import Foundation

/// Horaires bus pre-calcules (bucket Storage `bus-data`), cache disque.
/// Reseaux pilotes : voir `Config.busStoragePilotNetworks`.
actor BusScheduleService {
    static let shared = BusScheduleService()
    private init() {}

    enum BusScheduleError: LocalizedError {
        case http(Int, path: String)
        case unavailable
        case missingStopSchedule(stopId: String)
        var errorDescription: String? {
            switch self {
            case .http(let code, _): return "Erreur reseau (HTTP \(code))"
            case .unavailable: return "Horaires bus indisponibles"
            case .missingStopSchedule(let stopId): return "Horaires indisponibles pour l'arrêt \(stopId)"
            }
        }
    }

    private let decoder = JSONDecoder()
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.httpMaximumConnectionsPerHost = 6
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: cfg)
    }()

    private var manifestCache: [String: BusNetworkManifest] = [:]
    private var scheduleCache: [String: BusStopScheduleFile] = [:]
    private var tripCache: [String: BusTripStopTimesFile] = [:]
    private var routesCache: [String: BusRoutesIndexFile] = [:]

    /// Reseau pilote : horaires **uniquement** via Storage (pas de repli Postgres).
    func supportsStorage(networkId: String) -> Bool {
        Config.busStoragePilotNetworks.contains(networkId)
    }

    // MARK: - Manifest / index

    func loadManifest(networkId: String) async throws -> BusNetworkManifest {
        if let cached = manifestCache[networkId] { return cached }
        if let disk: BusNetworkManifest = loadFromDisk(networkId: networkId, name: "manifest.json") {
            manifestCache[networkId] = disk
            Task { try? await self.fetchManifestFromNetwork(networkId: networkId) }
            return disk
        }
        return try await fetchManifestFromNetwork(networkId: networkId)
    }

    func loadRoutesIndex(networkId: String) async throws -> BusRoutesIndexFile {
        if let cached = routesCache[networkId] { return cached }
        if let disk: BusRoutesIndexFile = loadFromDisk(networkId: networkId, name: "routes.json") {
            routesCache[networkId] = disk
            Task { try? await self.fetchRoutesFromNetwork(networkId: networkId) }
            return disk
        }
        return try await fetchRoutesFromNetwork(networkId: networkId)
    }

    func loadRoute(networkId: String, routeId: String) async -> BusRoute? {
        guard supportsStorage(networkId: networkId) else { return nil }
        guard let index = try? await loadRoutesIndex(networkId: networkId),
              let entry = index.routes.first(where: { $0.routeId == routeId }) else { return nil }
        return BusRoute(storageEntry: entry, networkId: networkId)
    }

    struct RouteFavoriteMetadata: Sendable {
        let longName: String?
        let shortName: String?
        let color: String?
    }

    /// Metadonnees ligne depuis `routes.json` (favoris profil / accueil).
    func routeFavoriteMetadata(networkId: String, routeIds: Set<String>) async -> [String: RouteFavoriteMetadata] {
        guard supportsStorage(networkId: networkId) else { return [:] }
        guard let index = try? await loadRoutesIndex(networkId: networkId) else { return [:] }

        var map: [String: RouteFavoriteMetadata] = [:]
        for entry in index.routes where routeIds.contains(entry.routeId) {
            map[entry.routeId] = RouteFavoriteMetadata(
                longName: Self.nonEmpty(entry.routeLongName),
                shortName: Self.nonEmpty(entry.routeShortName),
                color: Self.nonEmpty(entry.routeColor)
            )
        }
        return map
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    // MARK: - Horaires arret

    func loadStopSchedule(networkId: String, stopId: String) async throws -> BusStopScheduleFile {
        let trimmed = stopId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw BusScheduleError.missingStopSchedule(stopId: stopId) }

        let key = cacheKey(networkId: networkId, suffix: trimmed)
        if let cached = scheduleCache[key] { return cached }
        let fileName = BusScheduleFormatting.encodedStopId(trimmed) + ".json"
        guard !fileName.isEmpty, fileName != ".json" else {
            throw BusScheduleError.missingStopSchedule(stopId: trimmed)
        }
        if let disk: BusStopScheduleFile = loadFromDisk(
            networkId: networkId,
            name: "schedules/\(fileName)"
        ) {
            scheduleCache[key] = disk
            Task { try? await self.fetchStopScheduleFromNetwork(networkId: networkId, stopId: trimmed) }
            return disk
        }
        return try await fetchStopScheduleFromNetwork(networkId: networkId, stopId: trimmed)
    }

    /// Arret sans fichier Storage (ex. voisin Postgres sans depart GTFS) — nil, pas d'erreur.
    private func loadStopScheduleIfPresent(networkId: String, stopId: String) async -> BusStopScheduleFile? {
        try? await loadStopSchedule(networkId: networkId, stopId: stopId)
    }

    /// Liste complete (widget, collocated, ancienne RPC) avec option veille ≥ 24h.
    func fetchResolvedDepartures(
        networkId: String,
        stopIds: [String],
        primaryStopId: String,
        date: Date,
        startTime: String,
        includeOvernightFromPreviousDay: Bool,
        screen: String
    ) async throws -> [BusScheduleResolvedRow] {
        let rows = try await resolvedDepartures(
            networkId: networkId,
            stopIds: stopIds,
            primaryStopId: primaryStopId,
            date: date,
            startTime: startTime,
            includeOvernightFromPreviousDay: includeOvernightFromPreviousDay
        )
        BusScheduleDiagnostics.record(networkId: networkId, source: .storage, screen: screen)
        return rows
    }

    func fetchSchedulePageWithStops(
        networkId: String,
        stopIds: [String],
        primaryStopId: String,
        date: Date,
        startTime: String,
        includeOvernightFromPreviousDay: Bool,
        offset: Int,
        limit: Int,
        screen: String = "StopScheduleView.paged"
    ) async throws -> (rows: [BusScheduleResolvedRow], hasMore: Bool) {
        let deduped = try await resolvedDepartures(
            networkId: networkId,
            stopIds: stopIds,
            primaryStopId: primaryStopId,
            date: date,
            startTime: startTime,
            includeOvernightFromPreviousDay: includeOvernightFromPreviousDay
        )
        BusScheduleDiagnostics.record(networkId: networkId, source: .storage, screen: screen)

        let start = min(max(offset, 0), deduped.count)
        let end = min(start + limit + 1, deduped.count)
        let slice = Array(deduped[start..<end])
        let hasMore = slice.count > limit
        let page = hasMore ? Array(slice.prefix(limit)) : slice
        return (page, hasMore)
    }

    // MARK: - Trajet favori / detail course

    func lookupStopTime(
        networkId: String,
        tripId: String,
        stopId: String,
        preferDeparture: Bool,
        screen: String
    ) async -> BusScheduleStopTimeInfo {
        guard supportsStorage(networkId: networkId) else {
            return BusScheduleStopTimeInfo(time: nil, stopSequence: nil)
        }
        do {
            if let entries = try? await loadTripStopTimes(
                networkId: networkId, tripId: tripId, screen: screen
            ), let entry = entries.first(where: { $0.stopId == stopId }) {
                let time = preferDeparture
                    ? (entry.departureTime ?? entry.arrivalTime)
                    : (entry.arrivalTime ?? entry.departureTime)
                return BusScheduleStopTimeInfo(time: time, stopSequence: entry.stopSequence)
            }
            if let file = try? await loadStopSchedule(networkId: networkId, stopId: stopId),
               let dep = file.departures.first(where: { $0.tripId == tripId }) {
                BusScheduleDiagnostics.record(networkId: networkId, source: .storage, screen: screen)
                return BusScheduleStopTimeInfo(time: dep.departureTime, stopSequence: dep.stopSequence)
            }
        } catch {}
        return BusScheduleStopTimeInfo(time: nil, stopSequence: nil)
    }

    func tripRunsOnDate(
        networkId: String,
        tripId: String,
        stopId: String,
        date: Date,
        screen: String
    ) async -> Bool? {
        guard supportsStorage(networkId: networkId) else { return nil }
        do {
            let file = try await loadStopSchedule(networkId: networkId, stopId: stopId)
            guard let dep = file.departures.first(where: { $0.tripId == tripId }) else { return true }
            BusScheduleDiagnostics.record(networkId: networkId, source: .storage, screen: screen)
            return dep.calendar.runs(on: date)
        } catch {
            return nil
        }
    }

    func loadTripStopTimes(
        networkId: String,
        tripId: String,
        screen: String,
        recordDiagnostics: Bool = true
    ) async throws -> [StopTimeEntry] {
        let file = try await loadTripStopTimesFile(networkId: networkId, tripId: tripId)
        if recordDiagnostics {
            BusScheduleDiagnostics.record(networkId: networkId, source: .storage, screen: screen)
        }
        return file.stopTimes.map { row in
            StopTimeEntry(
                stopId: row.stopId,
                arrivalTime: row.arrivalTime,
                departureTime: row.departureTime,
                stopSequence: row.stopSequence,
                stops: row.stopName.map { StopInfo(stopId: row.stopId, stopName: $0, city: nil, stopDesc: nil, stopLat: nil, stopLon: nil) }
            )
        }
    }

    // MARK: - Internals

    private func resolvedDepartures(
        networkId: String,
        stopIds: [String],
        primaryStopId: String,
        date: Date,
        startTime: String,
        includeOvernightFromPreviousDay: Bool
    ) async throws -> [BusScheduleResolvedRow] {
        let ids = Array(Set(stopIds.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }))
        let primary = primaryStopId.trimmingCharacters(in: .whitespacesAndNewlines)
        let queryStopIds = ids.isEmpty ? [primary] : ids

        var resolved: [BusScheduleResolvedRow] = []
        for sid in queryStopIds {
            let file: BusStopScheduleFile
            if sid == primary {
                do {
                    file = try await loadStopSchedule(networkId: networkId, stopId: sid)
                } catch BusScheduleError.http(404, _), BusScheduleError.http(400, _) {
                    throw BusScheduleError.missingStopSchedule(stopId: sid)
                }
            } else if let optional = await loadStopScheduleIfPresent(networkId: networkId, stopId: sid) {
                file = optional
            } else {
                continue
            }
            resolved.append(contentsOf: filterDepartures(
                file.departures, date: date, startTime: startTime,
                includeOvernightFromPreviousDay: false, assignedStopId: sid))
        }
        if includeOvernightFromPreviousDay {
            let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: date) ?? date
            for sid in queryStopIds {
                if let file = await loadStopScheduleIfPresent(networkId: networkId, stopId: sid) {
                    resolved.append(contentsOf: filterDepartures(
                        file.departures, date: yesterday, startTime: "00:00:00",
                        includeOvernightFromPreviousDay: true, assignedStopId: sid))
                }
            }
        }

        var seen = Set<String>()
        resolved.sort {
            BusScheduleFormatting.departureSeconds($0.departure.departureTime)
                < BusScheduleFormatting.departureSeconds($1.departure.departureTime)
        }
        return resolved.filter { row in
            seen.insert("\(row.departure.tripId)|\(row.departure.departureTime)").inserted
        }
    }

    private func filterDepartures(
        _ departures: [BusScheduleDeparture],
        date: Date,
        startTime: String,
        includeOvernightFromPreviousDay: Bool,
        assignedStopId: String
    ) -> [BusScheduleResolvedRow] {
        let threshold = BusScheduleFormatting.startTimeSeconds(startTime)
        return departures.compactMap { dep in
            guard dep.routeType != 715 else { return nil }
            guard dep.calendar.runs(on: date) else { return nil }
            let secs = BusScheduleFormatting.departureSeconds(dep.departureTime)
            if includeOvernightFromPreviousDay {
                guard secs >= 24 * 3600 else { return nil }
            } else {
                guard secs >= threshold else { return nil }
            }
            return BusScheduleResolvedRow(departure: dep, stopId: assignedStopId)
        }
    }

    private func loadTripStopTimesFile(networkId: String, tripId: String) async throws -> BusTripStopTimesFile {
        let key = cacheKey(networkId: networkId, suffix: "trip|\(tripId)")
        if let cached = tripCache[key] { return cached }
        let fileName = BusScheduleFormatting.encodedTripId(tripId) + ".json"
        if let disk: BusTripStopTimesFile = loadFromDisk(networkId: networkId, name: "trips/\(fileName)") {
            tripCache[key] = disk
            Task { try? await self.fetchTripFromNetwork(networkId: networkId, tripId: tripId) }
            return disk
        }
        return try await fetchTripFromNetwork(networkId: networkId, tripId: tripId)
    }

    private func fetchManifestFromNetwork(networkId: String) async throws -> BusNetworkManifest {
        let url = URL(string: "\(Config.busDataBaseURL)/\(networkId)/manifest.json")!
        let (data, manifest): (Data, BusNetworkManifest) = try await fetch(url, path: url.path)
        manifestCache[networkId] = manifest
        applyVersion(networkId: networkId, generatedAt: manifest.generatedAt)
        writeDisk(networkId: networkId, name: "manifest.json", data: data)
        return manifest
    }

    private func fetchRoutesFromNetwork(networkId: String) async throws -> BusRoutesIndexFile {
        let url = URL(string: "\(Config.busDataBaseURL)/\(networkId)/routes.json")!
        let (data, index): (Data, BusRoutesIndexFile) = try await fetch(url, path: url.path)
        routesCache[networkId] = index
        writeDisk(networkId: networkId, name: "routes.json", data: data)
        return index
    }

    private func scheduleURL(networkId: String, stopId: String) -> URL? {
        let fileName = BusScheduleFormatting.encodedStopId(stopId) + ".json"
        guard !fileName.isEmpty, fileName != ".json" else { return nil }
        var components = URLComponents(string: Config.busDataBaseURL)
        components?.path += "/\(networkId)/schedules/\(fileName)"
        return components?.url
    }

    private func tripURL(networkId: String, tripId: String) -> URL? {
        let fileName = BusScheduleFormatting.encodedTripId(tripId) + ".json"
        guard !fileName.isEmpty, fileName != ".json" else { return nil }
        var components = URLComponents(string: Config.busDataBaseURL)
        components?.path += "/\(networkId)/trips/\(fileName)"
        return components?.url
    }

    private func fetchStopScheduleFromNetwork(networkId: String, stopId: String) async throws -> BusStopScheduleFile {
        guard let url = scheduleURL(networkId: networkId, stopId: stopId) else {
            throw BusScheduleError.missingStopSchedule(stopId: stopId)
        }
        let (data, file): (Data, BusStopScheduleFile) = try await fetch(url, path: url.path)
        scheduleCache[cacheKey(networkId: networkId, suffix: stopId)] = file
        let fileName = BusScheduleFormatting.encodedStopId(stopId) + ".json"
        writeDisk(networkId: networkId, name: "schedules/\(fileName)", data: data)
        return file
    }

    private func fetchTripFromNetwork(networkId: String, tripId: String) async throws -> BusTripStopTimesFile {
        guard let url = tripURL(networkId: networkId, tripId: tripId) else {
            throw BusScheduleError.http(400, path: tripId)
        }
        let (data, file): (Data, BusTripStopTimesFile) = try await fetch(url, path: url.path)
        tripCache[cacheKey(networkId: networkId, suffix: "trip|\(tripId)")] = file
        let fileName = BusScheduleFormatting.encodedTripId(tripId) + ".json"
        writeDisk(networkId: networkId, name: "trips/\(fileName)", data: data)
        return file
    }

    private func fetch<T: Decodable>(_ url: URL, path: String) async throws -> (Data, T) {
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw BusScheduleError.http(http.statusCode, path: path)
        }
        return (data, try decoder.decode(T.self, from: data))
    }

    private func cacheKey(networkId: String, suffix: String) -> String {
        "\(networkId)|\(suffix)"
    }

    private func versionKey(networkId: String) -> String {
        "bus_data_version_\(networkId)"
    }

    private func applyVersion(networkId: String, generatedAt: String) {
        let key = versionKey(networkId: networkId)
        let stored = UserDefaults.standard.string(forKey: key)
        if stored != generatedAt {
            clearDiskCache(networkId: networkId)
            scheduleCache = scheduleCache.filter { !$0.key.hasPrefix("\(networkId)|") }
            tripCache = tripCache.filter { !$0.key.hasPrefix("\(networkId)|") }
            routesCache.removeValue(forKey: networkId)
            UserDefaults.standard.set(generatedAt, forKey: key)
        }
    }

    private func cacheDir(networkId: String) -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("bus-data/\(networkId)", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func writeDisk(networkId: String, name: String, data: Data) {
        let dest = cacheDir(networkId: networkId).appendingPathComponent(name)
        let parent = dest.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: parent.path) {
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        try? data.write(to: dest, options: .atomic)
    }

    private func loadFromDisk<T: Decodable>(networkId: String, name: String) -> T? {
        let dest = cacheDir(networkId: networkId).appendingPathComponent(name)
        guard let data = try? Data(contentsOf: dest) else { return nil }
        return try? decoder.decode(T.self, from: data)
    }

    private func clearDiskCache(networkId: String) {
        try? FileManager.default.removeItem(at: cacheDir(networkId: networkId))
    }
}

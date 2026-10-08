import Foundation
import CoreLocation
import MapKit

// MARK: - Modèles

struct CitywayScheduleStop: Identifiable, Hashable {
    let id: Int
    let logicalId: Int?
    let code: String?
    let name: String
    let locality: String?
    let latitude: Double
    let longitude: Double
    let order: Int
    let isFirst: Bool
    let isLast: Bool
    /// Original GTFS visit sequence, including zero. Display order is separately
    /// one-based so visits 0 and 1 can never overwrite the same timeline cell.
    var gtfsSequence: Int? = nil

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var displayTitle: String { name }

    var displaySubtitle: String? {
        guard let city = locality?.trimmingCharacters(in: .whitespacesAndNewlines), !city.isEmpty else {
            return nil
        }
        return city
    }

    /// Passage dans la grille (order), pas l’arrêt physique.
    /// Ligne boucle : Gare départ et Gare terminus partagent le même `id`.
    var scheduleCellKey: Int { order > 0 ? order : id }
}

struct CitywayScheduleTrip: Identifiable, Hashable {
    let id: Int
    let destination: String
    let firstDate: Date
    /// A native aggregate course keeps its own identity; this is never a Cityway VJourney.
    var idfmGTFSJourneyRef: String? = nil
    var idfmGTFSServiceDay: String? = nil
}

struct CitywayScheduleCell: Hashable {
    let date: Date
    /// IDFM peut publier l'arrivée et le départ sur deux lignes du même arrêt.
    /// `date` reste le départ ; cette heure conserve l'arrivée du passage regroupé.
    let arrivalDate: Date?
    let displayTime: String
    let isCanceled: Bool
    let isDisrupted: Bool
    /// Heure SAE (`realDateTime`) — présente même sans GPS (véhicule non connecté).
    let realDate: Date?
    /// Forecast-only native courses have no published theoretical baseline.
    let hasScheduledTime: Bool

    init(
        date: Date,
        displayTime: String,
        isCanceled: Bool,
        isDisrupted: Bool,
        realDate: Date? = nil,
        arrivalDate: Date? = nil,
        hasScheduledTime: Bool = true
    ) {
        self.date = date
        self.arrivalDate = arrivalDate
        self.displayTime = displayTime
        self.isCanceled = isCanceled
        self.isDisrupted = isDisrupted
        self.realDate = realDate
        self.hasScheduledTime = hasScheduledTime
    }

    /// Retard / avance en minutes (`realDateTime` − `dateTime`). `nil` si pas de temps réel.
    var delayMinutes: Int? {
        Self.delayMinutes(aimed: date, expected: realDate)
    }

    static func delayMinutes(aimed: Date, expected: Date?) -> Int? {
        guard let expected else { return nil }
        let delay = Int((expected.timeIntervalSince(aimed) / 60.0).rounded())
        guard abs(delay) <= 120 else { return nil }
        return delay
    }
}

/// Temps réel d’une course Cityway (`Schedules/Line` + `realTime=true`).
struct CitywayTripRealtimeHour: Equatable {
    let stopOrder: Int
    let stopId: Int?
    let realDate: Date?
    let isCanceled: Bool
}

struct CitywayLineSchedule: Hashable {
    let direction: Int
    let directionName: String
    let stops: [CitywayScheduleStop]
    let trips: [CitywayScheduleTrip]
    /// Clé = `scheduleCellKey` (order du passage), puis vehicleJourneyId.
    /// Jamais `stop.id` seul : sur une boucle, départ et terminus sont le même arrêt.
    let cells: [Int: [Int: CitywayScheduleCell]]

    func cell(stop: CitywayScheduleStop, tripId: Int) -> CitywayScheduleCell? {
        cells[stop.scheduleCellKey]?[tripId]
    }

    /// Met à jour `realDateTime` / `isCanceled` d’une course sans toucher aux autres.
    func applyingTripRealtime(tripId: Int, hours: [CitywayTripRealtimeHour]) -> CitywayLineSchedule {
        guard !hours.isEmpty else { return self }
        var byOrder: [Int: CitywayTripRealtimeHour] = [:]
        var byStopId: [Int: CitywayTripRealtimeHour] = [:]
        for hour in hours {
            byOrder[hour.stopOrder] = hour
            if let stopId = hour.stopId {
                byStopId[stopId] = hour
            }
        }
        var next = cells
        var changed = false
        for stop in stops {
            let hour = byOrder[stop.order]
                ?? byOrder[stop.scheduleCellKey]
                ?? byStopId[stop.id]
            guard let hour, let cell = next[stop.scheduleCellKey]?[tripId] else { continue }
            if cell.realDate == hour.realDate, cell.isCanceled == hour.isCanceled { continue }
            var byTrip = next[stop.scheduleCellKey] ?? [:]
            byTrip[tripId] = CitywayScheduleCell(
                date: cell.date,
                displayTime: cell.displayTime,
                isCanceled: hour.isCanceled,
                isDisrupted: cell.isDisrupted,
                realDate: hour.realDate,
                arrivalDate: cell.arrivalDate
            )
            next[stop.scheduleCellKey] = byTrip
            changed = true
        }
        guard changed else { return self }
        return CitywayLineSchedule(
            direction: direction,
            directionName: directionName,
            stops: stops,
            trips: trips,
            cells: next
        )
    }
}

struct CitywayLineGeometry {
    let direction: Int
    let polylines: [[CLLocationCoordinate2D]]
}

struct CitywayLineScheduleBundle {
    let lineId: Int
    let baseURL: String
    let lineNumber: String?
    let schedules: [Int: CitywayLineSchedule]
    let geometries: [Int: CitywayLineGeometry]
    let directionNames: [Int: String]
}

struct CitywayStopServingLine: Hashable {
    let id: Int
    let number: String
    let colorHex: String?
}

enum CitywayLineScheduleError: LocalizedError {
    case unsupportedNetwork
    case empty
    case unavailable

    var errorDescription: String? {
        switch self {
        case .unsupportedNetwork:
            return "Cette ligne n’a pas d’horaires Cityway. L’horaire classique reste disponible."
        case .empty:
            return "Aucun horaire publié pour cette date."
        case .unavailable:
            return "Les horaires complets sont momentanément indisponibles. Réessayez."
        }
    }
}

// MARK: - Service (API Cityway, sans RPC Supabase)

/// Snapshot synchrone des `Name` GetLinesDetails — 1er frame de DirectionView sans GTFS.
enum CitywayDirectionNamesMemory {
    private static let lock = NSLock()
    private static var byRoute: [String: [Int: String]] = [:]

    static func peek(networkId: String, routeId: String) -> [Int: String]? {
        lock.lock()
        defer { lock.unlock() }
        let names = byRoute[routeKey(networkId: networkId, routeId: routeId)]
        return names?.isEmpty == false ? names : nil
    }

    static func store(networkId: String, routeId: String, names: [Int: String]) {
        guard !names.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        byRoute[routeKey(networkId: networkId, routeId: routeId)] = names
    }

    private static func routeKey(networkId: String, routeId: String) -> String {
        "\(SupabaseService.normalizedNetworkId(networkId))|\(routeId)"
    }
}

/// Horaires + tracé d’une ligne via le portail Cityway (même source qu’oise-mobilite.fr).
/// Un appel `Schedules/Line` ramène toute la grille du jour — pas les chaînes GTFS de TimetableView.
actor CitywayLineScheduleService {
    static let shared = CitywayLineScheduleService()

    static var serviceCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        return calendar
    }

    private let session: URLSession
    private let now: @Sendable () -> Date
    private var cache: [String: (date: Date, bundle: CitywayLineScheduleBundle)] = [:]
    private var routeCache: [String: (date: Date, bundle: CitywayLineScheduleBundle)] = [:]
    private var inFlight: [String: Task<CitywayLineScheduleBundle, Error>] = [:]
    private var stopLayoutCache: [String: [Int: CitywayLineSchedule]] = [:]
    private var stopLinesCache: [String: (date: Date, lines: [CitywayStopServingLine])] = [:]
    private var stopLinesInFlight: [String: Task<[CitywayStopServingLine], Never>] = [:]
    private var scheduleByKey: [String: (date: Date, schedule: CitywayLineSchedule?)] = [:]
    private var directionNamesByLine: [String: (date: Date, names: [Int: String])] = [:]
    private var directionNamesInFlight: [String: Task<[Int: String], Never>] = [:]
    private let cacheTtl: TimeInterval = 90
    private let theoreticalCacheTtl: TimeInterval = 15 * 60
    private let stopLinesTtl: TimeInterval = 10 * 60
    private let stopLinesConcurrency = 6

    init(session: URLSession = .shared, now: @escaping @Sendable () -> Date = { Date() }) {
        self.session = session
        self.now = now
    }

    private func routeCacheLifetime(_ networkId: String) -> TimeInterval {
        IDFMTransportSource.matches(networkId) ? theoreticalCacheTtl : cacheTtl
    }

    /// Temps réel d’une course (`realDateTime`), GPS ou non — même source qu’oise-mobilite.fr.
    func tripRealtimeHours(
        lineId: Int,
        direction: Int,
        vehicleJourneyId: Int,
        date: Date,
        baseURL: String
    ) async -> [CitywayTripRealtimeHour] {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var components = URLComponents(string: "\(base)/media/api/v1/fr/Schedules/Line/\(lineId)") else {
            return []
        }
        components.queryItems = [
            URLQueryItem(name: "realTime", value: "true"),
            URLQueryItem(name: "direction", value: String(direction)),
            URLQueryItem(name: "vehicleJourneyId", value: String(vehicleJourneyId)),
            URLQueryItem(name: "nbItems", value: "200"),
            URLQueryItem(name: "date", value: Self.scheduleDateParam(date)),
            URLQueryItem(name: "userId", value: "TSI_OISEMOB"),
        ]
        guard let url = components.url, let json = await getJSON(url),
              let stopHours = json["stopHours"] as? [[String: Any]]
        else { return [] }

        let cal = Self.serviceCalendar
        let dayStart = cal.startOfDay(for: date)
        let windowEnd = dayStart.addingTimeInterval(36 * 3600)
        var hours: [CitywayTripRealtimeHour] = []
        hours.reserveCapacity(stopHours.count)
        for (index, row) in stopHours.enumerated() {
            let order = intValue(row["order"]) ?? (index + 1)
            let stopId = intValue((row["stop"] as? [String: Any])?["id"])
                ?? intValue((row["stop"] as? [String: Any])?["logicalId"])
            let list = (row["hours"] as? [[String: Any]]) ?? []
            let match = list.first { hour in
                guard let dest = hour["destination"] as? [String: Any] else { return false }
                return intValue(dest["vehicleJourneyId"]) == vehicleJourneyId
                    || intValue(dest["id"]) == vehicleJourneyId
            } ?? (list.count == 1 ? list.first : nil)
            guard let hour = match,
                  let raw = hour["dateTime"] as? String,
                  let dateValue = Self.parseLocalISO(raw),
                  dateValue >= dayStart, dateValue < windowEnd
            else { continue }
            hours.append(
                CitywayTripRealtimeHour(
                    stopOrder: order,
                    stopId: stopId,
                    realDate: Self.hourRealDate(hour),
                    isCanceled: Self.hourIsCanceled(hour)
                )
            )
        }
        return hours
    }

    func cachedIfFresh(networkId: String, routeId: String, date: Date) -> CitywayLineScheduleBundle? {
        let key = routeCacheKey(networkId: networkId, routeId: routeId, date: date)
        guard let cached = routeCache[key], now().timeIntervalSince(cached.date) < routeCacheLifetime(networkId) else {
            return nil
        }
        return cached.bundle
    }

    /// Noms de terminus publiés, réutilisant le catalogue IDFM sans requête par ligne.
    func directionNames(
        networkId: String,
        routeShortName: String,
        routeId: String
    ) async -> [Int: String] {
        if IDFMTransportSource.matches(networkId) {
            let names = (try? await IDFMTransportService.shared.directionNames(routeId: routeId)) ?? [:]
            CitywayDirectionNamesMemory.store(networkId: networkId, routeId: routeId, names: names)
            return names
        }
        guard let resolved = await CitywaySDHLineResolver.resolve(
            networkId: networkId,
            routeShortName: routeShortName,
            routeId: routeId
        ) else { return [:] }
        let names = await directionNames(networkId: networkId, routeId: routeId, lineId: resolved.lineId, baseURL: resolved.baseURL)
        CitywayDirectionNamesMemory.store(networkId: networkId, routeId: routeId, names: names)
        return names
    }

    /// Démarre le fetch pendant que l’utilisateur choisit la direction.
    func prefetch(networkId: String, routeShortName: String, routeId: String, date: Date = Date()) async {
        let day = Self.serviceCalendar.startOfDay(for: date)
        if cachedIfFresh(networkId: networkId, routeId: routeId, date: day) != nil { return }
        _ = try? await load(networkId: networkId, routeShortName: routeShortName, routeId: routeId, date: day)
    }

    func load(
        networkId: String,
        routeShortName: String,
        routeId: String,
        date: Date,
        force: Bool = false
    ) async throws -> CitywayLineScheduleBundle {
        let day = Self.serviceCalendar.startOfDay(for: date)
        let routeKey = routeCacheKey(networkId: networkId, routeId: routeId, date: day)
        if !force, let cached = routeCache[routeKey], now().timeIntervalSince(cached.date) < routeCacheLifetime(networkId) {
            return cached.bundle
        }
        if !force, let existing = inFlight[routeKey] {
            return try await existing.value
        }

        let task = Task<CitywayLineScheduleBundle, Error> {
            try await self.fetchBundle(
                networkId: networkId,
                routeShortName: routeShortName,
                routeId: routeId,
                date: day,
                force: force
            )
        }
        inFlight[routeKey] = task
        do {
            let bundle = try await task.value
            inFlight[routeKey] = nil
            return bundle
        } catch {
            inFlight[routeKey] = nil
            throw error
        }
    }

    private func routeCacheKey(networkId: String, routeId: String, date: Date) -> String {
        "\(SupabaseService.normalizedNetworkId(networkId))|\(routeId)|\(Self.dayKey(date))"
    }

    private func fetchBundle(
        networkId: String,
        routeShortName: String,
        routeId: String,
        date: Date,
        force: Bool
    ) async throws -> CitywayLineScheduleBundle {
        guard let resolved = await CitywaySDHLineResolver.resolve(
            networkId: networkId,
            routeShortName: routeShortName,
            routeId: routeId
        ) else {
            throw CitywayLineScheduleError.unsupportedNetwork
        }

        let realTime = !IDFMTransportSource.matches(networkId)
        let day = Self.dayKey(date)
        let cacheKey = "\(resolved.baseURL)|\(resolved.lineId)|\(day)|\(realTime)"
        if !force, let cached = cache[cacheKey], now().timeIntervalSince(cached.date) < routeCacheLifetime(networkId) {
            rememberRoute(networkId: networkId, routeId: routeId, date: date, bundle: cached.bundle, fetchedAt: cached.date)
            return cached.bundle
        }

        let prevDate = Self.serviceCalendar.date(byAdding: .day, value: -1, to: date) ?? date
        async let details = directionNames(networkId: networkId, routeId: routeId, lineId: resolved.lineId, baseURL: resolved.baseURL)
        async let shapes = fetchShapes(lineId: resolved.lineId, baseURL: resolved.baseURL)
        async let dir1 = try fetchSchedule(
            lineId: resolved.lineId,
            direction: 1,
            date: date,
            baseURL: resolved.baseURL,
            realTime: realTime,
            force: force && !realTime
        )
        async let dir2 = try fetchSchedule(
            lineId: resolved.lineId,
            direction: 2,
            date: date,
            baseURL: resolved.baseURL,
            realTime: realTime,
            force: force && !realTime
        )
        async let prev1 = try fetchSchedule(
            lineId: resolved.lineId,
            direction: 1,
            date: prevDate,
            baseURL: resolved.baseURL,
            realTime: realTime,
            force: force && !realTime
        )
        async let prev2 = try fetchSchedule(
            lineId: resolved.lineId,
            direction: 2,
            date: prevDate,
            baseURL: resolved.baseURL,
            realTime: realTime,
            force: force && !realTime
        )

        let (publishedNames, geometries, schedule1, schedule2, overnight1, overnight2) = try await (
            details, shapes, dir1, dir2, prev1, prev2
        )
        var names = publishedNames
        if !realTime {
            for schedule in [schedule1, schedule2].compactMap({ $0 }) where names[schedule.direction]?.isEmpty != false {
                if let name = Self.humanTerminus(schedule.directionName) { names[schedule.direction] = name }
            }
        }

        var schedules: [Int: CitywayLineSchedule] = [:]
        if var s1 = schedule1 {
            if let name = names[1], !name.isEmpty { s1 = s1.withDirectionName(name) }
            schedules[1] = s1
        }
        if var s2 = schedule2 {
            if let name = names[2], !name.isEmpty { s2 = s2.withDirectionName(name) }
            schedules[2] = s2
        }
        if let overnight1 {
            schedules[1] = (schedules[1] ?? overnight1.withoutTrips()).mergingOvernight(from: overnight1, onto: date)
        }
        if let overnight2 {
            schedules[2] = (schedules[2] ?? overnight2.withoutTrips()).mergingOvernight(from: overnight2, onto: date)
        }
        let layoutKey = "\(resolved.baseURL)|\(resolved.lineId)"
        fillStopsIfNeeded(schedules: &schedules, layoutKey: layoutKey, layoutOnly: !realTime)
        // Jour sans circulation : on garde le tracé et les arrêts, sans recycler les horaires d’un autre jour.
        guard !schedules.isEmpty || !geometries.isEmpty || !names.isEmpty else {
            throw CitywayLineScheduleError.empty
        }

        let bundle = CitywayLineScheduleBundle(
            lineId: resolved.lineId,
            baseURL: resolved.baseURL,
            lineNumber: resolved.lineNumber,
            schedules: schedules,
            geometries: geometries,
            directionNames: names
        )
        cache[cacheKey] = (now(), bundle)
        rememberRoute(networkId: networkId, routeId: routeId, date: date, bundle: bundle)
        return bundle
    }

    private func rememberRoute(networkId: String, routeId: String, date: Date, bundle: CitywayLineScheduleBundle, fetchedAt: Date? = nil) {
        routeCache[routeCacheKey(networkId: networkId, routeId: routeId, date: date)] = (fetchedAt ?? now(), bundle)
        CitywayDirectionNamesMemory.store(
            networkId: networkId,
            routeId: routeId,
            names: bundle.directionNames
        )
        if IDFMTransportSource.matches(networkId) { trimTheoreticalCaches() }
    }

    /// Keep a few recently opened IDFM lines without retaining an unbounded
    /// number of complete day grids. Other networks keep their existing cache.
    private func trimTheoreticalCaches() {
        let routePrefix = "\(SupabaseService.normalizedNetworkId(IDFMTransportSource.networkId))|"
        for key in routeCache.filter({ $0.key.hasPrefix(routePrefix) })
            .sorted(by: { $0.value.date > $1.value.date }).dropFirst(8).map(\.key) {
            routeCache.removeValue(forKey: key)
        }
        for key in cache.filter({ $0.key.hasSuffix("|false") })
            .sorted(by: { $0.value.date > $1.value.date }).dropFirst(8).map(\.key) {
            cache.removeValue(forKey: key)
        }
        for key in scheduleByKey.filter({ $0.key.hasSuffix("|false") })
            .sorted(by: { $0.value.date > $1.value.date }).dropFirst(32).map(\.key) {
            scheduleByKey.removeValue(forKey: key)
        }
    }

    /// Premier jour après `from` qui a au moins une course.
    /// Scan chronologique par vagues — ne pas sauter via un calendrier GTFS
    /// incomplet (ex. rentrée 1er sept alors qu’il y a des courses le 24 août).
    func nextServiceDate(
        networkId: String,
        routeShortName: String,
        routeId: String,
        from date: Date,
        preferredDirection: Int? = nil,
        preferDates: [Date] = []
    ) async -> Date? {
        guard let resolved = await CitywaySDHLineResolver.resolve(
            networkId: networkId,
            routeShortName: routeShortName,
            routeId: routeId
        ) else { return nil }
        let cal = Self.serviceCalendar
        let start = cal.startOfDay(for: date)
        let firstDir = preferredDirection ?? 1
        let secondDir = firstDir == 1 ? 2 : 1
        _ = preferDates

        func hasTrips(_ probe: Date) async -> Bool {
            async let a = try? fetchSchedule(
                lineId: resolved.lineId,
                direction: firstDir,
                date: probe,
                baseURL: resolved.baseURL,
                realTime: !IDFMTransportSource.matches(networkId)
            )
            async let b = try? fetchSchedule(
                lineId: resolved.lineId,
                direction: secondDir,
                date: probe,
                baseURL: resolved.baseURL,
                realTime: !IDFMTransportSource.matches(networkId)
            )
            let (s1, s2) = await (a, b)
            return (s1?.trips.isEmpty == false) || (s2?.trips.isEmpty == false)
        }

        func firstHit(in days: [Date]) async -> Date? {
            await withTaskGroup(of: Date?.self) { group in
                for day in days {
                    group.addTask { await hasTrips(day) ? day : nil }
                }
                var hits: [Date] = []
                for await hit in group {
                    if let hit { hits.append(hit) }
                }
                return hits.min()
            }
        }

        let waveSize = 6
        var remaining: [Date] = []
        remaining.reserveCapacity(45)
        for offset in 1...45 {
            if let probe = cal.date(byAdding: .day, value: offset, to: start) {
                remaining.append(probe)
            }
        }

        var index = 0
        while index < remaining.count {
            let end = min(index + waveSize, remaining.count)
            let wave = Array(remaining[index..<end])
            index = end
            if let hit = await firstHit(in: wave) {
                return hit
            }
        }
        return nil
    }

    /// Lignes qui desservent **ce poteau** (`GetLines?StopIds=` = id d’arrêt, jamais le logicalId :
    /// un logicalId collisionne avec des StopIds d’autres réseaux).
    func linesServing(
        stop: CitywayScheduleStop,
        baseURL: String,
        excludingLineId: Int?,
        excludingLineNumber: String?
    ) async -> [CitywayStopServingLine] {
        await linesServing(
            stopId: stop.id,
            baseURL: baseURL,
            excludingLineId: excludingLineId,
            excludingLineNumber: excludingLineNumber
        )
    }

    /// Plusieurs arrêts, concurrence limitée, cache + requêtes en vol partagées.
    func linesServing(
        stops: [CitywayScheduleStop],
        baseURL: String,
        excludingLineId: Int?,
        excludingLineNumber: String?
    ) async -> [Int: [CitywayStopServingLine]] {
        var result: [Int: [CitywayStopServingLine]] = [:]
        var pending: [CitywayScheduleStop] = []
        pending.reserveCapacity(stops.count)
        for stop in stops {
            let cached = cachedServingLines(
                stopId: stop.id,
                baseURL: baseURL,
                excludingLineId: excludingLineId,
                excludingLineNumber: excludingLineNumber
            )
            if let cached {
                result[stop.id] = cached
            } else {
                pending.append(stop)
            }
        }
        guard !pending.isEmpty else { return result }

        var index = 0
        while index < pending.count {
            let end = min(index + stopLinesConcurrency, pending.count)
            let chunk = pending[index..<end]
            index = end
            await withTaskGroup(of: (Int, [CitywayStopServingLine]).self) { group in
                for stop in chunk {
                    group.addTask {
                        let lines = await self.linesServing(
                            stopId: stop.id,
                            baseURL: baseURL,
                            excludingLineId: excludingLineId,
                            excludingLineNumber: excludingLineNumber
                        )
                        return (stop.id, lines)
                    }
                }
                for await (id, lines) in group {
                    result[id] = lines
                }
            }
        }
        return result
    }

    private func cachedServingLines(
        stopId: Int,
        baseURL: String,
        excludingLineId: Int?,
        excludingLineNumber: String?
    ) -> [CitywayStopServingLine]? {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let cacheKey = "\(base)|stop|\(stopId)"
        guard let cached = stopLinesCache[cacheKey], Date().timeIntervalSince(cached.date) < stopLinesTtl else {
            return nil
        }
        return filterServingLines(
            cached.lines,
            excludingLineId: excludingLineId,
            excludingLineNumber: excludingLineNumber
        )
    }

    private func linesServing(
        stopId: Int,
        baseURL: String,
        excludingLineId: Int?,
        excludingLineNumber: String?
    ) async -> [CitywayStopServingLine] {
        if let cached = cachedServingLines(
            stopId: stopId,
            baseURL: baseURL,
            excludingLineId: excludingLineId,
            excludingLineNumber: excludingLineNumber
        ) {
            return cached
        }
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let cacheKey = "\(base)|stop|\(stopId)"
        if let existing = stopLinesInFlight[cacheKey] {
            let parsed = await existing.value
            return filterServingLines(
                parsed,
                excludingLineId: excludingLineId,
                excludingLineNumber: excludingLineNumber
            )
        }
        let task = Task { await self.fetchServingLines(stopId: stopId, baseURL: base, cacheKey: cacheKey) }
        stopLinesInFlight[cacheKey] = task
        let parsed = await task.value
        if stopLinesInFlight[cacheKey] != nil { stopLinesInFlight[cacheKey] = nil }
        return filterServingLines(
            parsed,
            excludingLineId: excludingLineId,
            excludingLineNumber: excludingLineNumber
        )
    }

    private func fetchServingLines(stopId: Int, baseURL: String, cacheKey: String) async -> [CitywayStopServingLine] {
        guard var components = URLComponents(string: "\(baseURL)/api/transport/v3/line/GetLines/json") else {
            return []
        }
        components.queryItems = [URLQueryItem(name: "StopIds", value: String(stopId))]
        guard let url = components.url else { return [] }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 8
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else {
            return []
        }
        let parsed = parseServingLines(json)
        stopLinesCache[cacheKey] = (Date(), parsed)
        return parsed
    }

    private func parseServingLines(_ json: [String: Any]) -> [CitywayStopServingLine] {
        let rows = (json["Data"] as? [[String: Any]]) ?? []
        var seen = Set<Int>()
        var result: [CitywayStopServingLine] = []
        for row in rows {
            guard let id = intValue(row["Id"]) ?? intValue(row["id"]), seen.insert(id).inserted else { continue }
            if (row["IsDeleted"] as? Bool) == true { continue }
            if (row["IsPublished"] as? Bool) == false { continue }
            let number = ((row["Number"] as? String) ?? (row["Code"] as? String))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !number.isEmpty, number.count <= 8 else { continue }
            let color = ((row["Color"] as? String) ?? (row["color"] as? String))?
                .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            result.append(CitywayStopServingLine(id: id, number: number, colorHex: color?.isEmpty == true ? nil : color))
        }
        return result.sorted { $0.number.localizedStandardCompare($1.number) == .orderedAscending }
    }

    private func filterServingLines(
        _ lines: [CitywayStopServingLine],
        excludingLineId: Int?,
        excludingLineNumber: String?
    ) -> [CitywayStopServingLine] {
        let currentNumber = excludingLineNumber?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        return lines.filter { line in
            if let excludingLineId, line.id == excludingLineId { return false }
            if let currentNumber, !currentNumber.isEmpty {
                let number = line.number.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                if number == currentNumber { return false }
            }
            let haystack = line.number.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            if haystack.contains("tad") { return false }
            return true
        }
    }

    /// Les arrêts ne dépendent pas du calendrier : on les réutilise si le jour n’a aucune course.
    private func fillStopsIfNeeded(
        schedules: inout [Int: CitywayLineSchedule],
        layoutKey: String,
        layoutOnly: Bool = false
    ) {
        if schedules.values.contains(where: { !$0.stops.isEmpty }) {
            stopLayoutCache[layoutKey] = layoutOnly ? schedules.mapValues { $0.withoutTrips() } : schedules
            return
        }
        if let cached = stopLayoutCache[layoutKey], cached.values.contains(where: { !$0.stops.isEmpty }) {
            schedules = cached.mapValues { $0.withoutTrips() }
        }
    }

    private func directionNames(networkId: String, routeId: String, lineId: Int, baseURL: String) async -> [Int: String] {
        if IDFMTransportSource.matches(networkId) {
            return (try? await IDFMTransportService.shared.directionNames(routeId: routeId)) ?? [:]
        }
        return await directionNames(lineId: lineId, baseURL: baseURL)
    }

    private func directionNames(lineId: Int, baseURL: String) async -> [Int: String] {
        let key = "\(baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")))|\(lineId)"
        if let cached = directionNamesByLine[key], Date().timeIntervalSince(cached.date) < cacheTtl {
            return cached.names
        }
        if let existing = directionNamesInFlight[key] {
            return await existing.value
        }
        let task = Task { await self.fetchDirectionNames(lineId: lineId, baseURL: baseURL) }
        directionNamesInFlight[key] = task
        let names = await task.value
        if directionNamesInFlight[key] != nil { directionNamesInFlight[key] = nil }
        directionNamesByLine[key] = (Date(), names)
        return names
    }

    // MARK: - HTTP

    private func fetchDirectionNames(lineId: Int, baseURL: String) async -> [Int: String] {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/api/transport/v3/line/GetLinesDetails/json?LineIds=\(lineId)") else {
            return [:]
        }
        guard let json = await getJSON(url),
              let rows = json["Data"] as? [[String: Any]],
              let first = rows.first,
              let dirs = first["LineDirections"] as? [[String: Any]]
        else { return [:] }

        var result: [Int: String] = [:]
        var parts: [Int: [String]] = [:]
        for row in dirs {
            let dir = intValue(row["Direction"]) ?? intValue(row["direction"])
            guard let dir else { continue }
            if parts[dir] == nil { parts[dir] = [] }
            if let name = stringField(row["Name"] ?? row["name"]) {
                parts[dir, default: []].append(name)
            } else if let destination = stringField(row["Destination"] ?? row["destination"]) {
                parts[dir, default: []].append(destination)
            } else if let origin = stringField(row["Origin"] ?? row["origin"]) {
                parts[dir, default: []].append(origin)
            }
        }
        for (dir, raw) in parts {
            var seen = Set<String>()
            var unique: [String] = []
            for chunk in raw.flatMap({ $0.components(separatedBy: " / ") }) {
                let item = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
                guard item.count >= 2 else { continue }
                let key = item.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                    .lowercased()
                guard seen.insert(key).inserted else { continue }
                unique.append(item)
            }
            result[dir] = unique.isEmpty ? "" : unique.joined(separator: " / ")
        }
        return result
    }

    private func fetchShapes(lineId: Int, baseURL: String) async -> [Int: CitywayLineGeometry] {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/api/transport/v3/line/GetLinesShapes/json?LineIds=\(lineId)") else {
            return [:]
        }
        guard let json = await getJSON(url),
              let rows = json["Data"] as? [[String: Any]]
        else { return [:] }

        var result: [Int: CitywayLineGeometry] = [:]
        for row in rows {
            let dir = intValue(row["LineDirection"]) ?? intValue(row["lineDirection"]) ?? 0
            let wkt = (row["Shape"] as? String) ?? ""
            let polylines = Self.parseWKT(wkt)
            guard !polylines.isEmpty else { continue }
            if let existing = result[dir] {
                result[dir] = CitywayLineGeometry(
                    direction: dir,
                    polylines: existing.polylines + polylines
                )
            } else {
                result[dir] = CitywayLineGeometry(direction: dir, polylines: polylines)
            }
        }
        return result
    }

    private func fetchSchedule(
        lineId: Int,
        direction: Int,
        date: Date,
        baseURL: String,
        realTime: Bool = true,
        force: Bool = false
    ) async throws -> CitywayLineSchedule? {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let cacheKey = "\(base)|\(lineId)|\(direction)|\(Self.dayKey(date))|\(realTime)"
        if !force, let cached = scheduleByKey[cacheKey],
           now().timeIntervalSince(cached.date) < (realTime ? cacheTtl : theoreticalCacheTtl) {
            return cached.schedule
        }
        let dateParam = Self.scheduleDateParam(date)
        guard var components = URLComponents(string: "\(base)/media/api/v1/fr/Schedules/Line/\(lineId)") else {
            return nil
        }
        components.queryItems = [
            // `isCanceled` n’est rempli que si realTime=true (site oise-mobilite.fr).
            // On garde `dateTime` théorique pour le matching des courses.
            URLQueryItem(name: "realTime", value: realTime ? "true" : "false"),
            URLQueryItem(name: "direction", value: String(direction)),
            URLQueryItem(name: "vehicleJourneyId", value: "null"),
            URLQueryItem(name: "nbItems", value: realTime ? "200" : "2000"),
            URLQueryItem(name: "date", value: dateParam),
            URLQueryItem(name: "userId", value: "TSI_OISEMOB"),
        ]
        guard let url = components.url,
              var json = await getJSON(url, allowsEmptySchedule: !realTime) else {
            if !realTime { throw CitywayLineScheduleError.unavailable }
            return nil
        }
        // The default 200 columns truncate frequent metro/RER services. Request
        // the full published day, then verify the response before caching it.
        if !realTime, let total = intValue(json["totalVehicleJourneys"]), total > 2000 {
            guard total <= 10000 else { throw CitywayLineScheduleError.unavailable }
            components.queryItems = components.queryItems?.map {
                $0.name == "nbItems" ? URLQueryItem(name: "nbItems", value: String(total)) : $0
            }
            guard let fullURL = components.url, let full = await getJSON(fullURL) else {
                throw CitywayLineScheduleError.unavailable
            }
            json = full
        }
        guard let stopHours = json["stopHours"] as? [[String: Any]] else {
            if !realTime { throw CitywayLineScheduleError.unavailable }
            return nil
        }
        if !realTime, let total = intValue(json["totalVehicleJourneys"]), total > 0 {
            let journeys = Set(stopHours.flatMap { ($0["hours"] as? [[String: Any]]) ?? [] }.compactMap {
                intValue(($0["destination"] as? [String: Any])?["vehicleJourneyId"])
            })
            guard journeys.count >= total else { throw CitywayLineScheduleError.unavailable }
        }
        guard !stopHours.isEmpty else {
            scheduleByKey[cacheKey] = (now(), nil)
            return nil
        }

        let normalizedHours = realTime ? stopHours : IDFMStopHours.normalized(stopHours)
        let ordered = normalizedHours.sorted {
            (intValue($0["order"]) ?? Int.max) < (intValue($1["order"]) ?? Int.max)
        }

        var stops: [CitywayScheduleStop] = []
        var cells: [Int: [Int: CitywayScheduleCell]] = [:]
        var tripFirstDate: [Int: Date] = [:]
        var tripDestination: [Int: String] = [:]
        var tripOrder: [Int] = []
        let cal = Self.serviceCalendar
        let dayStart = cal.startOfDay(for: date)
        let windowEnd = dayStart.addingTimeInterval(36 * 3600)

        // The IDFM grids repeat the same minute across thousands of cells.
        // Parse and format each timestamp once per grid, not once per passage.
        var parsedDates: [String: Date] = [:]
        var displayedTimes: [Date: String] = [:]
        func parsedDate(_ raw: String) -> Date? {
            guard !realTime else { return Self.parseLocalISO(raw) }
            if let cached = parsedDates[raw] { return cached }
            let parsed = Self.parseLocalISO(raw)
            if let parsed { parsedDates[raw] = parsed }
            return parsed
        }
        func displayedTime(_ date: Date) -> String {
            guard !realTime else { return Self.clock(from: date) }
            if let cached = displayedTimes[date] { return cached }
            let value = Self.clock(from: date)
            displayedTimes[date] = value
            return value
        }

        for row in ordered {
            guard let stopObj = row["stop"] as? [String: Any],
                  let stop = parseStop(stopObj, fallbackOrder: intValue(row["order"]) ?? stops.count + 1)
            else { continue }
            stops.append(stop)

            let hours = (row["hours"] as? [[String: Any]]) ?? []
            var byTrip: [Int: CitywayScheduleCell] = [:]
            var destByTrip: [Int: String] = [:]
            for hour in hours {
                guard let dest = hour["destination"] as? [String: Any],
                      let vj = intValue(dest["vehicleJourneyId"]) ?? intValue(dest["id"]),
                      let raw = hour["dateTime"] as? String,
                      let dateValue = parsedDate(raw),
                      dateValue >= dayStart, dateValue < windowEnd
                else { continue }
                let cell = CitywayScheduleCell(
                    date: dateValue,
                    displayTime: displayedTime(dateValue),
                    isCanceled: realTime && Self.hourIsCanceled(hour),
                    isDisrupted: realTime && (hour["isDisrupted"] as? Bool ?? false),
                    realDate: realTime ? Self.hourRealDate(hour) : nil,
                    arrivalDate: !realTime ? (hour["arrivalDateTime"] as? String).flatMap(parsedDate) : nil
                )
                if let existing = byTrip[vj] {
                    // Même arrêt, deux heures (boucle) : départ = plus tôt, terminus = plus tard.
                    let preferLater = stop.isLast && !stop.isFirst
                    if preferLater ? dateValue > existing.date : dateValue < existing.date {
                        byTrip[vj] = cell
                    }
                } else {
                    byTrip[vj] = cell
                }
                if destByTrip[vj] == nil {
                    let destName = (dest["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    destByTrip[vj] = destName
                }
            }
            cells[stop.scheduleCellKey] = byTrip
            // 1er passage de la course dans l’ordre du tracé = vrai départ
            // (pas l’arrivée boucle au même stop_id).
            for (vj, cell) in byTrip {
                if tripFirstDate[vj] == nil {
                    tripFirstDate[vj] = cell.date
                    tripOrder.append(vj)
                    tripDestination[vj] = destByTrip[vj] ?? ""
                }
            }
        }

        guard !stops.isEmpty else {
            scheduleByKey[cacheKey] = (now(), nil)
            return nil
        }

        let trips = tripOrder.compactMap { vj -> CitywayScheduleTrip? in
            guard let first = tripFirstDate[vj], first >= dayStart, first < windowEnd else { return nil }
            // IDFM publishes mission codes (NEGE, FECA...) in destination.name.
            // The final served passage identifies this course's actual terminus,
            // including short workings and branches within the same direction.
            let terminus = !realTime ? stops.reversed().first(where: {
                cells[$0.scheduleCellKey]?[vj] != nil
            }).flatMap { Self.humanTerminus($0.name) } : nil
            return CitywayScheduleTrip(
                id: vj,
                destination: !realTime ? (terminus ?? "") : (tripDestination[vj] ?? ""),
                firstDate: first
            )
        }
        .sorted { $0.firstDate < $1.firstDate }

        let fallbackName: String = {
            if !realTime {
                let names = Array(Set(trips.map(\.destination).filter { !$0.isEmpty })).sorted()
                return names.isEmpty ? (Self.humanTerminus(stops.last?.name) ?? "") : names.joined(separator: " / ")
            }
            if let first = stops.first, let last = stops.last, stops.count > 1,
               first.id == last.id {
                return first.name
            }
            return [stops.last?.name, stops.first?.name]
                .compactMap { $0 }
                .joined(separator: " → ")
        }()

        let parsed = CitywayLineSchedule(
            direction: direction,
            directionName: fallbackName,
            stops: stops,
            trips: trips,
            cells: cells
        )
        scheduleByKey[cacheKey] = (now(), parsed)
        return parsed
    }

    private static func humanTerminus(_ value: String?) -> String? {
        guard let name = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              name.rangeOfCharacter(from: .letters) != nil else { return nil }
        return name
    }

    private func parseStop(_ obj: [String: Any], fallbackOrder: Int) -> CitywayScheduleStop? {
        guard let id = intValue(obj["id"]) ?? intValue(obj["logicalId"]) else { return nil }
        let lat = (obj["latitude"] as? Double) ?? (obj["latitude"] as? NSNumber)?.doubleValue
        let lon = (obj["longitude"] as? Double) ?? (obj["longitude"] as? NSNumber)?.doubleValue
        guard let lat, let lon, lat != 0 || lon != 0 else { return nil }
        let name = (obj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Arrêt"
        return CitywayScheduleStop(
            id: id,
            logicalId: intValue(obj["logicalId"])
                ?? intValue((obj["logicalStop"] as? [String: Any])?["id"])
                ?? intValue((obj["LogicalStop"] as? [String: Any])?["Id"]),
            code: (obj["code"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            name: name.isEmpty ? "Arrêt" : name,
            locality: obj["localityName"] as? String,
            latitude: lat,
            longitude: lon,
            // `stopHours.order` (fallback) : unique sur une boucle. `stop.order`
            // Cityway est souvent absent, ou identique au départ et au terminus.
            order: fallbackOrder,
            isFirst: obj["isFirst"] as? Bool ?? false,
            isLast: obj["isLast"] as? Bool ?? false
        )
    }

    private func getJSON(_ url: URL, allowsEmptySchedule: Bool = false) async -> [String: Any]? {
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 18
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode)
        else { return nil }
        // Some IDFM lines publish only one direction. Cityway explicitly returns
        // HTTP 204 for the other one: a successful empty schedule, not a failure.
        // A 200 with no JSON remains invalid, as does a 204 after a full-day retry.
        if http.statusCode == 204 {
            guard allowsEmptySchedule else { return nil }
            return ["stopHours": [], "totalVehicleJourneys": 0]
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Cityway StopHours : `realDateTime` (null si pas de prévision SAE).
    private static func hourRealDate(_ hour: [String: Any]) -> Date? {
        if let raw = hour["realDateTime"] as? String {
            return parseLocalISO(raw)
        }
        if let raw = hour["realDatetime"] as? String {
            return parseLocalISO(raw)
        }
        return nil
    }

    /// Cityway StopHours : `isCanceled` (parfois `isCancelled` / 1).
    private static func hourIsCanceled(_ hour: [String: Any]) -> Bool {
        truthyFlag(hour["isCanceled"])
            || truthyFlag(hour["isCancelled"])
            || truthyFlag(hour["canceled"])
            || truthyFlag(hour["cancelled"])
    }

    private static func truthyFlag(_ raw: Any?) -> Bool {
        if let value = raw as? Bool { return value }
        if let value = raw as? Int { return value != 0 }
        if let value = raw as? Double { return value != 0 }
        if let value = raw as? NSNumber { return value.boolValue }
        if let value = raw as? String {
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return text == "true" || text == "1" || text == "yes"
        }
        return false
    }

    private func intValue(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let d = raw as? Double { return Int(d) }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String { return Int(s) }
        return nil
    }

    private func stringField(_ raw: Any?) -> String? {
        if let s = raw as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.count >= 2 ? trimmed : nil
        }
        if let obj = raw as? [String: Any] {
            return stringField(obj["Name"] ?? obj["name"] ?? obj["Label"] ?? obj["label"])
        }
        return nil
    }

    // MARK: - WKT / dates

    static func parseWKT(_ wkt: String) -> [[CLLocationCoordinate2D]] {
        let trimmed = wkt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var groups: [[CLLocationCoordinate2D]] = []
        var current = ""
        var depth = 0
        for ch in trimmed {
            if ch == "(" {
                depth += 1
                if depth == 2 { current = "" }
            } else if ch == ")" {
                if depth == 2 {
                    let coords = parseCoordinateList(current)
                    if coords.count >= 2 { groups.append(coords) }
                    current = ""
                }
                depth -= 1
            } else if depth >= 2 {
                current.append(ch)
            }
        }
        if groups.isEmpty {
            let coords = parseCoordinateList(trimmed)
            if coords.count >= 2 { groups.append(coords) }
        }
        return groups
    }

    private static func parseCoordinateList(_ raw: String) -> [CLLocationCoordinate2D] {
        raw.split(separator: ",").compactMap { pair in
            let parts = pair.split { $0 == " " || $0 == "\t" }.filter { !$0.isEmpty }
            guard parts.count >= 2,
                  let lon = Double(parts[0]),
                  let lat = Double(parts[1])
            else { return nil }
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
    }

    /// Ces formateurs sont appelés en boucle (une fois par arrêt, parfois deux
    /// fois par ligne de timeline) : en instancier un à chaque appel coûtait
    /// plus cher que le formatage lui-même.
    private static func makeFormatter(_ format: String, locale: String) -> DateFormatter {
        let df = DateFormatter()
        df.locale = Locale(identifier: locale)
        df.timeZone = TimeZone(identifier: "Europe/Paris")!
        df.dateFormat = format
        return df
    }

    private static let dayKeyFormatter = makeFormatter("yyyy-MM-dd", locale: "en_US_POSIX")
    private static let scheduleParamFormatter = makeFormatter("yyyy-MM-dd'_'HH-mm", locale: "en_US_POSIX")
    private static let localISOFormatter = makeFormatter("yyyy-MM-dd'T'HH:mm:ss", locale: "en_US_POSIX")
    private static let clockFormatter = makeFormatter("HH:mm", locale: "fr_FR")

    static func dayKey(_ date: Date) -> String {
        dayKeyFormatter.string(from: date)
    }

    static func scheduleDateParam(_ date: Date) -> String {
        scheduleParamFormatter.string(from: Self.serviceCalendar.startOfDay(for: date))
    }

    static func parseLocalISO(_ raw: String) -> Date? {
        localISOFormatter.date(from: String(raw.prefix(19)))
    }

    static func clock(from date: Date) -> String {
        clockFormatter.string(from: date)
    }
}

extension CitywayLineSchedule {
    func withDirectionName(_ name: String) -> CitywayLineSchedule {
        CitywayLineSchedule(
            direction: direction,
            directionName: name,
            stops: stops,
            trips: trips,
            cells: cells
        )
    }

    func withoutTrips() -> CitywayLineSchedule {
        CitywayLineSchedule(
            direction: direction,
            directionName: directionName,
            stops: stops,
            trips: [],
            cells: [:]
        )
    }

    /// Courses publiées la veille avec au moins un passage réellement daté du jour demandé.
    /// Un départ avant 5 h ne suffit pas : il peut appartenir au matin de la veille.
    func mergingOvernight(from previous: CitywayLineSchedule, onto date: Date) -> CitywayLineSchedule {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Paris")!

        func hasStopOnTargetDay(_ tripId: Int) -> Bool {
            previous.stops.contains { stop in
                guard let cell = previous.cell(stop: stop, tripId: tripId) else { return false }
                return cal.isDate(cell.date, inSameDayAs: date)
            }
        }

        var previousById: [Int: CitywayScheduleTrip] = [:]
        for trip in previous.trips {
            previousById[trip.id] = trip
        }
        for byTrip in previous.cells.values {
            for (tripId, cell) in byTrip where previousById[tripId] == nil {
                if hasStopOnTargetDay(tripId) {
                    previousById[tripId] = CitywayScheduleTrip(id: tripId, destination: "", firstDate: cell.date)
                }
            }
        }

        let overnightIds: Set<Int> = Set(previousById.values.compactMap { trip in
            hasStopOnTargetDay(trip.id) ? trip.id : nil
        })
        guard !overnightIds.isEmpty else { return self }

        var trips = self.trips
        var cells = self.cells
        var stops = self.stops
        for tripId in overnightIds {
            guard let trip = previousById[tripId] else { continue }
            if !trips.contains(where: { $0.id == trip.id }) {
                trips.append(trip)
            }
            for stop in previous.stops {
                guard let cell = previous.cell(stop: stop, tripId: trip.id) else { continue }
                let key = stop.scheduleCellKey
                if cells[key] == nil { cells[key] = [:] }
                cells[key]?[trip.id] = cell
                if !stops.contains(where: { $0.scheduleCellKey == key }) {
                    stops.append(stop)
                }
            }
        }
        trips.sort { $0.firstDate < $1.firstDate }
        if stops.count > 1 {
            stops.sort { $0.order < $1.order }
        }
        return CitywayLineSchedule(
            direction: direction,
            directionName: directionName,
            stops: stops,
            trips: trips,
            cells: cells
        )
    }
}

extension CitywayLineScheduleBundle {
    func withEmptyTrips() -> CitywayLineScheduleBundle {
        CitywayLineScheduleBundle(
            lineId: lineId,
            baseURL: baseURL,
            lineNumber: lineNumber,
            schedules: schedules.mapValues { $0.withoutTrips() },
            geometries: geometries,
            directionNames: directionNames
        )
    }

    /// Jour sans course Cityway : on garde directions / arrêts / tracé (souvent GTFS).
    func fillingStaticLayout(
        stops: [CitywayScheduleStop],
        polylines: [[CLLocationCoordinate2D]],
        directionNames fallbackNames: [Int: String]
    ) -> CitywayLineScheduleBundle {
        var names = directionNames
        for (key, value) in fallbackNames {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if names[key]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                names[key] = trimmed
            }
        }
        if names.isEmpty {
            names[1] = "Aller"
            names[2] = "Retour"
        }

        var nextSchedules = schedules
        for dir in names.keys.sorted() {
            if let existing = nextSchedules[dir], !existing.stops.isEmpty { continue }
            let ordered = dir == 2 ? Array(stops.reversed()) : stops
            guard !ordered.isEmpty else { continue }
            nextSchedules[dir] = CitywayLineSchedule(
                direction: dir,
                directionName: names[dir] ?? nextSchedules[dir]?.directionName ?? "Direction \(dir)",
                stops: ordered.enumerated().map { index, stop in
                    CitywayScheduleStop(
                        id: stop.id,
                        logicalId: stop.logicalId,
                        code: stop.code,
                        name: stop.name,
                        locality: stop.locality,
                        latitude: stop.latitude,
                        longitude: stop.longitude,
                        order: index + 1,
                        isFirst: index == 0,
                        isLast: index == ordered.count - 1
                    )
                },
                trips: nextSchedules[dir]?.trips ?? [],
                cells: nextSchedules[dir]?.cells ?? [:]
            )
        }

        var nextGeo = geometries
        let hasCitywayShape = nextGeo.values.contains { $0.polylines.contains { $0.count >= 2 } }
        if !hasCitywayShape {
            let usable = polylines.filter { $0.count >= 2 }
            if usable.count >= 2 {
                nextGeo[1] = CitywayLineGeometry(direction: 1, polylines: [usable[0]])
                nextGeo[2] = CitywayLineGeometry(direction: 2, polylines: [usable[1]])
            } else if let one = usable.first {
                nextGeo[1] = CitywayLineGeometry(direction: 1, polylines: [one])
                nextGeo[2] = CitywayLineGeometry(direction: 2, polylines: [Array(one.reversed())])
            }
        }

        return CitywayLineScheduleBundle(
            lineId: lineId,
            baseURL: baseURL,
            lineNumber: lineNumber,
            schedules: nextSchedules,
            geometries: nextGeo,
            directionNames: names
        )
    }

    func replacingSchedule(_ schedule: CitywayLineSchedule) -> CitywayLineScheduleBundle {
        var next = schedules
        let existing = next[schedule.direction]
        next[schedule.direction] = CitywayLineSchedule(
            direction: schedule.direction,
            directionName: schedule.directionName.isEmpty
                ? (existing?.directionName ?? schedule.directionName)
                : schedule.directionName,
            stops: schedule.stops.isEmpty ? (existing?.stops ?? []) : schedule.stops,
            trips: existing?.trips ?? schedule.trips,
            cells: schedule.cells.merging(existing?.cells ?? [:], uniquingKeysWith: { new, _ in new })
        )
        return CitywayLineScheduleBundle(
            lineId: lineId,
            baseURL: baseURL,
            lineNumber: lineNumber,
            schedules: next,
            geometries: geometries,
            directionNames: directionNames
        )
    }

    func embeddingOvernight(_ schedule: CitywayLineSchedule, direction: Int, onto date: Date) -> CitywayLineScheduleBundle {
        var next = schedules
        let existing = next[direction] ?? schedule.withoutTrips()
        next[direction] = existing.mergingOvernight(from: schedule, onto: date)
        return CitywayLineScheduleBundle(
            lineId: lineId,
            baseURL: baseURL,
            lineNumber: lineNumber,
            schedules: next,
            geometries: geometries,
            directionNames: directionNames
        )
    }
}

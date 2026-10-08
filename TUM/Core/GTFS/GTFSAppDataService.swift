import Foundation
import CoreLocation

/// Source selection follows the published registry and retains migrated IDs
/// during outages. An API error never selects obsolete SQL schedules.
enum GTFSAppSource {
    static func isEnabled(networkId: String) -> Bool {
        Config.gtfsServiceURL != nil && GTFSNetworkSelection.shared.contains(networkId)
    }

    static func resolve(networkId: String) async throws -> Bool {
        try await GTFSNetworkRegistry.shared.resolve(networkId: networkId)
    }

    static func includingNetworks(in existing: [BusNetwork]) async throws -> [BusNetwork] {
        guard Config.gtfsServiceURL != nil else { return existing }
        let registry = try await GTFSNetworkRegistry.shared.refresh()
        var result = existing
        let known = Set(existing.map(\.networkId))
        for network in registry.networks where !known.contains(network.networkId) {
            result.append(BusNetwork(networkId: network.networkId, networkName: network.name,
                networkDescription: nil, region: nil, logoUrl: nil, agencyName: network.name))
        }
        return result
    }

    /// STAR documents stop_desc as the INSEE municipality. Other GTFS feeds use
    /// this optional field as free-form passenger information, never a city.
    /// https://data.rennesmetropole.fr/explore/dataset/versions-des-horaires-theoriques-des-lignes-du-reseau-star-au-format-gtfs/
    static func stopCity(networkId: String, stopDescription: String?, explicitCity: String? = nil) -> String? {
        if let city = explicitCity?.trimmingCharacters(in: .whitespacesAndNewlines), !city.isEmpty { return city }
        guard networkId == "STAR",
              let city = stopDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
              !city.isEmpty else { return nil }
        return city
    }

    /// Date pickers express a civil day in the user's calendar, not a UTC instant.
    static func serviceDateString(on date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// GTFS Time is elapsed seconds from service-day noon minus twelve hours,
    /// including DST transition days: https://gtfs.org/documentation/schedule/reference/#field-types
    /// Extract the selected civil day first, then interpret it in the feed timezone.
    static func dateFromGTFS(_ raw: String, on date: Date, timeZone: String = "Europe/Paris") -> Date? {
        guard let seconds = secondsFromGTFS(raw), let zone = TimeZone(identifier: timeZone) else { return nil }
        let selected = Calendar.current.dateComponents([.year, .month, .day], from: date)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var noonComponents = DateComponents()
        noonComponents.year = selected.year
        noonComponents.month = selected.month
        noonComponents.day = selected.day
        noonComponents.hour = 12
        guard let noon = calendar.date(from: noonComponents) else { return nil }
        return noon.addingTimeInterval(Double(seconds - 43_200))
    }

    /// Elapsed GTFS time, preserving service-day hours above 24.
    static func secondsFromGTFS(_ raw: String) -> Int? {
        let components = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(components.count),
              components.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let hour = Int(components[0]), (0...999).contains(hour),
              let minute = Int(components[1]), (0...59).contains(minute),
              let second = components.count == 3 ? Int(components[2]) : 0, (0...59).contains(second) else { return nil }
        return hour * 3600 + minute * 60 + second
    }
}

/// A screen's civil date can contain services from two GTFS operating days.
/// Use physical bounds in the feed timezone; 24 elapsed hours is not always a
/// civil day at a daylight-saving transition.
enum GTFSCivilServiceDay {
    static func window(on date: Date, timeZone: String) -> Range<Date>? {
        guard let zone = TimeZone(identifier: timeZone) else { return nil }
        let civil = Calendar.current.dateComponents([.year, .month, .day], from: date)
        var feed = Calendar(identifier: .gregorian)
        feed.timeZone = zone
        guard let start = feed.date(from: civil),
              let end = feed.date(byAdding: .day, value: 1, to: start) else { return nil }
        return start..<end
    }

    static func trips(_ trips: [AvailableTrip], serviceDate: Date, selectedDate: Date,
                      dayOffset: Int, timeZone: String) -> [AvailableTrip] {
        guard let bounds = window(on: selectedDate, timeZone: timeZone) else { return [] }
        return trips.compactMap { original in
            guard let firstRaw = original.firstDepartureTime,
                  let first = GTFSAppSource.dateFromGTFS(firstRaw, on: serviceDate, timeZone: timeZone),
                  let last = GTFSAppSource.dateFromGTFS(original.lastArrivalTime ?? firstRaw,
                                                      on: serviceDate, timeZone: timeZone),
                  last >= first, first < bounds.upperBound, last >= bounds.lowerBound else { return nil }
            var row = original
            row.gtfsServiceDate = serviceDate
            row.gtfsCivilDayOffset = dayOffset
            return row
        }
    }
}

enum GTFSAppDataError: LocalizedError {
    case disabled
    case invalidConfiguration
    case connectionFailed
    case unavailableVersion
    case tripNotFound
    case rejectedRequest
    case serviceUnavailable
    case inconsistentData
    case excessiveData
    case importedDataReadOnly

    var errorDescription: String? {
        switch self {
        case .disabled: return "Les horaires de ce réseau ne sont pas disponibles."
        case .invalidConfiguration: return "L’adresse du service GTFS est invalide."
        case .connectionFailed: return "Connexion au service des horaires impossible. Réessayez dans un instant."
        case .unavailableVersion: return "Cette version des horaires n’est plus disponible. Actualisez les horaires."
        case .tripNotFound: return "Cette course n’existe pas dans la version GTFS chargée."
        case .rejectedRequest: return "Le service GTFS n’a pas accepté cette demande."
        case .serviceUnavailable: return "Le service GTFS est momentanément indisponible."
        case .inconsistentData: return "La réponse GTFS est incohérente. Les anciennes données ne seront pas mélangées avec cette version."
        case .importedDataReadOnly: return "Ce réseau utilise l’import GTFS automatique. L’édition directe des anciennes tables est désactivée. Les retards et suppressions manuels restent disponibles."
        case .excessiveData: return "La réponse GTFS dépasse la taille autorisée."
        }
    }
}

/// Shared adapter for the real app screens. One manifest version is pinned per
/// network until the registry announces a new publication. Late responses from
/// the previous publication are rejected before entering the visible cache. Nothing here writes accounts or favorites.
actor GTFSAppDataService {
    static let shared = GTFSAppDataService()

    private var client: GTFSPrototypeClient?
    private var manifests: [String: GTFSPrototypeManifest] = [:]
    private var publishedVersions: [String: String] = [:]
    private var publicationEpoch: UInt64 = 0

    func applyPublishedNetworks(_ networks: [GTFSPublishedNetwork]) {
        let next = Dictionary(uniqueKeysWithValues: networks.map { ($0.networkId, $0.version) })
        guard next != publishedVersions else { return }
        publishedVersions = next
        publicationEpoch &+= 1
        manifests = manifests.filter { next[$0.key] == $0.value.version }
    }

    private var routeCache = GTFSAppCache<[GTFSPrototypeRoute]>(capacity: 8, maximumWeight: 20_000)
    private var agencyNameCache = GTFSAppCache<[String: String]>(capacity: 4, maximumWeight: 10_000)
    private var directionCache = GTFSAppCache<[GTFSPrototypeDirection]>(capacity: 128, maximumWeight: 1_000)
    private var tripsCache = GTFSAppCache<[GTFSPrototypeTrip]>(capacity: 32, maximumWeight: 30_000)
    private var detailsCache = GTFSAppCache<GTFSPrototypeTripDetails>(capacity: 64, maximumWeight: 10_000)
    private var stopsCache = GTFSAppCache<[GTFSPrototypeStop]>(capacity: 32, maximumWeight: 10_000)
    private var stopCatalogCache = GTFSAppCache<[GTFSPrototypeStop]>(capacity: 2, maximumWeight: 100_000)
    private var stopSearchCache = GTFSAppCache<[GTFSPrototypeStop]>(capacity: 64, maximumWeight: 12_800)
    private var departuresCache = GTFSAppCache<[GTFSPrototypeDeparture]>(capacity: 128, maximumWeight: 30_000)
    private var routeShapesCache = GTFSAppCache<[GTFSPrototypeShapePoint]>(capacity: 16, maximumWeight: 150_000)
    private var shapeCache = GTFSAppCache<[GTFSPrototypeShapePoint]>(capacity: 32, maximumWeight: 100_000)
    private var mapCache = GTFSAppCache<NetworkMapData>(capacity: 4, maximumWeight: 200_000)
    private var mappingCache = GTFSAppCache<[String: Set<String>]>(capacity: 4, maximumWeight: 200_000)
    private var stopRoutesCache = GTFSAppCache<[GTFSPrototypeRoute]>(capacity: 512, maximumWeight: 10_000)

    private init() {}

    /// Explicit injection for local tests. Network selection still obeys Config.
    init(client: GTFSPrototypeClient) { self.client = client }

    func manifest(networkId: String) async throws -> GTFSPrototypeManifest {
        try Task.checkCancellation()
        let client = try transport(networkId: networkId)
        if let existing = manifests[networkId] { return existing }
        let expected = publishedVersions[networkId]
        let result = try await request { try await client.manifest(networkId: networkId, version: expected) }
        // Actor reentrancy: a simultaneous request may already have selected a
        // version. Always return that same winner, even if publication occurred.
        if let existing = manifests[networkId] { return existing }
        guard TimeZone(identifier: result.timezone) != nil else { throw GTFSAppDataError.inconsistentData }
        manifests[networkId] = result
        return result
    }

    func routes(networkId: String) async throws -> [BusRoute] {
        let snapshot = try await manifest(networkId: networkId)
        let epoch = publicationEpoch
        let key = GTFSAppCacheKey(network: networkId, version: snapshot.version)
        let rows: [GTFSPrototypeRoute]
        if let cached = routeCache.value(for: key) {
            rows = cached
        } else {
            let client = try transport(networkId: networkId)
            rows = try await collect(maximumItems: 100_000) { offset in
                try await client.routes(networkId: networkId, limit: 1000, offset: offset, version: snapshot.version)
            }
        }
        guard Set(rows.map(\.routeId)).count == rows.count else { throw GTFSAppDataError.inconsistentData }
        var mapped = try rows.map { try Self.appRoute($0, networkId: networkId) }
        routeCache.insert(rows, for: key, weight: rows.count)

        // The small operator catalogue is shared by all IDFM bus groups. A
        // temporary metadata error must not hide the usable line catalogue;
        // failures are not cached, so a later route-cache hit can hydrate it.
        if networkId == "IDFM" {
            var names: [String: String] = [:]
            do {
                names = try await agencyNames(networkId: networkId, version: snapshot.version)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Keep route identity and destinations available without names.
            }
            try Task.checkCancellation()
            guard epoch == publicationEpoch else { throw GTFSAppDataError.unavailableVersion }
            mapped = mapped.map { original in
                var route = original
                route.agencyName = route.agencyId.flatMap { names[$0] }
                return route
            }
        }
        return mapped
    }

    private func agencyNames(networkId: String, version: String) async throws -> [String: String] {
        let key = GTFSAppCacheKey(network: networkId, version: version)
        if let cached = agencyNameCache.value(for: key) { return cached }
        let client = try transport(networkId: networkId)
        let agencies: [GTFSPrototypeAgency] = try await collect(maximumItems: 10_000) { offset in
            try await client.agencies(networkId: networkId, limit: 1000, offset: offset, version: version)
        }
        guard Set(agencies.map(\.agencyId)).count == agencies.count else { throw GTFSAppDataError.inconsistentData }
        var names: [String: String] = [:]
        for agency in agencies {
            if let name = agency.agencyName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                names[agency.agencyId] = name
            }
        }
        agencyNameCache.insert(names, for: key, weight: agencies.count)
        return names
    }

    func directions(networkId: String, routeId: String) async throws -> [RouteDirection] {
        let snapshot = try await manifest(networkId: networkId)
        let key = GTFSAppCacheKey(network: networkId, version: snapshot.version, id: routeId)
        if let rows = directionCache.value(for: key) { return rows.map(Self.appDirection) }
        let client = try transport(networkId: networkId)
        let rows: [GTFSPrototypeDirection] = try await collect(maximumItems: 2) { offset in
            try await client.directions(networkId: networkId, routeId: routeId, limit: 1000, offset: offset, version: snapshot.version)
        }
        guard Set(rows.map(\.directionId)).count == rows.count else { throw GTFSAppDataError.inconsistentData }
        let sorted = rows.sorted { $0.directionId < $1.directionId }
        directionCache.insert(sorted, for: key, weight: sorted.count)
        return sorted.map(Self.appDirection)
    }

    func trips(networkId: String, routeId: String, directionId: Int?, date: Date) async throws -> [AvailableTrip] {
        let snapshot = try await manifest(networkId: networkId)
        let day = GTFSAppSource.serviceDateString(on: date)
        let key = GTFSAppCacheKey(network: networkId, version: snapshot.version, id: routeId, day: day, direction: directionId)
        if let rows = tripsCache.value(for: key) { return rows.map { Self.appTrip($0, networkId: networkId) } }
        let client = try transport(networkId: networkId)
        let rows: [GTFSPrototypeTrip] = try await collect(maximumItems: 100_000) { offset in
            try await client.trips(networkId: networkId, routeId: routeId, serviceDate: day, directionId: directionId,
                                   limit: 1000, offset: offset, version: snapshot.version)
        }
        guard Set(rows.map(\.tripId)).count == rows.count,
              rows.allSatisfy({ $0.routeId == routeId && (directionId == nil || ($0.directionId ?? 0) == directionId) }) else {
            throw GTFSAppDataError.inconsistentData
        }
        tripsCache.insert(rows, for: key, weight: rows.count)
        return rows.map { Self.appTrip($0, networkId: networkId) }
    }

    /// For passenger screens only. Calendar/RT validation continues to call
    /// trips(date:) with an exact operating day. Two requests are shared by the
    /// existing versioned cache; no stop-by-stop schedule requests are needed.
    func civilTrips(networkId: String, routeId: String, directionId: Int?, date: Date) async throws -> [AvailableTrip] {
        let snapshot = try await manifest(networkId: networkId)
        let current = Calendar.current.startOfDay(for: date)
        guard let previous = Calendar.current.date(byAdding: .day, value: -1, to: current) else {
            throw GTFSAppDataError.inconsistentData
        }
        async let priorRows = trips(networkId: networkId, routeId: routeId, directionId: directionId, date: previous)
        async let currentRows = trips(networkId: networkId, routeId: routeId, directionId: directionId, date: current)
        let (prior, today) = try await (priorRows, currentRows)
        guard try await manifest(networkId: networkId).version == snapshot.version else {
            throw GTFSAppDataError.inconsistentData
        }
        let rows = GTFSCivilServiceDay.trips(prior, serviceDate: previous, selectedDate: date,
                                           dayOffset: -1, timeZone: snapshot.timezone)
            + GTFSCivilServiceDay.trips(today, serviceDate: current, selectedDate: date,
                                       dayOffset: 0, timeZone: snapshot.timezone)
        guard Set(rows.map(\.scheduleIdentity)).count == rows.count else { throw GTFSAppDataError.inconsistentData }
        return rows.sorted { left, right in
            let first = left.firstDepartureTime.flatMap {
                GTFSAppSource.dateFromGTFS($0, on: left.gtfsServiceDate ?? current, timeZone: snapshot.timezone)
            } ?? .distantFuture
            let second = right.firstDepartureTime.flatMap {
                GTFSAppSource.dateFromGTFS($0, on: right.gtfsServiceDate ?? current, timeZone: snapshot.timezone)
            } ?? .distantFuture
            return first == second ? left.scheduleIdentity < right.scheduleIdentity : first < second
        }
    }

    func tripStopTimes(networkId: String, tripId: String) async throws -> [StopTimeEntry] {
        let detail = try await tripDetails(networkId: networkId, tripId: tripId)
        return detail.stopTimes.enumerated().sorted {
            let left = $0.element.stopSequence ?? Int.max, right = $1.element.stopSequence ?? Int.max
            return left == right ? $0.offset < $1.offset : left < right
        }.map { _, stop in
            StopTimeEntry(stopId: stop.stopId, arrivalTime: stop.arrivalTime, departureTime: stop.departureTime,
                          stopSequence: stop.stopSequence,
                          stops: StopInfo(stopId: stop.stopId, stopName: stop.stopName,
                                          city: GTFSAppSource.stopCity(networkId: networkId, stopDescription: stop.stopDesc, explicitCity: stop.stopCity), stopDesc: stop.stopDesc,
                                          stopLat: stop.stopLat, stopLon: stop.stopLon, stopDescIsCity: false))
        }
    }

    /// Exact ID lookup for admin search. Only the server's explicit missing-trip
    /// code means no result; an unavailable version or endpoint remains an error.
    func lookupTrip(networkId: String, tripId: String) async throws -> GTFSPrototypeTrip? {
        do { return try await tripDetails(networkId: networkId, tripId: tripId).trip }
        catch GTFSAppDataError.tripNotFound { return nil }
    }

    func tripRunsOnDate(networkId: String, tripId: String, date: Date) async throws -> Bool {
        guard let trip = try await lookupTrip(networkId: networkId, tripId: tripId) else { throw GTFSAppDataError.tripNotFound }
        let rows = try await trips(networkId: networkId, routeId: trip.routeId, directionId: trip.directionId, date: date)
        return rows.contains { $0.tripId == tripId }
    }

    /// Layout rows preserve producer stop IDs and stop order; no departure time
    /// is invented for a route-wide stop that is not a dated trip stop.
    func routeStops(networkId: String, routeId: String) async throws -> [StopTimeEntry] {
        let snapshot = try await manifest(networkId: networkId)
        let key = GTFSAppCacheKey(network: networkId, version: snapshot.version, id: routeId)
        if let rows = stopsCache.value(for: key) { return rows.map { Self.appStop($0, networkId: networkId) } }
        let client = try transport(networkId: networkId)
        let rows: [GTFSPrototypeStop] = try await collect(maximumItems: 100_000) { offset in
            try await client.routeStops(networkId: networkId, routeId: routeId, limit: 1000, offset: offset, version: snapshot.version)
        }
        stopsCache.insert(rows, for: key, weight: rows.count)
        return rows.map { Self.appStop($0, networkId: networkId) }
    }

    /// Complete immutable stop catalogue for exact-ID, parent/quay and nearby
    /// resolution in the UI. Loading it never queries the legacy stops table.
    func stops(networkId: String) async throws -> [GTFSPrototypeStop] {
        let snapshot = try await manifest(networkId: networkId)
        let key = GTFSAppCacheKey(network: networkId, version: snapshot.version)
        if let rows = stopCatalogCache.value(for: key) { return rows }
        let client = try transport(networkId: networkId)
        let rows: [GTFSPrototypeStop] = try await collect(maximumItems: 100_000) { offset in
            try await client.stops(networkId: networkId, limit: 1000, offset: offset, version: snapshot.version)
        }
        guard Set(rows.map(\.stopId)).count == rows.count else { throw GTFSAppDataError.inconsistentData }
        stopCatalogCache.insert(rows, for: key, weight: rows.count)
        return rows
    }

    /// Ranked suggestions are deliberately limited to one 200-stop page. Actual
    /// routing/stop-group resolution still uses the exhaustive stop catalogue.
    func searchStops(networkId: String, query: String, mode: String = "map") async throws -> [GTFSPrototypeStop] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard trimmed.utf16.count <= 256, ["map", "name"].contains(mode) else { throw GTFSAppDataError.rejectedRequest }
        let snapshot = try await manifest(networkId: networkId)
        let key = GTFSAppCacheKey(network: networkId, version: snapshot.version, id: trimmed, day: mode)
        if let rows = stopSearchCache.value(for: key) { return rows }
        let client = try transport(networkId: networkId)
        let response = try await request {
            try await client.stopSearch(networkId: networkId, query: trimmed, mode: mode, limit: 200, offset: 0, version: snapshot.version)
        }
        guard response.hasMore != nil, response.items.count <= 200,
              Set(response.items.map(\.stopId)).count == response.items.count else { throw GTFSAppDataError.inconsistentData }
        stopSearchCache.insert(response.items, for: key, weight: response.items.count)
        return response.items
    }

    /// Exhaustive departures across the requested quays for ONE service day.
    /// Callers request the previous service day explicitly for >=24h departures
    /// and keep each row's serviceDate when applying manual cancellations/delays.
    /// GTFS order zero and repeated visits to one stop are both preserved.
    func departures(networkId: String, stopIds: [String], serviceDate: String,
                    from: String = "00:00:00") async throws -> [GTFSPrototypeDeparture] {
        let snapshot = try await manifest(networkId: networkId)
        var seenStops: Set<String> = []
        let ids = stopIds.filter { !$0.isEmpty && seenStops.insert($0).inserted }
        guard ids.count <= 100 else { throw GTFSAppDataError.excessiveData }
        guard GTFSAppSource.secondsFromGTFS(from) != nil else { throw GTFSAppDataError.rejectedRequest }
        let rows = try await withThrowingTaskGroup(of: [GTFSPrototypeDeparture].self) { group in
            var nextIndex = 0
            for id in ids.prefix(4) {
                group.addTask {
                    try await self.departuresForStop(networkId: networkId, stopId: id,
                        serviceDate: serviceDate, from: from, version: snapshot.version)
                }
                nextIndex += 1
            }
            var merged: [GTFSPrototypeDeparture] = []
            while let batch = try await group.next() {
                try Task.checkCancellation()
                guard merged.count + batch.count <= 200_000 else { throw GTFSAppDataError.excessiveData }
                merged.append(contentsOf: batch)
                if nextIndex < ids.count {
                    let id = ids[nextIndex]
                    group.addTask {
                        try await self.departuresForStop(networkId: networkId, stopId: id,
                            serviceDate: serviceDate, from: from, version: snapshot.version)
                    }
                    nextIndex += 1
                }
            }
            return merged
        }
        try Task.checkCancellation()
        return rows.sorted { left, right in
            let lhs = GTFSAppSource.secondsFromGTFS(left.departureTime)!
            let rhs = GTFSAppSource.secondsFromGTFS(right.departureTime)!
            if lhs != rhs { return lhs < rhs }
            if left.tripId != right.tripId { return left.tripId < right.tripId }
            if left.stopSequence != right.stopSequence { return (left.stopSequence ?? 0) < (right.stopSequence ?? 0) }
            return left.stopId < right.stopId
        }
    }

    func stopRoutes(networkId: String, stopId: String) async throws -> [BusRoute] {
        try await stopRoutes(networkId: networkId, stopIds: [stopId])[stopId] ?? []
    }

    /// One bounded query serves all stops of an ordinary trip. Complete empty
    /// groups are cached too; pagination failures never become cached no-service.
    func stopRoutes(networkId: String, stopIds: [String]) async throws -> [String: [BusRoute]] {
        try Task.checkCancellation()
        guard stopIds.count <= 10_000,
              stopIds.allSatisfy({ !$0.isEmpty && $0.utf16.count <= 1024 }) else {
            throw GTFSAppDataError.rejectedRequest
        }
        let ids = Array(Set(stopIds)).sorted()
        guard !ids.isEmpty else { return [:] }
        let snapshot = try await manifest(networkId: networkId)
        let epoch = publicationEpoch
        var rowsByStop: [String: [GTFSPrototypeRoute]] = [:]
        var missing: [String] = []
        for id in ids {
            let key = GTFSAppCacheKey(network: networkId, version: snapshot.version, id: id)
            if let cached = stopRoutesCache.value(for: key) { rowsByStop[id] = cached }
            else { missing.append(id) }
        }
        let client = try transport(networkId: networkId)
        var index = 0
        var associationCount = rowsByStop.values.reduce(0) { $0 + $1.count }
        while index < missing.count {
            // Reserve room for the endpoint/version/pagination parameters below
            // the service's 8 KiB URL bound, including percent-encoded Unicode.
            var chunk: [String] = []
            var encodedBytes = 0
            while index < missing.count && chunk.count < 100 {
                let id = missing[index]
                var components = URLComponents()
                components.queryItems = [URLQueryItem(name: "stop_id", value: id)]
                let bytes = (components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").utf8.count ?? 0) + 1
                guard bytes <= 6000 else { throw GTFSAppDataError.rejectedRequest }
                if encodedBytes + bytes > 6000 { break }
                chunk.append(id)
                encodedBytes += bytes
                index += 1
            }
            let requested = chunk
            var complete = Dictionary(uniqueKeysWithValues: requested.map { ($0, [GTFSPrototypeRoute]()) })
            var seen = Dictionary(uniqueKeysWithValues: requested.map { ($0, Set<String>()) })
            var offset = 0
            while true {
                let pageOffset = offset
                let response = try await request {
                    try await client.stopRoutesBatch(networkId: networkId, stopIds: requested,
                        limit: 1000, offset: pageOffset, version: snapshot.version)
                }
                guard epoch == publicationEpoch else { throw GTFSAppDataError.unavailableVersion }
                guard let hasMore = response.hasMore,
                      response.items.count == requested.count,
                      Set(response.items.map(\.stopId)) == Set(requested) else {
                    throw GTFSAppDataError.inconsistentData
                }
                let pageCount = response.items.reduce(0) { $0 + $1.routes.count }
                guard pageCount <= 1000, associationCount + pageCount <= 100_000 else {
                    throw GTFSAppDataError.excessiveData
                }
                for group in response.items {
                    for row in group.routes {
                        guard seen[group.stopId]!.insert(row.routeId).inserted else {
                            throw GTFSAppDataError.inconsistentData
                        }
                    }
                    complete[group.stopId]!.append(contentsOf: group.routes)
                }
                associationCount += pageCount
                offset += pageCount
                if !hasMore { break }
                guard pageCount > 0 else { throw GTFSAppDataError.inconsistentData }
            }
            rowsByStop.merge(complete) { _, new in new }
        }
        try Task.checkCancellation()
        guard epoch == publicationEpoch else { throw GTFSAppDataError.unavailableVersion }
        let mapped = try rowsByStop.mapValues { rows in try rows.map { try Self.appRoute($0, networkId: networkId) } }
        for id in missing {
            let rows = rowsByStop[id]!
            stopRoutesCache.insert(rows, for: GTFSAppCacheKey(network: networkId, version: snapshot.version, id: id), weight: rows.count)
        }
        return mapped
    }

    func routeShapes(networkId: String, routeId: String) async throws -> [[CLLocationCoordinate2D]] {
        let snapshot = try await manifest(networkId: networkId)
        let key = GTFSAppCacheKey(network: networkId, version: snapshot.version, id: routeId)
        if let rows = routeShapesCache.value(for: key) { return try Self.polylines(rows) }
        let client = try transport(networkId: networkId)
        let rows: [GTFSPrototypeShapePoint] = try await collect(maximumItems: 1_000_000) { offset in
            try await client.routeShapes(networkId: networkId, routeId: routeId, limit: 1000, offset: offset, version: snapshot.version)
        }
        let lines = try Self.polylines(rows)
        routeShapesCache.insert(rows, for: key, weight: rows.count)
        return lines
    }

    func tripShapes(networkId: String, tripId: String) async throws -> [[CLLocationCoordinate2D]] {
        let detail = try await tripDetails(networkId: networkId, tripId: tripId)
        guard let shapeId = detail.trip.shapeId, !shapeId.isEmpty else { return [] }
        let key = GTFSAppCacheKey(network: networkId, version: detail.version, id: shapeId)
        if let rows = shapeCache.value(for: key) { return try Self.polylines(rows) }
        let client = try transport(networkId: networkId)
        let rows: [GTFSPrototypeShapePoint] = try await collect(maximumItems: 1_000_000) { offset in
            try await client.shape(networkId: networkId, shapeId: shapeId, limit: 1000, offset: offset, version: detail.version)
        }
        guard rows.allSatisfy({ $0.shapeId == shapeId }) else { throw GTFSAppDataError.inconsistentData }
        let lines = try Self.polylines(rows)
        shapeCache.insert(rows, for: key, weight: rows.count)
        return lines
    }

    func busStops(networkId: String) async throws -> [BusStop] {
        try await stops(networkId: networkId).compactMap { row in
            guard let lat = row.stopLat, let lon = row.stopLon else { return nil }
            return BusStop(stopId: row.stopId, networkId: networkId, stopName: row.stopName ?? row.stopId,
                stopLat: lat, stopLon: lon, stopCode: row.stopCode, locationType: row.locationType, parentStation: row.parentStation,
                city: GTFSAppSource.stopCity(networkId: networkId, stopDescription: row.stopDesc, explicitCity: row.stopCity))
        }
    }

    func networkMapData(networkId: String) async throws -> NetworkMapData {
        let snapshot = try await manifest(networkId: networkId)
        let key = GTFSAppCacheKey(network: networkId, version: snapshot.version)
        if let cached = mapCache.value(for: key) { return cached }
        let epoch = publicationEpoch
        let client = try transport(networkId: networkId)
        let routes = try await routes(networkId: networkId)
        let stops = try await busStops(networkId: networkId)
        let index: [GTFSRouteShapeIndex] = try await collect(maximumItems: 200_000) { offset in
            try await client.routeShapeIndex(networkId: networkId, offset: offset, version: snapshot.version)
        }
        guard epoch == publicationEpoch else { throw GTFSAppDataError.unavailableVersion }
        let grouped = Dictionary(grouping: index, by: \.routeId)
        let result = NetworkMapData(routes: routes.map {
            NetworkMapRoute(routeId: $0.routeId, routeShortName: $0.routeShortName, routeLongName: $0.routeLongName,
                routeColor: $0.routeColor, routeTextColor: $0.routeTextColor, routeType: $0.routeType)
        }, stops: stops.map { NetworkMapStop(stopId: $0.stopId, stopName: $0.stopName, stopLat: $0.stopLat, stopLon: $0.stopLon, city: $0.city) },
        routeShapes: grouped.keys.sorted().map { NetworkMapRouteShape(routeId: $0, shapeIds: grouped[$0]!.map(\.shapeId)) }, shapes: [:])
        mapCache.insert(result, for: key, weight: routes.count + stops.count + index.count)
        return result
    }

    func stopRouteMapping(networkId: String) async throws -> [String: Set<String>] {
        let snapshot = try await manifest(networkId: networkId)
        let key = GTFSAppCacheKey(network: networkId, version: snapshot.version)
        if let cached = mappingCache.value(for: key) { return cached }
        let client = try transport(networkId: networkId)
        let rows: [GTFSStopRouteIndex] = try await collect(maximumItems: 500_000) { offset in
            try await client.stopRouteIndex(networkId: networkId, offset: offset, version: snapshot.version)
        }
        var result: [String: Set<String>] = [:]
        for row in rows { result[row.stopId, default: []].insert(row.routeId) }
        mappingCache.insert(result, for: key, weight: rows.count)
        return result
    }

    private func tripDetails(networkId: String, tripId: String) async throws -> GTFSPrototypeTripDetails {
        let snapshot = try await manifest(networkId: networkId)
        let key = GTFSAppCacheKey(network: networkId, version: snapshot.version, id: tripId)
        if let existing = detailsCache.value(for: key) { return existing }
        let client = try transport(networkId: networkId)
        let result = try await request {
            try await client.tripDetails(networkId: networkId, tripId: tripId, version: snapshot.version)
        }
        guard result.stopTimes.allSatisfy({ $0.tripId == nil || $0.tripId == tripId }) else { throw GTFSAppDataError.inconsistentData }
        detailsCache.insert(result, for: key, weight: result.stopTimes.count + 1)
        return result
    }

    private func departuresForStop(networkId: String, stopId: String, serviceDate: String,
                                   from: String, version: String) async throws -> [GTFSPrototypeDeparture] {
        try Task.checkCancellation()
        let key = GTFSAppCacheKey(network: networkId, version: version, id: stopId, day: serviceDate, fromTime: from)
        if let rows = departuresCache.value(for: key) { return rows }
        let client = try transport(networkId: networkId)
        let rows: [GTFSPrototypeDeparture] = try await collect(maximumItems: 100_000) { offset in
            try await client.departures(networkId: networkId, stopId: stopId, serviceDate: serviceDate,
                from: from, limit: 1000, offset: offset, version: version)
        }
        var identities: Set<GTFSAppDepartureKey> = []
        for row in rows {
            guard row.stopId == stopId, row.serviceDate == serviceDate,
                  !row.tripId.isEmpty, !row.routeId.isEmpty,
                  let sequence = row.stopSequence, sequence >= 0,
                  GTFSAppSource.secondsFromGTFS(row.departureTime) != nil,
                  identities.insert(GTFSAppDepartureKey(trip: row.tripId, stop: row.stopId,
                                                       sequence: sequence, serviceDate: serviceDate)).inserted else {
                throw GTFSAppDataError.inconsistentData
            }
        }
        departuresCache.insert(rows, for: key, weight: rows.count)
        return rows
    }

    private func transport(networkId: String) throws -> GTFSPrototypeClient {
        guard GTFSAppSource.isEnabled(networkId: networkId) else { throw GTFSAppDataError.disabled }
        if let client { return client }
        guard let value = Config.gtfsServiceURL, let url = URL(string: value),
              let instance = try? GTFSPrototypeClient(baseURL: url) else { throw GTFSAppDataError.invalidConfiguration }
        client = instance
        return instance
    }

    private func collect<Item: Decodable & Sendable>(maximumItems: Int,
        _ page: @Sendable (Int) async throws -> GTFSPrototypeList<Item>) async throws -> [Item] {
        var items: [Item] = []
        while true {
            try Task.checkCancellation()
            let offset = items.count
            let response = try await request { try await page(offset) }
            guard response.items.count <= 1000, items.count + response.items.count <= maximumItems else {
                throw GTFSAppDataError.excessiveData
            }
            guard let hasMore = response.hasMore else { throw GTFSAppDataError.inconsistentData }
            items.append(contentsOf: response.items)
            guard hasMore else { return items }
            // A server declaring another page without progress must not create
            // an unbounded loop or silently return an incomplete collection.
            guard !response.items.isEmpty else { throw GTFSAppDataError.inconsistentData }
        }
    }

    private func request<Value: Sendable>(_ operation: @Sendable () async throws -> Value) async throws -> Value {
        let epoch = publicationEpoch
        do {
            try Task.checkCancellation()
            let result = try await operation()
            try Task.checkCancellation()
            guard epoch == publicationEpoch else { throw GTFSAppDataError.unavailableVersion }
            return result
        } catch is CancellationError { throw CancellationError() }
        catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw GTFSAppDataError.connectionFailed
        } catch let error as GTFSPrototypeError {
            switch error {
            case .responseTooLarge: throw GTFSAppDataError.excessiveData
            case .invalidBaseURL: throw GTFSAppDataError.invalidConfiguration
            case .invalidParameter: throw GTFSAppDataError.rejectedRequest
            case .http(let status, let code, _):
                if status == 404 && code == "trip_not_found" { throw GTFSAppDataError.tripNotFound }
                if status == 404 || status == 409 { throw GTFSAppDataError.unavailableVersion }
                if status >= 500 { throw GTFSAppDataError.serviceUnavailable }
                throw GTFSAppDataError.rejectedRequest
            default: throw GTFSAppDataError.inconsistentData
            }
        } catch let error as GTFSAppDataError { throw error }
        catch { throw GTFSAppDataError.connectionFailed }
    }

    private static func appRoute(_ row: GTFSPrototypeRoute, networkId: String) throws -> BusRoute {
        guard let type = row.routeType, !row.routeId.isEmpty else { throw GTFSAppDataError.inconsistentData }
        let displayName = row.routeDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let longName = displayName.flatMap { $0.isEmpty ? nil : $0 } ?? row.routeLongName
        return BusRoute(routeId: row.routeId, networkId: networkId, routeShortName: row.routeShortName,
                        routeLongName: longName, routeDesc: row.routeDesc, routeType: type,
                        routeColor: row.routeColor, routeTextColor: row.routeTextColor, etat: nil,
                        displayOrder: nil, routeSortOrder: row.routeSortOrder, agencyId: row.agencyId)
    }

    private static func appDirection(_ row: GTFSPrototypeDirection) -> RouteDirection {
        RouteDirection(directionId: row.directionId, terminusNames: row.displayedTermini)
    }

    private static func appTrip(_ row: GTFSPrototypeTrip, networkId: String) -> AvailableTrip {
        AvailableTrip(tripId: row.tripId, networkId: networkId, routeId: row.routeId, directionId: row.directionId ?? 0,
                      firstDepartureTime: row.firstDepartureTime, lastArrivalTime: row.lastArrivalTime, tripHeadsign: row.tripHeadsign,
                      tripDisplayHeadsign: row.tripDisplayHeadsign)
    }

    private static func appStop(_ row: GTFSPrototypeStop, networkId: String) -> StopTimeEntry {
        StopTimeEntry(stopId: row.stopId, arrivalTime: nil, departureTime: nil, stopSequence: row.stopSequence,
                      stops: StopInfo(stopId: row.stopId, stopName: row.stopName,
                                      city: GTFSAppSource.stopCity(networkId: networkId, stopDescription: row.stopDesc, explicitCity: row.stopCity), stopDesc: row.stopDesc,
                                      stopLat: row.stopLat, stopLon: row.stopLon, stopDescIsCity: false))
    }

    private static func polylines(_ points: [GTFSPrototypeShapePoint]) throws -> [[CLLocationCoordinate2D]] {
        let grouped = Dictionary(grouping: points, by: \.shapeId)
        return try grouped.keys.sorted().map { shapeId in
            let rows = grouped[shapeId]!.sorted { $0.sequence < $1.sequence }
            guard Set(rows.map(\.sequence)).count == rows.count else { throw GTFSAppDataError.inconsistentData }
            return rows.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        }
    }
}

private struct GTFSAppCacheKey: Hashable {
    let network: String
    let version: String
    var id = ""
    var day = ""
    var direction: Int? = nil
    var fromTime = ""
}

private struct GTFSAppDepartureKey: Hashable {
    let trip: String
    let stop: String
    let sequence: Int
    let serviceDate: String
}

/// LRU bounded by both entries and row count; large one-off responses are returned
/// to the caller without displacing the entire session cache.
private struct GTFSAppCache<Value> {
    let capacity: Int
    let maximumWeight: Int
    private var storage: [GTFSAppCacheKey: (value: Value, weight: Int)] = [:]
    private var order: [GTFSAppCacheKey] = []
    private var totalWeight = 0

    init(capacity: Int, maximumWeight: Int) {
        self.capacity = capacity
        self.maximumWeight = maximumWeight
    }

    mutating func value(for key: GTFSAppCacheKey) -> Value? {
        guard let item = storage[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return item.value
    }

    mutating func insert(_ value: Value, for key: GTFSAppCacheKey, weight: Int) {
        let weight = max(1, weight)
        guard weight <= maximumWeight else { return }
        if let old = storage.removeValue(forKey: key) { totalWeight -= old.weight }
        order.removeAll { $0 == key }
        while !order.isEmpty && (storage.count >= capacity || totalWeight + weight > maximumWeight) {
            let oldest = order.removeFirst()
            if let removed = storage.removeValue(forKey: oldest) { totalWeight -= removed.weight }
        }
        storage[key] = (value, weight)
        order.append(key)
        totalWeight += weight
    }
}

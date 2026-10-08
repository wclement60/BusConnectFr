import Foundation

/// A published favorite keeps the producer's exact stop identifiers. A repeated
/// stop may be disambiguated by its saved full GTFS clock, never by a nearby name
/// or a clock modulo 24 hours. Ambiguous or missing calls require a new selection.
enum PublishedGTFSFavoriteStopResolver {
    static func segment(in rows: [StopTimeEntry], departureId: String, arrivalId: String,
                        departureClock: String?, arrivalClock: String?) -> (boarding: StopTimeEntry, arrival: StopTimeEntry)? {
        func call(id: String, clock: String?, departure: Bool) -> StopTimeEntry? {
            let matches = rows.filter { $0.stopId == id && $0.stopSequence != nil }
            if matches.count == 1 { return matches.first }
            guard let clock, let saved = GTFSAppSource.secondsFromGTFS(clock) else { return nil }
            let exact = matches.filter {
                let time = departure ? ($0.departureTime ?? $0.arrivalTime) : ($0.arrivalTime ?? $0.departureTime)
                return time.flatMap(GTFSAppSource.secondsFromGTFS) == saved
            }
            return exact.count == 1 ? exact.first : nil
        }
        guard !departureId.isEmpty, !arrivalId.isEmpty,
              let boarding = call(id: departureId, clock: departureClock, departure: true),
              let arrival = call(id: arrivalId, clock: arrivalClock, departure: false),
              let first = boarding.stopSequence, let last = arrival.stopSequence, first < last,
              let departure = (boarding.departureTime ?? boarding.arrivalTime).flatMap(GTFSAppSource.secondsFromGTFS),
              let arrivalTime = (arrival.arrivalTime ?? arrival.departureTime).flatMap(GTFSAppSource.secondsFromGTFS),
              departure <= arrivalTime else { return nil }
        return (boarding, arrival)
    }
}

struct FavoriteTripCreationSchedule {
    let serviceDate: Date
    let directions: [FavoriteTripCreationDirection]
}

struct FavoriteTripCreationDirection: Identifiable {
    let id: Int
    let name: String
    let departures: [FavoriteTripCreationDeparture]
}

struct FavoriteTripCreationDeparture: Identifiable, Hashable {
    enum Source: String { case gtfs, cityway }
    let tripId: String
    let directionId: Int
    let headsign: String
    /// Heure de service au premier arrêt, avec les heures après minuit (25:10).
    let departureTime: String
    let departureDate: Date
    let citywayVjourneyId: Int?
    let source: Source
    var id: String { "\(source.rawValue):\(directionId):\(tripId)" }
}

struct FavoriteTripCreationDetails {
    let tripId: String
    let directionId: Int
    let citywayVjourneyId: Int?
    let stopTimes: [StopTimeEntry]
}

/// Course explicitement présente dans la grille Cityway du jour demandé.
/// Les arrêts gardent les identifiants opérateur ; aucun mapping n'est supposé.
struct FavoriteTripPublishedCitywayTrip {
    let departure: FavoriteTripCreationDeparture
    let stopTimes: [StopTimeEntry]
}

/// Les identifiants sont exclusivement ceux d'un mapping d'arrêts vérifié.
/// À défaut, les noms et les deux heures théoriques doivent correspondre exactement.
struct FavoriteTripCitywaySavedSegment {
    let directionId: Int?
    let departureStopIDs: Set<Int>
    let arrivalStopIDs: Set<Int>
    let departureName: String
    let arrivalName: String
    let departureTime: String?
    let arrivalTime: String?
}

struct FavoriteTripPublishedCitywaySegment {
    let trip: FavoriteTripPublishedCitywayTrip
    let boarding: StopTimeEntry
    let arrival: StopTimeEntry
}

enum FavoriteTripCreationError: LocalizedError {
    case unavailable, invalidSchedule, ambiguousIdentifier, selectionExpired

    var errorDescription: String? {
        switch self {
        case .unavailable: return "Les horaires détaillés de cette ligne ne sont pas disponibles."
        case .invalidSchedule: return "Les arrêts et horaires de cette course sont incomplets."
        case .ambiguousIdentifier: return "Cette course ne peut pas être identifiée avec certitude. Réessayez plus tard."
        case .selectionExpired: return "Les horaires ont changé. Choisissez à nouveau votre départ."
        }
    }
}

/// Horaires uniquement : aucune carte, position GPS, prévision, publicité ou boucle de rafraîchissement.
/// Les clés gardent les identifiants bruts et le jour de service, sans rapprochement d'horaires.
actor FavoriteTripCreationService {
    static let shared = FavoriteTripCreationService()

    private struct Key: Hashable {
        let network: String
        let route: String
        let day: String
    }
    private struct DetailKey: Hashable {
        let schedule: Key
        let departure: FavoriteTripCreationDeparture
    }
    private struct Loaded {
        let schedule: FavoriteTripCreationSchedule
        let citywayStops: [String: [StopTimeEntry]]
    }
    private struct Cached<Value> {
        let value: Value
        let date: Date
    }
    private struct SourceRow: Decodable { let scheduleSource: String? }
    struct JourneyMapping: Decodable {
        let tripId: String
        let routeId: String?
        let directionId: Int?
        let vJourneyId: Int?
    }
    struct StopMapping: Decodable {
        let stopId: String
        let citywayStopId: Int
        let citywayLogicalId: Int?
    }

    private let session: URLSession
    private var cache: [Key: Cached<Loaded>] = [:]
    private var inFlight: [Key: Task<Loaded, Error>] = [:]
    private var citywayCache: [Key: Cached<Loaded>] = [:]
    private var citywayInFlight: [Key: Task<Loaded, Error>] = [:]
    private var detailCache: [DetailKey: Cached<FavoriteTripCreationDetails>] = [:]
    private var detailInFlight: [DetailKey: Task<FavoriteTripCreationDetails, Error>] = [:]
    private var sourceCache: [String: Cached<Bool>] = [:]
    private var stopMapCache: [String: Cached<[StopMapping]>] = [:]
    private let ttl: TimeInterval = 300

    init(session: URLSession = .shared) { self.session = session }

    func load(route: BusRoute, date: Date, networkType: String? = nil) async throws -> FavoriteTripCreationSchedule {
        try await loaded(route: route, date: date).schedule
    }

    /// Présence exacte dans une grille statique, y compris quand le réseau garde
    /// le GTFS comme source principale. Une erreur de source reste une erreur,
    /// jamais une preuve de non-circulation. `nil` signifie identité non trouvée.
    /// Le premier ID est autoritaire (mapping daté avant ancien ID enregistré) :
    /// un ancien ID supplémentaire n'est jamais utilisé comme repli.
    func publishedCitywayTrip(
        route: BusRoute,
        date: Date,
        journeyIDs: [Int]
    ) async throws -> FavoriteTripPublishedCitywayTrip? {
        guard let journey = journeyIDs.first, journey > 0 else { return nil }
        let loaded = try await citywayLoaded(route: route, date: date)
        let matches = loaded.schedule.directions.flatMap(\.departures).filter { $0.citywayVjourneyId == journey }
        guard matches.count <= 1 else { throw FavoriteTripCreationError.ambiguousIdentifier }
        guard let departure = matches.first, let stops = loaded.citywayStops[departure.id] else { return nil }
        return FavoriteTripPublishedCitywayTrip(departure: departure, stopTimes: stops)
    }

    /// Un mapping daté peut désigner une ancienne version de l'offre. Il ne
    /// devient une identité temps réel qu'après validation du segment publié.
    /// Tous les favoris de cette ligne réutilisent la même grille en mémoire.
    func resolvePublishedCitywayTrip(
        route: BusRoute,
        date: Date,
        journeyIDs: [Int],
        segment: FavoriteTripCitywaySavedSegment
    ) async throws -> FavoriteTripPublishedCitywaySegment? {
        let loaded = try await citywayLoaded(route: route, date: date)
        let trips = loaded.schedule.directions.flatMap(\.departures).compactMap { departure in
            loaded.citywayStops[departure.id].map {
                FavoriteTripPublishedCitywayTrip(departure: departure, stopTimes: $0)
            }
        }
        return try Self.resolvePublishedCitywaySegment(in: trips, date: date, journeyIDs: journeyIDs, segment: segment)
    }

    /// Aucun voisin horaire, numéro approchant ni premier résultat arbitraire.
    /// Les boucles doivent elles aussi fournir une seule paire de passages.
    static func resolvePublishedCitywaySegment(
        in trips: [FavoriteTripPublishedCitywayTrip],
        date: Date,
        journeyIDs: [Int],
        segment: FavoriteTripCitywaySavedSegment
    ) throws -> FavoriteTripPublishedCitywaySegment? {
        guard let departureDate = FavoriteTripCreationClock.date(segment.departureTime, on: date),
              var arrivalDate = FavoriteTripCreationClock.date(segment.arrivalTime, on: date) else { return nil }
        // Les anciens favoris pouvaient sauver 23:50 → 00:10 au lieu de 24:10.
        // Le report ne concerne que cette notation civile, jamais une heure de
        // service explicite (24h+) contradictoire.
        if arrivalDate < departureDate,
           let hour = segment.arrivalTime?.split(separator: ":").first.flatMap({ Int($0) }), hour < 24 {
            for _ in 0..<2 where arrivalDate < departureDate {
                guard let next = FavoriteTripCreationClock.calendar.date(byAdding: .day, value: 1, to: arrivalDate) else { return nil }
                arrivalDate = next
            }
        }
        guard arrivalDate >= departureDate else { return nil }

        func normalized(_ name: String) -> String {
            name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
                .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        }
        func matches(_ row: StopTimeEntry, ids: Set<Int>, name: String, aimed: Date, boarding: Bool) -> Bool {
            let clock = boarding ? (row.departureTime ?? row.arrivalTime) : (row.arrivalTime ?? row.departureTime)
            guard FavoriteTripCreationClock.date(clock, on: date) == aimed else { return false }
            if !ids.isEmpty { return row.stopId.flatMap(Int.init).map(ids.contains) == true }
            let expectedName = normalized(name)
            return !expectedName.isEmpty && normalized(row.displayName) == expectedName
        }
        func validSegment(_ trip: FavoriteTripPublishedCitywayTrip) -> FavoriteTripPublishedCitywaySegment? {
            if let direction = segment.directionId, trip.departure.directionId != direction { return nil }
            let departures = trip.stopTimes.filter {
                matches($0, ids: segment.departureStopIDs, name: segment.departureName, aimed: departureDate, boarding: true)
            }
            let arrivals = trip.stopTimes.filter {
                matches($0, ids: segment.arrivalStopIDs, name: segment.arrivalName, aimed: arrivalDate, boarding: false)
            }
            var pairs: [(StopTimeEntry, StopTimeEntry)] = []
            for departure in departures {
                for arrival in arrivals {
                    if let start = departure.stopSequence, let end = arrival.stopSequence, start < end {
                        pairs.append((departure, arrival))
                    }
                }
            }
            guard pairs.count == 1, let pair = pairs.first else { return nil }
            return FavoriteTripPublishedCitywaySegment(trip: trip, boarding: pair.0, arrival: pair.1)
        }

        var seen = Set<Int>()
        for journey in journeyIDs where journey > 0 && seen.insert(journey).inserted {
            let candidates = trips.filter { $0.departure.citywayVjourneyId == journey }
            // Une identité dupliquée ne peut pas être désambiguïsée par sa place dans le tableau.
            guard candidates.count <= 1 else { throw FavoriteTripCreationError.ambiguousIdentifier }
            if let trip = candidates.first, let resolved = validSegment(trip) { return resolved }
        }
        let matches = trips.compactMap(validSegment)
        guard matches.count <= 1 else { throw FavoriteTripCreationError.ambiguousIdentifier }
        return matches.first
    }

    func loadStopTimes(
        for departure: FavoriteTripCreationDeparture,
        route: BusRoute,
        date: Date
    ) async throws -> FavoriteTripCreationDetails {
        if try await GTFSAppSource.resolve(networkId: route.networkId) {
            return try await fetchDetails(departure: departure, route: route, date: date)
        }
        let key = DetailKey(schedule: Self.key(route: route, date: date), departure: departure)
        if let cached = detailCache[key], Date().timeIntervalSince(cached.date) < ttl { return cached.value }
        if let pending = detailInFlight[key] { return try await pending.value }
        let task = Task { try await self.fetchDetails(departure: departure, route: route, date: date) }
        detailInFlight[key] = task
        do {
            let result = try await task.value
            detailInFlight[key] = nil
            detailCache[key] = Cached(value: result, date: Date())
            Self.trim(&detailCache, limit: 24)
            return result
        } catch {
            detailInFlight[key] = nil
            throw error
        }
    }

    private static func key(route: BusRoute, date: Date) -> Key {
        Key(network: route.networkId, route: route.routeId, day: FavoriteTripCreationClock.dayKey(date))
    }

    private static func trim<Key: Hashable, Value>(_ values: inout [Key: Cached<Value>], limit: Int) {
        while values.count > limit, let oldest = values.min(by: { $0.value.date < $1.value.date })?.key {
            values[oldest] = nil
        }
    }

    private func loaded(route: BusRoute, date: Date) async throws -> Loaded {
        if try await GTFSAppSource.resolve(networkId: route.networkId) {
            return try await fetchPublishedGTFS(route: route, date: date)
        }
        let key = Self.key(route: route, date: date)
        if let cached = cache[key], Date().timeIntervalSince(cached.date) < ttl { return cached.value }
        if let pending = inFlight[key] { return try await pending.value }
        let day = FavoriteTripCreationClock.calendar.startOfDay(for: date)
        let task = Task {
            if try await self.usesCitywaySchedule(networkId: route.networkId) {
                return try await self.citywayLoaded(route: route, date: day)
            }
            return try await self.fetchGTFS(route: route, date: day)
        }
        inFlight[key] = task
        do {
            let result = try await task.value
            inFlight[key] = nil
            cache[key] = Cached(value: result, date: Date())
            Self.trim(&cache, limit: 8)
            return result
        } catch {
            inFlight[key] = nil
            throw error
        }
    }

    private func citywayLoaded(route: BusRoute, date: Date) async throws -> Loaded {
        let key = Self.key(route: route, date: date)
        if let cached = citywayCache[key], Date().timeIntervalSince(cached.date) < ttl { return cached.value }
        if let pending = citywayInFlight[key] { return try await pending.value }
        let day = FavoriteTripCreationClock.calendar.startOfDay(for: date)
        let task = Task { try await self.fetchCityway(route: route, date: day) }
        citywayInFlight[key] = task
        do {
            let result = try await task.value
            citywayInFlight[key] = nil
            citywayCache[key] = Cached(value: result, date: Date())
            Self.trim(&citywayCache, limit: 8)
            return result
        } catch {
            citywayInFlight[key] = nil
            throw error
        }
    }

    private func usesCitywaySchedule(networkId: String) async throws -> Bool {
        if IDFMTransportSource.matches(networkId) { return true }
        // Amétis / Ilévia publient des PDF, pas des courses Cityway. Leurs données structurées sont GTFS.
        if InstantSystemNetworkSource.source(forTumNetworkId: networkId) != nil
            || IleviaTrafficSource.matches(tumNetworkId: networkId) { return false }
        if let cached = sourceCache[networkId], Date().timeIntervalSince(cached.date) < 900 { return cached.value }
        let rows: [SourceRow] = try await SupabaseService.shared.fetch(
            from: "agency", query: ["network_id": "eq.\(networkId)"], select: "schedule_source", limit: 2
        )
        let sources = Set(rows.map { ($0.scheduleSource ?? "gtfs").lowercased().trimmingCharacters(in: .whitespacesAndNewlines) })
        guard sources.count <= 1 else { throw FavoriteTripCreationError.ambiguousIdentifier }
        let isCityway = sources.first == "cityway"
        sourceCache[networkId] = Cached(value: isCityway, date: Date())
        Self.trim(&sourceCache, limit: 8)
        return isCityway
    }

    private func fetchGTFS(route: BusRoute, date: Date) async throws -> Loaded {
        let directions: [RouteDirection] = try await SupabaseService.shared.rpc(
            "get_route_directions", params: ["route_id_param": route.routeId, "network_id_param": route.networkId]
        )
        let ids = directions.isEmpty ? [0, 1] : Array(Set(directions.map(\.directionId))).sorted()
        let names = Dictionary(grouping: directions, by: \.directionId).mapValues {
            $0.map(\.displayName).filter { !$0.isEmpty }.joined(separator: " / ")
        }
        let result = try await withThrowingTaskGroup(of: FavoriteTripCreationDirection.self) { group in
            for direction in ids {
                group.addTask {
                    let rows: [AvailableTrip] = try await SupabaseService.shared.rpc(
                        "get_available_trips",
                        params: ["p_network_id": route.networkId, "p_route_id": route.routeId,
                                 "p_direction_id": String(direction), "p_current_date": FavoriteTripCreationClock.dayKey(date, compact: true),
                                 "p_day_of_week": String(FavoriteTripCreationClock.calendar.component(.weekday, from: date) - 1)],
                        order: nil
                    )
                    let trips = try Self.gtfsDepartures(rows, route: route, direction: direction, date: date)
                    let fallback = Array(Set(trips.map(\.headsign).filter { !$0.isEmpty })).sorted().joined(separator: " / ")
                    let name = names[direction].flatMap { $0.isEmpty ? nil : $0 } ?? (fallback.isEmpty ? "Direction \(direction + 1)" : fallback)
                    return FavoriteTripCreationDirection(id: direction, name: name, departures: trips)
                }
            }
            var all: [FavoriteTripCreationDirection] = []
            for try await direction in group { all.append(direction) }
            return all.sorted { $0.id < $1.id }
        }
        return Loaded(schedule: .init(serviceDate: date, directions: result), citywayStops: [:])
    }

    private func fetchPublishedGTFS(route: BusRoute, date: Date) async throws -> Loaded {
        let source = GTFSAppDataService.shared
        let manifest = try await source.manifest(networkId: route.networkId)
        let directions = try await source.directions(networkId: route.networkId, routeId: route.routeId)
        let ids = directions.isEmpty ? [0, 1] : Array(Set(directions.map(\.directionId))).sorted()
        let names = Dictionary(grouping: directions, by: \.directionId).mapValues {
            $0.map(\.displayName).filter { !$0.isEmpty }.joined(separator: " / ")
        }
        let result = try await withThrowingTaskGroup(of: FavoriteTripCreationDirection.self) { group in
            for direction in ids {
                group.addTask {
                    let rows = try await source.trips(networkId: route.networkId, routeId: route.routeId,
                                                      directionId: direction, date: date)
                    let trips = try Self.gtfsDepartures(rows, route: route, direction: direction,
                                                       date: date, timeZone: manifest.timezone)
                    let fallback = Array(Set(trips.map(\.headsign).filter { !$0.isEmpty })).sorted().joined(separator: " / ")
                    return FavoriteTripCreationDirection(id: direction,
                        name: names[direction].flatMap { $0.isEmpty ? nil : $0 }
                            ?? (fallback.isEmpty ? "Direction \(direction + 1)" : fallback), departures: trips)
                }
            }
            var all: [FavoriteTripCreationDirection] = []
            for try await direction in group { all.append(direction) }
            return all.sorted { $0.id < $1.id }
        }
        return Loaded(schedule: .init(serviceDate: date, directions: result), citywayStops: [:])
    }

    static func gtfsDepartures(_ rows: [AvailableTrip], route: BusRoute, direction: Int, date: Date,
                               timeZone: String? = nil) throws -> [FavoriteTripCreationDeparture] {
        let matching = rows.filter {
            ($0.networkId == nil || $0.networkId == route.networkId)
                && ($0.routeId == nil || $0.routeId == route.routeId)
                && ($0.directionId == nil || $0.directionId == direction)
        }
        var byID: [String: FavoriteTripCreationDeparture] = [:]
        for row in matching {
            guard !row.tripId.isEmpty, let time = row.firstDepartureTime else { continue }
            let instant = timeZone.map { GTFSAppSource.dateFromGTFS(time, on: date, timeZone: $0) }
                ?? FavoriteTripCreationClock.date(time, on: date)
            guard let firstDate = instant else { continue }
            let candidate = FavoriteTripCreationDeparture(
                tripId: row.tripId, directionId: direction, headsign: row.displayHeadsign ?? "",
                departureTime: time, departureDate: firstDate, citywayVjourneyId: nil, source: .gtfs
            )
            if let previous = byID[row.tripId], previous != candidate { throw FavoriteTripCreationError.ambiguousIdentifier }
            byID[row.tripId] = candidate
        }
        return byID.values.sorted { $0.departureDate == $1.departureDate ? $0.tripId < $1.tripId : $0.departureDate < $1.departureDate }
    }

    private func fetchCityway(route: BusRoute, date: Date) async throws -> Loaded {
        guard let line = await CitywaySDHLineResolver.resolve(
            networkId: route.networkId, routeShortName: route.routeShortName ?? route.routeId, routeId: route.routeId
        ) else { throw FavoriteTripCreationError.unavailable }
        let isIDFM = IDFMTransportSource.matches(route.networkId)
        let directionNames = isIDFM
            ? ((try? await IDFMTransportService.shared.directionNames(routeId: route.routeId)) ?? [:]) : [:]
        let result = try await withThrowingTaskGroup(of: (FavoriteTripCreationDirection, [String: [StopTimeEntry]]).self) { group in
            for direction in [1, 2] {
                group.addTask {
                    let data = try await self.fetchCitywaySchedule(
                        baseURL: line.baseURL, lineID: line.lineId, direction: direction, date: date,
                        fullDay: isIDFM
                    )
                    return try Self.citywayDepartures(data: data, direction: direction - 1, date: date,
                                                     directionName: directionNames[direction], humanTermini: isIDFM)
                }
            }
            var directions: [FavoriteTripCreationDirection] = []
            var stops: [String: [StopTimeEntry]] = [:]
            for try await (direction, rows) in group {
                directions.append(direction)
                stops.merge(rows) { old, _ in old }
            }
            let visibleDirections = isIDFM && !directionNames.isEmpty
                ? directions.filter { directionNames[$0.id + 1] != nil || !$0.departures.isEmpty }
                : directions
            return Loaded(schedule: .init(serviceDate: date, directions: visibleDirections.sorted { $0.id < $1.id }), citywayStops: stops)
        }
        return result
    }

    private func fetchCitywaySchedule(baseURL: String, lineID: Int, direction: Int, date: Date, fullDay: Bool) async throws -> Data {
        func request(_ limit: Int, allowNoContent: Bool = false) async throws -> Data {
            let url = try Self.citywayURL(baseURL: baseURL, lineID: lineID, direction: direction, date: date, itemLimit: limit)
            var request = URLRequest(url: url)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 20
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw FavoriteTripCreationError.unavailable
            }
            if fullDay, http.statusCode == 204 {
                // IDFM explicitly returns No Content for a direction/day without
                // service. A retry after a declared positive total cannot erase it.
                guard allowNoContent else { throw FavoriteTripCreationError.unavailable }
                return Data("{\"stopHours\":[],\"totalVehicleJourneys\":0}".utf8)
            }
            return data
        }
        var data = try await request(fullDay ? 2000 : 200, allowNoContent: fullDay)
        guard fullDay else { return data }

        // A frequent metro/RER line can exceed 200 courses. Never publish or cache
        // a partial day as an authoritative absence of the saved afternoon trip.
        var summary = try Self.citywayScheduleSummary(data)
        let initialTotal = summary.total ?? 0
        if initialTotal > 2000 {
            data = try await request(initialTotal)
            summary = try Self.citywayScheduleSummary(data)
        }
        guard summary.count >= max(initialTotal, summary.total ?? 0) else {
            throw FavoriteTripCreationError.invalidSchedule
        }
        return data
    }

    private static func citywayScheduleSummary(_ data: Data) throws -> (total: Int?, count: Int) {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = json["stopHours"] as? [[String: Any]] else { throw FavoriteTripCreationError.invalidSchedule }
        if let status = integer(json["statusCode"] ?? json["StatusCode"]), !(200..<300).contains(status) {
            throw FavoriteTripCreationError.unavailable
        }
        if let error = json["error"] ?? json["Error"], !(error is NSNull) {
            throw FavoriteTripCreationError.unavailable
        }
        let total = integer(json["totalVehicleJourneys"])
        if let total, !(0...10000).contains(total) { throw FavoriteTripCreationError.invalidSchedule }
        let journeys = Set(rows.flatMap { $0["hours"] as? [[String: Any]] ?? [] }.compactMap { hour -> Int? in
            guard let destination = hour["destination"] as? [String: Any],
                  let id = integer(destination["vehicleJourneyId"]) ?? integer(destination["id"]), id > 0 else { return nil }
            return id
        })
        return (total, journeys.count)
    }

    static func citywayURL(baseURL: String, lineID: Int, direction: Int, date: Date, itemLimit: Int = 200) throws -> URL {
        guard var url = URLComponents(string: "\(baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/media/api/v1/fr/Schedules/Line/\(lineID)") else {
            throw FavoriteTripCreationError.unavailable
        }
        url.queryItems = [
            .init(name: "realTime", value: "false"), .init(name: "direction", value: String(direction)),
            .init(name: "vehicleJourneyId", value: "null"), .init(name: "nbItems", value: String(itemLimit)),
            .init(name: "date", value: FavoriteTripCreationClock.dayKey(date) + "_00-00"),
            .init(name: "userId", value: "TSI_OISEMOB")
        ]
        guard let result = url.url else { throw FavoriteTripCreationError.unavailable }
        return result
    }

    /// Parse uniquement `dateTime` théorique. Une identité réutilisée avec deux heures
    /// différentes au même passage est ambiguë, jamais résolue en choisissant un bus.
    static func citywayDepartures(data: Data, direction: Int, date: Date, directionName: String? = nil, humanTermini: Bool = false) throws -> (FavoriteTripCreationDirection, [String: [StopTimeEntry]]) {
        func humanName(_ value: String?) -> String? {
            guard let name = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  name.rangeOfCharacter(from: .letters) != nil else { return nil }
            return name
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawRows = json["stopHours"] as? [[String: Any]] else { throw FavoriteTripCreationError.invalidSchedule }
        let rows = humanTermini ? IDFMStopHours.normalized(rawRows) : rawRows
        var byJourney: [Int: [Int: StopTimeEntry]] = [:]
        var headsigns: [Int: String] = [:]
        // Dense IDFM grids repeat the same minute at many stops and across
        // courses. Keep this service-day cache local to one parse, never across dates.
        var timeCache: [String: String] = [:]
        func serviceTime(_ raw: String) -> String? {
            if humanTermini, let cached = timeCache[raw] { return cached }
            guard let timestamp = FavoriteTripCreationClock.parseLocalISO(raw),
                  let time = FavoriteTripCreationClock.serviceTime(timestamp, on: date) else { return nil }
            if humanTermini { timeCache[raw] = time }
            return time
        }
        for (index, row) in rows.enumerated() {
            guard let stop = row["stop"] as? [String: Any],
                  let stopID = integer(stop["id"]) ?? integer(stop["logicalId"]), stopID > 0 else { continue }
            let sequence = integer(row["order"]) ?? index + 1
            for hour in row["hours"] as? [[String: Any]] ?? [] {
                guard let destination = hour["destination"] as? [String: Any],
                      let journey = integer(destination["vehicleJourneyId"]) ?? integer(destination["id"]), journey > 0,
                      let raw = hour["dateTime"] as? String,
                      let time = serviceTime(raw) else { continue }
                let arrivalTime = humanTermini
                    ? (hour["arrivalDateTime"] as? String).flatMap(serviceTime) ?? time
                    : time
                let entry = StopTimeEntry(
                    stopId: String(stopID), arrivalTime: arrivalTime, departureTime: time, stopSequence: sequence,
                    stops: StopInfo(stopId: String(stopID), stopName: stop["name"] as? String, city: stop["localityName"] as? String,
                                    stopDesc: nil, stopLat: stop["latitude"] as? Double, stopLon: stop["longitude"] as? Double)
                )
                if let previous = byJourney[journey]?[sequence],
                   previous.stopId != entry.stopId || previous.departureTime != entry.departureTime || previous.arrivalTime != entry.arrivalTime {
                    throw FavoriteTripCreationError.ambiguousIdentifier
                }
                byJourney[journey, default: [:]][sequence] = entry
                if let name = destination["name"] as? String, !name.isEmpty { headsigns[journey] = name }
            }
        }
        var departures: [FavoriteTripCreationDeparture] = []
        var stops: [String: [StopTimeEntry]] = [:]
        for (journey, rows) in byJourney {
            let ordered = rows.values.sorted { ($0.stopSequence ?? 0) < ($1.stopSequence ?? 0) }
            guard ordered.count >= 2, let time = ordered.first?.departureTime,
                  let departureDate = FavoriteTripCreationClock.date(time, on: date) else { continue }
            // IDFM destination.name may be a train mission code or numeric id.
            // Use the last served stop of this course, preserving short workings.
            let headsign = humanTermini
                ? (humanName(ordered.last?.stops?.stopName) ?? humanName(directionName) ?? "")
                : (headsigns[journey] ?? ordered.last?.displayName ?? "")
            let candidate = FavoriteTripCreationDeparture(
                tripId: String(journey), directionId: direction, headsign: headsign,
                departureTime: time, departureDate: departureDate, citywayVjourneyId: journey, source: .cityway
            )
            departures.append(candidate)
            stops[candidate.id] = ordered
        }
        departures.sort { $0.departureDate == $1.departureDate ? $0.tripId < $1.tripId : $0.departureDate < $1.departureDate }
        let names = Array(Set(departures.map(\.headsign).filter { !$0.isEmpty })).sorted()
        let name = humanTermini ? humanName(directionName) : nil
        let fallback = humanTermini ? (direction == 0 ? "Aller" : "Retour") : "Direction \(direction + 1)"
        return (.init(id: direction, name: name ?? (names.isEmpty ? fallback : names.joined(separator: " / ")), departures: departures), stops)
    }

    private static func integer(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? String { return Int(value) }
        return nil
    }

    private func fetchDetails(departure: FavoriteTripCreationDeparture, route: BusRoute, date: Date) async throws -> FavoriteTripCreationDetails {
        let publishedGTFS = try await GTFSAppSource.resolve(networkId: route.networkId)
        let current = try await loaded(route: route, date: date)
        guard current.schedule.directions.contains(where: { $0.departures.contains(departure) }) else {
            throw FavoriteTripCreationError.selectionExpired
        }
        let mapping = publishedGTFS ? nil : try await journeyMapping(departure: departure, route: route, date: date)
        var tripID = mapping?.tripId ?? departure.tripId
        let journeyID = mapping?.vJourneyId ?? departure.citywayVjourneyId
        var directionID = mapping?.directionId ?? departure.directionId
        let stops: [StopTimeEntry]
        if departure.source == .gtfs {
            if publishedGTFS {
                stops = try await GTFSAppDataService.shared.tripStopTimes(networkId: route.networkId, tripId: tripID)
            } else if await BusScheduleService.shared.supportsStorage(networkId: route.networkId) {
                // Aucun repli SQL si Storage est la source officielle du réseau.
                stops = try await BusScheduleService.shared.loadTripStopTimes(
                    networkId: route.networkId, tripId: tripID, screen: "AddFavoriteTripView", recordDiagnostics: false
                )
            } else {
                stops = try await SupabaseService.shared.fetch(
                    from: "stop_times", query: ["network_id": "eq.\(route.networkId)", "trip_id": "eq.\(tripID)"],
                    select: "stop_id,arrival_time,departure_time,stop_sequence,stops(stop_id,stop_name,city,stop_desc,stop_lat,stop_lon)",
                    order: "stop_sequence"
                )
            }
        } else {
            let rows = current.citywayStops[departure.id] ?? []
            if mapping != nil, let stopMap = try? await stopMappings(networkId: route.networkId),
               let canonical = try? Self.mapCitywayStops(rows, mappings: stopMap) {
                stops = canonical
            } else {
                // Compatibilité des favoris Cityway : sans liaison GTFS complète
                // et unique, conserver ensemble VJourneyId + StopPointId opérateur.
                // Ne jamais mélanger une course GTFS avec les arrêts d'une autre,
                // ni deviner un identifiant par l'heure, le nom ou la proximité.
                tripID = departure.tripId
                directionID = departure.directionId
                stops = rows
            }
        }
        let ordered = stops.sorted { ($0.stopSequence ?? 0) < ($1.stopSequence ?? 0) }
        guard ordered.count >= 2, ordered.allSatisfy({
            guard let id = $0.stopId, !id.isEmpty else { return false }
            return FavoriteTripCreationClock.date($0.departureTime ?? $0.arrivalTime, on: date) != nil
        }) else { throw FavoriteTripCreationError.invalidSchedule }
        return FavoriteTripCreationDetails(tripId: tripID, directionId: directionID,
                                           citywayVjourneyId: journeyID, stopTimes: ordered)
    }

    private func journeyMapping(departure: FavoriteTripCreationDeparture, route: BusRoute, date: Date) async throws -> JourneyMapping? {
        // IDFM conserve les identifiants Cityway : aucune offre GTFS n'est importée.
        if IDFMTransportSource.matches(route.networkId) { return nil }
        var query = ["network_id": "eq.\(route.networkId)", "route_id": "eq.\(route.routeId)",
                     "service_date": "eq.\(FavoriteTripCreationClock.dayKey(date))"]
        if let journey = departure.citywayVjourneyId { query["v_journey_id"] = "eq.\(journey)" }
        else { query["trip_id"] = "eq.\(departure.tripId)" }
        let rows: [JourneyMapping]
        do {
            rows = try await SupabaseService.shared.fetch(from: "cityway_vj_trip_map", query: query,
                                                          select: "trip_id,route_id,direction_id,v_journey_id", limit: 2)
        } catch {
            // La liaison SAE est optionnelle pour les horaires GTFS : l'identifiant
            // GTFS reste exact même si le serveur de mapping est indisponible.
            if departure.source == .gtfs { return nil }
            throw error
        }
        return try Self.uniqueJourneyMapping(rows, routeID: route.routeId, departure: departure)
    }

    static func uniqueJourneyMapping(_ rows: [JourneyMapping], routeID: String, departure: FavoriteTripCreationDeparture) throws -> JourneyMapping? {
        let matching = rows.filter {
            $0.routeId == routeID && !$0.tripId.isEmpty
                && (departure.citywayVjourneyId == nil || $0.vJourneyId == departure.citywayVjourneyId)
                && (departure.source == .cityway || $0.tripId == departure.tripId)
                && (departure.source == .cityway || $0.directionId == nil || $0.directionId == departure.directionId)
        }
        // Une liaison ambiguë n'est pas une identité : l'appelant conserve alors
        // la source brute exacte (GTFS ou VJourneyId), comme en absence de mapping.
        guard matching.count <= 1 else { return nil }
        return matching.first
    }

    private func stopMappings(networkId: String) async throws -> [StopMapping] {
        if let cached = stopMapCache[networkId], Date().timeIntervalSince(cached.date) < 900 { return cached.value }
        let rows: [StopMapping] = try await SupabaseService.shared.fetch(
            from: "cityway_stop_map", query: ["network_id": "eq.\(networkId)"],
            select: "stop_id,cityway_stop_id,cityway_logical_id", limit: 5000
        )
        stopMapCache[networkId] = Cached(value: rows, date: Date())
        Self.trim(&stopMapCache, limit: 4)
        return rows
    }

    static func mapCitywayStops(_ rows: [StopTimeEntry], mappings: [StopMapping]) throws -> [StopTimeEntry] {
        try rows.map { row in
            let rawID = row.stopId ?? ""
            let physical = mappings.filter { String($0.citywayStopId) == rawID }
            let matching = physical.isEmpty ? mappings.filter { $0.citywayLogicalId.map(String.init) == rawID } : physical
            let ids = Set(matching.map(\.stopId).filter { !$0.isEmpty })
            guard ids.count <= 1 else { throw FavoriteTripCreationError.ambiguousIdentifier }
            guard let id = ids.first else { throw FavoriteTripCreationError.unavailable }
            return StopTimeEntry(stopId: id, arrivalTime: row.arrivalTime, departureTime: row.departureTime, stopSequence: row.stopSequence,
                                 stops: StopInfo(stopId: id, stopName: row.stops?.stopName, city: row.stops?.city, stopDesc: row.stops?.stopDesc,
                                                 stopLat: row.stops?.stopLat, stopLon: row.stops?.stopLon))
        }
    }
}

enum FavoriteTripCreationClock {
    private static let parsingLock = NSLock()
    private static let fractionalISOFormatter: ISO8601DateFormatter = {
        let value = ISO8601DateFormatter()
        value.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return value
    }()
    private static let isoFormatter: ISO8601DateFormatter = {
        let value = ISO8601DateFormatter()
        value.formatOptions = [.withInternetDateTime]
        return value
    }()
    private static let localFormatter: DateFormatter = {
        let value = DateFormatter()
        value.locale = Locale(identifier: "en_US_POSIX")
        value.timeZone = TimeZone(identifier: "Europe/Paris")!
        value.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        value.isLenient = false
        return value
    }()

    static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Europe/Paris")!
        return value
    }

    static func dayKey(_ date: Date, compact: Bool = false) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: compact ? "%04d%02d%02d" : "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func date(_ raw: String?, on day: Date) -> Date? {
        guard let raw else { return nil }
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count), let hours = Int(parts[0]), (0...71).contains(hours),
              let minutes = Int(parts[1]), (0...59).contains(minutes) else { return nil }
        let seconds = parts.count == 3 ? Int(parts[2]) : 0
        guard let seconds, (0...59).contains(seconds),
              let targetDay = calendar.date(byAdding: .day, value: hours / 24, to: calendar.startOfDay(for: day)) else { return nil }
        var components = calendar.dateComponents([.year, .month, .day], from: targetDay)
        components.hour = hours % 24
        components.minute = minutes
        components.second = seconds
        return calendar.date(from: components)
    }

    static func serviceTime(_ timestamp: Date, on day: Date) -> String? {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: day), to: calendar.startOfDay(for: timestamp)).day ?? -1
        guard (0...2).contains(days) else { return nil }
        let parts = calendar.dateComponents([.hour, .minute, .second], from: timestamp)
        return String(format: "%02d:%02d:%02d", days * 24 + (parts.hour ?? 0), parts.minute ?? 0, parts.second ?? 0)
    }

    static func parseLocalISO(_ raw: String) -> Date? {
        // URLSession direction tasks may parse concurrently. Reuse immutable
        // formatter configuration while protecting Foundation's shared instances.
        parsingLock.lock()
        defer { parsingLock.unlock() }
        if let date = fractionalISOFormatter.date(from: raw) { return date }
        if let date = isoFormatter.date(from: raw) { return date }
        return localFormatter.date(from: String(raw.prefix(19)))
    }
}

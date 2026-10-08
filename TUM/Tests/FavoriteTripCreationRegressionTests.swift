import Foundation

enum GTFSAppSource {
    static func resolve(networkId: String) async throws -> Bool {
        if networkId == "unknown-api" { throw URLError(.notConnectedToInternet) }
        return networkId == "published"
    }
    // EXTRACTED_GTFS_TIME_HELPERS
}
actor GTFSAppDataService {
    struct Manifest { let timezone = "Europe/Paris" }
    static let shared = GTFSAppDataService()
    var revision = 1
    var failure = false
    func configure(revision: Int = 1, failure: Bool = false) { self.revision = revision; self.failure = failure }
    func manifest(networkId: String) throws -> Manifest {
        if failure { throw URLError(.timedOut) }; return Manifest()
    }
    func directions(networkId: String, routeId: String) throws -> [RouteDirection] {
        [RouteDirection(directionId: 0, terminusNames: ["Publié"])]
    }
    func trips(networkId: String, routeId: String, directionId: Int?, date: Date) throws -> [AvailableTrip] {
        [AvailableTrip(tripId: "0007:raw/\(revision)", networkId: networkId, routeId: routeId,
            directionId: 0, firstDepartureTime: "25:10:00", tripHeadsign: "EADO", tripDisplayHeadsign: "Publié")]
    }
    func tripStopTimes(networkId: String, tripId: String) throws -> [StopTimeEntry] {
        [StopTimeEntry(stopId: "0007", arrivalTime: "25:10:00", departureTime: "25:10:00", stopSequence: 0, stops: nil),
         StopTimeEntry(stopId: "finish", arrivalTime: "25:30:00", departureTime: "25:30:00", stopSequence: 9, stops: nil)]
    }
}

struct BusRoute { let networkId: String; let routeId: String; let routeShortName: String? }
enum IDFMTransportSource { static func matches(_ id: String) -> Bool { id == "IDFM" } }
actor IDFMTransportService {
    static let shared = IDFMTransportService()
    func directionNames(routeId: String) async throws -> [Int: String] {
        if routeId == "IDFM:C02501" { return [2: "Les Vignes"] }
        if routeId == "IDFM:no-labels" { return [:] }
        return [1: "Terminus publié", 2: "Origine publiée"]
    }
}
struct RouteDirection: Decodable { let directionId: Int; let terminusNames: [String]; var displayName: String { terminusNames.joined(separator: " / ") } }
struct AvailableTrip: Decodable {
    let tripId: String; let networkId: String?; let routeId: String?; let directionId: Int?
    let firstDepartureTime: String?; let tripHeadsign: String?
    var tripDisplayHeadsign: String? = nil
    // EXTRACTED_DISPLAY_HEADSIGN
}
struct StopInfo: Decodable {
    let stopId: String?; let stopName: String?; let city: String?; let stopDesc: String?; let stopLat: Double?; let stopLon: Double?
}
struct StopTimeEntry: Decodable {
    let stopId: String?; let arrivalTime: String?; let departureTime: String?; let stopSequence: Int?; let stops: StopInfo?
    var displayName: String { stops?.stopName ?? stopId ?? "?" }
}
enum InstantSystemNetworkSource { static func source(forTumNetworkId: String) -> Int? { forTumNetworkId == "ametis" ? 80 : nil } }
enum IleviaTrafficSource { static func matches(tumNetworkId: String) -> Bool { tumNetworkId == "ilevia" } }
enum CitywaySDHLineResolver {
    struct Resolved { let lineId: Int; let baseURL: String }
    static func resolve(networkId: String, routeShortName: String, routeId: String) async -> Resolved? {
        Resolved(lineId: 44, baseURL: "https://fixture.invalid")
    }
}

actor SupabaseService {
    static let shared = SupabaseService()
    var calls: [String: Int] = [:]
    var queries: [[String: String]] = []
    var mappingJSON = "[]"
    var stopMapJSON = "[]"
    func reset(mapping: String = "[]", stops: String = "[]") { calls = [:]; queries = []; mappingJSON = mapping; stopMapJSON = stops }
    func count(_ key: String) -> Int { calls[key, default: 0] }
    func lastQueries() -> [[String: String]] { queries }
    private func decode<T: Decodable>(_ text: String) throws -> [T] {
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([T].self, from: Data(text.utf8))
    }
    func fetch<T: Decodable>(from table: String, query: [String: String] = [:], select: String = "*", order: String? = nil, limit: Int? = nil) async throws -> [T] {
        calls[table, default: 0] += 1; queries.append(query)
        switch table {
        case "agency": return try decode(query["network_id"] == "eq.city" ? "[{\"schedule_source\":\"cityway\"}]" : "[{\"schedule_source\":\"gtfs\"}]")
        case "cityway_vj_trip_map": return try decode(mappingJSON)
        case "cityway_stop_map": return try decode(stopMapJSON)
        case "stop_times": return try decode(Self.stopJSON)
        default: fatalError("Unexpected query: \(table)")
        }
    }
    func rpc<T: Decodable>(_ name: String, params: [String: Any], order: String? = nil) async throws -> [T] {
        calls[name, default: 0] += 1
        try await Task.sleep(nanoseconds: 10_000_000)
        switch name {
        case "get_route_directions": return try decode("[{\"direction_id\":0,\"terminus_names\":[\"Gare\"]},{\"direction_id\":1,\"terminus_names\":[\"Centre\"]}]")
        case "get_available_trips": return try decode(params["p_direction_id"] as? String == "0" ? "[{\"trip_id\":\"raw:a:7\",\"first_departure_time\":\"25:10:00\",\"trip_headsign\":\"Gare\"}]" : "[]")
        default: fatalError("Unexpected RPC: \(name)")
        }
    }
    static let stopJSON = "[{\"stop_id\":\"raw:start\",\"departure_time\":\"25:10:00\",\"stop_sequence\":1},{\"stop_id\":\"raw:end\",\"arrival_time\":\"25:30:00\",\"stop_sequence\":2}]"
}
actor BusScheduleService {
    static let shared = BusScheduleService()
    var loads = 0
    func supportsStorage(networkId: String) -> Bool { networkId == "storage" }
    func loadTripStopTimes(networkId: String, tripId: String, screen: String, recordDiagnostics: Bool = true) async throws -> [StopTimeEntry] {
        loads += 1
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([StopTimeEntry].self, from: Data(SupabaseService.stopJSON.utf8))
    }
}

final class OfflineCityway: URLProtocol {
    enum Mode { case valid, httpFailure, malformed, duplicateDirection, conflictingSequence, fullDay, largeDay, truncatedDay, excessiveDay, declaredFailure, retryFailure, oneWay, noService, retryNoContent, emptyBody }
    private static let lock = NSLock()
    private static var mode = Mode.valid
    private static var requests = 0
    private static var limits: [Int] = []
    static func configure(_ next: Mode, resetCount: Bool = true) {
        lock.lock(); defer { lock.unlock() }
        mode = next
        if resetCount { requests = 0; limits = [] }
    }
    static func requestCount() -> Int { lock.lock(); defer { lock.unlock() }; return requests }
    static func requestedLimits() -> [Int] { lock.lock(); defer { lock.unlock() }; return limits }
    private static func recordRequest(limit: Int) -> Mode {
        lock.lock(); defer { lock.unlock() }
        requests += 1
        limits.append(limit)
        return mode
    }
    static let schedule = """
    {"stopHours":[
      {"order":1,"stop":{"id":10,"name":"Gare"},"hours":[{"destination":{"vehicleJourneyId":88,"name":"Boucle"},"dateTime":"2026-09-26T01:10:00","realDateTime":"2026-09-26T08:00:00"}]},
      {"order":2,"stop":{"id":20,"name":"Centre"},"hours":[{"destination":{"vehicleJourneyId":99,"name":"Autre"},"dateTime":"2026-09-25T10:00:00"}]},
      {"order":3,"stop":{"id":10,"name":"Gare","isLast":true},"hours":[{"destination":{"vehicleJourneyId":88,"name":"Boucle"},"dateTime":"2026-09-26T01:30:00"}]}]}
    """
    static func daySchedule(count: Int, total: Int) -> String {
        let rows: [[String: Any]] = [0, 1].map { stop in
            let hours: [[String: Any]] = (0..<count).map { index in
                let seconds = 5 * 3600 + index * (total == 350 ? 180 : 30) + stop * 300
                let clock = String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
                return ["destination": ["vehicleJourneyId": 10000 + index, "name": "Terminus"],
                        "dateTime": "2026-09-25T" + clock]
            }
            return ["order": stop + 1, "stop": ["id": 10 + stop, "name": stop == 0 ? "Départ" : "Terminus"], "hours": hours]
        }
        return String(data: try! JSONSerialization.data(withJSONObject: ["stopHours": rows, "totalVehicleJourneys": total]), encoding: .utf8)!
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
        let limit = Int(items.first { $0.name == "nbItems" }!.value!)!
        let mode = Self.recordRequest(limit: limit)
        precondition(items.contains { $0.name == "realTime" && $0.value == "false" })
        let firstDirection = items.contains { $0.name == "direction" && $0.value == "1" }
        let json: String
        switch mode {
        case .valid, .httpFailure: json = firstDirection ? Self.schedule : "{\"stopHours\":[]}"
        case .malformed: json = "{\"error\":\"temporarily unavailable\"}"
        case .duplicateDirection: json = Self.schedule
        case .conflictingSequence: json = firstDirection ? Self.schedule.replacingOccurrences(of: "\"order\":3", with: "\"order\":1") : "{\"stopHours\":[]}"
        case .fullDay: json = firstDirection ? Self.daySchedule(count: min(limit, 350), total: 350) : "{\"stopHours\":[],\"totalVehicleJourneys\":0}"
        case .largeDay, .retryFailure, .retryNoContent: json = firstDirection ? Self.daySchedule(count: min(limit, 2001), total: 2001) : "{\"stopHours\":[],\"totalVehicleJourneys\":0}"
        case .truncatedDay: json = firstDirection ? Self.daySchedule(count: 200, total: 350) : "{\"stopHours\":[],\"totalVehicleJourneys\":0}"
        case .excessiveDay: json = "{\"stopHours\":[],\"totalVehicleJourneys\":10001}"
        case .declaredFailure: json = "{\"stopHours\":[],\"totalVehicleJourneys\":0,\"StatusCode\":503}"
        case .oneWay: json = firstDirection ? "" : Self.daySchedule(count: 11, total: 11)
        case .noService, .emptyBody: json = ""
        }
        let noContent = (mode == .oneWay && firstDirection) || mode == .noService || (mode == .retryNoContent && limit > 2000)
        let status = noContent ? 204 : (mode == .httpFailure || (mode == .retryFailure && limit > 2000) ? 503 : 200)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: noContent ? Data() : Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main struct FavoriteTripCreationTests {
    static func main() async throws {
        var checks = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
        let day = FavoriteTripCreationClock.parseLocalISO("2026-09-25T00:00:00")!
        let local = FavoriteTripCreationClock.parseLocalISO("2026-09-25T10:00:00")!
        check(FavoriteTripCreationClock.parseLocalISO("2026-09-25T08:00:00Z") == local
              && FavoriteTripCreationClock.parseLocalISO("2026-09-25T10:00:00+02:00") == local,
              "Reused date formatters preserve local Paris time and explicit ISO offsets")
        let fractional = FavoriteTripCreationClock.parseLocalISO("2026-09-25T08:00:00.125Z")!
        check(abs(fractional.timeIntervalSince(local) - 0.125) < 0.001,
              "Fractional ISO timestamps retain their precision")
        check(FavoriteTripCreationClock.parseLocalISO("not-a-date") == nil, "Malformed timestamps remain rejected")
        let concurrentDates = await withTaskGroup(of: Bool.self) { group in
            for index in 0..<48 {
                group.addTask {
                    let raw = index % 2 == 0 ? "2026-09-25T10:00:00" : "2026-09-25T08:00:00Z"
                    return FavoriteTripCreationClock.parseLocalISO(raw) == local
                }
            }
            var valid = true
            for await result in group { valid = valid && result }
            return valid
        }
        check(concurrentDates, "Concurrent direction parsers cannot mix date formatter state")
        let route = BusRoute(networkId: "network", routeId: "R", routeShortName: "1")
        let trip = AvailableTrip(tripId: "raw:a:7", networkId: "network", routeId: "R", directionId: 0, firstDepartureTime: "25:10:00", tripHeadsign: "Gare")
        let other = AvailableTrip(tripId: "raw:b:7", networkId: "network", routeId: "R", directionId: 0, firstDepartureTime: "26:10:00", tripHeadsign: "Gare")
        let departures = try FavoriteTripCreationService.gtfsDepartures([trip, other, trip], route: route, direction: 0, date: day)
        check(departures.map(\.tripId) == ["raw:a:7", "raw:b:7"], "Exact raw identities, deduplicated without suffix collisions")
        check(departures.first?.departureTime == "25:10:00", "Service hours are retained")
        check(FavoriteTripCreationClock.dayKey(departures[0].departureDate) == "2026-09-26", "25h belongs to following civil day")
        let collision = AvailableTrip(tripId: "raw:a:7", networkId: "network", routeId: "R", directionId: 0, firstDepartureTime: "26:10:00", tripHeadsign: "Gare")
        do { _ = try FavoriteTripCreationService.gtfsDepartures([trip, collision], route: route, direction: 0, date: day); fatalError("Ambiguous GTFS ID accepted") }
        catch FavoriteTripCreationError.ambiguousIdentifier { checks += 1 }
        check(try FavoriteTripCreationService.gtfsDepartures([trip], route: route, direction: 1, date: day).isEmpty, "Other direction excluded")
        check(FavoriteTripCreationClock.date("25:72:00", on: day) == nil && FavoriteTripCreationClock.date("72:00:00", on: day) == nil, "Invalid service time refused")
        let dst = FavoriteTripCreationClock.parseLocalISO("2026-03-28T00:00:00")!
        let overnight = FavoriteTripCreationClock.date("27:15:00", on: dst)!
        check(FavoriteTripCreationClock.serviceTime(overnight, on: dst) == "27:15:00", "DST uses civil days")
        check(FavoriteTripCreationClock.serviceTime(day.addingTimeInterval(-1), on: day) == nil, "No previous-day courses merged")
        let parsed = try FavoriteTripCreationService.citywayDepartures(data: Data(OfflineCityway.schedule.utf8), direction: 0, date: day)
        check(parsed.0.departures.count == 1, "A course with no complete segment is excluded")
        let cityTrip = parsed.0.departures[0]
        let loop = parsed.1[cityTrip.id]!
        check(loop.map(\.stopId) == ["10", "10"] && loop.map(\.stopSequence) == [1, 3], "Loop passages and served stops preserved")
        check(loop.map(\.departureTime) == ["25:10:00", "25:30:00"], "No realtime contamination")
        check(loop.last?.stopSequence == 3 && loop.last?.arrivalTime == "25:30:00", "Cityway isLast terminus retained, including a loop with repeated stop ID")
        let partial = """
        {"stopHours":[
          {"order":1,"stop":{"id":10,"name":"Départ"},"hours":[{"destination":{"vehicleJourneyId":88},"dateTime":"2026-09-25T10:00:00"}]},
          {"order":2,"stop":{"id":20,"name":"Dernier arrêt de cette course"},"hours":[{"destination":{"vehicleJourneyId":88},"dateTime":"2026-09-25T10:10:00"}]},
          {"order":3,"stop":{"id":30,"name":"Terminus de la ligne","isLast":true},"hours":[]}]}
        """
        let partialSchedule = try FavoriteTripCreationService.citywayDepartures(data: Data(partial.utf8), direction: 0, date: day)
        check(partialSchedule.1[partialSchedule.0.departures[0].id]?.map(\.stopId) == ["10", "20"], "No invented terminal passage when operator publishes no hours for the selected course")
        for code in ["NEGE", "123456"] {
            let coded = partial.replacingOccurrences(of: "\"vehicleJourneyId\":88", with: "\"vehicleJourneyId\":88,\"name\":\"\(code)\"")
            let human = try FavoriteTripCreationService.citywayDepartures(data: Data(coded.utf8), direction: 0, date: day,
                directionName: "Terminus de la ligne / Branche", humanTermini: true)
            check(human.0.departures[0].headsign == "Dernier arrêt de cette course",
                  "IDFM mission/numeric codes use the last served stop, not the unserved line terminus")
            check(human.0.name == "Terminus de la ligne / Branche", "The global direction retains official catalogue termini")
            let unchanged = try FavoriteTripCreationService.citywayDepartures(data: Data(coded.utf8), direction: 0, date: day)
            check(unchanged.0.departures[0].headsign == code, "Other networks retain published destination labels")
        }
        let unnamed = try FavoriteTripCreationService.citywayDepartures(data: Data("{\"stopHours\":[]}".utf8), direction: 1, date: day, humanTermini: true)
        check(unnamed.0.name == "Retour", "IDFM empty direction never displays an internal numeric identifier")
        let duplicatedPassages = """
        {"stopHours":[
          {"order":1,"stop":{"id":1,"name":"Porte"},"hours":[{"destination":{"vehicleJourneyId":88},"dateTime":"2026-09-25T09:30:00"}]},
          {"order":2,"stop":{"id":32149,"code":"IDFM:22133","name":"Simplon","latitude":48.89,"longitude":2.34},"hours":[{"destination":{"vehicleJourneyId":88},"dateTime":"2026-09-25T09:37:00"},{"destination":{"vehicleJourneyId":99},"dateTime":"2026-09-25T10:00:00"}]},
          {"order":3,"stop":{"id":32149,"code":"IDFM:22133","name":"Simplon","latitude":48.89,"longitude":2.34},"hours":[{"destination":{"vehicleJourneyId":88},"dateTime":"2026-09-25T09:38:00"},{"destination":{"vehicleJourneyId":99},"dateTime":"2026-09-25T10:01:00"}]},
          {"order":4,"stop":{"id":51605,"name":"Marcadet"},"hours":[{"destination":{"vehicleJourneyId":88},"dateTime":"2026-09-25T09:38:00"}]},
          {"order":5,"stop":{"id":51605,"name":"Marcadet"},"hours":[{"destination":{"vehicleJourneyId":88},"dateTime":"2026-09-25T09:39:00"}]},
          {"order":6,"stop":{"id":32149,"code":"IDFM:22133","name":"Simplon","latitude":48.89,"longitude":2.34},"hours":[{"destination":{"vehicleJourneyId":88},"dateTime":"2026-09-25T09:45:00"},{"destination":{"vehicleJourneyId":99},"dateTime":"2026-09-25T10:10:00"}]}]}
        """
        let mergedPassages = try FavoriteTripCreationService.citywayDepartures(data: Data(duplicatedPassages.utf8), direction: 0, date: day, humanTermini: true)
        let mergedDeparture = mergedPassages.0.departures.first { $0.tripId == "88" }!
        let mergedStops = mergedPassages.1[mergedDeparture.id]!
        check(mergedStops.map(\.stopSequence) == [1, 2, 4, 6] && mergedStops.map(\.stopId) == ["1", "32149", "51605", "32149"],
              "Adjacent IDFM arrival/departure rows become one passage with the first raw order while true loop returns survive")
        check(mergedStops[1].arrivalTime == "09:37:00" && mergedStops[1].departureTime == "09:38:00"
              && mergedStops[2].arrivalTime == "09:38:00" && mergedStops[2].departureTime == "09:39:00",
              "Favorites retain separate arrival and departure times for the normalized station passage")
        let skippingDeparture = mergedPassages.0.departures.first { $0.tripId == "99" }!
        check(mergedPassages.1[skippingDeparture.id]?.map(\.stopSequence) == [2, 6],
              "A course skipping an intermediate station does not merge its two nonadjacent visits to the same stop")
        let normalizedTrip = FavoriteTripPublishedCitywayTrip(departure: mergedDeparture, stopTimes: mergedStops)
        func dwellSegment(departure: String, arrival: String) -> FavoriteTripCitywaySavedSegment {
            .init(directionId: 0, departureStopIDs: [32149], arrivalStopIDs: [51605], departureName: "Simplon", arrivalName: "Marcadet", departureTime: departure, arrivalTime: arrival)
        }
        let resolvedDwell = try FavoriteTripCreationService.resolvePublishedCitywaySegment(in: [normalizedTrip], date: day, journeyIDs: [88], segment: dwellSegment(departure: "09:38:00", arrival: "09:38:00"))
        check(resolvedDwell?.boarding.stopSequence == 2 && resolvedDwell?.arrival.stopSequence == 4,
              "Exact favorite identity uses boarding departure and destination arrival after normalization")
        check(try FavoriteTripCreationService.resolvePublishedCitywaySegment(in: [normalizedTrip], date: day, journeyIDs: [88], segment: dwellSegment(departure: "09:37:00", arrival: "09:38:00")) == nil,
              "Old arrival-only boarding clocks do not silently broaden favorite identity")
        check(try FavoriteTripCreationService.resolvePublishedCitywaySegment(in: [normalizedTrip], date: day, journeyIDs: [88], segment: dwellSegment(departure: "09:38:00", arrival: "09:39:00")) == nil,
              "Destination departure is not accepted as the saved arrival")
        let unmergedOther = try FavoriteTripCreationService.citywayDepartures(data: Data(duplicatedPassages.utf8), direction: 0, date: day)
        check(unmergedOther.1[unmergedOther.0.departures.first { $0.tripId == "88" }!.id]?.count == 6,
              "Other networks retain their existing raw passage representation")
        let mapping = FavoriteTripCreationService.JourneyMapping(tripId: "canonical", routeId: "R", directionId: 1, vJourneyId: 88)
        check(try FavoriteTripCreationService.uniqueJourneyMapping([mapping], routeID: "R", departure: cityTrip)?.tripId == "canonical", "Unique exact mapping accepted")
        check(try FavoriteTripCreationService.uniqueJourneyMapping([mapping, mapping], routeID: "R", departure: cityTrip) == nil, "Ambiguous mapping keeps source identity")
        check(try FavoriteTripCreationService.uniqueJourneyMapping([mapping], routeID: "other", departure: cityTrip) == nil, "Wrong route cannot bind")

        await SupabaseService.shared.reset()
        let service = FavoriteTripCreationService()
        async let first = service.load(route: route, date: day)
        async let second = service.load(route: route, date: day)
        let schedules = try await (first, second)
        check(schedules.0.directions.count == 2 && schedules.1.directions.count == 2, "Concurrent callers both receive schedule")
        check(await SupabaseService.shared.count("get_available_trips") == 2, "Concurrent calls coalesce once per direction")
        _ = try await service.load(route: route, date: day.addingTimeInterval(3600))
        check(await SupabaseService.shared.count("get_route_directions") == 1, "Same service-day cache reused")
        let detail = try await service.loadStopTimes(for: schedules.0.directions[0].departures[0], route: route, date: day)
        check(detail.tripId == "raw:a:7" && detail.stopTimes.first?.stopId == "raw:start", "GTFS stop identities retained")
        check(detail.stopTimes.count == 2 && detail.stopTimes.last?.stopId == "raw:end"
              && detail.stopTimes.last?.departureTime == nil && detail.stopTimes.last?.arrivalTime == "25:30:00",
              "GTFS terminus with arrival time only remains available")
        _ = try await service.loadStopTimes(for: schedules.0.directions[0].departures[0], route: route, date: day)
        check(await SupabaseService.shared.count("stop_times") == 1, "Selected trip details cached")
        let queries = await SupabaseService.shared.lastQueries()
        check(queries.contains { $0["service_date"] == "eq.2026-09-25" && $0["route_id"] == "eq.R" && $0["trip_id"] == "eq.raw:a:7" }, "Mapping bound to service date and exact route/trip")
        let storageRoute = BusRoute(networkId: "storage", routeId: "R", routeShortName: nil)
        let storage = try await service.load(route: storageRoute, date: day)
        let storageDetails = try await service.loadStopTimes(for: storage.directions[0].departures[0], route: storageRoute, date: day)
        check(storageDetails.stopTimes.count == 2 && storageDetails.stopTimes.last?.stopId == "raw:end"
              && storageDetails.stopTimes.last?.departureTime == nil && storageDetails.stopTimes.last?.arrivalTime == "25:30:00",
              "Storage terminus with arrival time only remains available")
        check(await SupabaseService.shared.count("stop_times") == 1, "Storage has no SQL stop-time fallback")

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineCityway.self]
        let cityRoute = BusRoute(networkId: "city", routeId: "R", routeShortName: "1")
        func cityService() -> FavoriteTripCreationService { .init(session: URLSession(configuration: config)) }
        await SupabaseService.shared.reset()
        let idfmService = cityService()
        let idfmRoute = BusRoute(networkId: "IDFM", routeId: "IDFM:C01371", routeShortName: "1")
        let idfmSchedule = try await idfmService.load(route: idfmRoute, date: day)
        let idfmDetails = try await idfmService.loadStopTimes(for: idfmSchedule.directions[0].departures[0], route: idfmRoute, date: day)
        check(idfmSchedule.directions.map(\.name) == ["Terminus publié", "Origine publiée"]
              && idfmSchedule.directions.map(\.id) == [0, 1], "IDFM direction labels use the catalogue with unchanged zero-based identities")
        check(idfmDetails.tripId == "88" && idfmDetails.citywayVjourneyId == 88
              && idfmDetails.stopTimes.map(\.stopId) == ["10", "10"], "IDFM favorites keep raw Cityway journey and stop identities")
        check(await SupabaseService.shared.lastQueries().isEmpty, "IDFM creation does not query agency, GTFS or mapping tables")
        OfflineCityway.configure(.fullDay)
        let fullDayService = cityService()
        let fullDay = try await fullDayService.load(route: idfmRoute, date: day)
        check(fullDay.directions[0].departures.count == 350 && fullDay.directions[0].departures.last?.departureTime == "22:27:00",
              "IDFM creation includes afternoon and evening courses beyond the first 200")
        check(OfflineCityway.requestedLimits() == [2000, 2000], "IDFM starts with 2000 theoretical courses in both directions")
        let evening = try await fullDayService.publishedCitywayTrip(route: idfmRoute, date: day, journeyIDs: [10349])
        check(evening?.departure.departureTime == "22:27:00" && evening?.stopTimes.last?.arrivalTime == "22:32:00",
              "Published favorite reader resolves an evening course beyond the old 200 limit")
        check(OfflineCityway.requestCount() == 2, "Creation and published reader share the complete validated day")
        OfflineCityway.configure(.largeDay)
        let largeDay = try await cityService().load(route: idfmRoute, date: day)
        check(largeDay.directions[0].departures.count == 2001 && OfflineCityway.requestedLimits().sorted() == [2000, 2000, 2001],
              "Declared total above 2000 is refetched once with the full bounded limit")
        OfflineCityway.configure(.truncatedDay)
        let truncatedService = cityService()
        do {
            _ = try await truncatedService.publishedCitywayTrip(route: idfmRoute, date: day, journeyIDs: [10349])
            fatalError("Truncated IDFM data must not imply an absent evening trip")
        } catch FavoriteTripCreationError.invalidSchedule { checks += 1 }
        OfflineCityway.configure(.fullDay)
        let restoredEvening = try await truncatedService.publishedCitywayTrip(route: idfmRoute, date: day, journeyIDs: [10349])
        check(restoredEvening != nil && OfflineCityway.requestCount() == 2, "Incomplete IDFM days are never cached")
        OfflineCityway.configure(.excessiveDay)
        do {
            _ = try await cityService().load(route: idfmRoute, date: day)
            fatalError("Oversized schedule must not issue an unbounded retry")
        } catch FavoriteTripCreationError.invalidSchedule { checks += 1 }
        check(OfflineCityway.requestedLimits().allSatisfy { $0 == 2000 }, "Declared totals above 10000 fail without unbounded requests")
        OfflineCityway.configure(.declaredFailure)
        do {
            _ = try await cityService().load(route: idfmRoute, date: day)
            fatalError("API error wrapped in HTTP 200 must not become an empty IDFM day")
        } catch FavoriteTripCreationError.unavailable { checks += 1 }
        OfflineCityway.configure(.retryFailure)
        let retryService = cityService()
        do {
            _ = try await retryService.load(route: idfmRoute, date: day)
            fatalError("Failed full-day retry must not keep the first truncated page")
        } catch FavoriteTripCreationError.unavailable { checks += 1 }
        OfflineCityway.configure(.fullDay)
        check(try await retryService.load(route: idfmRoute, date: day).directions[0].departures.count == 350,
              "Failed retry does not cache its initially successful partial response")
        OfflineCityway.configure(.oneWay)
        let oneWayService = cityService()
        let oneWayRoute = BusRoute(networkId: "IDFM", routeId: "IDFM:C02501", routeShortName: "U")
        let oneWay = try await oneWayService.load(route: oneWayRoute, date: day)
        check(oneWay.directions.count == 1 && oneWay.directions[0].id == 1 && oneWay.directions[0].name == "Les Vignes"
              && oneWay.directions[0].departures.count == 11,
              "IDFM U selects its sole named direction with 11 courses instead of displaying the empty unnamed direction first")
        let oneWayTrip = try await oneWayService.publishedCitywayTrip(route: oneWayRoute, date: day, journeyIDs: [10010])
        check(oneWayTrip?.departure.directionId == 1 && OfflineCityway.requestCount() == 2,
              "One-way favorites preserve direction 2 as app direction 1 and share the complete cached day")
        OfflineCityway.configure(.noService)
        let noService = cityService()
        let dayOff = try await noService.load(route: oneWayRoute, date: day)
        check(dayOff.directions.count == 1 && dayOff.directions[0].id == 1 && dayOff.directions[0].name == "Les Vignes"
              && dayOff.directions[0].departures.isEmpty, "A named direction remains visible on an explicit HTTP 204 day off")
        check(try await noService.publishedCitywayTrip(route: oneWayRoute, date: day, journeyIDs: [10010]) == nil && OfflineCityway.requestCount() == 2,
              "A validated no-service day is cached as authoritative absence")
        OfflineCityway.configure(.fullDay)
        let unnamedCourses = try await cityService().load(route: oneWayRoute, date: day)
        check(unnamedCourses.directions.map(\.id) == [0, 1] && unnamedCourses.directions[0].departures.count == 350,
              "A direction with real courses is retained even if its label is missing from the catalogue")
        OfflineCityway.configure(.oneWay)
        let noLabels = try await cityService().load(route: .init(networkId: "IDFM", routeId: "IDFM:no-labels", routeShortName: "U"), date: day)
        check(noLabels.directions.map(\.id) == [0, 1] && noLabels.directions[1].departures.count == 11,
              "Unknown catalogue directions retain the existing two-direction fallback")
        OfflineCityway.configure(.retryNoContent)
        let retryEmptyService = cityService()
        do {
            _ = try await retryEmptyService.load(route: idfmRoute, date: day)
            fatalError("HTTP 204 retry must not erase the initial declared positive total")
        } catch FavoriteTripCreationError.unavailable { checks += 1 }
        OfflineCityway.configure(.oneWay)
        check(try await retryEmptyService.load(route: idfmRoute, date: day).directions[1].departures.count == 11 && OfflineCityway.requestCount() == 2,
              "A contradictory no-content retry is not cached and can recover")
        OfflineCityway.configure(.emptyBody)
        do {
            _ = try await cityService().load(route: idfmRoute, date: day)
            fatalError("HTTP 200 with an empty body is still an invalid schedule")
        } catch { checks += 1 }
        OfflineCityway.configure(.oneWay)
        do {
            _ = try await cityService().load(route: cityRoute, date: day)
            fatalError("HTTP 204 handling must not change existing non-IDFM networks")
        } catch { checks += 1 }
        OfflineCityway.configure(.valid)
        await SupabaseService.shared.reset()
        let rawCity = cityService()
        let rawSchedule = try await rawCity.load(route: cityRoute, date: day)
        let rawDetails = try await rawCity.loadStopTimes(for: rawSchedule.directions[0].departures[0], route: cityRoute, date: day)
        check(rawDetails.tripId == "88" && rawDetails.citywayVjourneyId == 88 && rawDetails.stopTimes.map(\.stopId) == ["10", "10"], "Missing map keeps exact operator identifiers together")
        check(await SupabaseService.shared.count("cityway_stop_map") == 0, "No unused stop-map request without GTFS binding")
        check(OfflineCityway.requestedLimits() == [200, 200], "Existing Cityway networks retain the 200-item request")
        await SupabaseService.shared.reset(mapping: "[{\"trip_id\":\"canonical\",\"route_id\":\"R\",\"direction_id\":1,\"v_journey_id\":88}]", stops: "[{\"stop_id\":\"canonical-stop\",\"cityway_stop_id\":10}]")
        let boundCity = cityService()
        let boundSchedule = try await boundCity.load(route: cityRoute, date: day)
        let bound = try await boundCity.loadStopTimes(for: boundSchedule.directions[0].departures[0], route: cityRoute, date: day)
        check(bound.tripId == "canonical" && bound.directionId == 1 && bound.stopTimes.map(\.stopId) == ["canonical-stop", "canonical-stop"], "Complete mapping uses GTFS trip and stops together")
        await SupabaseService.shared.reset(mapping: "[{\"trip_id\":\"canonical\",\"route_id\":\"R\",\"direction_id\":1,\"v_journey_id\":88}]", stops: "[{\"stop_id\":\"first\",\"cityway_stop_id\":10},{\"stop_id\":\"second\",\"cityway_stop_id\":10}]")
        let ambiguousCity = cityService()
        let ambiguousSchedule = try await ambiguousCity.load(route: cityRoute, date: day)
        let ambiguous = try await ambiguousCity.loadStopTimes(for: ambiguousSchedule.directions[0].departures[0], route: cityRoute, date: day)
        check(ambiguous.tripId == "88" && ambiguous.directionId == 0 && ambiguous.stopTimes.map(\.stopId) == ["10", "10"], "Ambiguous stop map never mixes raw stops and GTFS trip")

        // The tracking/calendar reader reuses the static line/day data, never a map
        // bundle that silently absorbs source errors as an empty schedule.
        OfflineCityway.configure(.valid)
        let publishedService = cityService()
        async let publishedFirst = publishedService.publishedCitywayTrip(route: cityRoute, date: day, journeyIDs: [88])
        async let publishedSecond = publishedService.publishedCitywayTrip(route: cityRoute, date: day, journeyIDs: [88])
        let published = try await (publishedFirst, publishedSecond)
        check(published.0?.departure.citywayVjourneyId == 88 && published.1?.stopTimes.count == 2, "Concurrent exact Cityway identity resolves for both readers")
        check(OfflineCityway.requestCount() == 2, "Published course reader coalesces two direction requests per line/day")
        check(published.0?.stopTimes.map(\.stopSequence) == [1, 3] && published.0?.stopTimes.last?.arrivalTime == "25:30:00", "Published reader retains raw passage sequences and overnight hours for tracking")
        let authoritativeMissing = try await publishedService.publishedCitywayTrip(route: cityRoute, date: day, journeyIDs: [999, 88])
        check(authoritativeMissing == nil, "Missing dated identity never falls back to an old stored journey")
        _ = try await publishedService.publishedCitywayTrip(route: cityRoute, date: day.addingTimeInterval(3600), journeyIDs: [88])
        check(OfflineCityway.requestCount() == 2, "Published source cache is shared across times on the same service day")
        _ = try await publishedService.load(route: cityRoute, date: day)
        check(OfflineCityway.requestCount() == 2, "Favorite creation reuses the same cached Cityway schedule")
        let savedSegment = FavoriteTripCitywaySavedSegment(directionId: 0,
            departureStopIDs: [10], arrivalStopIDs: [10], departureName: "Gare", arrivalName: "Gare",
            departureTime: "25:10:00", arrivalTime: "25:30:00")
        async let validatedFirst = publishedService.resolvePublishedCitywayTrip(
            route: cityRoute, date: day, journeyIDs: [999, 88], segment: savedSegment)
        async let validatedSecond = publishedService.resolvePublishedCitywayTrip(
            route: cityRoute, date: day, journeyIDs: [999], segment: savedSegment)
        let validated = try await (validatedFirst, validatedSecond)
        check(validated.0?.trip.departure.citywayVjourneyId == 88 && validated.1?.trip.departure.citywayVjourneyId == 88,
              "Both stale mapping fallback and unique segment lookup reuse the published exact journey")
        check(validated.0?.boarding.stopSequence == 1 && validated.0?.arrival.stopSequence == 3,
              "Validated loop segment retains both exact occurrences with hours after midnight")
        check(OfflineCityway.requestCount() == 2, "Per-favorite segment validation does not add line API requests")
        OfflineCityway.configure(.valid)
        let sharedValidation = cityService()
        async let coldFirst = sharedValidation.resolvePublishedCitywayTrip(
            route: cityRoute, date: day, journeyIDs: [999, 88], segment: savedSegment)
        async let coldSecond = sharedValidation.resolvePublishedCitywayTrip(
            route: cityRoute, date: day, journeyIDs: [88], segment: savedSegment)
        _ = try await (coldFirst, coldSecond)
        check(OfflineCityway.requestCount() == 2, "Concurrent favorite resolution coalesces into one request per direction")
        let nextDay = FavoriteTripCreationClock.calendar.date(byAdding: .day, value: 1, to: day)!
        _ = try await publishedService.publishedCitywayTrip(route: cityRoute, date: nextDay, journeyIDs: [88])
        check(OfflineCityway.requestCount() == 4, "A different service day performs its own source read")

        OfflineCityway.configure(.httpFailure)
        let failedService = cityService()
        do {
            _ = try await failedService.publishedCitywayTrip(route: cityRoute, date: day, journeyIDs: [88])
            fatalError("HTTP failure must not become an absent trip")
        } catch FavoriteTripCreationError.unavailable { checks += 1 }
        OfflineCityway.configure(.valid)
        let recovered = try await failedService.publishedCitywayTrip(route: cityRoute, date: day, journeyIDs: [88])
        check(recovered != nil && OfflineCityway.requestCount() == 2, "Source failure is not cached as an empty day")

        OfflineCityway.configure(.malformed)
        do {
            _ = try await cityService().publishedCitywayTrip(route: cityRoute, date: day, journeyIDs: [88])
            fatalError("Malformed response must not become an absent trip")
        } catch FavoriteTripCreationError.invalidSchedule { checks += 1 }
        OfflineCityway.configure(.duplicateDirection)
        do {
            _ = try await cityService().publishedCitywayTrip(route: cityRoute, date: day, journeyIDs: [88])
            fatalError("Cross-direction duplicate identity must not choose a trip")
        } catch FavoriteTripCreationError.ambiguousIdentifier { checks += 1 }
        OfflineCityway.configure(.conflictingSequence)
        do {
            _ = try await cityService().publishedCitywayTrip(route: cityRoute, date: day, journeyIDs: [88])
            fatalError("Conflicting passage sequence must not choose a stop")
        } catch FavoriteTripCreationError.ambiguousIdentifier { checks += 1 }
        // A published network never borrows SQL/Cityway schedules or identity.
        await SupabaseService.shared.reset()
        let publishedRoute = BusRoute(networkId: "published", routeId: "route:01", routeShortName: "C1")
        let apiService = FavoriteTripCreationService()
        let apiSchedule = try await apiService.load(route: publishedRoute, date: day)
        check(apiSchedule.directions[0].departures[0].headsign == "Publié", "Published favorites must display destination, not the underlying mission code")
        let departure = apiSchedule.directions[0].departures[0]
        check(departure.tripId == "0007:raw/1" && departure.departureTime == "25:10:00",
              "Published schedule keeps exact producer identity and service clock")
        let apiDetails = try await apiService.loadStopTimes(for: departure, route: publishedRoute, date: day)
        check(apiDetails.tripId == departure.tripId && apiDetails.citywayVjourneyId == nil
            && apiDetails.stopTimes[0].stopSequence == 0 && apiDetails.stopTimes[0].stopId == "0007",
              "Published selection never remaps numeric stops or a trip to Cityway")
        check(await SupabaseService.shared.calls.isEmpty, "Published creation has no legacy catalogue, timetable or mapping reads")
        await GTFSAppDataService.shared.configure(revision: 2)
        do {
            _ = try await apiService.loadStopTimes(for: departure, route: publishedRoute, date: day)
            fatalError("A trip removed in the next publication must not borrow a new trip with matching times")
        } catch FavoriteTripCreationError.selectionExpired { checks += 1 }
        let updated = try await apiService.load(route: publishedRoute, date: day)
        check(updated.directions[0].departures[0].tripId == "0007:raw/2", "Publication bypasses secondary five-minute schedule caches")
        await GTFSAppDataService.shared.configure(failure: true)
        do { _ = try await apiService.load(route: publishedRoute, date: day); fatalError("API failure must not become old SQL") }
        catch let error as URLError { check(error.code == .timedOut, "Published API failure remains explicit") }
        do {
            _ = try await apiService.load(route: BusRoute(networkId: "unknown-api", routeId: "r", routeShortName: nil), date: day)
            fatalError("An unresolved registry must not choose SQL")
        } catch let error as URLError { check(error.code == .notConnectedToInternet, "Registry uncertainty remains explicit") }
        check(await SupabaseService.shared.calls.isEmpty, "Failures and changed IDs do not fall back to SQL")

        let repeated = [
            StopTimeEntry(stopId: "0007", arrivalTime: "01:10:00", departureTime: "01:10:00", stopSequence: 0, stops: nil),
            StopTimeEntry(stopId: "0007", arrivalTime: "25:10:00", departureTime: "25:10:00", stopSequence: 4, stops: nil),
            StopTimeEntry(stopId: "finish", arrivalTime: "25:30:00", departureTime: "25:30:00", stopSequence: 9, stops: nil)]
        let segment = PublishedGTFSFavoriteStopResolver.segment(in: repeated, departureId: "0007", arrivalId: "finish",
            departureClock: "25:10:00", arrivalClock: "25:30:00")
        check(segment?.boarding.stopSequence == 4, "Repeated stop uses full GTFS time; 01h is not 25h")
        check(PublishedGTFSFavoriteStopResolver.segment(in: repeated, departureId: "7", arrivalId: "finish",
            departureClock: "25:10:00", arrivalClock: "25:30:00") == nil, "Numeric-looking stop ID is never normalized")
        check(PublishedGTFSFavoriteStopResolver.segment(in: repeated, departureId: "0007", arrivalId: "finish",
            departureClock: nil, arrivalClock: "25:30:00") == nil, "Ambiguous repeated stop requires a fresh selection")
        check(PublishedGTFSFavoriteStopResolver.segment(in: repeated, departureId: "finish", arrivalId: "0007",
            departureClock: "25:30:00", arrivalClock: "25:10:00") == nil, "An arrival before boarding is not a valid segment")
        print("Favorite trip creation: \(checks) regression checks passed")
    }
}

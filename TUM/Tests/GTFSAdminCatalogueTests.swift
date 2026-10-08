// Production models and AdminTripsAPI are extracted by the adjacent runner.
// No real request, write, user preference, or widget action is performed.
import Foundation

// EXTRACTED_PRODUCTION

enum GTFSAppSource {
    static var enabled = true
    static func isEnabled(networkId: String) -> Bool { enabled && ["STAR", "NEW"].contains(networkId) }
    static func resolve(networkId: String) async throws -> Bool { isEnabled(networkId: networkId) }
    static func includingNetworks(in rows: [BusNetwork]) async throws -> [BusNetwork] { rows }
}
enum Config { static var gtfsServiceURL: String? { GTFSAppSource.enabled ? "https://gtfs.invalid" : nil } }
struct PublishedNetwork { let networkId: String }
struct PublishedRegistry { let networks: [PublishedNetwork] }
actor GTFSNetworkRegistry {
    static let shared = GTFSNetworkRegistry()
    func refresh() -> PublishedRegistry { .init(networks: [.init(networkId: "STAR")]) }
}
enum GTFSAppDataError: Error { case inconsistentData, connectionFailed }
struct BusNetwork: Decodable { let networkId: String }
struct BusRoute {
    let routeId: String
    let routeShortName: String?
    let routeLongName: String?
    var routeColor: String? = "112233"
    var routeTextColor: String? = "FFFFFF"
}
struct GTFSPrototypeTrip { let tripId: String; let routeId: String }

actor GTFSAppDataService {
    static let shared = GTFSAppDataService()
    struct Call {
        let method: String
        let network: String
        var id: String? = nil
        var direction: Int? = nil
        var date: Date? = nil
    }
    private(set) var calls: [Call] = []
    private var failure = false
    private var missing = false
    func reset(failure: Bool = false, missing: Bool = false) {
        calls = []; self.failure = failure; self.missing = missing
    }
    private func record(_ call: Call) throws {
        calls.append(call)
        if failure { throw GTFSAppDataError.connectionFailed }
    }
    func routes(networkId: String) throws -> [BusRoute] {
        try record(.init(method: "routes", network: networkId))
        return [.init(routeId: "agency:10", routeShortName: "10", routeLongName: "Ten"),
                .init(routeId: "agency:2", routeShortName: "2", routeLongName: "Two")]
    }
    func directions(networkId: String, routeId: String) throws -> [RouteDirection] {
        try record(.init(method: "directions", network: networkId, id: routeId))
        return [.init(directionId: 1, terminusNames: ["Terminus brut"])]
    }
    func trips(networkId: String, routeId: String, directionId: Int?, date: Date) throws -> [AvailableTrip] {
        try record(.init(method: "trips", network: networkId, id: routeId, direction: directionId, date: date))
        return [
            .init(tripId: "0001", networkId: networkId, routeId: routeId, directionId: directionId,
                  firstDepartureTime: "25:30:00", lastArrivalTime: "26:30:00", tripHeadsign: "Nuit"),
            .init(tripId: "agency:1", networkId: networkId, routeId: routeId, directionId: directionId,
                  firstDepartureTime: "23:30:00", lastArrivalTime: "24:30:00", tripHeadsign: "Soir"),
        ]
    }
    func tripStopTimes(networkId: String, tripId: String) throws -> [StopTimeEntry] {
        try record(.init(method: "stops", network: networkId, id: tripId))
        return [.init(stopId: "stop:0001", arrivalTime: "25:30:00", departureTime: "25:30:00", stopSequence: 0,
                      stops: .init(stopId: "stop:0001", stopName: "Gare", city: nil, stopDesc: nil, stopLat: nil, stopLon: nil))]
    }
    func lookupTrip(networkId: String, tripId: String) throws -> GTFSPrototypeTrip? {
        try record(.init(method: "lookup", network: networkId, id: tripId))
        return missing ? nil : .init(tripId: tripId, routeId: "agency:2")
    }
}

actor SupabaseService {
    static let shared = SupabaseService()
    struct Call { let name: String; let query: [String: String] }
    private(set) var calls: [Call] = []
    private var json = "[]"
    func reset(json: String = "[]") { calls = []; self.json = json }
    private func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: Data(json.utf8))
    }
    func fetch<T: Decodable>(from table: String, query: [String: String] = [:], select: String,
                             order: String? = nil, limit: Int? = nil) throws -> [T] {
        calls.append(.init(name: table, query: query)); return try decode([T].self)
    }
    func rpc<T: Decodable>(_ name: String, params: [String: String]) throws -> [T] {
        calls.append(.init(name: name, query: params)); return try decode([T].self)
    }
    func delete(from table: String, query: [String: String]) throws {
        preconditionFailure("Unexpected deletion in catalogue fixtures")
    }
}
actor TripAdminAPI {
    struct Write: Equatable { let network: String; let trip: String; let date: String; let reason: String }
    static var writes: [Write] = []
    static func markTripCancelled(networkId: String, tripId: String, date: String, reason: String) async throws {
        writes.append(.init(network: networkId, trip: tripId, date: date, reason: reason))
    }
}
final class WidgetCenter {
    static let shared = WidgetCenter()
    func reloadAllTimelines() { preconditionFailure("Unexpected widget refresh in catalogue fixtures") }
}
extension DateFormatter {
    static let shortDate: DateFormatter = {
        let result = DateFormatter(); result.dateFormat = "yyyy-MM-dd"; return result
    }()
}
private var checks = 0
private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1; precondition(condition(), message)
}

@main struct GTFSAdminCatalogueTests {
    static func reset(failure: Bool = false, missing: Bool = false, sql: String = "[]") async {
        GTFSAppSource.enabled = true
        await GTFSAppDataService.shared.reset(failure: failure, missing: missing)
        await SupabaseService.shared.reset(json: sql)
    }
    static func main() async throws {
        let api = GTFSAppDataService.shared, sql = SupabaseService.shared
        let date = DateFormatter.shortDate.date(from: "2026-10-03")!
        await reset()
        let routes = try await AdminTripsAPI.loadRoutes(networkId: "STAR")
        require(routes.map(\.routeId) == ["agency:2", "agency:10"], "API route IDs are retained with natural label order")
        let directions = try await AdminTripsAPI.loadDirections(networkId: "STAR", routeId: "agency:2")
        require(directions.first?.directionId == 1 && directions.first?.displayName == "Terminus brut", "API direction is retained")
        let trips = try await AdminTripsAPI.loadAvailableTrips(networkId: "STAR", routeId: "agency:2", directionId: 1, date: date)
        require(trips.map(\.tripId) == ["agency:1", "0001"], "Raw IDs and chronology beyond 24h are retained")
        require(trips.last?.firstDepartureTime == "25:30:00", "Admin does not wrap GTFS service time")
        let stops = try await AdminTripsAPI.loadStopsForTrip(networkId: "STAR", tripId: "0001")
        require(stops.first?.stopId == "stop:0001" && stops.first?.tripId == "0001", "Admin stop identity remains exact")
        require(stops.first?.stopSequence == 0 && stops.first?.stopName == "Gare", "Sequence zero and stop name are retained")
        let calls = await api.calls
        require(calls.map(\.method) == ["routes", "directions", "trips", "stops"], "Each catalogue uses the API")
        require(calls[2].network == "STAR" && calls[2].id == "agency:2" && calls[2].direction == 1 && calls[2].date == date,
                "Dated trip lookup receives the exact network, route, direction and service day")
        let untouchedSQL = await sql.calls
        require(untouchedSQL.isEmpty, "STAR catalogue never falls back to SQL")

        await reset()
        _ = try await AdminTripsAPI.loadRoutes(networkId: "NEW")
        let newCalls = await api.calls, newSQL = await sql.calls
        require(newCalls.first?.network == "NEW" && newSQL.isEmpty, "A newly activated network uses the same catalogue without STAR hardcoding")

        for action in 0..<5 {
            await reset(failure: true)
            do {
                switch action {
                case 0: _ = try await AdminTripsAPI.loadRoutes(networkId: "STAR")
                case 1: _ = try await AdminTripsAPI.loadDirections(networkId: "STAR", routeId: "agency:2")
                case 2: _ = try await AdminTripsAPI.loadAvailableTrips(networkId: "STAR", routeId: "agency:2", directionId: 1, date: date)
                case 3: _ = try await AdminTripsAPI.loadStopsForTrip(networkId: "STAR", tripId: "0001")
                default: _ = try await AdminTripsAPI.searchTrips(byTripId: "0001")
                }
                preconditionFailure("An API failure was swallowed")
            } catch GTFSAppDataError.connectionFailed {}
            let calls = await sql.calls
            require(calls.isEmpty, "API errors do not activate legacy STAR reads")
        }

        let globalRows = #"[{"trip_id":"0001","network_id":"OTHER","route_id":"other:route"},{"trip_id":"0001","network_id":"STAR","route_id":"stale:route"}]"#
        await reset(sql: globalRows)
        let found = try await AdminTripsAPI.searchTrips(byTripId: " 0001 ")
        require(found.map(\.networkId) == ["STAR", "OTHER"], "Global search includes other networks without duplicate stale STAR")
        require(found[0].tripId == "0001" && found[0].routeId == "agency:2" && found[0].routes?.routeShortName == "2",
                "Exact API lookup resolves the route without enumerating courses")
        let searchCalls = await api.calls, otherQueries = await sql.calls
        require(searchCalls.map(\.method) == ["lookup", "routes"] && searchCalls[0].id == "0001", "No fuzzy scan is performed")
        require(otherQueries[0].query == ["trip_id": "eq.0001"], "Global query uses the central legacy exclusion guard")

        await reset(missing: true, sql: globalRows)
        let absent = try await AdminTripsAPI.searchTrips(byTripId: "0001")
        require(absent.count == 1 && absent[0].networkId == "OTHER", "An absent API trip cannot reappear from old SQL STAR")
        let absentCalls = await api.calls
        require(absentCalls.map(\.method) == ["lookup"], "Missing trip avoids loading the route catalogue")

        await reset(sql: #"[{"route_id":"legacy","route_short_name":"L"}]"#)
        _ = try await AdminTripsAPI.loadRoutes(networkId: "OTHER")
        let legacyQueries = await sql.calls, legacyAPI = await api.calls
        require(legacyQueries[0].query == ["network_id": "eq.OTHER"] && legacyAPI.isEmpty, "Other networks retain their provider")
        await reset(sql: globalRows)
        GTFSAppSource.enabled = false
        let disabled = try await AdminTripsAPI.searchTrips(byTripId: "0001")
        let disabledQueries = await sql.calls, disabledAPI = await api.calls
        require(disabled.count == 2 && disabledQueries[0].query == ["trip_id": "eq.0001"] && disabledAPI.isEmpty,
                "Disabling the prototype preserves the legacy global search")

        await reset()
        try await AdminTripsAPI.markTripsCancelled(networkId: "STAR", tripIds: ["0001", "agency:1"], date: date, reason: "Test")
        require(TripAdminAPI.writes == [
            .init(network: "STAR", trip: "0001", date: "2026-10-03", reason: "Test"),
            .init(network: "STAR", trip: "agency:1", date: "2026-10-03", reason: "Test"),
        ], "Cancellation writer retains raw IDs and the selected service day despite departures beyond 24h")
        print("GTFS admin catalogue tests passed: \(checks) checks")
    }
}

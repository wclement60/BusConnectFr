import Foundation

// The runner inserts the production navigation phase, loader and complete
// CitywayDirectionTermini implementation. Only their external dependencies are
// replaced with fixtures, including a SQL stub that rejects every IDFM request.
struct BusRoute {
    let networkId: String
    let routeId: String
    let routeShortName: String?
}

struct RouteDirection: Decodable, Equatable {
    let directionId: Int
    let terminusNames: [String]
    var displayName: String { terminusNames.joined(separator: " / ") }
}

struct CitywayLineScheduleBundle {
    let lineId: Int
    let baseURL: String
    let lineNumber: String?
    let schedules: [Int: Schedule]
    let geometries: [Int: String]
    let directionNames: [Int: String]
    struct Schedule {
        let directionName: String
        let stops: [Stop]
        let trips: [Trip]
    }
    struct Stop { let id: Int; let name: String; let isLast: Bool }
    struct Trip { let destination: String }
}

enum IDFMTransportSource { static func matches(_ id: String) -> Bool { id == "IDFM" } }
enum InstantSystemNetworkSource { static func source(forTumNetworkId: String) -> Int? { nil } }
enum IleviaTrafficSource { static func matches(tumNetworkId: String) -> Bool { false } }
enum CitywaySDHLineResolver {
    static func matchesCitywayNetworkType(_ type: String?) -> Bool { type == "CITYWAY" }
}
enum CitywayDirectionNamesMemory {
    static func peek(networkId: String, routeId: String) -> [Int: String]? { nil }
}

@MainActor final class LineScheduleRoutingCache {
    static let shared = LineScheduleRoutingCache()
    func usesCitywayMap(networkId: String, networkType: String?) async -> Bool {
        preconditionFailure("IDFM metadata must not depend on a database-backed routing lookup")
    }
}

@MainActor final class CitywayLineScheduleService {
    static let shared = CitywayLineScheduleService()
    var names: [Int: String] = [:]
    func directionNames(networkId: String, routeShortName: String, routeId: String) async -> [Int: String] {
        precondition(networkId == "IDFM" && routeId == "IDFM:C01371")
        return names
    }
}

@MainActor final class IDFMTransportService {
    static let shared = IDFMTransportService()
    var names: [Int: String] = [:]
    var error: Error?
    var ignoresCancellation = false
    var queries: [String] = []

    func reset() {
        names = [:]
        error = nil
        ignoresCancellation = false
        queries = []
    }

    func directionNames(routeId: String) async throws -> [Int: String] {
        queries.append(routeId)
        if ignoresCancellation {
            // A provider cache can return even after its caller has cancelled.
            // The production navigation guard must still reject that result.
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        if let error { throw error }
        return names
    }
}

@MainActor final class SupabaseService {
    static let shared = SupabaseService()
    var requests = 0
    var rows = [RouteDirection(directionId: 0, terminusNames: ["Gare hors IDFM"])]

    func rpc<T: Decodable>(_ name: String, params: [String: String]) async throws -> [T] {
        precondition(params["network_id_param"] != "IDFM", "IDFM must never query SQL directions")
        precondition(name == "get_route_directions")
        requests += 1
        return rows as! [T]
    }
}

// EXTRACTED_DIRECTION_NAMING

@MainActor private final class Subject {
    let route: BusRoute
    // EXTRACTED_PHASE
    var phase: Phase = .loading

    init(networkId: String = "IDFM") {
        route = BusRoute(networkId: networkId, routeId: "IDFM:C01371", routeShortName: "1")
    }

    // EXTRACTED_LOAD
}

@main private enum IDFMDirectRouteRegressionTests {
    @MainActor static func main() async {
        let provider = IDFMTransportService.shared
        provider.reset()
        provider.names = [2: "La Défense (Grande Arche)", 1: "Château de Vincennes"]
        let subject = Subject()
        await subject.loadDirections()
        guard case .pickDirection(let directions) = subject.phase else { preconditionFailure("Two directions need a picker") }
        precondition(directions == [
            RouteDirection(directionId: 0, terminusNames: ["Château de Vincennes"]),
            RouteDirection(directionId: 1, terminusNames: ["La Défense (Grande Arche)"]),
        ], "Real destinations must map Cityway 1/2 to app 0/1 in deterministic order")
        precondition(provider.queries == ["IDFM:C01371"], "Resolve by complete line Code, never the printed number")
        precondition(SupabaseService.shared.requests == 0)

        provider.names = [2: "La Défense (Grande Arche)"]
        await subject.loadDirections()
        guard case .timetable(let only) = subject.phase else { preconditionFailure("One direction opens its timetable") }
        precondition(only.directionId == 1 && only.displayName == "La Défense (Grande Arche)")

        provider.error = URLError(.notConnectedToInternet)
        await subject.loadDirections()
        guard case .error(let message) = subject.phase else { preconditionFailure("API errors must reach the retry UI") }
        precondition(!message.isEmpty && SupabaseService.shared.requests == 0)
        provider.error = nil
        await subject.loadDirections()
        guard case .timetable = subject.phase else { preconditionFailure("Retry must recover after a transport error") }

        provider.error = CancellationError()
        await subject.loadDirections()
        guard case .loading = subject.phase else { preconditionFailure("Cancellation must not show an error or navigate") }
        provider.error = URLError(.cancelled)
        await subject.loadDirections()
        guard case .loading = subject.phase else { preconditionFailure("URLSession cancellation must not show a retry error") }

        provider.error = nil
        provider.ignoresCancellation = true
        let cancelled = Task { await subject.loadDirections() }
        cancelled.cancel()
        await cancelled.value
        guard case .loading = subject.phase else { preconditionFailure("Late API results must not navigate after cancellation") }
        provider.ignoresCancellation = false

        provider.names = [:]
        await subject.loadDirections()
        guard case .pickDirection(let fallback) = subject.phase else { preconditionFailure("Missing destinations retain usable direction choices") }
        precondition(fallback.map(\.directionId) == [0, 1] && fallback.map(\.displayName) == ["Aller", "Retour"])

        precondition(CitywayDirectionTermini.hidesGtfsTermini(
            networkId: "IDFM", networkType: nil, isCitywayNetwork: nil
        ), "IDFM must hide GTFS names before API metadata resolves")
        precondition(CitywayDirectionTermini.hidesGtfsTermini(
            networkId: "IDFM", networkType: "GTFS", isCitywayNetwork: false
        ), "Local IDFM registration takes precedence over stale source metadata")
        CitywayLineScheduleService.shared.names = [1: "Château de Vincennes", 2: "La Défense (Grande Arche)"]
        let refreshed = await CitywayDirectionTermini.resolved(
            gtfs: [], route: subject.route, networkType: nil, isCitywayNetwork: false
        )
        precondition(refreshed == directions, "Refreshing labels must preserve names and 0/1 direction identity")
        precondition(SupabaseService.shared.requests == 0)

        let existingNetwork = Subject(networkId: "OTHER")
        await existingNetwork.loadDirections()
        guard case .timetable(let legacy) = existingNetwork.phase else { preconditionFailure("Existing networks keep their routing") }
        precondition(legacy.displayName == "Gare hors IDFM" && SupabaseService.shared.requests == 1)
        print("PASS IDFM direct search: API-only names, 0/1 mapping, single direction, retry, cancellation and source isolation")
    }
}

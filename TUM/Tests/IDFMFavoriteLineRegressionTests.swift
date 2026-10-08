import Foundation

struct FavoriteLine { let networkId: String; let lineId: String }
struct BusRoute: Decodable, Equatable {
    let networkId: String
    let routeId: String
    let routeType: Int
    let routeDesc: String
}
struct RouteDirection: Decodable { let directionId: Int; let terminusNames: [String] }
enum IDFMTransportSource { static func matches(_ id: String) -> Bool { id == "IDFM" } }
@MainActor final class IDFMTransportService {
    static let shared = IDFMTransportService()
    var selected = BusRoute(networkId: "IDFM", routeId: "IDFM:C01371", routeType: 1, routeDesc: "Métro")
    var queries: [String] = []
    var fail = false
    var missing = false
    func route(id: String) async throws -> BusRoute? {
        queries.append(id)
        if fail { throw URLError(.notConnectedToInternet) }
        return missing ? nil : selected
    }
}
@MainActor enum CitywayDirectionTermini {
    static var requests: [BusRoute] = []
    static func resolved(gtfs: [RouteDirection], route: BusRoute, networkType: String?, isCitywayNetwork: Bool?) async -> [RouteDirection] {
        precondition(gtfs.isEmpty && networkType == "CITYWAY" && isCitywayNetwork == true)
        requests.append(route)
        return [RouteDirection(directionId: 0, terminusNames: ["Château de Vincennes"])]
    }
}
@MainActor final class BusScheduleService {
    static let shared = BusScheduleService()
    func supportsStorage(networkId: String) async -> Bool { fatalError("IDFM must not query GTFS storage") }
    func loadRoute(networkId: String, routeId: String) async -> BusRoute? { fatalError("IDFM must not load a GTFS route") }
}
@MainActor final class SupabaseService {
    static let shared = SupabaseService()
    func fetch<T: Decodable>(from: String, query: [String: String], limit: Int) async throws -> [T] {
        fatalError("IDFM favorite line must not query SQL routes")
    }
    func rpc<T: Decodable>(_ name: String, params: [String: String]) async throws -> [T] {
        fatalError("IDFM favorite line must not query SQL directions")
    }
}
@MainActor final class Subject {
    let favoriteLine = FavoriteLine(networkId: "IDFM", lineId: "IDFM:C01371")
    var route: BusRoute?
    var directions: [RouteDirection] = []
    var isLoading = false
    var error: String?
    // EXTRACTED_LOAD
}

@main struct Tests {
    @MainActor static func main() async {
        let subject = Subject()
        await subject.load()
        precondition(subject.route == IDFMTransportService.shared.selected, "Favorite line retains full API metadata, including metro route type")
        precondition(IDFMTransportService.shared.queries == ["IDFM:C01371"], "Favorite line resolves by exact stored Code")
        precondition(subject.directions.first?.terminusNames == ["Château de Vincennes"], "Favorite line uses Cityway destination names")
        precondition(!subject.isLoading && subject.error == nil)
        IDFMTransportService.shared.missing = true
        await subject.load()
        precondition(subject.route == nil && subject.error == nil && !subject.isLoading, "Missing API line becomes the existing unavailable state")
        IDFMTransportService.shared.fail = true
        await subject.load()
        precondition(subject.error != nil && !subject.isLoading, "API transport errors remain retryable without SQL fallback")
        print("IDFM favorite line: 6 checks passed")
    }
}

import Foundation

enum GTFSAppSource {
    static var publishedNetworks: Set<String> = []
    static func resolve(networkId: String) async throws -> Bool { publishedNetworks.contains(networkId) }
    // EXTRACTED_STOP_CITY
}
struct GTFSMetadataStop {
    let stopId: String
    let stopName: String?
    var stopDesc: String? = nil
    var stopCity: String? = nil
}
actor GTFSAppDataService {
    static let shared = GTFSAppDataService()
    var catalogue: [String: [GTFSMetadataStop]] = [:]
    var calls: [String] = []
    func routes(networkId: String) throws -> [BusRoute] { [] }
    func stops(networkId: String) throws -> [GTFSMetadataStop] { calls.append(networkId); return catalogue[networkId] ?? [] }
    func configure(_ value: [String: [GTFSMetadataStop]]) { catalogue = value; calls = [] }
}


struct BusRoute: Equatable {
    let routeId: String
    let routeLongName: String?
    let routeShortName: String?
    let routeColor: String?
    var badgeMode: String? = nil
}
struct FavoriteLine: Equatable {
    var id: String { "\(networkId)-\(lineId)" }
    let networkId: String
    let lineId: String
    let lineName: String
    let lineColor: String?
    let routeLongName: String?
    let routeShortName: String?
    let routeColor: String?
    var idfmBadgeMode: String? = nil
}
enum IDFMTransportSource {
    static func matches(_ id: String) -> Bool { id.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "IDFM" }
    static func badgeMode(for route: BusRoute) -> String? { route.badgeMode }
}
struct IDFMStopMetadata {
    let stopName: String?
    let city: String?
}
actor IDFMTransportService {
    static let shared = IDFMTransportService()
    var snapshot: [BusRoute]?
    var routeCalls: [String] = []
    var metadataCalls: [[String]] = []
    var metadata: [String: IDFMStopMetadata] = [:]
    var failRoutes = false
    func configure(snapshot: [BusRoute]?, failRoutes: Bool = false, metadata: [String: IDFMStopMetadata] = [:]) {
        self.snapshot = snapshot
        self.failRoutes = failRoutes
        self.metadata = metadata
        routeCalls = []
        metadataCalls = []
    }
    func cachedRoutes() -> [BusRoute]? { snapshot }
    func route(id: String) throws -> BusRoute? {
        routeCalls.append(id)
        if failRoutes { throw URLError(.notConnectedToInternet) }
        return snapshot?.first { $0.routeId == id }
    }
    func routes() async throws -> [BusRoute] {
        fatalError("Optional favourite metadata must not await the slow full catalogue")
    }
    func stopMetadata(ids: [String]) -> [String: IDFMStopMetadata] {
        metadataCalls.append(ids)
        return metadata.filter { ids.contains($0.key) }
    }
}
actor BusScheduleService {
    static let shared = BusScheduleService()
    struct Entry { let longName: String?; let shortName: String?; let color: String? }
    func supportsStorage(networkId: String) -> Bool {
        precondition(!IDFMTransportSource.matches(networkId), "No IDFM transport DB lookup")
        return false
    }
    func routeFavoriteMetadata(networkId: String, routeIds: Set<String>) -> [String: Entry] { [:] }
}
actor SupabaseService {
    static let shared = SupabaseService()
    var requests: [(String, [String: String])] = []
    func reset() { requests = [] }
    func fetch<T: Decodable>(from: String, query: [String: String], select: String? = nil, order: String? = nil) async throws -> [T] {
        requests.append((from, query))
        let body: String
        switch from {
        case "favorite_lines":
            body = #"[{"networkId":"IDFM","lineId":"IDFM:C01371","lineName":"1","lineColor":"FFCC00"},{"networkId":"IDFM","lineId":"IDFM:Cmissing","lineName":"Ancien favori","lineColor":"123456"}]"#
        case "stops":
            precondition(query["network_id"] == "eq.OTHER", "IDFM stops never query transport SQL")
            body = #"[{"stopId":"32121","city":"Autre ville","stopName":"Autre arrêt"}]"#
        default:
            fatalError("Unexpected transport-table lookup: \(from)")
        }
        return try JSONDecoder().decode([T].self, from: Data(body.utf8))
    }
    // EXTRACTED_METADATA_METHODS
}

@main struct Tests {
    static func main() async throws {
        var checks = 0
        func require(_ condition: Bool, _ message: String) {
            precondition(condition, message)
            checks += 1
        }
        let metro = BusRoute(routeId: "IDFM:C01371", routeLongName: "Château de Vincennes ↔ La Défense",
                             routeShortName: "1", routeColor: "FFCD00", badgeMode: "Métro")
        await IDFMTransportService.shared.configure(snapshot: [metro])
        let lines = try await SupabaseService.shared.fetchFavoriteLines(userId: "user")
        require(lines.count == 2 && lines[0].routeLongName == metro.routeLongName
                && lines[0].routeColor == metro.routeColor && lines[0].idfmBadgeMode == "Métro",
                "Enrich existing IDFM favourites from local catalogue labels, colours and mode")
        require(lines[1].lineName == "Ancien favori" && lines[1].lineColor == "123456"
                && lines[1].routeLongName == nil && lines[1].idfmBadgeMode == nil,
                "A line absent from the catalogue remains a favourite with its saved display fields")
        let requests = await SupabaseService.shared.requests
        let routeCalls = await IDFMTransportService.shared.routeCalls
        require(requests.count == 1 && requests[0].0 == "favorite_lines" && routeCalls == ["IDFM:C01371"],
                "Read favourite rows only, use exact stable Code, and avoid SQL transport enrichment")

        await IDFMTransportService.shared.configure(snapshot: nil, failRoutes: true)
        let noCatalogue = try await SupabaseService.shared.fetchFavoriteLines(userId: "user")
        let noRouteCalls = await IDFMTransportService.shared.routeCalls
        require(noCatalogue.count == 2 && noCatalogue.map(\.lineName) == ["1", "Ancien favori"] && noRouteCalls.isEmpty,
                "Missing local metadata does not cause a network catalogue wait or hide favourites")
        await IDFMTransportService.shared.configure(snapshot: [metro], failRoutes: true)
        let failedRefresh = try await SupabaseService.shared.fetchFavoriteLines(userId: "user")
        require(failedRefresh == lines, "A failed optional route refresh preserves cached names and colours")

        let stopRows = [
            SupabaseService.FavoriteStopRow(stopId: "32121", networkId: "IDFM", stopName: "Bérault", stopLat: nil, stopLon: nil),
            SupabaseService.FavoriteStopRow(stopId: "32121", networkId: "OTHER", stopName: "Autre arrêt", stopLat: nil, stopLon: nil),
            SupabaseService.FavoriteStopRow(stopId: "99999", networkId: "IDFM", stopName: "Arrêt sauvegardé", stopLat: nil, stopLon: nil),
        ]
        await SupabaseService.shared.reset()
        await IDFMTransportService.shared.configure(snapshot: nil, metadata: [
            "32121": IDFMStopMetadata(stopName: "Bérault", city: "Vincennes")
        ])
        let metadata = await SupabaseService.shared.fetchCitiesForFavoriteStops(stopRows)
        require(metadata["IDFM-32121"]?.city == "Vincennes" && metadata["IDFM-32121"]?.stopName == "Bérault",
                "Translate exact API metadata into the existing favourite-stop contract")
        require(metadata["OTHER-32121"]?.city == "Autre ville" && metadata["IDFM-99999"] == nil,
                "Same numeric ids on different networks stay separate; unavailable metadata remains optional")
        let stopRequests = await SupabaseService.shared.requests
        let metadataCalls = await IDFMTransportService.shared.metadataCalls
        require(stopRequests.count == 1 && stopRequests[0].0 == "stops"
                && metadataCalls.count == 1 && Set(metadataCalls[0]) == ["32121", "99999"],
                "Batch IDFM favourites through Cityway while retaining existing enrichment for other networks")
        await IDFMTransportService.shared.configure(snapshot: nil)
        let unavailable = await SupabaseService.shared.fetchCitiesForFavoriteStops([stopRows[0]])
        require(unavailable.isEmpty, "Missing optional API metadata never becomes a favourite-loading error")
        GTFSAppSource.publishedNetworks = ["IDFM", "STAR"]
        await SupabaseService.shared.reset()
        await IDFMTransportService.shared.configure(snapshot: nil)
        await GTFSAppDataService.shared.configure([
            "IDFM": [.init(stopId: "IDFM:monomodalStopPlace:4321", stopName: "Bérault", stopDesc: "Quai direction est", stopCity: " Vincennes "),
                     .init(stopId: "IDFM:missing-city", stopName: "Pont de Neuilly - Avenue", stopDesc: "Informations voyageurs")],
            "STAR": [.init(stopId: "same", stopName: "Gare", stopDesc: "Rennes")]
        ])
        let publishedRows = [
            SupabaseService.FavoriteStopRow(stopId: "IDFM:monomodalStopPlace:4321", networkId: "IDFM", stopName: "Ancien nom", stopLat: nil, stopLon: nil),
            SupabaseService.FavoriteStopRow(stopId: "IDFM:missing-city", networkId: "IDFM", stopName: "Ancien nom", stopLat: nil, stopLon: nil),
            SupabaseService.FavoriteStopRow(stopId: "same", networkId: "STAR", stopName: "Gare", stopLat: nil, stopLon: nil)
        ]
        let publishedMetadata = await SupabaseService.shared.fetchCitiesForFavoriteStops(publishedRows)
        require(publishedMetadata["IDFM-IDFM:monomodalStopPlace:4321"]?.city == "Vincennes" && publishedMetadata["IDFM-IDFM:monomodalStopPlace:4321"]?.stopName == "Bérault",
                "Published favourites retain the original stop identity and the VPS municipality")
        require(publishedMetadata["IDFM-IDFM:missing-city"]?.city == nil && publishedMetadata["STAR-same"]?.city == "Rennes",
                "Unknown municipalities stay empty while the documented STAR fallback remains")
        let publishedRequests = await SupabaseService.shared.requests
        let oldMetadataCalls = await IDFMTransportService.shared.metadataCalls
        let publishedCalls = await GTFSAppDataService.shared.calls
        require(publishedRequests.isEmpty && oldMetadataCalls.isEmpty && publishedCalls.count == 2 && Set(publishedCalls) == ["IDFM", "STAR"],
                "Published favourites batch by network and never call static Cityway, SQL or a city lookup per stop")
        print("IDFM favourite metadata: \(checks) regression checks passed")
    }
}

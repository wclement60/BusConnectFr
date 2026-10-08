import Foundation

enum GTFSAppSource {
    static func resolve(networkId: String) async throws -> Bool {
        if networkId == "unknown-api" { throw URLError(.notConnectedToInternet) }
        return networkId == "published"
    }
    static func includingNetworks(in networks: [BusNetwork]) async throws -> [BusNetwork] {
        let additions = await GTFSAppDataService.shared.networks
        return networks + additions.filter { added in !networks.contains { $0.networkId == added.networkId } }
    }
}
actor GTFSAppDataService {
    static let shared = GTFSAppDataService()
    var revision = 1
    var failure = false
    var networks: [BusNetwork] = []
    func configure(revision: Int = 1, failure: Bool = false) {
        self.revision = revision; self.failure = failure
        networks = [BusNetwork(networkId: "published", networkName: "Nouvel opérateur")]
    }
    func routes(networkId: String) throws -> [BusRoute] {
        if failure { throw URLError(.timedOut) }
        return [BusRoute("api:\(revision)", networkId: networkId)]
    }
}

struct BusNetwork: Decodable, Sendable {
    let networkId: String
    let networkName: String
    var region: String? = nil
    var agencyName = "Inconnu"
    var networkType: String? = nil
}
struct Agency: Decodable, Sendable {
    let networkId: String
    let agencyName: String
    let networkType: String?
}
struct BusRoute: Decodable, Sendable {
    let routeId: String
    let networkId: String
    let etat: Int
    init(_ routeId: String, networkId: String, etat: Int = 1) {
        self.routeId = routeId; self.networkId = networkId; self.etat = etat
    }
    init(storageEntry: String, networkId: String) { self.init(storageEntry, networkId: networkId) }
}
enum RemoteLogoRegistry { static func register(networks: [BusNetwork]) {} }
enum IDFMTransportSource {
    static let networkId = "IDFM"
    static let network = BusNetwork(networkId: networkId, networkName: "Île-de-France Mobilités", region: "Île-de-France")
    static func matches(_ id: String) -> Bool { id == networkId }
    static func includingNetwork(in networks: [BusNetwork]) -> [BusNetwork] {
        networks.filter { !matches($0.networkId) } + [network]
    }
}
actor IDFMTransportService {
    static let shared = IDFMTransportService()
    var calls = 0
    func routes() async throws -> [BusRoute] {
        calls += 1
        return [BusRoute("IDFM:C01371", networkId: "IDFM")]
    }
}
enum BusRouteDisplaySort {
    static func isRouteVisible(_ route: BusRoute) -> Bool { route.etat == 1 }
    static func sortedForDisplay(_ input: [BusRoute]) -> [BusRoute] { input.sorted { $0.routeId < $1.routeId } }
}
struct Index: Sendable { let routes: [String] }
actor BusScheduleService {
    static let shared = BusScheduleService()
    var indexCalls = 0
    func supportsStorage(networkId: String) -> Bool { networkId == "storage" }
    func loadRoutesIndex(networkId: String) async throws -> Index {
        indexCalls += 1
        try await Task.sleep(nanoseconds: 20_000_000)
        return Index(routes: ["B", "A"])
    }
}
actor SupabaseService {
    static let shared = SupabaseService()
    var counts: [String: Int] = [:]
    var failCatalog = false
    func setCatalogFailure(_ value: Bool) { failCatalog = value }
    func fetch<T: Decodable>(from table: String, query: [String: String] = [:], select: String = "*", order: String? = nil) async throws -> [T] {
        let key = table == "routes" ? "routes/" + (query["network_id"] ?? "") : table
        counts[key, default: 0] += 1
        let count = counts[key]!
        try await Task.sleep(nanoseconds: 20_000_000)
        if failCatalog && (table == "networks" || table == "agency") { throw URLError(.timedOut) }
        if table == "networks" { return [BusNetwork(networkId: "urban", networkName: "Demo")] as! [T] }
        if table == "agency" { return [Agency(networkId: "urban", agencyName: "Operator", networkType: "Urbain")] as! [T] }
        if key == "routes/eq.retry" && count == 1 { throw NSError(domain: "fixture", code: 1) }
        let id = String((query["network_id"] ?? "").dropFirst(3))
        return [BusRoute("B", networkId: id), BusRoute("hidden", networkId: id, etat: 0), BusRoute("A", networkId: id)] as! [T]
    }
}

@main struct Tests {
    static func main() async throws {
        let service = FavoriteTripCatalogService.shared
        let catalog = try await withThrowingTaskGroup(of: [BusNetwork].self) { group in
            for _ in 0..<20 { group.addTask { try await service.networks() } }
            var result: [BusNetwork] = []
            for try await networks in group { result = networks }
            return result
        }
        precondition(catalog[0].agencyName == "Operator" && catalog[0].networkType == "Urbain")
        _ = try await service.networks()
        let counts = await SupabaseService.shared.counts
        precondition(counts["networks"] == 1 && counts["agency"] == 1, "catalog requests coalesced and cached")
        precondition(catalog.contains { $0.networkId == "IDFM" }, "API-only network is present without a database row")
        let idfmRoutes = try await service.routes(for: IDFMTransportSource.network)
        _ = try await service.routes(for: IDFMTransportSource.network)
        precondition(idfmRoutes.map(\.routeId) == ["IDFM:C01371"], "Full API line Code retained")
        let idfmCalls = await IDFMTransportService.shared.calls
        let afterIDFM = await SupabaseService.shared.counts
        precondition(idfmCalls == 1 && afterIDFM["routes/eq.IDFM"] == nil, "API-only route lookup is cached without SQL reads")

        for (raw, expected) in [("Urbain", FavoriteTripNetworkKind.urban), ("INTERURBAIN", .interurban), ("inter-urbain", .interurban), ("Réseau urbain CITYWAY", .urban), ("CITYWAY SERVER R", .other), ("SIRI", .other), ("GTFS", .other), ("Périurbain", .other)] {
            var network = catalog[0]; network.networkType = raw
            precondition(FavoriteTripNetworkKind.kind(for: network) == expected, raw)
        }

        var regionChecks = 0
        func checkRegion(_ condition: @autoclosure () -> Bool, _ message: String) {
            regionChecks += 1
            precondition(condition(), message)
        }
        let paris = BusNetwork(networkId: "network:agency", networkName: "A", region: "  Île-de-France\n")
        let parisVariant = BusNetwork(networkId: "NETWORK:agency", networkName: "B", region: "ILE-DE-FRANCE")
        let parisDecomposed = BusNetwork(networkId: "third", networkName: "C", region: "I\u{0302}le-de-France")
        let loire = BusNetwork(networkId: "loire", networkName: "D", region: "Pays de la Loire")
        let loireVariant = BusNetwork(networkId: "loire:agency", networkName: "E", region: " \tPays\u{00a0}de  la\nLoire ")
        let noRegion = BusNetwork(networkId: "missing", networkName: "F")
        let blankRegion = BusNetwork(networkId: "blank", networkName: "G", region: "\n \t\u{00a0}")
        let emptyRegion = BusNetwork(networkId: "empty", networkName: "H", region: "")
        let brittany = BusNetwork(networkId: "brittany", networkName: "I", region: "Bretagne")
        let foreign = BusNetwork(networkId: "foreign", networkName: "J", region: "Étranger")
        let normandy = BusNetwork(networkId: "normandy", networkName: "K", region: "Normandie")
        let regionFixtures = [noRegion, normandy, paris, loire, parisVariant, blankRegion,
                              brittany, foreign, loireVariant, parisDecomposed, emptyRegion]
        let regions = FavoriteTripNetworkRegion.regions(in: regionFixtures)
        checkRegion(FavoriteTripNetworkRegion.regions(in: []).isEmpty, "An empty catalogue has no invented region")
        checkRegion(FavoriteTripNetworkRegion.id(for: paris) == FavoriteTripNetworkRegion.id(for: parisVariant),
                    "Case, accents and outer whitespace do not create duplicate regions")
        checkRegion(FavoriteTripNetworkRegion.id(for: paris) == FavoriteTripNetworkRegion.id(for: parisDecomposed),
                    "Composed and decomposed French accents share the same region")
        checkRegion(FavoriteTripNetworkRegion.id(for: loire) == FavoriteTripNetworkRegion.id(for: loireVariant),
                    "Repeated spaces, tabs and nonbreaking spaces are normalized")
        checkRegion(FavoriteTripNetworkRegion.id(for: noRegion) == FavoriteTripNetworkRegion.id(for: blankRegion)
                    && FavoriteTripNetworkRegion.id(for: blankRegion) == FavoriteTripNetworkRegion.id(for: emptyRegion),
                    "Missing, empty and whitespace-only regions share the fallback group")
        checkRegion(regions.map(\.title) == ["Bretagne", "Étranger", "Île-de-France", "Normandie", "Pays de la Loire", "Autres réseaux"],
                    "French alphabetical ordering preserves readable accents and places missing regions last")
        checkRegion(Set(regions.map(\.id)).count == regions.count, "Region identifiers are unique")
        checkRegion(FavoriteTripNetworkRegion.regions(in: [paris, parisVariant]).map(\.title) == ["Île-de-France"],
                    "A region title keeps the first supplied spelling after whitespace cleanup")
        checkRegion(FavoriteTripNetworkRegion.regions(in: [noRegion, blankRegion, emptyRegion]).map(\.title) == ["Autres réseaux"],
                    "A catalogue containing only missing regions has exactly one fallback")
        checkRegion(!FavoriteTripNetworkRegion.regions(in: [paris, loire]).contains { $0.title == "Autres réseaux" },
                    "The fallback is absent when every network has a region")
        let parisNetworks = regionFixtures.filter { FavoriteTripNetworkRegion.id(for: $0) == FavoriteTripNetworkRegion.id(for: paris) }
        checkRegion(parisNetworks.map(\.networkId) == ["network:agency", "NETWORK:agency", "third"],
                    "Grouping regions preserves every exact network ID, including case and namespace separators")
        checkRegion(FavoriteTripNetworkRegion.id(for: paris) == FavoriteTripNetworkRegion.regions(in: [parisVariant, paris])[0].id,
                    "Selection IDs remain stable if catalogue order changes")

        let storage = BusNetwork(networkId: "storage", networkName: "Storage")
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<20 { group.addTask {
                let routes = try await service.routes(for: storage)
                precondition(routes.map(\.routeId) == ["A", "B"])
            } }
            try await group.waitForAll()
        }
        _ = try await service.routes(for: storage)
        let indexCalls = await BusScheduleService.shared.indexCalls
        precondition(indexCalls == 1)
        let afterStorage = await SupabaseService.shared.counts
        precondition(afterStorage["routes/eq.storage"] == nil, "storage must not use Postgres")

        let standard = BusNetwork(networkId: "network:agency", networkName: "GTFS")
        let routes = try await service.routes(for: standard)
        _ = try await service.routes(for: standard)
        precondition(routes.map(\.routeId) == ["A", "B"] && routes.allSatisfy { $0.networkId == "network:agency" })
        let afterRoutes = await SupabaseService.shared.counts
        precondition(afterRoutes["routes/eq.network:agency"] == 1, "exact network identity, cache and visibility")

        let retry = BusNetwork(networkId: "retry", networkName: "Retry")
        do { _ = try await service.routes(for: retry); preconditionFailure("first call should fail") } catch {}
        let retried = try await service.routes(for: retry)
        precondition(retried.count == 2)
        let recovering = FavoriteTripCatalogService()
        await SupabaseService.shared.setCatalogFailure(true)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<12 { group.addTask {
                let fallback = try await recovering.networks()
                precondition(fallback.map(\.networkId) == ["IDFM"], "IDFM remains available during a database catalogue failure")
            } }
            try await group.waitForAll()
        }
        await SupabaseService.shared.setCatalogFailure(false)
        let recovered = try await recovering.networks()
        precondition(Set(recovered.map(\.networkId)) == ["urban", "IDFM"], "A catalogue failure is not cached as a successful reduced catalogue")
        await GTFSAppDataService.shared.configure()
        let extended = try await service.networks()
        precondition(extended.contains { $0.networkId == "published" }, "A newly registered network appears even while the SQL catalogue cache is warm")
        let apiNetwork = BusNetwork(networkId: "published", networkName: "API")
        let version1 = try await service.routes(for: apiNetwork)
        await GTFSAppDataService.shared.configure(revision: 2)
        let version2 = try await service.routes(for: apiNetwork)
        precondition(version1[0].routeId == "api:1" && version2[0].routeId == "api:2", "API catalogue uses the current shared versioned cache")
        await GTFSAppDataService.shared.configure(failure: true)
        do { _ = try await service.routes(for: apiNetwork); preconditionFailure("API failure must remain explicit") }
        catch let error as URLError { precondition(error.code == .timedOut) }
        do {
            _ = try await service.routes(for: BusNetwork(networkId: "unknown-api", networkName: "Unknown"))
            preconditionFailure("Unknown registry state must not fall back to SQL")
        } catch let error as URLError { precondition(error.code == .notConnectedToInternet) }
        let afterPublished = await SupabaseService.shared.counts
        precondition(afterPublished["routes/eq.published"] == nil && afterPublished["routes/eq.unknown-api"] == nil,
                     "Published and unresolved networks never query legacy SQL routes")
        print("PASS: catalogue coalescing/cache, metadata, 8 categories, \(regionChecks) region checks, storage isolation, visibility/sort, exact IDs, error retry, published networks/version refresh/no SQL fallback")
    }
}

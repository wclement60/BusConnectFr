import Foundation
import Combine

// External account/API boundaries are controlled; the runner inserts the actual
// model properties, loader, sorting, mode lookup and IDFM source configuration.
struct BusNetwork {
    let networkId: String
    let networkName: String
    let networkDescription: String?
    let region: String?
    let logoUrl: String?
    var agencyName: String?
    var networkType: String?
    var logoURL: URL? { nil }
}
struct BusRoute {
    var networkId: String = "IDFM"
    var routeShortName: String? = nil
    var routeLongName: String? = nil
    let routeId: String
    let routeType: Int
    let routeDesc: String?
}
struct FavoriteNetwork {
    let networkId: String
    let networkName: String
    let agencyName: String
    let region: String?
}
struct FavoriteLine: Equatable {
    let networkId: String
    let lineId: String
    let lineName: String
    let routeLongName: String
    let routeColor: String
}
struct User { let id: String }
@MainActor final class AuthStore {
    static let shared = AuthStore()
    var currentUser: User?
}
// EXTRACTED_CATEGORY
// EXTRACTED_SOURCE
// EXTRACTED_MODEL

private enum FixtureError: Error { case offline }
@MainActor private final class SupabaseService {
    static let shared = SupabaseService()
    struct FavoriteStopRow { let stopId: String; let networkId: String; let stopName: String }
    struct FavoriteStopMeta { let city: String?; let stopName: String? }
    var lines: [FavoriteLine] = []
    var networkIds = ["IDFM"]
    var stopRows = [FavoriteStopRow(stopId: "32121", networkId: "IDFM", stopName: "Ancien nom")]
    var metadataPaused = false
    var metadataContinuation: CheckedContinuation<[String: FavoriteStopMeta], Never>?
    var hasPendingMetadata: Bool { metadataContinuation != nil }
    func fetchFavoriteNetworkIds(userId: String) async throws -> [String] { networkIds }
    func fetchFavoriteLines(userId: String) async throws -> [FavoriteLine] { lines }
    func fetchFavoriteStops(userId: String) async throws -> [FavoriteStopRow] { stopRows }
    func fetchCitiesForFavoriteStops(_ rows: [FavoriteStopRow]) async -> [String: FavoriteStopMeta] {
        if metadataPaused {
            return await withCheckedContinuation { metadataContinuation = $0 }
        }
        return ["IDFM-32121": FavoriteStopMeta(city: "Vincennes", stopName: "Bérault")]
    }
    func finishMetadata() {
        let pending = metadataContinuation
        metadataContinuation = nil
        pending?.resume(returning: ["IDFM-32121": FavoriteStopMeta(city: "Vincennes", stopName: "Bérault")])
    }
}
@MainActor private final class FavoritesStore {
    static let shared = FavoritesStore()
    var replacements = 0
    var enrichments = 0
    var rows: [SupabaseService.FavoriteStopRow] = []
    var metadata: [String: SupabaseService.FavoriteStopMeta] = [:]
    var networkNames: [String: String] = [:]
    func replaceFromServer(_ rows: [SupabaseService.FavoriteStopRow],
                           metaMap: [String: SupabaseService.FavoriteStopMeta] = [:], networkNameMap: [String: String]) {
        replacements += 1
        self.rows = rows
        metadata = metaMap
        networkNames = networkNameMap
    }
    func enrichMetadata(_ metaMap: [String: SupabaseService.FavoriteStopMeta], networkNameMap: [String: String]) {
        enrichments += 1
        metadata = metaMap
        networkNames = networkNameMap
    }
}
@MainActor private final class FavoriteTripCatalogService {
    static let shared = FavoriteTripCatalogService()
    var unavailable = false
    func networks() async throws -> [BusNetwork] {
        if unavailable { throw FixtureError.offline }
        return [BusNetwork(networkId: "IDFM", networkName: "Nom IDFM administré", networkDescription: "Description administrée",
                           region: "Région administrée", logoUrl: "https://example.com/idfm-admin.png")]
    }
}
private enum LogoFileLoader {
    static func prefetchRemoteLogos(_ urls: [URL]) async {}
}
@MainActor private final class IDFMTransportService {
    static let shared = IDFMTransportService()
    var snapshot: [BusRoute]? = []
    var cachedReads = 0
    func cachedRoutes() async -> [BusRoute]? { cachedReads += 1; return snapshot }
}
@MainActor private enum GTFSAppSource {
    static var enabled = false
    static var fails = false
    static func resolve(networkId: String) async throws -> Bool {
        if fails { throw FixtureError.offline }
        return enabled
    }
}
@MainActor private final class GTFSAppDataService {
    static let shared = GTFSAppDataService()
    var value: [BusRoute] = []
    var reads = 0
    var fails = false
    func routes(networkId: String) async throws -> [BusRoute] {
        precondition(networkId == "IDFM")
        reads += 1
        if fails { throw FixtureError.offline }
        return value
    }
}

@main @MainActor private enum IDFMProfileFavoritesRegressionTests {
    static func main() async {
        let metro = line("IDFM:METRO:1", number: "1", title: "La Défense – Château de Vincennes", color: "FFCE00")
        let bus = line("IDFM:BUS:1", number: "1", title: "Mairie – Gare", color: "0088AA")
        let tram = line("IDFM:TRAM:T2", number: "T2", title: "Pont de Bezons – Porte de Versailles", color: "D80073")
        SupabaseService.shared.lines = [bus, metro, tram]
        IDFMTransportService.shared.snapshot = [
            BusRoute(routeId: bus.lineId, routeType: 3, routeDesc: nil),
            BusRoute(routeId: metro.lineId, routeType: 1, routeDesc: nil),
            BusRoute(routeId: tram.lineId, routeType: 0, routeDesc: nil),
            BusRoute(routeId: "IDFM:METRO:OTHER", routeType: 1, routeDesc: nil),
        ]
        AuthStore.shared.currentUser = User(id: "alice")
        let vm = FavoritesManagementViewModel()
        await vm.load()
        precondition(vm.favoriteNetworks.count == 1)
        precondition(vm.favoriteNetworks[0].networkId == "IDFM")
        precondition(vm.favoriteNetworks[0].networkName == "Nom IDFM administré")
        precondition(vm.favoriteNetworks[0].region == "Région administrée")
        precondition(vm.metadata(for: "IDFM")?.logoUrl == "https://example.com/idfm-admin.png")
        precondition(vm.favoriteLines == [bus, metro, tram], "The account's exact saved IDs, names and colors remain intact")
        precondition(vm.favoriteLineCount(forNetworkId: "IDFM") == 3, "API catalogue entries never create new favorites")
        precondition(vm.transportCategory(for: metro) == .metro && vm.transportCategory(for: bus) == .bus)
        precondition(vm.sortedLines(vm.favoriteLines) == [metro, tram, bus], "Identical printed numbers remain separate modes")
        precondition(!vm.isLoading)
        precondition(FavoritesStore.shared.metadata["IDFM-32121"]?.city == "Vincennes")
        precondition(FavoritesStore.shared.metadata["IDFM-32121"]?.stopName == "Bérault")
        precondition(FavoritesStore.shared.rows[0].stopId == "32121")
        precondition(FavoritesStore.shared.networkNames["IDFM"] == "Nom IDFM administré")

        FavoriteTripCatalogService.shared.unavailable = true
        await vm.load()
        precondition(vm.favoriteLines == [bus, metro, tram] && vm.favoriteNetworks[0].networkName == "Île-de-France Mobilités",
                     "Missing DB network metadata must not erase IDFM account favorites")
        let other = FavoriteLine(networkId: "SIBRA", lineId: metro.lineId, lineName: "1", routeLongName: "Autre réseau", routeColor: "111111")
        precondition(vm.transportCategory(for: other) == nil, "Mode metadata must never cross network boundaries")

        SupabaseService.shared.metadataPaused = true
        let before = FavoritesStore.shared.replacements
        let beforeEnrichment = FavoritesStore.shared.enrichments
        let pending = Task { await vm.load() }
        await eventually { SupabaseService.shared.hasPendingMetadata }
        precondition(!vm.isLoading && vm.favoriteLines == [bus, metro, tram],
                     "Stop metadata does not keep the line/network page behind a spinner")
        precondition(FavoritesStore.shared.replacements == before + 1,
                     "Saved stops are visible before their API metadata is ready")
        AuthStore.shared.currentUser = nil
        await vm.load()
        SupabaseService.shared.finishMetadata()
        await pending.value
        precondition(vm.favoriteLines.isEmpty && vm.favoriteNetworks.isEmpty && !vm.isLoading)
        precondition(FavoritesStore.shared.replacements == before + 1 && FavoritesStore.shared.enrichments == beforeEnrichment,
                     "A response from the old account must not overwrite shared favorites after sign-out")

        AuthStore.shared.currentUser = User(id: "alice")
        let deletionLoad = Task { await vm.load() }
        await eventually { SupabaseService.shared.hasPendingMetadata }
        let afterPublication = FavoritesStore.shared.replacements
        FavoritesStore.shared.rows = [] // The user removes the stop during API enrichment.
        SupabaseService.shared.finishMetadata()
        await deletionLoad.value
        precondition(FavoritesStore.shared.rows.isEmpty && FavoritesStore.shared.replacements == afterPublication,
                     "Completing metadata must enrich existing favorites, never replace/re-add removed stops")

        AuthStore.shared.currentUser = User(id: "bob")
        SupabaseService.shared.metadataPaused = false
        SupabaseService.shared.lines = [other]
        SupabaseService.shared.networkIds = ["SIBRA"]
        let reads = IDFMTransportService.shared.cachedReads
        await vm.load()
        precondition(vm.favoriteLines == [other] && vm.transportCategory(for: other) == nil)
        precondition(IDFMTransportService.shared.cachedReads == reads, "Other networks do not read the IDFM catalogue")
        GTFSAppSource.enabled = true
        let rer = line("IDFM:C01742", number: "A", title: "RER A", color: "E2231A")
        SupabaseService.shared.lines = [rer]
        SupabaseService.shared.networkIds = ["IDFM"]
        GTFSAppDataService.shared.value = [BusRoute(routeId: rer.lineId, routeType: 2, routeDesc: "")]
        let legacyReads = IDFMTransportService.shared.cachedReads
        await vm.load()
        precondition(vm.favoriteLines == [rer] && vm.transportCategory(for: rer) == .rer,
                     "Published profile categories come from the VPS and preserve the exact favorite identity")
        precondition(GTFSAppDataService.shared.reads == 1 && IDFMTransportService.shared.cachedReads == legacyReads,
                     "Migrated IDFM profile does not consult the legacy catalogue")
        GTFSAppDataService.shared.fails = true
        await vm.load()
        precondition(vm.favoriteLines == [rer] && IDFMTransportService.shared.cachedReads == legacyReads,
                     "VPS catalogue outage retains account favorites without falling back to Cityway")
        GTFSAppSource.fails = true
        let publishedReads = GTFSAppDataService.shared.reads
        await vm.load()
        precondition(vm.favoriteLines == [rer] && GTFSAppDataService.shared.reads == publishedReads
                     && IDFMTransportService.shared.cachedReads == legacyReads,
                     "Registry outage cannot erase favorites or guess a legacy provider")
        print("PASS profile favorites: published and legacy IDFM catalogue, full saved identity, modes, offline favorites and account guards")
    }

    private static func line(_ id: String, number: String, title: String, color: String) -> FavoriteLine {
        FavoriteLine(networkId: "IDFM", lineId: id, lineName: number, routeLongName: title, routeColor: color)
    }
    private static func eventually(_ predicate: @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(3)
        while !predicate() {
            precondition(Date() < deadline, "Timed out awaiting controlled metadata suspension")
            await Task.yield()
        }
    }
}

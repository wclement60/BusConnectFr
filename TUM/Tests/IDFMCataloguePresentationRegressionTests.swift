import Foundation

// The runner inserts the production index and classifier. Foundation-only route
// fixtures isolate rendering preparation from networking and SwiftUI.
struct BusRoute: Hashable {
    let routeId: String
    let routeShortName: String?
    let routeLongName: String?
    let routeDesc: String?
    let routeType: Int
    var agencyId: String? = nil
    var agencyName: String? = nil
    var displayName: String { routeShortName ?? routeLongName ?? routeId }
}

// EXTRACTED_CATEGORY
enum IDFMTransportSource {
    static func matches(_ networkId: String) -> Bool { networkId == "IDFM" }
    // EXTRACTED_CLASSIFICATION
}
// EXTRACTED_INDEX

@main @MainActor private enum IDFMCataloguePresentationRegressionTests {
    static func main() async {
        let metro = route("METRO:1", number: "1", name: "Château de Vincennes", type: 1)
        let rer = route("RER:A", number: "A", name: "Saint-Germain-en-Laye", type: 2, description: "RER")
        let train = route("TRAIN:J", number: "J", name: "Paris Saint-Lazare", type: 2, description: "Transilien")
        let tram = route("TRAM:1", number: "T1", name: "Gare de Noisy-le-Sec", type: 0)
        let bus = route("BUS:1", number: "1", name: "École de la République", type: 3)
        let otherBus = route("BUS:1:OTHER", number: "1", name: "Mairie de Paris", type: 3)
        let other = route("CABLE:1", number: "C1", name: "Pointe du Lac", type: 6)
        // Provider order is already natural within each category. Do not re-sort
        // or collapse lines with identical printed numbers during presentation.
        let routes = [metro, rer, train, tram, bus, otherBus, other]
        let index = LinesCatalogueIndex(routes: routes, isIDFM: true)
        precondition(index.transportCategories == [.metro, .rer, .transilien, .tram, .bus, .other])
        let all = index.sections(search: "", selectedCategory: nil)
        precondition(all.map(\.id) == ["lines-metro", "lines-rer", "lines-transilien", "lines-tram", "lines-bus", "lines-other"])
        precondition(all.flatMap(\.routes) == routes)

        let favorites = Set([metro.routeId, otherBus.routeId])
        let grouped = index.sections(search: "", selectedCategory: nil, favoriteRouteIds: favorites)
        precondition(grouped.prefix(2).map(\.id) == ["favorites-metro", "favorites-bus"])
        precondition(grouped.prefix(2).flatMap(\.routes) == [metro, otherBus])
        precondition(Set(grouped.flatMap(\.routes)) == Set(routes))
        precondition(grouped.flatMap(\.routes).count == routes.count, "Favorites must appear exactly once")
        let busOnly = index.sections(search: "1", selectedCategory: .bus, favoriteRouteIds: favorites)
        precondition(busOnly.map(\.id) == ["favorites-bus", "lines-bus"])
        precondition(busOnly.flatMap(\.routes) == [otherBus, bus], "Mode filtering keeps both full bus identities")
        precondition(index.sections(search: "  ECOLE  ", selectedCategory: nil).flatMap(\.routes) == [bus])
        precondition(index.sections(search: "transilien", selectedCategory: nil).flatMap(\.routes) == [train])
        precondition(index.sections(search: "missing", selectedCategory: nil).isEmpty)
        precondition(index.sections(search: "école", selectedCategory: .metro).isEmpty)

        let picker = index.sections(search: "", selectedCategory: nil, favoriteRouteIds: favorites, groupingFavorites: false)
        precondition(picker.map(\.id) == all.map(\.id) && picker.flatMap(\.routes) == routes,
                     "The favorite-trip picker preserves the same category and line order")
        let removedFavorite = index.sections(search: "", selectedCategory: nil, favoriteRouteIds: [metro.routeId])
        precondition(removedFavorite.filter { $0.id == "lines-bus" }.flatMap(\.routes) == [bus, otherBus])
        let replacedCatalogue = LinesCatalogueIndex(routes: [rer, bus], isIDFM: true)
        precondition(replacedCatalogue.transportCategories == [.rer, .bus])
        precondition(replacedCatalogue.sections(search: "", selectedCategory: nil, favoriteRouteIds: favorites).flatMap(\.routes) == [rer, bus],
                     "Refreshing the catalogue does not retain removed favorite routes")
        precondition(LinesCatalogueIndex(routes: [], isIDFM: true).sections(search: "", selectedCategory: nil).isEmpty)

        benchmark()
        await checkProgressiveLoading()
        await checkInitialLoadLifecycle()
        await checkOverlappingLoads()
        await checkCompletedCatalogueWhileFavoritesWait()
        print("PASS IDFM catalogue presentation: modes, full identity, favorites, accents, filtering and refreshed data")
    }

    private static func checkProgressiveLoading() async {
        GTFSAppSource.enabled = false
        let cached = route("METRO:1", number: "1", name: "Snapshot", type: 1)
        let fresh = route("METRO:1", number: "1", name: "Actualisé", type: 1)
        AuthStore.shared.currentUser = TestUser(id: "alice")
        IDFMTransportService.shared.prepare(snapshot: [cached])
        SupabaseService.shared.prepare()
        let subject = LinesLoaderSubject()
        let loading = Task { await subject.load() }
        await eventually { IDFMTransportService.shared.isWaiting && SupabaseService.shared.isWaiting }
        precondition(subject.routes == [cached] && !subject.isLoading && subject.hasLoadedRoutes && !subject.showsInitialLoading && subject.error == nil,
                     "The snapshot must be visible while refresh and account favorites are suspended")

        // onAppear may ask for favorites concurrently with load(). Both callers
        // must share one account read, independent of the slow catalogue refresh.
        var secondStarted = false
        let secondFavoriteRead = Task {
            secondStarted = true
            await subject.syncFavoritesFromAccount()
        }
        await eventually { secondStarted }
        precondition(SupabaseService.shared.favoriteReadCount == 1)
        SupabaseService.shared.finishFavorites([cached.routeId])
        await secondFavoriteRead.value
        precondition(subject.favoriteRouteIds == [cached.routeId] && IDFMTransportService.shared.isWaiting,
                     "Favorites must become visible before the catalogue refresh completes")
        IDFMTransportService.shared.finish(.success([fresh]))
        await loading.value
        precondition(subject.routes == [fresh] && !subject.isLoading && subject.error == nil)
        precondition(SupabaseService.shared.favoriteReadCount == 1)

        // A failing refresh must preserve the usable snapshot without switching
        // the list into the full-screen error state.
        AuthStore.shared.currentUser = nil
        IDFMTransportService.shared.prepare(snapshot: [cached])
        let offline = LinesLoaderSubject()
        let offlineLoad = Task { await offline.load() }
        await eventually { IDFMTransportService.shared.isWaiting }
        IDFMTransportService.shared.finish(.failure(URLError(.notConnectedToInternet)))
        await offlineLoad.value
        precondition(offline.routes == [cached] && !offline.isLoading && offline.hasLoadedRoutes && !offline.showsInitialLoading && offline.error == nil)

        // Without any local data, the same real failure must remain actionable.
        IDFMTransportService.shared.prepare(snapshot: nil)
        let empty = LinesLoaderSubject()
        let emptyLoad = Task { await empty.load() }
        await eventually { IDFMTransportService.shared.isWaiting }
        IDFMTransportService.shared.finish(.failure(URLError(.notConnectedToInternet)))
        await emptyLoad.value
        precondition(empty.routes.isEmpty && !empty.isLoading && !empty.hasLoadedRoutes && !empty.showsInitialLoading && empty.error != nil)

        AuthStore.shared.currentUser = TestUser(id: "alice")
        SupabaseService.shared.prepare()
        let switchedAccount = LinesLoaderSubject()
        let oldRead = Task { await switchedAccount.syncFavoritesFromAccount() }
        await eventually { SupabaseService.shared.isWaiting }
        AuthStore.shared.currentUser = TestUser(id: "bob")
        SupabaseService.shared.finishFavorites([cached.routeId])
        await oldRead.value
        precondition(switchedAccount.favoriteRouteIds.isEmpty,
                     "An old account response must never populate the newly selected account")

        SupabaseService.shared.prepare()
        let editedFavorites = LinesLoaderSubject()
        let staleRead = Task { await editedFavorites.syncFavoritesFromAccount() }
        await eventually { SupabaseService.shared.isWaiting }
        editedFavorites.idfmFavoriteRevision += 1
        editedFavorites.favoriteRouteIds = [fresh.routeId]
        SupabaseService.shared.finishFavorites([])
        await staleRead.value
        precondition(editedFavorites.favoriteRouteIds == [fresh.routeId],
                     "An older account read must not undo a newer favorite mutation")
        print("PASS extracted LinesViewModel loader: immediate snapshot, independent/coalesced favorites, offline fallback, account/revision guards")
    }

    private static func checkInitialLoadLifecycle() async {
        AuthStore.shared.currentUser = nil
        GTFSAppSource.enabled = true
        let provider = GTFSAppDataService.shared
        let fresh = route("METRO:1", number: "1", name: "VPS destination", type: 1)

        // The first render precedes SwiftUI's .task. No response has yet
        // confirmed an empty network, so its initial state must be loading.
        let beforeTask = LinesLoaderSubject()
        precondition(beforeTask.routes.isEmpty && beforeTask.error == nil && !beforeTask.hasLoadedRoutes)
        precondition(beforeTask.isLoading && beforeTask.showsInitialLoading,
                     "The pre-task frame must represent loading, never an empty network")
        precondition(LinesLoaderSubject(networkId: "STAR").showsInitialLoading,
                     "The pre-task loading contract also covers other networks")

        provider.prepare()
        let populated = Task { await beforeTask.load() }
        await eventually { provider.pendingCount == 1 }
        precondition(beforeTask.routes.isEmpty && beforeTask.showsInitialLoading && !beforeTask.hasLoadedRoutes,
                     "A suspended published catalogue cannot be mistaken for an empty result")
        provider.finish(request: 0, .success([fresh]))
        await populated.value
        precondition(beforeTask.routes == [fresh] && beforeTask.hasLoadedRoutes && !beforeTask.isLoading && !beforeTask.showsInitialLoading)
        let reads = provider.requestCount
        await beforeTask.load()
        precondition(provider.requestCount == reads && !beforeTask.isLoading,
                     "Reappearing with usable routes does not restart loading")

        provider.prepare()
        let empty = LinesLoaderSubject()
        let emptyLoad = Task { await empty.load() }
        await eventually { provider.pendingCount == 1 }
        precondition(empty.showsInitialLoading && !empty.hasLoadedRoutes,
                     "An eventual empty response is still pending until it returns")
        provider.finish(request: 0, .success([]))
        await emptyLoad.value
        precondition(empty.routes.isEmpty && empty.hasLoadedRoutes && !empty.isLoading && !empty.showsInitialLoading && empty.error == nil,
                     "A confirmed empty network permits the empty state only after the result")

        provider.prepare()
        let failed = LinesLoaderSubject()
        let failure = Task { await failed.load() }
        await eventually { provider.pendingCount == 1 }
        provider.finish(request: 0, .failure(URLError(.notConnectedToInternet)))
        await failure.value
        precondition(failed.routes.isEmpty && !failed.hasLoadedRoutes && !failed.isLoading && !failed.showsInitialLoading && failed.error != nil,
                     "A real failure stays actionable instead of becoming empty data or an endless spinner")
        let retry = Task { await failed.load() }
        await eventually { provider.pendingCount == 1 }
        precondition(failed.showsInitialLoading && failed.error == nil && !failed.hasLoadedRoutes)
        provider.finish(request: 1, .success([fresh]))
        await retry.value
        precondition(failed.routes == [fresh] && failed.hasLoadedRoutes && !failed.showsInitialLoading && !failed.isLoading)

        // The controlled provider deliberately ignores cancellation until its
        // continuation is resumed, testing the loader's late-response guard.
        provider.prepare()
        let cancelled = LinesLoaderSubject()
        let cancelledLoad = Task { await cancelled.load() }
        await eventually { provider.pendingCount == 1 }
        cancelledLoad.cancel()
        provider.finish(request: 0, .success([fresh]))
        await cancelledLoad.value
        precondition(cancelled.routes.isEmpty && !cancelled.hasLoadedRoutes && !cancelled.isLoading && cancelled.error == nil,
                     "Cancellation rejects late data and cleans the activity flag")
        precondition(cancelled.showsInitialLoading,
                     "Cancellation cannot turn an unconfirmed catalogue into an empty network")
        let afterCancel = Task { await cancelled.load() }
        await eventually { provider.pendingCount == 1 }
        provider.finish(request: 1, .success([]))
        await afterCancel.value
        precondition(cancelled.hasLoadedRoutes && !cancelled.isLoading && !cancelled.showsInitialLoading,
                     "Loading restarts after cancellation and accepts a genuine empty response")

        provider.prepare()
        let providerCancellation = LinesLoaderSubject()
        let networkCancelled = Task { await providerCancellation.load() }
        await eventually { provider.pendingCount == 1 }
        provider.finish(request: 0, .failure(URLError(.cancelled)))
        await networkCancelled.value
        precondition(providerCancellation.error == nil && !providerCancellation.isLoading && !providerCancellation.hasLoadedRoutes && providerCancellation.showsInitialLoading,
                     "URLSession cancellation has the same pending-catalogue contract without an error")
        print("PASS published loader: pre-task/delayed states, populated/empty responses, failure/retry and cancellation")
    }

    private static func checkOverlappingLoads() async {
        AuthStore.shared.currentUser = nil
        GTFSAppSource.enabled = true
        let provider = GTFSAppDataService.shared
        let oldRoute = route("BUS:OLD", number: "1", name: "Old destination", type: 3)
        let newRoute = route("BUS:NEW", number: "2", name: "New destination", type: 3)
        for staleFailure in [false, true] {
            provider.prepare()
            let subject = LinesLoaderSubject()
            let older = Task { await subject.load() }
            await eventually { provider.pendingCount == 1 }
            let newer = Task { await subject.load(force: true) }
            await eventually { provider.pendingCount == 2 }
            if staleFailure {
                provider.finish(request: 0, .failure(URLError(.timedOut)))
            } else {
                provider.finish(request: 0, .success([oldRoute]))
            }
            await older.value
            precondition(subject.routes.isEmpty && subject.error == nil && !subject.hasLoadedRoutes && subject.isLoading && subject.showsInitialLoading,
                         "A stale result or catch/defer must not stop the newer generation's spinner or change its state")
            provider.finish(request: 1, .success([newRoute]))
            await newer.value
            precondition(subject.routes == [newRoute] && subject.hasLoadedRoutes && !subject.isLoading && !subject.showsInitialLoading)
        }

        provider.prepare()
        let subject = LinesLoaderSubject()
        let older = Task { await subject.load() }
        await eventually { provider.pendingCount == 1 }
        let newer = Task { await subject.load(force: true) }
        await eventually { provider.pendingCount == 2 }
        provider.finish(request: 1, .success([newRoute]))
        await newer.value
        provider.finish(request: 0, .success([oldRoute]))
        await older.value
        precondition(subject.routes == [newRoute] && subject.hasLoadedRoutes && !subject.isLoading && subject.error == nil,
                     "An older result arriving last cannot replace the newer visible catalogue")
        print("PASS published loader generations: stale success/error cannot stop or overwrite a newer load")
    }

    private static func checkCompletedCatalogueWhileFavoritesWait() async {
        GTFSAppSource.enabled = true
        AuthStore.shared.currentUser = TestUser(id: "alice")
        GTFSAppDataService.shared.prepare()
        SupabaseService.shared.prepare()
        let subject = LinesLoaderSubject()
        let loading = Task { await subject.load() }
        await eventually { GTFSAppDataService.shared.pendingCount == 1 && SupabaseService.shared.isWaiting }
        GTFSAppDataService.shared.finish(request: 0, .success([]))
        await eventually { subject.hasLoadedRoutes }
        precondition(!subject.isLoading && !subject.showsInitialLoading && SupabaseService.shared.isWaiting,
                     "A completed empty catalogue stops loading before the slower favorites request completes")
        SupabaseService.shared.finishFavorites([])
        await loading.value
        AuthStore.shared.currentUser = nil
        GTFSAppSource.enabled = false
        print("PASS published loader: catalogue completion is independent of slow account favorites")
    }

    private static func eventually(_ predicate: @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(3)
        while !predicate() {
            precondition(Date() < deadline, "Timed out waiting for a controlled test suspension")
            await Task.yield()
        }
    }

    private static func route(_ code: String, number: String, name: String, type: Int, description: String? = nil) -> BusRoute {
        BusRoute(routeId: "IDFM:\(code)", routeShortName: number, routeLongName: name, routeDesc: description, routeType: type)
    }

    private static func benchmark() {
        let types = [1, 2, 2, 0, 3, 6]
        let names = ["Métro", "RER", "Transilien", "Tramway", "Bus", "Autres"]
        let routes = (0..<2020).map { index in
            route("LINE:\(index)", number: "\(index % 150)", name: "Gare de la République – École \(index)",
                  type: types[index % types.count], description: names[index % names.count])
        }
        let favorites = Set(routes.prefix(36).map(\.routeId))
        let buildStart = Date()
        let index = LinesCatalogueIndex(routes: routes, isIDFM: true)
        let buildMS = Date().timeIntervalSince(buildStart) * 1000
        let queries = ["gare", "ÉCOLE", "", "134", "missing"]
        var checksum = 0
        let queryStart = Date()
        for iteration in 0..<60 {
            let sections = index.sections(search: queries[iteration % queries.count], selectedCategory: nil, favoriteRouteIds: favorites)
            checksum += sections.reduce(0) { $0 + $1.routes.count }
        }
        let queryMS = Date().timeIntervalSince(queryStart) * 1000 / 60
        precondition(checksum > 0)
        // Informational only: hardware speed is not a correctness assertion.
        print(String(format: "2,020 routes: index %.2f ms; filter/group %.2f ms/query; checksum %d", buildMS, queryMS, checksum))
    }
}

// Only transport/account boundaries are faked. Initial state and loader methods
// are extracted verbatim from LinesViewModel on every test run.
@MainActor private final class LinesLoaderSubject {
    let networkId: String
    init(networkId: String = "IDFM") { self.networkId = networkId }
    var routes: [BusRoute] = []
    var favoriteRouteIds: Set<String> = []
    var usesCitywayMap: Bool?
    // EXTRACTED_INITIAL_STATE
    var error: String?
    var idfmFavoriteRead: (id: UUID, userId: String, revision: Int, task: Task<[String], Error>)?
    var idfmFavoriteRevision = 0
    func resolveCitywayRouting() async {}
    // EXTRACTED_LOADER
}

@MainActor private final class IDFMTransportService {
    static let shared = IDFMTransportService()
    private var snapshot: [BusRoute]?
    private var continuation: CheckedContinuation<[BusRoute], Error>?
    var isWaiting: Bool { continuation != nil }

    func prepare(snapshot: [BusRoute]?) {
        precondition(continuation == nil)
        self.snapshot = snapshot
    }
    func cachedRoutes() async -> [BusRoute]? { snapshot }
    func routes() async throws -> [BusRoute] {
        try await withCheckedThrowingContinuation { continuation = $0 }
    }
    func finish(_ result: Result<[BusRoute], Error>) {
        precondition(continuation != nil)
        let pending = continuation
        continuation = nil
        pending?.resume(with: result)
    }
}

private struct TestUser { let id: String }
@MainActor private final class AuthStore {
    static let shared = AuthStore()
    var currentUser: TestUser?
}

@MainActor private final class SupabaseService {
    static let shared = SupabaseService()
    var favoriteReadCount = 0
    private var favoriteContinuation: CheckedContinuation<[String], Error>?
    var isWaiting: Bool { favoriteContinuation != nil }

    func prepare() {
        precondition(favoriteContinuation == nil)
        favoriteReadCount = 0
    }
    func fetchFavoriteLineIds(userId: String, networkId: String) async throws -> [String] {
        precondition(networkId == "IDFM")
        favoriteReadCount += 1
        return try await withCheckedThrowingContinuation {
            precondition(favoriteContinuation == nil, "Concurrent favorite reads must coalesce")
            favoriteContinuation = $0
        }
    }
    func finishFavorites(_ ids: [String]) {
        precondition(favoriteContinuation != nil)
        let pending = favoriteContinuation
        favoriteContinuation = nil
        pending?.resume(returning: ids)
    }
    func fetch<T>(from: String, query: [String: String], order: String) async throws -> [T] {
        fatalError("IDFM transport data must never query the database")
    }
}

private struct StorageEntry {}
private struct StorageIndex { let routes: [StorageEntry] }
private struct BusScheduleService {
    static let shared = BusScheduleService()
    func supportsStorage(networkId: String) async -> Bool { fatalError("IDFM must use its API provider") }
    func loadRoutesIndex(networkId: String) async throws -> StorageIndex { fatalError("IDFM must use its API provider") }
}
private enum BusRouteDisplaySort {
    static func sortedForDisplay(_ routes: [BusRoute]) -> [BusRoute] { routes }
    static func isRouteVisible(_ route: BusRoute) -> Bool { true }
}
private extension BusRoute {
    init(storageEntry: StorageEntry, networkId: String) { fatalError("Unreachable for IDFM") }
}

@MainActor private enum GTFSAppSource {
    static var enabled = false
    static func resolve(networkId: String) async throws -> Bool { enabled }
}

// Independent continuations allow actual overlapping requests and late replies;
// no sleeps or UI implementation assertions are needed.
@MainActor private final class GTFSAppDataService {
    static let shared = GTFSAppDataService()
    private var pending: [Int: CheckedContinuation<[BusRoute], Error>] = [:]
    private(set) var requestCount = 0
    var pendingCount: Int { pending.count }

    func prepare() {
        precondition(pending.isEmpty, "Every controlled request must be completed")
        requestCount = 0
    }
    func routes(networkId: String) async throws -> [BusRoute] {
        let request = requestCount
        requestCount += 1
        return try await withCheckedThrowingContinuation { pending[request] = $0 }
    }
    func finish(request: Int, _ result: Result<[BusRoute], Error>) {
        guard let continuation = pending.removeValue(forKey: request) else {
            preconditionFailure("Missing controlled request \(request)")
        }
        continuation.resume(with: result)
    }
}

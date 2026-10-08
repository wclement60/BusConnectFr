import Foundation

struct BusRoute: Sendable {
    let routeId: String
    let displayName: String
    let iconRouteType: Int
    let routeColor: String?
    var networkId = "STAR"
}
struct CitywayScheduleStop: Sendable { let id: Int; let code: String? }
struct StopConnectionLine: Sendable, Equatable {
    let routeId: String
    let displayName: String
    let routeColorHex: String?
}
enum GTFSAppSource { static func isEnabled(networkId: String) -> Bool { networkId == "STAR" } }
enum FixtureError: Error { case offline }
actor GTFSAppDataService {
    static let shared = GTFSAppDataService()
    var requests: [[String]] = []
    var pending: [Int: CheckedContinuation<[String: [BusRoute]], Error>] = [:]
    func stopRoutes(networkId: String, stopIds: [String]) async throws -> [String: [BusRoute]] {
        let index = requests.count
        requests.append(stopIds)
        return try await withCheckedThrowingContinuation { pending[index] = $0 }
    }
    func count() -> Int { requests.count }
    func ids(_ index: Int) -> [String] { requests[index] }
    func complete(_ index: Int, empty: Bool = false) {
        let rows = empty ? [] : [BusRoute(routeId: "SELF", displayName: "C1", iconRouteType: 3, routeColor: "00AA00"),
            BusRoute(routeId: "OTHER", displayName: "4", iconRouteType: 3, routeColor: "AABBCC"),
            BusRoute(routeId: "TAD", displayName: "TAD", iconRouteType: 715, routeColor: nil)]
        pending.removeValue(forKey: index)!.resume(returning: Dictionary(uniqueKeysWithValues: requests[index].map { ($0, rows) }))
    }
    func fail(_ index: Int) { pending.removeValue(forKey: index)!.resume(throwing: FixtureError.offline) }
}
@MainActor final class Model {
    var route = BusRoute(routeId: "SELF", displayName: "C1", iconRouteType: 3, routeColor: "00AA00")
    var endpointConnections: [Int: [StopConnectionLine]] = [:]
    var gtfsConnectionsByCode: [String: [StopConnectionLine]] = [:]
    var legacyCalls = 0
    var valid = true
    func fetchGtfsStopConnections(stopId: String) async -> [StopConnectionLine] { legacyCalls += 1; return [] }
    // PRODUCTION
}
@main enum Tests {
    @MainActor static func main() async {
        var checks = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
        func start(_ model: Model, _ stops: [CitywayScheduleStop]) async -> (Task<Void, Never>, Int) {
            let index = await GTFSAppDataService.shared.count()
            let task = Task { await model.loadGtfsConnections(for: stops, isCurrent: { !Task.isCancelled && model.valid }) }
            for _ in 0..<10_000 {
                if await GTFSAppDataService.shared.count() > index { return (task, index) }
                await Task.yield()
            }
            preconditionFailure("Connection task did not issue the expected batch")
        }
        let stops = (0..<41).map { CitywayScheduleStop(id: $0, code: "stop/\($0)") }
        let model = Model()
        let (first, firstID) = await start(model, stops + [.init(id: 99, code: "stop/0")])
        let requested = await GTFSAppDataService.shared.ids(firstID)
        check(requested.count == 41, "Timeline must issue one batch of unique stop codes for 41 stops")
        check(model.endpointConnections.isEmpty, "Pending response must not publish incomplete data")
        await GTFSAppDataService.shared.complete(firstID)
        await first.value
        check(model.endpointConnections.count == 42 && model.gtfsConnectionsByCode.count == 41, "All stop occurrences must reuse their code's connections")
        check(model.endpointConnections[0]?.map(\.routeId) == ["OTHER"], "Timeline connections must filter own route and on-demand routes")
        check(model.endpointConnections[0]?.first?.routeColorHex == "AABBCC", "Connection color metadata was lost")
        check(model.legacyCalls == 0, "Migrated network must never use legacy per-stop RPC")
        let beforeCache = await GTFSAppDataService.shared.count()
        await model.loadGtfsConnections(for: stops, isCurrent: { true })
        check(await GTFSAppDataService.shared.count() == beforeCache, "Repeated hydration must use per-stop cached connections")

        let overlap = stops + [.init(id: 50, code: "new/stop")]
        let (extra, extraID) = await start(model, overlap)
        check(await GTFSAppDataService.shared.ids(extraID) == ["new/stop"], "Only missing stops may enter the next batch")
        await GTFSAppDataService.shared.complete(extraID, empty: true)
        await extra.value
        check(model.endpointConnections[50] == [] && model.gtfsConnectionsByCode["new/stop"] == [], "Authoritative empty connections must be cached")

        let stale = Model()
        let (staleTask, staleID) = await start(stale, stops)
        stale.valid = false
        await GTFSAppDataService.shared.complete(staleID)
        await staleTask.value
        check(stale.endpointConnections.isEmpty && stale.gtfsConnectionsByCode.isEmpty, "Previous selection's slow batch must not overwrite current connections")

        let cancelled = Model()
        let (cancelledTask, cancelledID) = await start(cancelled, stops)
        cancelledTask.cancel()
        await GTFSAppDataService.shared.complete(cancelledID)
        await cancelledTask.value
        check(cancelled.endpointConnections.isEmpty && cancelled.gtfsConnectionsByCode.isEmpty, "Cancelled batches must not populate visible caches")

        let failed = Model()
        let (failureTask, failureID) = await start(failed, stops)
        await GTFSAppDataService.shared.fail(failureID)
        await failureTask.value
        check(failed.endpointConnections.isEmpty && failed.gtfsConnectionsByCode.isEmpty, "Network failure must not be cached as no connections")
        let (retryTask, retryID) = await start(failed, stops)
        await GTFSAppDataService.shared.complete(retryID)
        await retryTask.value
        check(failed.endpointConnections.count == 41, "Failed batch must be retryable on next hydration")

        let legacy = Model(); legacy.route.networkId = "LEGACY"
        await legacy.loadGtfsConnections(for: Array(stops.prefix(2)), isCurrent: { true })
        check(legacy.legacyCalls == 2, "Unmigrated networks must keep their existing source")
        print("GTFS timeline connection batching: \(checks) checks passed.")
    }
}

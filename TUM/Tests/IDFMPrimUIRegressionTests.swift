import Foundation
import CoreLocation

// Only framework presentation types are stubbed. The runner extracts the
// actual provider DTOs/freshness/matcher and the two production UI adapters.
struct Color {
    init() {}
    init?(hex: String) {}
    static let blue = Color()
    func darken(by: Double) -> Color { self }
    var readableTextColor: Color { self }
}
struct BusRoute {
    let routeId: String
    let routeShortName: String?
    let routeColor: String?
    let routeType: Int
}
enum IDFMTransportSource {
    static let networkId = "IDFM"
    static func matches(_ id: String) -> Bool { id == networkId }
    static func badgeMode(for route: BusRoute) -> String? { route.routeType == 1 ? "Métro" : "Bus" }
}
// EXTRACTED_CITYWAY
// EXTRACTED_PRIM
// EXTRACTED_STOP
// EXTRACTED_LINE

private let now = ISO8601DateFormatter().date(from: "2026-09-27T23:59:00+02:00")!
private let route = BusRoute(routeId: "IDFM:C01371", routeShortName: "1", routeColor: "FFCC00", routeType: 1)
private let lineRef = IDFMPrimIdentity.lineRef(routeId: route.routeId)!
private let stopRef = "STIF:StopPoint:Q:22105:"

private func call(_ id: String = "journey-a", stop: String = stopRef,
                  aimed: Date? = nil, expected: Date? = now.addingTimeInterval(123)) -> IDFMPrimCall {
    IDFMPrimCall(id: "\(id)|\(stop)", journeyRef: id, lineRef: lineRef,
                 stopRef: stop, stopName: "Bérault", destination: "La Défense",
                 sourceRecordedAt: now.addingTimeInterval(-10), aimedDeparture: aimed,
                 expectedDeparture: expected, monitored: true)
}
private func snapshot(_ calls: [IDFMPrimCall], expires: Date = now.addingTimeInterval(90)) -> IDFMPrimSnapshot {
    IDFMPrimSnapshot(calls: calls, fetchedAt: now.addingTimeInterval(-5), expiresAt: expires,
                     requestedStopRef: stopRef, resolvedStopRefs: [stopRef])
}
private func theoretical(_ routeId: String = route.routeId) -> StopDeparture {
    StopDeparture(tripId: "cityway-456", routeId: routeId, stopId: "32121", stopSequence: 1,
                  tripHeadsign: "La Défense", routeShortName: "1", routeColorHex: "FFCC00",
                  routeType: 1, scheduledTime: "23:59:30", scheduledDate: now.addingTimeInterval(30),
                  sourceNetworkId: "IDFM")
}
private func board(_ snapshot: IDFMPrimSnapshot?, theory: [StopDeparture] = [theoretical()],
                   at date: Date = now) -> [StopDeparture] {
    IDFMStopRealtimeBoard.departures(snapshot: snapshot, routes: [route], stopId: "32121",
                                    theoretical: theory, at: date)
}

private struct BoardSelection {
    enum Phase { case active, background }
    var isIDFM = true
    var usesPrototypeGTFS = false
    var isLiveNowSearch = true
    var scenePhase = Phase.active
    var idfmPrimSnapshot: IDFMPrimSnapshot? = snapshot([call()])
    var idfmPrimRoutes = [route]
    var stopId = "32121"
    var allDepartures = [theoretical()]
    var now = IDFMPrimUIRegressionTests.referenceDate
    var result: [StopDeparture] { boardDepartures }
    // EXTRACTED_BOARD_SELECTION
}

private final class UIApplication {
    enum State { case active, background }
    static let shared = UIApplication()
    var applicationState = State.active
}
private actor IDFMPrimService {
    static let shared = IDFMPrimService()
    private(set) var count = 0
    func lineSnapshot(routeId: String) async throws -> IDFMPrimSnapshot {
        precondition(routeId == "IDFM:C01371")
        count += 1
        return snapshot([call()])
    }
}
enum CitywayLineScheduleService {
    static func dayKey(_ date: Date) -> String {
        IDFMPrimSnapshot.OfficialJourneyIdentity.serviceDay(for: date)
    }
    static func clock(from date: Date) -> String {
        let formatter = DateFormatter(); formatter.timeZone = TimeZone(identifier: "Europe/Paris")!
        formatter.dateFormat = "HH:mm"; return formatter.string(from: date)
    }
}
private actor IDFMRealtimeService {
    static let shared = IDFMRealtimeService()
    struct PreparedSnapshot {
        let snapshot: IDFMPrimSnapshot
        let matches: [IDFMPrimMatchedJourney]
        let nativeCourses: [IDFMGTFSNativeSchedule.NativeCourse]
    }
    func preload(routeId: String) async { _ = try? await IDFMPrimService.shared.lineSnapshot(routeId: routeId) }
    private struct Request {
        let continuation: CheckedContinuation<IDFMPrimSnapshot, Error>
        let update: (@Sendable (IDFMPrimSnapshot) async -> Void)?
        let preparedUpdate: (@Sendable (PreparedSnapshot) async -> Void)?
        let routeId: String
        let schedules: [CitywayLineSchedule]
        let direction: Int?
        var lastPublication: IDFMPrimSnapshot? = nil
    }
    private var pending: [Request] = []
    private(set) var preparations = 0
    func lineSnapshot(routeId: String, schedules: [CitywayLineSchedule], preferredTripID: Int?, preferredDirection: Int?, allowNativeCourses: Bool = false,
                      onUpdate: (@Sendable (IDFMPrimSnapshot) async -> Void)? = nil,
                      onPreparedUpdate: (@Sendable (PreparedSnapshot) async -> Void)? = nil) async throws -> IDFMPrimSnapshot {
        precondition(routeId == "IDFM:C01371")
        return try await withCheckedThrowingContinuation {
            pending.append(Request(continuation: $0, update: onUpdate, preparedUpdate: onPreparedUpdate,
                routeId: routeId, schedules: schedules, direction: preferredDirection))
        }
    }
    var count: Int { pending.count }
    var directions: [Int?] { pending.map(\.direction) }
    private func publish(_ value: IDFMPrimSnapshot, request: Request) async {
        preparations += 1
        let date = Date()
        let prepared = PreparedSnapshot(snapshot: value,
            matches: IDFMPrimMatcher.matches(snapshot: value, routeId: request.routeId,
                schedules: request.schedules, at: date),
            nativeCourses: IDFMGTFSNativeSchedule.nativeCourses(snapshot: value, routeId: request.routeId,
                metadata: request.schedules, at: date))
        await request.update?(value)
        await request.preparedUpdate?(prepared)
    }
    func publishFirst(_ value: IDFMPrimSnapshot? = nil) async {
        guard !pending.isEmpty else { return }
        let value = value ?? snapshot([call()])
        pending[0].lastPublication = value
        await publish(value, request: pending[0])
    }
    func completeFirst(_ value: IDFMPrimSnapshot? = nil) async {
        let request = pending.removeFirst()
        let value = value ?? request.lastPublication ?? snapshot([call()])
        if request.lastPublication.map({ $0.calls == value.calls && $0.fetchedAt == value.fetchedAt
            && $0.expiresAt == value.expiresAt }) != true {
            await publish(value, request: request)
        }
        request.continuation.resume(returning: value)
    }
}
@MainActor
private final class LinePollingHarness {
    struct Route { let networkId = "IDFM"; let routeId = "IDFM:C01371" }
    let route = Route()
    struct Bundle { var schedules: [Int: CitywayLineSchedule] }
    var bundle: Bundle? = Bundle(schedules: [1: IDFMPrimUIRegressionTests.schedule()])
    var scheduleVersion = 0
    var selectedDate = Date()
    var loadedDayKey: String? = CitywayLineScheduleService.dayKey(Date())
    var selectedTripId: Int?
    var citywayDirection = 1
    var currentTrip: CitywayScheduleTrip? { bundle?.schedules[citywayDirection]?.trips.first }
    var isToday = true
    var idfmPrimTask: Task<Void, Never>?
    var idfmPrimGeneration = 0
    var idfmPrimSnapshot: IDFMPrimSnapshot? {
        didSet { if idfmPrimSnapshot != nil { receivedSnapshots += 1 } }
    }
    var idfmPrimMatches: [IDFMPrimMatchedJourney] = []
    var idfmNativeCourses: [Int: IDFMGTFSNativeSchedule.NativeCourse] = [:]
    var idfmNativeVersion = 0
    var allowAutoLiveTrip = true
    var isLiveClock = true
    func ensureTripShapeMatcher() {}
    var currentIDFMPrimCalls: [Int: IDFMPrimCall] { [:] }
    var isIDFMRealtimeInitialLoading = false
    var receivedSnapshots = 0
    func invalidateIDFMRealtimeRows() {}
    func clearIDFMTimelineRail() {}
    func refreshIDFMTimelineRail(at date: Date = Date()) {}
    func adoptLiveTripIfNeeded() {}
    func start() { startIDFMRealtime() }
    func clear() { clearIDFMRealtime() }
    func select(direction: Int) { citywayDirection = direction; restartIDFMRealtimeForSelection() }
    func accept(_ snapshot: IDFMPrimSnapshot, at date: Date) { acceptIDFMRealtimeSnapshot(snapshot, at: date) }
    // EXTRACTED_POLL_TASK
}

@main
private enum IDFMPrimUIRegressionTests {
    static let referenceDate = now
    static var checks = 0
    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        precondition(condition(), message)
    }
    static func main() async {
        testBoardIdentityAndMissingAimed()
        testFreshnessAndFallback()
        testBoardLifecycle()
        testLineOverlayIdentityAndDirection()
        testStableGTFSCallIDCannotReviveOldForecast()
        testNativeSelectionSurvivesPauseWithoutRealtime()
        testExpectedOnlyCallOnIdentifiedCourse()
        testMeasuredDelayPresentationWithoutGPS()
        testLineStatus()
        testUnmatchedForecastAvailability()
        testSnapshotRetentionAfterFailure()
        await testPollingTaskLifecycle()
        await testPrefetchAndSelectionRestart()
        testPartialRefreshRetention()
        await testPartialCallbackRetention()
        await testPreparedCallbackRejectsOldGrid()
        await testPollingWaitsForSelectedServiceDay()
        print("PASS IDFM PRIM UI: \(checks) checks — actual production board, lifecycle selection, freshness, exact course/direction, dedup and theoretical fallback")
    }

    static func testMeasuredDelayPresentationWithoutGPS() {
        // Exact production presentation decision used by makeTimelineRowModels.
        // PRIM aimed times intentionally differ from Cityway's visible baseline.
        func date(_ raw: String) -> Date { ISO8601DateFormatter().date(from: raw)! }
        let cases: [(scheduled: String, aimed: String, expected: String, displayed: Int)] = [
            ("2026-09-27T05:23:00+02:00", "2026-09-27T05:23:40+02:00", "2026-09-27T05:26:04+02:00", 3),
            ("2026-09-27T05:25:00+02:00", "2026-09-27T05:25:38+02:00", "2026-09-27T05:27:02+02:00", 2),
            ("2026-09-27T05:26:00+02:00", "2026-09-27T05:26:06+02:00", "2026-09-27T05:25:58+02:00", -1),
            ("2026-09-27T05:23:00+02:00", "2026-09-27T05:23:30+02:00", "2026-09-27T05:23:22+02:00", 0),
            ("2026-09-27T05:26:00+02:00", "2026-09-27T05:26:06+02:00", "2026-09-27T05:32:06+02:00", 6),
            ("2026-09-27T23:59:00+02:00", "2026-09-27T23:59:58+02:00", "2026-09-28T00:02:04+02:00", 3),
            ("2026-09-28T00:00:00+02:00", "2026-09-28T00:00:06+02:00", "2026-09-27T23:59:58+02:00", -1),
        ]
        for sample in cases {
            let expected = date(sample.expected)
            let measured = call(aimed: date(sample.aimed), expected: expected)
            let raw = IDFMLineRealtimeOverlay.delay(measured)
            expect(IDFMLineRealtimeOverlay.displayedDelay(
                raw: raw, connected: false, primCall: measured, scheduledDate: date(sample.scheduled)
            ) == sample.displayed, "badge/color follow visible expected vs timetable minutes: \(sample.expected)")
            expect(IDFMLineRealtimeOverlay.expectedDate(measured) == expected,
                   "presentation does not round or mutate the exact PRIM instant")
        }
        let scheduled = date("2026-09-27T05:23:00+02:00")
        let expectedOnly = call(expected: date("2026-09-27T05:26:04+02:00"))
        expect(IDFMLineRealtimeOverlay.displayedDelay(raw: nil, connected: false, primCall: expectedOnly, scheduledDate: scheduled) == 3,
               "already identified row supplies its displayed reference even without PRIM aimed")
        expect(IDFMLineRealtimeOverlay.displayedDelay(raw: nil, connected: false, primCall: expectedOnly) == nil,
               "no timetable reference means no invented badge")
        var arrivalOnly = call(expected: nil)
        arrivalOnly.expectedArrival = expectedOnly.expectedDeparture
        expect(IDFMLineRealtimeOverlay.displayedDelay(raw: nil, connected: false, primCall: arrivalOnly, scheduledDate: scheduled) == 3,
               "arrival-only presentation compares the same expected event as its displayed clock")
        expect(IDFMLineRealtimeOverlay.displayedDelay(raw: 0, connected: false, primCall: nil) == nil,
               "non-PRIM disconnected zero retains its existing theoretical style")
        expect(IDFMLineRealtimeOverlay.displayedDelay(raw: 0, connected: true, primCall: nil) == 0,
               "other connected feeds preserve confirmed on-time state")
    }

    static func testLineStatus() {
        expect(IDFMLineRealtimeStatus.resolve(isToday: false, hasFreshCalls: false, isInitialLoading: false) == .theoretical,
               "another date has only theoretical status")
        expect(IDFMLineRealtimeStatus.resolve(isToday: true, hasFreshCalls: false, isInitialLoading: true) == .loading,
               "first request is visibly loading")
        expect(IDFMLineRealtimeStatus.resolve(isToday: true, hasFreshCalls: false, isInitialLoading: false) == .unavailable,
               "empty/failed request without usable stop forecasts remains unavailable")
        expect(IDFMLineRealtimeStatus.resolve(isToday: true, hasFreshCalls: true, isInitialLoading: false) == .live,
               "only fresh matched calls display live state")
        expect(IDFMLineRealtimeStatus.resolve(isToday: true, hasFreshCalls: false, isInitialLoading: false,
                                              hasUnmatchedForecasts: true) == .unmatched,
               "usable stop forecasts without a course identity are distinct from total unavailability")
        expect(IDFMLineRealtimeStatus.resolve(isToday: true, hasFreshCalls: true, isInitialLoading: true,
                                              hasUnmatchedForecasts: true) == .live,
               "matched forecasts take precedence over unmatched availability and a refresh")
        expect(IDFMLineRealtimeStatus.resolve(isToday: true, hasFreshCalls: false, isInitialLoading: true,
                                              hasUnmatchedForecasts: true) == .unmatched,
               "retained usable forecasts do not regress to initial loading")
        expect(IDFMLineRealtimeStatus.resolve(isToday: false, hasFreshCalls: true, isInitialLoading: true,
                                              isFinished: true, hasUnmatchedForecasts: true) == .theoretical,
               "another day never advertises today's retained realtime")
        expect(IDFMLineRealtimeStatus.resolve(isToday: true, hasFreshCalls: true, isInitialLoading: true,
                                              isFinished: true, hasUnmatchedForecasts: true) == .finished,
               "a finished course takes precedence over line forecast availability")
    }

    static func testUnmatchedForecastAvailability() {
        let grid = schedule()
        func available(_ snap: IDFMPrimSnapshot?, at date: Date = now) -> Bool {
            IDFMLineRealtimeOverlay.hasUnmatchedForecasts(
                snapshot: snap, routeId: route.routeId, stops: grid.stops, at: date
            )
        }
        let snap = snapshot([call()])
        expect(available(snap), "exact official line/quay with future expected-only time is usable availability")
        expect(!available(nil), "missing snapshot does not imply forecasts")
        expect(!available(snapshot([call(stop: "STIF:StopPoint:Q:999:")])),
               "same stop label at another official quay never advertises availability here")
        let otherLine = IDFMPrimCall(id: "other-line", journeyRef: "journey-b", lineRef: "STIF:Line::C00999:",
                                    stopRef: stopRef, stopName: "Bérault", destination: "La Défense",
                                    sourceRecordedAt: now.addingTimeInterval(-10),
                                    expectedDeparture: now.addingTimeInterval(120), monitored: true)
        expect(!available(snapshot([otherLine])), "same stop on another official line is excluded")
        expect(!available(snapshot([call(expected: now.addingTimeInterval(-1))])),
               "a source-fresh but already-passed expected event is not usable availability")
        expect(available(snapshot([call(expected: now)])), "a passage exactly now is still relevant")
        expect(!available(snapshot([call()], expires: now)), "expired envelope cannot report unmatched realtime")
        var stale = call()
        stale.sourceRecordedAt = now.addingTimeInterval(-121)
        expect(!available(snapshot([stale])), "a new envelope cannot refresh a stale source observation")
        stale.sourceRecordedAt = nil
        expect(!available(snapshot([stale])), "unknown source freshness is rejected")
        stale.sourceRecordedAt = now.addingTimeInterval(1)
        expect(!available(snapshot([stale])), "future source observation is rejected")
        var unmonitored = call()
        unmonitored.monitored = false
        expect(!available(snapshot([unmonitored])), "unmonitored data does not report realtime availability")
        var canceled = call()
        canceled.isCancelled = true
        expect(!available(snapshot([canceled])), "a canceled passage is not an upcoming forecast")
        var arrival = call(expected: nil)
        arrival.expectedArrival = now.addingTimeInterval(60)
        expect(available(snapshot([arrival])), "arrival-only forecast remains usable at its exact stop")
        var area = call(stop: "STIF:StopArea:SP:999:")
        area.expectedQuayRef = stopRef
        expect(available(snapshot([area])), "explicit official quay assignment allows area-level forecasts")
        let matches = IDFMPrimMatcher.matches(snapshot: snap, routeId: route.routeId, schedules: [grid], at: now)
        expect(matches.isEmpty, "availability alone never fabricates a scheduled course association")
        expect(IDFMLineRealtimeOverlay.calls(snapshot: snap, matches: matches, tripId: 456,
                                              direction: 1, at: now).isEmpty,
               "unmatched expected-only forecasts never populate the selected timeline")
        expect(grid.cells[1]?[456]?.realDate == nil, "availability check leaves timetable and delay baseline untouched")
    }

    static func testSnapshotRetentionAfterFailure() {
        let good = snapshot([call()])
        let kept = IDFMLineRealtimeOverlay.retainedAfterFailure(good, at: now)
        expect(kept?.calls == good.calls && kept?.fetchedAt == good.fetchedAt && kept?.expiresAt == good.expiresAt,
               "transient refresh failure retains valid data without extending envelope or source age")
        expect(IDFMLineRealtimeOverlay.retainedAfterFailure(nil, at: now) == nil,
               "first request failure has no snapshot to invent")
        expect(IDFMLineRealtimeOverlay.retainedAfterFailure(good, at: good.expiresAt) == nil,
               "retention stops at envelope expiry")
        let oldEnvelope = IDFMPrimSnapshot(calls: good.calls, fetchedAt: now.addingTimeInterval(-121),
                                           expiresAt: now.addingTimeInterval(60))
        expect(IDFMLineRealtimeOverlay.retainedAfterFailure(oldEnvelope, at: now) == nil,
               "future expiry cannot bypass maximum envelope age")
        var staleCall = call()
        staleCall.sourceRecordedAt = now.addingTimeInterval(-121)
        let sourceStale = snapshot([staleCall])
        let retainedStale = IDFMLineRealtimeOverlay.retainedAfterFailure(sourceStale, at: now)
        expect(retainedStale != nil && retainedStale?.freshCalls(at: now).isEmpty == true,
               "retaining an envelope never makes stale source calls fresh")
        expect(!IDFMLineRealtimeOverlay.hasUnmatchedForecasts(snapshot: retainedStale, routeId: route.routeId,
                                                             stops: schedule().stops, at: now),
               "retained stale observations cannot display unmatched realtime status")
        var nearExpiry = call()
        nearExpiry.sourceRecordedAt = now.addingTimeInterval(-119)
        let sourceAgesOut = IDFMLineRealtimeOverlay.retainedAfterFailure(snapshot([nearExpiry]), at: now.addingTimeInterval(2))
        expect(sourceAgesOut?.freshCalls(at: now.addingTimeInterval(2)).isEmpty == true,
               "source validity ages independently while a failed refresh retains the envelope")
    }

    @MainActor
    static func testPollingTaskLifecycle() async {
        let vm = LinePollingHarness()
        vm.start()
        expect(vm.isIDFMRealtimeInitialLoading, "initial request publishes loading before suspension")
        // Deterministic reproduction: the main actor changes the day before
        // the newly created task enters its first guard.
        vm.isToday = false
        for _ in 0..<20 { await Task.yield() }
        expect(vm.idfmPrimTask == nil && !vm.isIDFMRealtimeInitialLoading,
               "early day-change return releases completed handle so polling can restart")
        vm.isToday = true
        vm.start()
        for _ in 0..<1000 {
            if await IDFMRealtimeService.shared.count == 1 { break }
            await Task.yield()
        }
        let firstCount = await IDFMRealtimeService.shared.count
        expect(firstCount == 1, "polling restarted and issued request")
        vm.clear()
        vm.start()
        for _ in 0..<1000 {
            if await IDFMRealtimeService.shared.count == 2 { break }
            await Task.yield()
        }
        let replacementCount = await IDFMRealtimeService.shared.count
        expect(replacementCount == 2, "replacement request is independent of canceled old generation")
        await IDFMRealtimeService.shared.publishFirst()
        expect(vm.receivedSnapshots == 0, "progressive update from an old generation is ignored")
        await IDFMRealtimeService.shared.completeFirst()
        for _ in 0..<20 { await Task.yield() }
        expect(vm.idfmPrimTask != nil && vm.isIDFMRealtimeInitialLoading,
               "old canceled request cannot clear replacement handle or loading state")
        await IDFMRealtimeService.shared.publishFirst()
        let pendingBeforeFinal = await IDFMRealtimeService.shared.count
        let preparationsBeforeFinal = await IDFMRealtimeService.shared.preparations
        expect(vm.receivedSnapshots == 1 && !vm.isIDFMRealtimeInitialLoading && pendingBeforeFinal == 1,
               "a current progressive forecast displays before the secondary request finishes")
        await IDFMRealtimeService.shared.completeFirst()
        for _ in 0..<20 { await Task.yield() }
        expect(vm.receivedSnapshots == 1 && !vm.isIDFMRealtimeInitialLoading,
               "the final return does not duplicate its already published prepared callback")
        let preparationsAfterFinal = await IDFMRealtimeService.shared.preparations
        expect(preparationsAfterFinal == preparationsBeforeFinal,
               "returning an already prepared snapshot does not recompute course associations")
        vm.clear()
    }

    @MainActor
    static func testPrefetchAndSelectionRestart() async {
        let vm = LinePollingHarness()
        vm.bundle = nil
        let before = await IDFMPrimService.shared.count
        vm.start()
        for _ in 0..<1000 {
            if await IDFMPrimService.shared.count > before { break }
            await Task.yield()
        }
        let prefetched = await IDFMPrimService.shared.count
        let pendingWithoutGrid = await IDFMRealtimeService.shared.count
        expect(prefetched == before + 1 && pendingWithoutGrid == 0,
               "PRIM starts before Cityway's grid, while course matching still waits for the grid")
        vm.clear()
        vm.bundle = LinePollingHarness.Bundle(schedules: [1: schedule(), 2: schedule(direction: 2)])
        vm.start()
        for _ in 0..<1000 {
            if await IDFMRealtimeService.shared.count == 1 { break }
            await Task.yield()
        }
        await IDFMRealtimeService.shared.publishFirst()
        let retained = vm.idfmPrimSnapshot
        vm.select(direction: 2)
        expect(retained != nil && vm.idfmPrimSnapshot?.calls == retained?.calls
                && vm.idfmPrimSnapshot?.fetchedAt == retained?.fetchedAt
                && vm.idfmPrimSnapshot?.expiresAt == retained?.expiresAt,
               "selection keeps the existing line snapshot while restarting matching")
        for _ in 0..<1000 {
            if await IDFMRealtimeService.shared.count == 2 { break }
            await Task.yield()
        }
        let directions = await IDFMRealtimeService.shared.directions
        expect(directions == [1, 2], "direction change wakes a new request without waiting for the poll timer")
        let received = vm.receivedSnapshots
        await IDFMRealtimeService.shared.publishFirst()
        await IDFMRealtimeService.shared.completeFirst()
        for _ in 0..<20 { await Task.yield() }
        expect(vm.receivedSnapshots == received, "old course progress and completion cannot overwrite a changed selection")
        await IDFMRealtimeService.shared.publishFirst()
        await IDFMRealtimeService.shared.completeFirst()
        for _ in 0..<20 { await Task.yield() }
        expect(vm.receivedSnapshots == received + 1, "replacement direction receives one prepared publication, without duplicating the final return")
        vm.clear()
    }

    @MainActor
    static func testPartialRefreshRetention() {
        let first = call(aimed: now, expected: now.addingTimeInterval(120))
        let second = call(stop: "STIF:StopPoint:Q:22106:", aimed: now.addingTimeInterval(300),
                          expected: now.addingTimeInterval(420))
        let good = snapshot([first, second], expires: now.addingTimeInterval(50))
        let partial = snapshot([call("unmatched-provider-course")])
        let vm = LinePollingHarness()
        vm.accept(good, at: now)
        expect(vm.idfmPrimMatches.count == 1, "fixture starts from a genuinely identified selected course")
        let matches = vm.idfmPrimMatches
        vm.isIDFMRealtimeInitialLoading = true
        vm.accept(partial, at: now.addingTimeInterval(10))
        expect(vm.idfmPrimSnapshot?.calls == good.calls && vm.idfmPrimSnapshot?.fetchedAt == good.fetchedAt
                && vm.idfmPrimSnapshot?.expiresAt == good.expiresAt
                && vm.idfmPrimMatches.first?.journeyRef == matches.first?.journeyRef,
               "partial progressive/final response retains the selected course with its original collection and expiry")
        expect(!vm.isIDFMRealtimeInitialLoading, "retained fresh course does not return to initial loading")

        var changedFirst = first, changedSecond = second
        changedFirst.expectedDeparture = now.addingTimeInterval(180)
        changedSecond.expectedDeparture = now.addingTimeInterval(480)
        let changed = snapshot([changedFirst, changedSecond])
        vm.accept(changed, at: now.addingTimeInterval(11))
        expect(vm.idfmPrimSnapshot?.calls == changed.calls
                && vm.idfmPrimMatches.first?.callsByStopOrder[1]?.expectedDeparture == changedFirst.expectedDeparture,
               "a new matched forecast immediately replaces the retained one")

        vm.accept(good, at: now)
        vm.accept(partial, at: good.expiresAt)
        expect(vm.idfmPrimSnapshot?.calls == partial.calls && vm.idfmPrimMatches.isEmpty,
               "partial response replaces expired previous data; original snapshot TTL is never prolonged")
        var agingFirst = first, agingSecond = second
        agingFirst.sourceRecordedAt = now.addingTimeInterval(-119)
        agingSecond.sourceRecordedAt = now.addingTimeInterval(-119)
        vm.accept(snapshot([agingFirst, agingSecond]), at: now)
        vm.accept(partial, at: now.addingTimeInterval(2))
        expect(vm.idfmPrimSnapshot?.calls == partial.calls && vm.idfmPrimMatches.isEmpty,
               "operator observation expiry also ends retention even when the envelope is still valid")

        vm.accept(good, at: now)
        var cancellation = first
        cancellation.expectedDeparture = nil
        cancellation.isCancelled = true
        let cancelled = snapshot([cancellation])
        vm.accept(cancelled, at: now.addingTimeInterval(10))
        expect(vm.idfmPrimSnapshot?.calls == cancelled.calls,
               "a fresh cancellation for the already identified official journey cannot be hidden by its old forecast")
        expect(IDFMLineRealtimeOverlay.calls(snapshot: vm.idfmPrimSnapshot, matches: vm.idfmPrimMatches,
                                              tripId: 456, direction: 1, at: now.addingTimeInterval(10)).isEmpty,
               "partial cancellation cannot retain the old vehicle-position forecast")

        vm.accept(good, at: now)
        var staleCancellation = cancellation
        staleCancellation.sourceRecordedAt = now.addingTimeInterval(-121)
        vm.accept(snapshot([staleCancellation]), at: now)
        expect(vm.idfmPrimSnapshot?.calls == good.calls, "stale cancellation cannot erase a fresh identified journey")
        var unrelatedCancellation = call("other-journey", aimed: now, expected: nil)
        unrelatedCancellation.isCancelled = true
        vm.accept(snapshot([unrelatedCancellation]), at: now)
        expect(vm.idfmPrimSnapshot?.calls == good.calls, "another journey's cancellation is not applied to this course")

        vm.citywayDirection = 2
        vm.accept(partial, at: now.addingTimeInterval(10))
        expect(vm.idfmPrimSnapshot?.calls == partial.calls && vm.idfmPrimMatches.isEmpty,
               "forecasts belonging only to the old direction do not prevent the new direction from updating")
    }

    @MainActor
    static func testPartialCallbackRetention() async {
        let live = Date(), vm = LinePollingHarness()
        vm.bundle = LinePollingHarness.Bundle(schedules: [1: schedule(offset: live.timeIntervalSince(now))])
        var first = call(aimed: live, expected: live.addingTimeInterval(120))
        var second = call(stop: "STIF:StopPoint:Q:22106:", aimed: live.addingTimeInterval(300),
                          expected: live.addingTimeInterval(420))
        first.sourceRecordedAt = live.addingTimeInterval(-1)
        second.sourceRecordedAt = first.sourceRecordedAt
        let full = IDFMPrimSnapshot(calls: [first, second], fetchedAt: live, expiresAt: live.addingTimeInterval(45))
        var unmatched = call("partial-provider", expected: live.addingTimeInterval(150))
        unmatched.sourceRecordedAt = first.sourceRecordedAt
        let partial = IDFMPrimSnapshot(calls: [unmatched], fetchedAt: live, expiresAt: live.addingTimeInterval(60))
        vm.start()
        for _ in 0..<1000 {
            if await IDFMRealtimeService.shared.count == 1 { break }
            await Task.yield()
        }
        await IDFMRealtimeService.shared.publishFirst(full)
        expect(vm.idfmPrimMatches.count == 1, "actual polling callback accepts the initially matched current course")
        await IDFMRealtimeService.shared.publishFirst(partial)
        expect(vm.idfmPrimSnapshot?.calls == full.calls && vm.idfmPrimMatches.count == 1,
               "actual progressive callback does not flash the selected course back to theory on a partial response")
        await IDFMRealtimeService.shared.completeFirst(partial)
        for _ in 0..<20 { await Task.yield() }
        expect(vm.idfmPrimSnapshot?.calls == full.calls && vm.idfmPrimSnapshot?.expiresAt == full.expiresAt,
               "actual final response also retains the prior course without extending expiry")
        vm.clear()
    }

    @MainActor
    static func testPreparedCallbackRejectsOldGrid() async {
        let live = Date(), vm = LinePollingHarness()
        vm.bundle = .init(schedules: [1: schedule(offset: live.timeIntervalSince(now))])
        func response(offset: TimeInterval) -> IDFMPrimSnapshot {
            var first = call(aimed: live.addingTimeInterval(offset),
                             expected: live.addingTimeInterval(offset + 60))
            var second = call(stop: "STIF:StopPoint:Q:22106:",
                aimed: live.addingTimeInterval(offset + 300),
                expected: live.addingTimeInterval(offset + 360))
            first.sourceRecordedAt = live
            second.sourceRecordedAt = live
            return .init(calls: [first, second], fetchedAt: live, expiresAt: live.addingTimeInterval(60))
        }
        vm.start()
        for _ in 0..<1000 {
            if await IDFMRealtimeService.shared.count == 1 { break }
            await Task.yield()
        }
        vm.bundle = .init(schedules: [1: schedule(offset: live.timeIntervalSince(now) + 600)])
        vm.scheduleVersion += 1
        await IDFMRealtimeService.shared.publishFirst(response(offset: 0))
        expect(vm.receivedSnapshots == 0 && vm.idfmPrimMatches.isEmpty,
               "prepared associations for an old grid cannot be applied after the grid changes")
        await IDFMRealtimeService.shared.completeFirst(response(offset: 0))
        for _ in 0..<1000 {
            if await IDFMRealtimeService.shared.count == 1 { break }
            await Task.yield()
        }
        expect(vm.receivedSnapshots == 0,
               "the old raw return cannot bypass the prepared callback's grid-version check")
        let current = response(offset: 600)
        await IDFMRealtimeService.shared.publishFirst(current)
        expect(vm.receivedSnapshots == 1 && vm.idfmPrimMatches.count == 1,
               "the next request prepares and publishes associations against the replacement grid")
        let beforeReturn = await IDFMRealtimeService.shared.preparations
        await IDFMRealtimeService.shared.completeFirst(current)
        for _ in 0..<20 { await Task.yield() }
        let afterReturn = await IDFMRealtimeService.shared.preparations
        expect(vm.receivedSnapshots == 1 && beforeReturn == afterReturn,
               "the prepared current-grid response publishes once and is not rematched on final return")
        vm.clear()
    }

    @MainActor
    static func testPollingWaitsForSelectedServiceDay() async {
        let vm = LinePollingHarness(), live = Date()
        let previousDay = CitywayLineScheduleService.dayKey(live.addingTimeInterval(-86400))
        let selectedDay = CitywayLineScheduleService.dayKey(vm.selectedDate)
        vm.loadedDayKey = previousDay
        let preloadBefore = await IDFMPrimService.shared.count
        vm.start()
        for _ in 0..<1000 {
            if await IDFMPrimService.shared.count > preloadBefore { break }
            await Task.yield()
        }
        try? await Task.sleep(nanoseconds: 550_000_000)
        let pendingWrongDay = await IDFMRealtimeService.shared.count
        let preloadAfter = await IDFMPrimService.shared.count
        expect(preloadAfter > preloadBefore && pendingWrongDay == 0,
               "a stale visible grid may preload the line feed but cannot request course associations for the wrong day")
        expect(vm.idfmPrimTask != nil && vm.receivedSnapshots == 0,
               "polling remains alive while waiting for the selected service day's grid")
        vm.loadedDayKey = selectedDay
        for _ in 0..<100 {
            if await IDFMRealtimeService.shared.count == 1 { break }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let pendingCorrectDay = await IDFMRealtimeService.shared.count
        expect(pendingCorrectDay == 1,
               "loading the correct service day resumes the existing poll without a manual restart")
        var value = call(expected: live.addingTimeInterval(90))
        value.sourceRecordedAt = live
        let fresh = IDFMPrimSnapshot(calls: [value], fetchedAt: live, expiresAt: live.addingTimeInterval(60))
        vm.loadedDayKey = previousDay
        await IDFMRealtimeService.shared.publishFirst(fresh)
        expect(vm.receivedSnapshots == 0,
               "a callback cannot publish if the loaded service day changed while its request was in flight")
        vm.loadedDayKey = selectedDay
        await IDFMRealtimeService.shared.publishFirst(fresh)
        expect(vm.receivedSnapshots == 1 && vm.idfmPrimSnapshot?.calls == fresh.calls,
               "the current prepared callback is accepted once the selected service day is loaded")
        await IDFMRealtimeService.shared.completeFirst(fresh)
        for _ in 0..<20 { await Task.yield() }
        expect(vm.receivedSnapshots == 1,
               "resuming after the day guard still publishes only once, through the prepared callback")
        vm.clear()
    }

    static func testBoardIdentityAndMissingAimed() {
        let raw = call()
        let other = theoretical("IDFM:C00999")
        let result = board(snapshot([raw, raw]), theory: [theoretical(), other])
        expect(result.count == 2, "duplicate PRIM occurrence + its unresolved Cityway equivalent must not double the board")
        let live = result.first!
        expect(live.isPrimRealtime && live.routeId == route.routeId, "full exact line identity")
        expect(live.tripId.hasPrefix("PRIM|") && live.tripId != "cityway-456", "no invented Cityway trip match")
        expect(live.routeShortName == "1" && live.routeType == 1 && live.routeColorHex == "FFCC00"
               && live.badgeMode == "Métro" && live.displayRouteName == "1",
               "catalogue presentation retains the IDFM pictogram mode and bare line number")
        expect(live.primExpectedDate == raw.expectedDeparture && live.secondsFromNow(now: now) == 123, "expected-only passage retains exact seconds")
        expect(live.effectiveDisplay == "00:01", "Paris midnight prediction independent of device timezone")
        expect(live.rt == .theoretical && live.delayMinutes == 0, "no aimed means no invented on-time or delay")
        expect(!live.isAtStop && result.last == other, "no fictitious GPS; unrelated line retains theory")
        expect(board(snapshot([raw, call("journey-b")])).count == 2, "different real journeys at identical times remain distinct")
        expect(board(snapshot([call(stop: "STIF:StopPoint:Q:999:")])).first?.isPrimRealtime == false,
               "other platform is not accepted through name proximity")
        var delayed = call(aimed: now.addingTimeInterval(3))
        expect(board(snapshot([delayed])).first?.rt == .delayed(2), "delay only from paired aimed/expected")
        delayed.actualDeparture = now.addingTimeInterval(-1)
        expect(board(snapshot([delayed])).first?.isPrimRealtime == false, "already departed event is not next departure")
        var arrival = call(expected: nil)
        arrival.expectedArrival = now.addingTimeInterval(61)
        expect(board(snapshot([arrival])).first?.secondsFromNow(now: now) == 61, "arrival-only next passage remains usable")
        var canceled = call(aimed: now.addingTimeInterval(60), expected: nil)
        canceled.isCancelled = true
        expect(board(snapshot([canceled])).first?.rt == .cancelled(nil), "explicit cancellation requires no invented expected time")
    }

    static func testFreshnessAndFallback() {
        expect(board(nil) == [theoretical()], "network failure clears overlay to exact theoretical baseline")
        expect(board(snapshot([call()], expires: now)) == [theoretical()], "expired snapshot is theoretical")
        expect(board(snapshot([call()]), at: now.addingTimeInterval(91)) == [theoretical()], "clock tick invalidates predictions without network update")
        var stale = call()
        stale.sourceRecordedAt = now.addingTimeInterval(-121)
        expect(board(snapshot([stale])) == [theoretical()], "recent download does not refresh old source observation")
        stale.sourceRecordedAt = nil
        expect(board(snapshot([stale])) == [theoretical()], "missing observation freshness is unknown")
        stale.sourceRecordedAt = now.addingTimeInterval(1)
        expect(board(snapshot([stale])) == [theoretical()], "future source timestamp rejected")
        stale = call()
        stale.monitored = false
        expect(board(snapshot([stale])) == [theoretical()], "unmonitored forecast cannot be marked live")
        expect(board(snapshot([call(expected: now.addingTimeInterval(-31))])) == [theoretical()], "passed predictions fall back")
    }

    static func testBoardLifecycle() {
        var selection = BoardSelection()
        expect(selection.result.first?.isPrimRealtime == true, "active live board uses PRIM")
        selection.scenePhase = .background
        expect(selection.result == selection.allDepartures, "background view does not expose cached live state")
        selection.scenePhase = .active
        selection.isLiveNowSearch = false
        expect(selection.result == selection.allDepartures, "dated/time-specific query retains theoretical schedule")
        selection.isLiveNowSearch = true
        selection.usesPrototypeGTFS = true
        expect(selection.result == selection.allDepartures, "published IDFM board must not be replaced with legacy PRIM rows")
        selection.usesPrototypeGTFS = false
        selection.isIDFM = false
        expect(selection.result == selection.allDepartures, "other networks unchanged")
    }

    static func schedule(direction: Int = 1, offset: TimeInterval = 0) -> CitywayLineSchedule {
        let stops = [22105, 22106].enumerated().map { index, id in
            CitywayScheduleStop(id: id + 10000, logicalId: nil, code: "IDFM:\(id)", name: "Stop",
                                locality: nil, latitude: 48.8, longitude: 2.4, order: index + 1,
                                isFirst: index == 0, isLast: index == 1)
        }
        let cells = Dictionary(uniqueKeysWithValues: stops.enumerated().map { index, stop in
            (stop.order, [456: CitywayScheduleCell(date: now.addingTimeInterval(offset + Double(index * 300)),
                                                 displayTime: "23:59", isCanceled: false, isDisrupted: false)])
        })
        return CitywayLineSchedule(direction: direction, directionName: "Direction", stops: stops,
                                   trips: [CitywayScheduleTrip(id: 456, destination: "Terminus", firstDate: now)], cells: cells)
    }

    static func testLineOverlayIdentityAndDirection() {
        let first = call(aimed: now, expected: now.addingTimeInterval(120))
        let second = call(stop: "STIF:StopPoint:Q:22106:", aimed: now.addingTimeInterval(300), expected: now.addingTimeInterval(420))
        let snap = snapshot([first, second])
        let schedules = [schedule(), schedule(direction: 2, offset: 60)]
        let pristine = schedules
        let matches = IDFMPrimMatcher.matches(snapshot: snap, routeId: route.routeId, schedules: schedules, at: now)
        expect(matches.count == 1 && matches[0].direction == 1, "two exact observations identify only correct direction")
        let overlay = IDFMLineRealtimeOverlay.calls(snapshot: snap, matches: matches, tripId: 456, direction: 1, at: now)
        expect(overlay.count == 2, "matched observations reach exact stop orders")
        expect(IDFMLineRealtimeOverlay.expectedDate(overlay[1]!) == first.expectedDeparture, "exact predicted timestamp preserved")
        expect(IDFMLineRealtimeOverlay.delay(overlay[1]!) == 2, "paired delay")
        expect(IDFMLineRealtimeOverlay.calls(snapshot: snap, matches: matches, tripId: 456, direction: 2, at: now).isEmpty,
               "same integer trip ID in opposite direction never inherits overlay")
        expect(IDFMLineRealtimeOverlay.calls(snapshot: snap, matches: matches, tripId: 999, direction: 1, at: now).isEmpty, "wrong course remains theoretical")
        expect(IDFMLineRealtimeOverlay.calls(snapshot: snap, matches: matches, tripId: 456, direction: 1, at: now.addingTimeInterval(91)).isEmpty,
               "expired map forecasts disappear")
        expect(IDFMLineRealtimeOverlay.calls(snapshot: nil, matches: matches, tripId: 456, direction: 1, at: now).isEmpty, "map errors clear the overlay")
        expect(IDFMLineRealtimeOverlay.calls(snapshot: snap, matches: matches + matches, tripId: 456, direction: 1, at: now).isEmpty, "ambiguous overlay rejected defensively")
        expect(IDFMPrimMatcher.matches(snapshot: snapshot([first]), routeId: route.routeId, schedules: schedules, at: now).isEmpty,
               "single nearby stop never links a course")
        expect(IDFMPrimMatcher.matches(snapshot: snap, routeId: route.routeId, schedules: [schedule(), schedule(direction: 2)], at: now).isEmpty,
               "identical schedules in both directions are ambiguous")
        var shifted = first
        // Cityway publishes whole minutes; a different minute must still fail
        // instead of choosing the nearest train's theoretical departure.
        shifted.aimedDeparture = now.addingTimeInterval(90)
        expect(IDFMPrimMatcher.matches(snapshot: snapshot([shifted, second]), routeId: route.routeId, schedules: schedules, at: now).isEmpty,
               "no nearest-time matching across published minutes")
        expect(IDFMPrimMatcher.matches(snapshot: snapshot([call(), call(stop: second.stopRef)]), routeId: route.routeId, schedules: schedules, at: now).isEmpty,
               "expected-only stop passages never become a Cityway course")
        expect(schedules == pristine && schedules[0].cells[1]?[456]?.realDate == nil, "presentation does not contaminate theoretical cache")
    }

    static func testExpectedOnlyCallOnIdentifiedCourse() {
        let base = schedule()
        let third = CitywayScheduleStop(id: 32107, logicalId: nil, code: "IDFM:22107", name: "Terminus",
                                       locality: nil, latitude: 48.8, longitude: 2.4, order: 3,
                                       isFirst: false, isLast: true)
        let scheduled = now.addingTimeInterval(600)
        var cells = base.cells
        cells[3] = [456: CitywayScheduleCell(date: scheduled, displayTime: "00:09",
                                           isCanceled: false, isDisrupted: false)]
        let grid = CitywayLineSchedule(direction: 1, directionName: base.directionName,
                                      stops: base.stops + [third], trips: base.trips, cells: cells)
        let anchors = [call(aimed: now), call(stop: "STIF:StopPoint:Q:22106:", aimed: now.addingTimeInterval(300))]
        for minutes in [-2, 0, 3] {
            let expected = scheduled.addingTimeInterval(Double(minutes * 60 + 15))
            let prediction = call(stop: "STIF:StopPoint:Q:22107:", expected: expected)
            let snap = snapshot(anchors + [prediction])
            let matches = IDFMPrimMatcher.matches(snapshot: snap, routeId: route.routeId, schedules: [grid], at: now)
            let overlay = IDFMLineRealtimeOverlay.calls(snapshot: snap, matches: matches, tripId: 456, direction: 1, at: now)
            expect(overlay[3]?.id == prediction.id, "identified course carries its expected-only third stop to the timeline")
            let matchedCall = overlay[3]!
            expect(IDFMLineRealtimeOverlay.expectedDate(matchedCall) == expected,
                   "timeline receives precise real time without a synthetic aimed timestamp")
            expect(IDFMLineRealtimeOverlay.displayedDelay(raw: nil, connected: false,
                   primCall: matchedCall, scheduledDate: scheduled) == minutes,
                   "identified third stop displays signed delay \(minutes) without GPS, across midnight")
            expect(IDFMLineRealtimeOverlay.calls(snapshot: snap, matches: matches, tripId: 456,
                   direction: 1, at: now.addingTimeInterval(91)).isEmpty,
                   "enriched timeline times and badges expire with their source snapshot")
        }
        expect(grid.cells[3]?[456]?.realDate == nil, "enrichment leaves the shared theoretical grid unchanged")
    }

    static func testStableGTFSCallIDCannotReviveOldForecast() {
        var original = IDFMPrimCall(id: "gtfs:IDFM:course-a|2026-09-27|22105|1",
            journeyRef: "gtfs:IDFM:course-a", lineRef: lineRef, stopRef: stopRef,
            stopName: "Bérault", destination: "La Défense",
            expectedDeparture: now.addingTimeInterval(180), monitored: true)
        original.source = .idfmGTFS
        original.collectionFetchedAt = now
        original.collectionExpiresAt = now.addingTimeInterval(45)
        original.feedTimestamp = now
        original.serviceDay = "2026-09-27"
        original.order = 1
        let oldMatch = IDFMPrimMatchedJourney(tripId: -456, direction: 1,
            journeyRef: original.journeyRef, callsByStopOrder: [2: original])
        let oldSnapshot = IDFMPrimSnapshot(calls: [original], fetchedAt: now,
                                         expiresAt: original.collectionExpiresAt!)
        expect(IDFMLineRealtimeOverlay.calls(snapshot: oldSnapshot, matches: [oldMatch],
            tripId: -456, direction: 1, at: now)[2] == original,
            "a current native course uses its original prediction")

        var updated = original
        updated.expectedDeparture = now.addingTimeInterval(240)
        updated.collectionFetchedAt = now.addingTimeInterval(30)
        updated.collectionExpiresAt = now.addingTimeInterval(90)
        updated.feedTimestamp = now.addingTimeInterval(30)
        let refreshed = IDFMPrimSnapshot(calls: [updated], fetchedAt: updated.collectionFetchedAt!,
                                        expiresAt: updated.collectionExpiresAt!)
        expect(updated.id == original.id && updated != original,
               "the producer reuses occurrence IDs when its forecast or collection changes")
        for offset: TimeInterval in [30, 46] {
            expect(IDFMLineRealtimeOverlay.calls(snapshot: refreshed, matches: [oldMatch],
                tripId: -456, direction: 1, at: now.addingTimeInterval(offset)).isEmpty,
                "a stable ID in a new snapshot cannot reuse the old ETA or extend its original validity")
        }
        let updatedMatch = IDFMPrimMatchedJourney(tripId: -456, direction: 1,
            journeyRef: updated.journeyRef, callsByStopOrder: [2: updated])
        expect(IDFMLineRealtimeOverlay.calls(snapshot: refreshed, matches: [updatedMatch],
            tripId: -456, direction: 1, at: now.addingTimeInterval(46))[2] == updated,
            "a rematched current native course displays the replacement ETA and collection")
        updated.expectedDeparture = original.expectedDeparture
        let unchangedETA = IDFMPrimSnapshot(calls: [updated], fetchedAt: updated.collectionFetchedAt!,
                                           expiresAt: updated.collectionExpiresAt!)
        expect(IDFMLineRealtimeOverlay.calls(snapshot: unchangedETA, matches: [oldMatch],
            tripId: -456, direction: 1, at: now.addingTimeInterval(46)).isEmpty,
               "even an unchanged ETA cannot silently revive an expired match through its stable ID")
    }

    @MainActor
    static func testNativeSelectionSurvivesPauseWithoutRealtime() {
        var calls: [IDFMPrimCall] = []
        for journey in ["a", "b"] {
            for (index, ref) in [stopRef, "STIF:StopPoint:Q:22106:"].enumerated() {
                var value = IDFMPrimCall(id: "gtfs:IDFM:pause-\(journey)|\(index)",
                    journeyRef: "gtfs:IDFM:pause-\(journey)", lineRef: lineRef, stopRef: ref,
                    stopName: "Stop", destination: "Terminus",
                    expectedDeparture: now.addingTimeInterval(Double(30 + index * 180)), monitored: true)
                value.source = .idfmGTFS
                value.collectionFetchedAt = now
                value.collectionExpiresAt = now.addingTimeInterval(60)
                value.feedTimestamp = now
                value.serviceDay = "2026-09-27"
                value.order = index
                calls.append(value)
            }
        }
        let live = IDFMPrimSnapshot(calls: calls, fetchedAt: now, expiresAt: now.addingTimeInterval(60))
        let vm = LinePollingHarness()
        vm.accept(live, at: now)
        expect(vm.idfmNativeCourses.count == 2, "the production adapter creates two independent native courses")
        let chosen = vm.idfmNativeCourses.values.first { $0.journeyRef == "gtfs:IDFM:pause-a" }!
        vm.selectedTripId = chosen.tripID
        vm.allowAutoLiveTrip = false
        expect(IDFMLineRealtimeOverlay.calls(snapshot: vm.idfmPrimSnapshot, matches: vm.idfmPrimMatches,
            tripId: chosen.tripID, direction: chosen.schedule.direction, at: now).count == 2,
            "the selected native course starts with two usable forecasts")
        let oldVersion = vm.idfmNativeVersion, oldGeneration = vm.idfmPrimGeneration
        vm.clear()
        expect(vm.idfmNativeCourses.count == 1 && vm.idfmNativeCourses[chosen.tripID]?.schedule == chosen.schedule,
               "a lifecycle pause retains only the chosen native identity and its timeline rows")
        expect(vm.selectedTripId == chosen.tripID && !vm.allowAutoLiveTrip,
               "pausing does not select a different theoretical course or unlock the manual selection")
        expect(vm.idfmPrimSnapshot == nil && vm.idfmPrimMatches.isEmpty,
               "retained native rows do not retain a live snapshot or live matches")
        expect(IDFMLineRealtimeOverlay.calls(snapshot: vm.idfmPrimSnapshot, matches: vm.idfmPrimMatches,
            tripId: chosen.tripID, direction: chosen.schedule.direction, at: now).isEmpty,
            "a paused native course cannot display a live time or vehicle from retained metadata")
        expect(vm.idfmNativeVersion == oldVersion + 1 && vm.idfmPrimGeneration == oldGeneration + 1,
               "pausing invalidates the selected-course caches and prior request generation")
        vm.selectedTripId = 456
        vm.clear()
        expect(vm.idfmNativeCourses.isEmpty,
               "when the selected course is Cityway no unselected native course survives the pause")
    }
}

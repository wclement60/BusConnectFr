// Run with run_native_app_tracking_tests.py against the real tracker implementation.
// Clock, authentication, analytics and transport are in-memory; no network or disk state.
import Foundation

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message)
}

enum ScenePhase { case active, inactive, background }
enum AdminDestination: String { case onlineUsers }

@MainActor
final class AuthStore {
    struct User { let id: String }
    static let shared = AuthStore()
    var currentUser: User?
}

@MainActor
final class GoogleAnalyticsService {
    static let shared = GoogleAnalyticsService()
    var screens: [String] = []
    var users: [String?] = []
    func logScreenView(_ screen: String) { screens.append(screen) }
    func syncUserId(_ userId: String?) { users.append(userId) }
}

@MainActor
final class TrackingTestClock {
    struct Sleeper {
        let deadline: Date
        let continuation: CheckedContinuation<Void, Error>
    }
    var date = Date(timeIntervalSince1970: 0)
    var sleepers: [UUID: Sleeper] = [:]

    func sleep(_ seconds: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    sleepers[id] = .init(deadline: date.addingTimeInterval(seconds), continuation: continuation)
                }
            }
        } onCancel: {
            Task { @MainActor in
                self.sleepers.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
            }
        }
    }

    func advance(_ seconds: TimeInterval) async {
        await settle()
        date = date.addingTimeInterval(seconds)
        let due = sleepers.filter { $0.value.deadline <= date }
        for (id, sleeper) in due {
            sleepers.removeValue(forKey: id)
            sleeper.continuation.resume()
        }
        await settle()
    }

    func settle() async {
        for _ in 0..<40 { await Task.yield() }
    }
}

@MainActor
final class SupabaseService {
    struct Request {
        let rpc: String
        let userId: String?
        let status: String?
        let screen: String?
        let timestamp: Date
    }
    enum Failure: Error { case offline }
    static let shared = SupabaseService()
    var userJwt: String? { get async { nil } }
    var requests: [Request] = []
    var completed: [Request] = []
    var failuresRemaining = 0
    var holdNext = false
    var heldRequest: CheckedContinuation<Void, Never>?
    var clock = TrackingTestClock()

    func rpcVoid(_ rpc: String, params: [String: Any]) async throws {
        require(params["p_guest_token"] is NSNull, "The tracker must never send guest identity")
        let request = Request(rpc: rpc, userId: params["p_user_id"] as? String,
                              status: params["p_status"] as? String,
                              screen: params["p_screen"] as? String, timestamp: clock.date)
        requests.append(request)
        if holdNext {
            holdNext = false
            // Deliberately ignores cancellation to model a server that already received a write.
            await withCheckedContinuation { heldRequest = $0 }
        }
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            throw Failure.offline
        }
        completed.append(request)
    }

    func release() {
        heldRequest?.resume()
        heldRequest = nil
    }

    func reset(clock: TrackingTestClock) {
        require(heldRequest == nil, "The previous test must release held requests")
        self.clock = clock
        requests = []
        completed = []
        failuresRemaining = 0
        holdNext = false
        AuthStore.shared.currentUser = nil
        GoogleAnalyticsService.shared.screens = []
        GoogleAnalyticsService.shared.users = []
    }
}

extension NativeAppTrackingStore {
    fileprivate static func make(clock: TrackingTestClock) -> NativeAppTrackingStore {
        .init(liveSender: NativeAppLivePresenceSender(now: { clock.date }, sleep: { try await clock.sleep($0) }, credentials: { nil }, guestToken: { UUID(uuidString: "78d787e6-d776-4080-bfcc-ffb1f08078ec")! }, transport: { _ in throw SupabaseService.Failure.offline }, jitter: { 0 }), now: { clock.date }, sleep: { try await clock.sleep($0) })
    }

    fileprivate func finishForTest() {
        liveSender.stop()
        isRunning = false
        cancelHeartbeat()
        requestTask?.cancel()
        memberId = nil
        pendingAway = false
        pendingDisconnect = nil
        identityGeneration += 1
    }
}

@main
struct NativeAppTrackingRegressionTests {
    @MainActor
    static func main() async {
        await guestAndCoalescing()
        await lifecycle()
        await failureBackoff()
        await logoutOrdering()
        await identitySwitch()
        await cancelledTimer()
        await backgroundLaunch()
        print("NativeAppTracking regression checks passed: guests, 90s budget, screen coalescing, lifecycle, backoff, logout, identity races.")
    }

    @MainActor
    static func fixture() -> (NativeAppTrackingStore, TrackingTestClock, SupabaseService) {
        let clock = TrackingTestClock()
        let transport = SupabaseService.shared
        transport.reset(clock: clock)
        return (.make(clock: clock), clock, transport)
    }

    @MainActor
    static func guestAndCoalescing() async {
        let (store, clock, transport) = fixture()
        defer { store.finishForTest() }
        store.start()
        store.setScreen("/app/home")
        store.handleScenePhase(.active)
        await clock.advance(1_000)
        require(transport.requests.isEmpty, "Guests must produce zero Supabase presence requests")
        require(GoogleAnalyticsService.shared.screens == ["/app/home"], "Existing GA screen calls must remain")

        AuthStore.shared.currentUser = .init(id: "member-a")
        store.handleUserDidSignIn(userId: "member-a")
        store.start()
        store.handleUserDidSignIn(userId: "member-a")
        await clock.settle()
        require(transport.requests.count == 1, "Repeated login/profile callbacks must share one initial ping")
        require(transport.requests[0].userId == "member-a", "Only the authenticated member may be reported")
        for page in 0..<100 {
            store.setScreen("/app/page/\(page)")
            store.recordActivity()
        }
        for _ in 0..<10 {
            store.handleScenePhase(.inactive)
            store.handleScenePhase(.active)
            store.handleUserDidSignIn(userId: "member-a")
        }
        await clock.settle()
        require(transport.requests.count == 1, "Rapid navigation and lifecycle events must not emit extra pings")
        await clock.advance(89)
        require(transport.requests.count == 1, "A normal member ping must wait at least 90 seconds")
        await clock.advance(1)
        require(transport.requests.count == 2, "Heartbeat must run after 90 seconds")
        require(transport.requests[1].screen == "/app/page/99", "Heartbeat must send the latest coalesced screen")
        store.refreshAnalyticsScreen()
        require(GoogleAnalyticsService.shared.screens.last == "/app/page/99", "GA consent refresh must use the current screen")
    }

    @MainActor
    static func lifecycle() async {
        let (store, clock, transport) = fixture()
        defer { store.finishForTest() }
        AuthStore.shared.currentUser = .init(id: "member-a")
        store.start()
        await clock.settle()
        store.handleScenePhase(.inactive)
        await clock.advance(900)
        require(transport.requests.count == 1, "Inactive system sheets must neither end nor keep pinging a session")
        store.handleScenePhase(.active)
        await clock.settle()
        require(transport.requests.count == 2, "An overdue heartbeat must resume when the app becomes active")
        store.handleScenePhase(.background)
        store.handleScenePhase(.background)
        await clock.settle()
        require(transport.requests.count == 3 && transport.requests.last?.status == "away", "Background must add one away request")
        await clock.advance(10)
        store.handleScenePhase(.active)
        store.setScreen("/app/latest-after-switch")
        await clock.settle()
        require(transport.requests.count == 3, "A brief app switch must preserve the heartbeat deadline")
        store.handleScenePhase(.background)
        await clock.settle()
        require(transport.requests.count == 3, "Repeated background transitions without a new online ping must not flood away writes")
        await clock.advance(1_000)
        require(transport.requests.count == 3, "Background time must produce no periodic traffic")
        store.handleScenePhase(.active)
        await clock.settle()
        require(transport.requests.last?.screen == "/app/latest-after-switch", "Resumption must retain the newest screen")
        store.stop()
        await clock.settle()
        let count = transport.requests.count
        await clock.advance(1_000)
        require(transport.requests.count == count, "Stopped tracking must produce no periodic traffic")
        store.start()
        await clock.settle()
        require(transport.requests.count == count + 1, "Tracking must restart after a stop")
    }

    @MainActor
    static func failureBackoff() async {
        let (store, clock, transport) = fixture()
        defer { store.finishForTest() }
        AuthStore.shared.currentUser = .init(id: "member-a")
        transport.failuresRemaining = 3
        store.start()
        await clock.settle()
        require(transport.requests.count == 1, "First ping should be attempted")
        await clock.advance(20)
        store.handleScenePhase(.inactive)
        store.handleScenePhase(.active)
        await clock.settle()
        await clock.advance(69)
        require(transport.requests.count == 1, "Lifecycle events must not reset a failed request's backoff")
        await clock.advance(1)
        require(transport.requests.count == 2, "First failure retries after 90 seconds")
        await clock.advance(179)
        require(transport.requests.count == 2, "Second failure waits 180 seconds")
        await clock.advance(1)
        require(transport.requests.count == 3, "Second retry must execute at 180 seconds")
        await clock.advance(299)
        require(transport.requests.count == 3, "Further failures wait 300 seconds")
        await clock.advance(1)
        require(transport.requests.count == 4 && transport.completed.count == 1, "Backoff must cap at 300 seconds and recover")
        await clock.advance(90)
        require(transport.requests.count == 5, "Successful recovery must restore the 90-second interval")
    }

    @MainActor
    static func logoutOrdering() async {
        let (store, clock, transport) = fixture()
        defer { store.finishForTest() }
        AuthStore.shared.currentUser = .init(id: "member-a")
        transport.holdNext = true
        store.start()
        await clock.settle()
        require(transport.heldRequest != nil, "The online request must be in flight")
        store.handleUserDidSignOut()
        AuthStore.shared.currentUser = nil
        await clock.advance(500)
        require(transport.requests.count == 1, "Logout must wait for an in-flight online write")
        transport.release()
        await clock.settle()
        require(transport.requests.count == 2, "Logout must send one final disconnect")
        require(transport.requests.last?.rpc == "tum_native_track_disconnect", "The last server write must close the session")
        require(transport.requests.last?.userId == "member-a", "Logout must retain the member ID after AuthStore clears")
        await clock.advance(1_000)
        require(transport.requests.count == 2, "Logout must never resume heartbeats or guest tracking")
    }

    @MainActor
    static func identitySwitch() async {
        let (store, clock, transport) = fixture()
        defer { store.finishForTest() }
        AuthStore.shared.currentUser = .init(id: "member-a")
        transport.holdNext = true
        store.start()
        await clock.settle()
        store.handleUserDidSignOut()
        AuthStore.shared.currentUser = .init(id: "member-b")
        store.handleUserDidSignIn(userId: "member-b")
        store.setScreen("/app/profile")
        await clock.settle()
        require(transport.requests.count == 1, "An identity switch must not overlap the old request")
        transport.release()
        await clock.settle()
        require(transport.requests.count == 2, "The new member must report after the old request settles")
        require(transport.requests.last?.userId == "member-b" && transport.requests.last?.screen == "/app/profile", "The current identity and screen must win")
        require(!transport.requests.contains { $0.rpc == "tum_native_track_disconnect" }, "A new login must supersede stale queued logout")
        await clock.advance(90)
        require(transport.requests.count == 3 && transport.requests.last?.userId == "member-b", "Old completion must not cancel or alter the new member's timer")
    }

    @MainActor
    static func cancelledTimer() async {
        let (store, clock, transport) = fixture()
        defer { store.finishForTest() }
        AuthStore.shared.currentUser = .init(id: "member-a")
        store.start()
        await clock.settle()
        // Session invalidation also clears currentUser without the explicit logout hook.
        AuthStore.shared.currentUser = nil
        await clock.advance(90)
        require(transport.requests.count == 1, "A cleared authentication state must block stale periodic reports")
        AuthStore.shared.currentUser = .init(id: "member-a")
        store.handleUserDidSignIn(userId: "member-a")
        await clock.settle()
        require(transport.requests.count == 2, "The same member must be able to resume after session restoration")
    }

    @MainActor
    static func backgroundLaunch() async {
        let (store, clock, transport) = fixture()
        defer { store.finishForTest() }
        AuthStore.shared.currentUser = .init(id: "member-a")
        // TUMApp initializes scenePhase before start, including a silent/background launch.
        store.handleScenePhase(.background)
        store.start()
        store.handleUserDidSignIn(userId: "member-a")
        await clock.advance(1_000)
        require(transport.requests.isEmpty, "Launching while backgrounded must not report a member online")
        store.handleScenePhase(.active)
        await clock.settle()
        require(transport.requests.count == 1, "The first actual foreground appearance should report presence")
    }
}

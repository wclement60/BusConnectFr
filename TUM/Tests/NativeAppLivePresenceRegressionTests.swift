// The runner compiles this with the actual sender and the shared fake clock.
import Foundation

@MainActor
private final class LiveFixture {
    struct Call {
        let path: String
        let bearer: String
        let body: [String: Any]
        let at: Date
    }
    let clock = TrackingTestClock()
    var auth: (userId: String, jwt: String)?
    var calls: [Call] = []
    var statuses: [(Int, String?)] = []
    var held: CheckedContinuation<Void, Never>?
    var holdNext = false
    var holdCredentialsNext = false
    var heldCredentials: CheckedContinuation<Void, Never>?
    var inFlight = 0
    var maxInFlight = 0
    var ticketCount = 0
    let guestToken = UUID(uuidString: "78d787e6-d776-4080-bfcc-ffb1f08078ec")!
    lazy var sender = NativeAppLivePresenceSender(
        now: { self.clock.date }, sleep: { try await self.clock.sleep($0) },
        currentUserId: { self.auth?.userId }, credentials: { await self.readCredentials() }, guestToken: { self.guestToken }, transport: { try await self.send($0) },
        jitter: { 0 }, appVersion: "test"
    )

    var live: [Call] { calls.filter { $0.path.hasSuffix("/live") } }
    var tickets: [Call] { calls.filter { $0.path.hasSuffix("/ticket") } }
    var guestTickets: [Call] { calls.filter { $0.path.hasSuffix("/guest-ticket") } }

    func signIn(_ user: String = "member-a") {
        auth = (user, "jwt-\(user)")
        sender.signIn(userId: user)
    }

    func readCredentials() async -> (userId: String, jwt: String)? {
        let snapshot = auth
        if holdCredentialsNext {
            holdCredentialsNext = false
            await withCheckedContinuation { heldCredentials = $0 }
        }
        return snapshot
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        inFlight += 1
        maxInFlight = max(maxInFlight, inFlight)
        defer { inFlight -= 1 }
        let path = request.url!.path
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        calls.append(Call(path: path, bearer: request.value(forHTTPHeaderField: "Authorization") ?? "", body: body, at: clock.date))
        let responseSpec = statuses.isEmpty ? (200, nil) : statuses.removeFirst()
        if holdNext {
            holdNext = false
            await withCheckedContinuation { held = $0 }
        }
        var data = Data()
        if path.hasSuffix("/ticket") || path.hasSuffix("/guest-ticket") {
            ticketCount += 1
            data = try JSONSerialization.data(withJSONObject: [
                "ticket": "ticket-\(ticketCount)",
                "expiresAt": ISO8601DateFormatter().string(from: clock.date.addingTimeInterval(600)),
                "heartbeatSeconds": 30,
                "minEventIntervalMs": 1000,
            ])
        }
        let headers = responseSpec.1.map { ["Retry-After": $0] }
        return (data, HTTPURLResponse(url: request.url!, statusCode: responseSpec.0, httpVersion: nil, headerFields: headers)!)
    }

    func release() {
        held?.resume()
        held = nil
    }

    func finish() async {
        sender.stop()
        release()
        await clock.settle()
    }
}

extension NativeAppTrackingStore {
    fileprivate static func makeLive(clock: TrackingTestClock, sender: NativeAppLivePresenceSender) -> NativeAppTrackingStore {
        .init(liveSender: sender, now: { clock.date }, sleep: { try await clock.sleep($0) })
    }
}

@main
struct NativeAppLivePresenceRegressionTests {
    @MainActor
    static func main() async {
        await guestNavigationAndPrivacy()
        await guestPersistenceHourlyBudget()
        await guestPersistenceSurvivesErrors()
        await guestBackgroundAndRenewal()
        await guestSessionRotationDuringInflight()
        await guestInactiveDoesNotRotate()
        await guestStopStartsNewSession()
        await guestSubsecondForegroundDate()
        await guestBackoff()
        await guestToMemberWhileLiveIsInflight()
        await guestTicketCannotLeakAcrossLogin()
        await rapidIdentitiesKeepOneDeparture()
        await memberLogoutStartsGuestOnce()
        await guestsNeverUseDirectDatabase()
        await memberNavigationBudget()
        await oneInflightLatestPage()
        await foregroundAndBackground()
        await retryAndRateLimit()
        await unauthorizedRenewalIsBounded()
        await ticketRenewal()
        await accountSwitchDuringCredentialRead()
        await accountSwitchDuringTicketRequest()
        await logoutDuringLiveRequest()
        await backgroundDuringTicketRequest()
        await clearedAuthenticationCanResume()
        await independentDatabaseBudget()
        print("NativeAppLivePresence regression checks passed: guest history90s budget, zero direct guest SQL, ordered identity transitions, 1s coalescing, 30s heartbeat, single inflight, lifecycle, backoff, Retry-After, bounded 401 renewal, ticket cache, identity races, unchanged 90s DB budget.")
    }

    @MainActor
    static func guestNavigationAndPrivacy() async {
        let f = LiveFixture()
        f.sender.start()
        await f.clock.settle()
        require(f.guestTickets.count == 1 && f.tickets.isEmpty && f.live.count == 1, "An unauthenticated foreground launch uses one guest ticket and live event")
        let issued = f.guestTickets[0]
        require(issued.bearer.isEmpty, "Guest ticket issuance must never attach a Supabase JWT or anon key")
        require(issued.body["guestToken"] as? String == f.guestToken.uuidString.lowercased(), "Guest identity must come from the random local token provider")
        require(Set(issued.body.keys) == Set(["guestToken", "sessionId", "connectedAt"]), "Guest ticket must contain no account, contact, device or advertising identifiers")
        for index in 0..<100 { f.sender.setScreen("/app/guest/\(index)") }
        await f.clock.settle()
        require(f.live.count == 1, "Guest navigation must respect the one second coalescing budget")
        await f.clock.advance(1)
        require(f.live.count == 2 && f.live.last?.body["currentPage"] as? String == "/app/guest/99", "One guest message publishes the most recent screen")
        f.sender.signOut()
        f.sender.signOut()
        f.sender.setScreen("/app/guest/99")
        await f.clock.advance(29)
        require(f.live.count == 2, "Repeated nil authentication callbacks and duplicate screens must not flood guest presence")
        await f.clock.advance(1)
        require(f.live.count == 3 && f.guestTickets.count == 1, "Guest reading uses a thirty second heartbeat and cached ticket")
        for call in f.live {
            require(Set(call.body.keys).isSubset(of: Set(["currentPage", "status", "sequence", "appVersion", "persist"])), "Raw guest token and account data must never appear in a live event")
        }
        await f.finish()
    }

    @MainActor
    static func guestPersistenceHourlyBudget() async {
        let f = LiveFixture()
        f.sender.start()
        await f.clock.settle()
        require(f.live[0].body["persist"] as? Bool == true, "Initial guest activity must request history persistence")
        // [0,3600): 120 thirty-second live heartbeats, exactly40 bounded writes.
        for _ in 0..<119 { await f.clock.advance(30) }
        let writes = f.live.filter { $0.body["persist"] as? Bool == true }
        require(f.live.count == 120 && writes.count == 40, "One foreground hour must produce at most40 guest history requests")
        for pair in zip(writes, writes.dropFirst()) {
            require(pair.1.at.timeIntervalSince(pair.0.at) >= 90, "Guest history attempts must be at least90seconds apart")
        }
        let ticketCount = f.guestTickets.count
        for index in 0..<89 {
            f.sender.setScreen("/app/rapid/\(index)")
            await f.clock.advance(1)
        }
        require(f.live.filter { $0.body["persist"] as? Bool == true }.count == 41, "One-second navigation must retain the90second persistence cadence")
        require(f.guestTickets.count <= ticketCount + 1, "Rapid navigation must reuse guest tickets")
        f.sender.handleScenePhase(.background)
        await f.clock.settle()
        require(f.live.last?.body["persist"] as? Bool == true && f.live.last?.body["status"] as? String == "offline", "Guest departure requests one final history closure")
        let count = f.calls.count
        await f.clock.advance(1_000)
        require(f.calls.count == count, "Guest history closure cannot create background traffic")
        await f.finish()
    }

    @MainActor
    static func guestPersistenceSurvivesErrors() async {
        let f = LiveFixture()
        f.statuses = [(200, nil), (401, nil), (200, nil), (500, nil), (500, nil), (500, nil), (500, nil), (500, nil)]
        f.sender.start()
        await f.clock.settle()
        require(f.live.count == 2 && f.live[0].body["persist"] as? Bool == true && f.live[1].body["persist"] == nil, "Immediate401 renewal must never repeat the persistence request")
        for delta: TimeInterval in [2, 5, 15, 30] {
            f.sender.setScreen("/app/retry/\(delta)")
            await f.clock.advance(delta)
        }
        require(f.live.filter { $0.body["persist"] as? Bool == true }.count == 1, "HTTP failures and page updates cannot consume another write before90seconds")
        await f.clock.advance(60)
        let writes = f.live.filter { $0.body["persist"] as? Bool == true }
        require(writes.count == 2 && writes[1].at.timeIntervalSince(writes[0].at) >= 90, "A failed history attempt is eligible again only after the90second budget")
        f.signIn()
        await f.clock.settle()
        require(f.live.last?.body["persist"] == nil, "Member live events must never request the guest persistence path")
        await f.finish()
    }

    @MainActor
    static func guestBackgroundAndRenewal() async {
        let f = LiveFixture()
        f.sender.handleScenePhase(.background)
        f.sender.start()
        await f.clock.advance(1_000)
        require(f.calls.isEmpty, "Background guest launch must not generate HTTP traffic")
        f.sender.handleScenePhase(.active)
        await f.clock.settle()
        require(f.live.count == 1 && f.guestTickets.count == 1, "The guest begins at the first foreground appearance")
        f.sender.handleScenePhase(.background)
        await f.clock.settle()
        require(f.live.count == 2 && f.live[1].body["status"] as? String == "offline", "Guest background immediately closes the session best effort")
        await f.clock.advance(1_000)
        require(f.calls.count == 3, "Guest background generates neither heartbeat nor token renewal")
        f.sender.handleScenePhase(.active)
        await f.clock.settle()
        require(f.guestTickets.count == 2 && f.live.count == 3, "Returning to foreground renews an expired guest ticket")
        require(f.guestTickets[0].body["guestToken"] as? String == f.guestTickets[1].body["guestToken"] as? String, "Guest renewal reuses the local installation identity")
        require(f.guestTickets[0].body["sessionId"] as? String != f.guestTickets[1].body["sessionId"] as? String, "A guest returning from background must open a new session")
        require(f.guestTickets[0].body["connectedAt"] as? String != f.guestTickets[1].body["connectedAt"] as? String, "Guest foreground starts a new connection timestamp")
        require(f.live[1].bearer != f.live[2].bearer, "The closed guest session cannot publish resumed activity")
        f.sender.stop()
        await f.clock.settle()
        let count = f.calls.count
        await f.clock.advance(1_000)
        f.sender.setScreen("/app/stopped")
        await f.clock.settle()
        require(f.calls.count == count, "A stopped guest sender must never generate navigation or timer traffic")
        await f.finish()
    }

    @MainActor
    static func guestSessionRotationDuringInflight() async {
        let f = LiveFixture()
        f.sender.start()
        await f.clock.settle()
        f.holdNext = true
        f.sender.setScreen("/app/old-guest-session")
        await f.clock.advance(1)
        f.sender.handleScenePhase(.background)
        await f.clock.advance(2)
        f.sender.handleScenePhase(.active)
        f.sender.setScreen("/app/new-guest-session")
        await f.clock.settle()
        require(f.live.count == 2 && f.guestTickets.count == 1, "Foreground rotation must wait for the previous session's in-flight online")
        f.release()
        await f.clock.settle()
        require(f.live.count == 4 && f.live[2].body["status"] as? String == "offline" && f.live[3].body["status"] as? String == "online", "The old guest session must close before the new one becomes online")
        require(f.guestTickets.count == 2 && f.guestTickets[0].body["sessionId"] as? String != f.guestTickets[1].body["sessionId"] as? String, "Guest resumption cannot reuse the closed session identifier")
        require(f.guestTickets[0].body["connectedAt"] as? String != f.guestTickets[1].body["connectedAt"] as? String, "Guest resumption must report a fresh connectedAt")
        require(f.guestTickets[0].body["guestToken"] as? String == f.guestTickets[1].body["guestToken"] as? String, "The installation identity remains stable across guest sessions")
        require(f.live[2].bearer == f.live[0].bearer && f.live[3].bearer != f.live[0].bearer, "Old and resumed sessions must use distinct signed tickets")
        await f.clock.advance(30)
        require(f.live.filter { $0.bearer == "Bearer ticket-1" && $0.body["status"] as? String == "online" }.count == 2, "Closed guest activity must never be resurrected by a heartbeat")
        require(f.live.last?.bearer == "Bearer ticket-2" && f.maxInFlight == 1, "Only the new guest session owns future heartbeats")
        await f.finish()
    }

    @MainActor
    static func guestInactiveDoesNotRotate() async {
        let f = LiveFixture()
        f.sender.start()
        await f.clock.settle()
        f.sender.handleScenePhase(.inactive)
        await f.clock.advance(5)
        f.sender.handleScenePhase(.active)
        await f.clock.settle()
        require(f.guestTickets.count == 1 && f.live.count == 2, "A temporary inactive system overlay must retain the guest session and ticket")
        require(f.live.allSatisfy { $0.body["status"] as? String == "online" }, "Inactive phase must not create a guest history closure")
        require(f.live[1].body["persist"] == nil, "Returning from inactive cannot reset the guest persistence budget")
        await f.finish()
    }

    @MainActor
    static func guestStopStartsNewSession() async {
        let f = LiveFixture()
        f.sender.start()
        await f.clock.settle()
        f.sender.stop()
        await f.clock.settle()
        await f.clock.advance(5)
        f.sender.start()
        await f.clock.settle()
        require(f.guestTickets.count == 2 && f.live.count == 3, "Restarting stopped guest tracking must open a new signed session")
        require(f.guestTickets[0].body["sessionId"] as? String != f.guestTickets[1].body["sessionId"] as? String && f.guestTickets[0].body["connectedAt"] as? String != f.guestTickets[1].body["connectedAt"] as? String, "Guest stop/start must renew session ID and connection timestamp")
        require(f.live[1].body["status"] as? String == "offline" && f.live[2].body["status"] as? String == "online", "Stopped guest closure must precede the replacement session")
        await f.finish()
    }

    @MainActor
    static func guestSubsecondForegroundDate() async {
        let f = LiveFixture()
        f.sender.start()
        await f.clock.settle()
        f.sender.handleScenePhase(.background)
        await f.clock.settle()
        await f.clock.advance(0.25)
        f.sender.handleScenePhase(.active)
        await f.clock.settle()
        require(f.guestTickets.count == 2, "A subsecond guest background/foreground needs a new ticket")
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let before = formatter.date(from: f.guestTickets[0].body["connectedAt"] as! String)
        let after = formatter.date(from: f.guestTickets[1].body["connectedAt"] as! String)
        require(before != nil && after != nil && after! > before!, "Fractional connection timestamps must distinguish guest sessions within one second")
        require(after!.timeIntervalSince(before!) < 1, "The regression must exercise an actual subsecond restart")
        require(f.live.last?.body["persist"] as? Bool == true, "A new guest session must request its opening even within the old90second window")
        require(f.live[1].body["status"] as? String == "offline" && f.live[2].body["status"] as? String == "online", "Subsecond guest resumption must preserve close-before-open ordering")
        await f.finish()
    }

    @MainActor
    static func guestBackoff() async {
        let f = LiveFixture()
        f.statuses = [(429, "20"), (200, nil), (503, "40"), (200, nil)]
        f.sender.start()
        await f.clock.settle()
        require(f.guestTickets.count == 1 && f.live.isEmpty, "Guest ticket rate limit must not fall back to SQL or another endpoint")
        for index in 0..<100 { f.sender.setScreen("/app/guest/\(index)") }
        f.sender.handleScenePhase(.inactive)
        f.sender.handleScenePhase(.active)
        await f.clock.advance(19)
        require(f.guestTickets.count == 1, "Navigation and lifecycle cannot bypass guest ticket Retry-After")
        await f.clock.advance(1)
        require(f.guestTickets.count == 2 && f.live.count == 1, "Guest ticket retries at Retry-After")
        await f.clock.advance(39)
        require(f.live.count == 1, "Guest broadcast failure honors Retry-After")
        await f.clock.advance(1)
        require(f.live.count == 2 && f.guestTickets.count == 2, "Guest recovery reuses the ticket rather than minting again")
        require(f.tickets.isEmpty, "Guest failures can never initiate member authentication")
        await f.finish()
    }

    @MainActor
    static func guestToMemberWhileLiveIsInflight() async {
        let f = LiveFixture()
        f.sender.start()
        await f.clock.settle()
        f.holdNext = true
        f.sender.setScreen("/app/guest-reading")
        await f.clock.advance(1)
        require(f.held != nil, "The guest's online request should be in flight")
        f.signIn()
        f.sender.setScreen("/app/member")
        await f.clock.settle()
        require(f.live.count == 2 && f.tickets.isEmpty, "Login must wait for the old guest request")
        f.release()
        await f.clock.settle()
        require(f.live.count == 4 && f.live[2].body["status"] as? String == "offline" && f.live[3].body["status"] as? String == "online", "Guest departure must precede authenticated presence")
        require(f.live[2].bearer == f.live[0].bearer && f.live[3].bearer != f.live[0].bearer, "Guest ticket may only close its own session")
        require(f.tickets.count == 1 && f.tickets[0].bearer == "Bearer jwt-member-a", "Member presence uses a verified member ticket")
        require(f.guestTickets[0].body["sessionId"] as? String != f.tickets[0].body["sessionId"] as? String, "Authentication creates a fresh live session and sequence")
        require(f.live[3].body["sequence"] as? Int == 2, "Only current identity events contribute to its new sequence")
        require(f.maxInFlight == 1, "Guest authentication must preserve the single inflight request limit")
        await f.finish()
    }

    @MainActor
    static func guestTicketCannotLeakAcrossLogin() async {
        let f = LiveFixture()
        f.holdNext = true
        f.sender.start()
        await f.clock.settle()
        require(f.held != nil && f.live.isEmpty, "First guest ticket should be pending")
        f.signIn()
        f.release()
        await f.clock.settle()
        require(f.live.count == 1 && f.live[0].bearer == "Bearer ticket-2", "A guest ticket arriving after login must never bring the guest or member online")
        require(f.tickets.count == 1 && f.maxInFlight == 1, "Login must issue the member's own ticket serially")
        await f.finish()
    }

    @MainActor
    static func rapidIdentitiesKeepOneDeparture() async {
        let f = LiveFixture()
        f.sender.start()
        await f.clock.settle()
        f.holdNext = true
        f.sender.setScreen("/app/held")
        await f.clock.advance(1)
        f.signIn("member-a")
        f.signIn("member-b")
        f.sender.signOut()
        f.auth = nil
        f.sender.signOut()
        f.signIn("member-c")
        f.release()
        await f.clock.settle()
        require(f.tickets.count == 1 && f.tickets[0].bearer == "Bearer jwt-member-c", "Only the latest authenticated identity should be queued")
        require(f.live.count == 4 && f.live[2].body["status"] as? String == "offline", "Intermediate identities cannot erase the previous guest's pending departure")
        require(f.guestTickets.count == 1 && f.maxInFlight == 1, "Identity bursts cannot create extra guest tickets or overlapping requests")
        await f.finish()
    }

    @MainActor
    static func memberLogoutStartsGuestOnce() async {
        let f = LiveFixture()
        f.signIn()
        f.sender.start()
        f.sender.setScreen("/app/admin/private-member-screen")
        await f.clock.settle()
        f.sender.signOut() // Called before AuthStore clears currentUser.
        f.auth = nil
        f.sender.signOut() // The subsequent @Published nil callback is idempotent.
        await f.clock.settle()
        require(f.live.count == 3 && f.live[1].body["status"] as? String == "offline", "Member logout must close the member before creating one guest presence")
        require(f.guestTickets.count == 1 && f.live.last?.body["currentPage"] as? String == "/app/home", "New guest identity must not inherit a member's private screen")
        let firstGuestSession = f.guestTickets[0].body["sessionId"] as? String
        f.signIn("member-b")
        await f.clock.settle()
        f.sender.signOut()
        f.auth = nil
        await f.clock.settle()
        require(f.guestTickets.count == 2, "A second logout opens one new guest session")
        require(firstGuestSession != f.guestTickets[1].body["sessionId"] as? String, "Guest sessions on opposite sides of authentication cannot share ordering state")
        require(f.guestTickets[0].body["guestToken"] as? String == f.guestTickets[1].body["guestToken"] as? String, "Guest installation token remains stable without retaining account data")
        await f.finish()
    }

    @MainActor
    static func guestsNeverUseDirectDatabase() async {
        let f = LiveFixture()
        let db = SupabaseService.shared
        db.reset(clock: f.clock)
        let store = NativeAppTrackingStore.makeLive(clock: f.clock, sender: f.sender)
        store.start()
        await f.clock.settle()
        for index in 0..<100 {
            store.setScreen("/app/guest/\(index)")
            await f.clock.advance(1)
        }
        require(db.requests.isEmpty && !f.live.isEmpty, "Guest navigation/heartbeats must produce zero direct Supabase RPC requests")
        f.statuses = [(503, nil)]
        store.setScreen("/app/failing-guest")
        await f.clock.advance(1)
        await f.clock.advance(90)
        require(db.requests.isEmpty, "Guest broadcast errors must never fall back to direct Supabase writes")
        f.auth = ("member-a", "jwt-member-a")
        AuthStore.shared.currentUser = .init(id: "member-a")
        store.handleUserDidSignIn(userId: "member-a")
        await f.clock.settle()
        require(db.requests.count == 1 && db.requests[0].userId == "member-a", "Member sign-in preserves the original one initial database write")
        store.handleUserDidSignOut()
        f.auth = nil
        AuthStore.shared.currentUser = nil
        store.handleUserDidSignOut()
        await f.clock.settle()
        require(db.requests.count == 2 && db.requests[1].rpc == "tum_native_track_disconnect", "Logout persists only the departing member, never its replacement guest")
        let count = db.requests.count
        await f.clock.advance(1_000)
        store.handleScenePhase(.background)
        await f.clock.settle()
        require(db.requests.count == count, "Remaining guest presence and background closure must not touch the database")
        store.finishForTest()
        await f.finish()
    }

    @MainActor
    static func memberNavigationBudget() async {
        let f = LiveFixture()
        f.signIn()
        f.sender.start()
        await f.clock.settle()
        require(f.tickets.count == 1 && f.live.count == 1, "A member starts with one ticket and one live message")
        let session = f.tickets[0].body["sessionId"] as? String
        require(session.flatMap(UUID.init(uuidString:)) != nil, "Each authentication session needs a UUID")
        for index in 0..<100 { f.sender.setScreen("/app/page/\(index)") }
        await f.clock.settle()
        require(f.live.count == 1, "Navigation must be coalesced for one second")
        await f.clock.advance(0.99)
        require(f.live.count == 1, "No navigation event may be emitted before one second")
        await f.clock.advance(0.01)
        require(f.live.count == 2 && f.live.last?.body["currentPage"] as? String == "/app/page/99", "Only the most recent page is sent at one second")
        f.sender.setScreen("/app/page/99")
        f.sender.signIn(userId: "member-a")
        f.sender.start()
        f.sender.handleScenePhase(.active)
        await f.clock.advance(29)
        require(f.live.count == 2, "Duplicate pages/auth callbacks/active phase must emit no extra event")
        await f.clock.advance(1)
        require(f.live.count == 3 && f.tickets.count == 1, "Reading the same page uses one heartbeat at30s and the cached ticket")
        require(f.live.map { $0.body["sequence"] as! Int }.sorted() == f.live.map { $0.body["sequence"] as! Int }, "Sequences must increase")
        await f.finish()
    }

    @MainActor
    static func oneInflightLatestPage() async {
        let f = LiveFixture()
        f.signIn()
        f.sender.start()
        await f.clock.settle()
        f.holdNext = true
        f.sender.setScreen("/app/held")
        await f.clock.advance(1)
        require(f.held != nil, "The live request should be held")
        for index in 0..<100 { f.sender.setScreen("/app/queued/\(index)") }
        await f.clock.advance(100)
        require(f.live.count == 2 && f.maxInFlight == 1, "A held request cannot spawn other requests or a heartbeat queue")
        f.release()
        await f.clock.settle()
        require(f.live.count == 3 && f.live.last?.body["currentPage"] as? String == "/app/queued/99", "One latest page should follow an inflight request")
        require(f.maxInFlight == 1, "Only one HTTP request is permitted at a time")
        await f.finish()
    }

    @MainActor
    static func foregroundAndBackground() async {
        let f = LiveFixture()
        f.signIn()
        f.sender.handleScenePhase(.background)
        f.sender.start()
        await f.clock.advance(1_000)
        require(f.calls.isEmpty, "Background launch cannot create a ticket or live event")
        f.sender.handleScenePhase(.active)
        await f.clock.settle()
        require(f.live.count == 1, "First foreground sends online")
        f.sender.handleScenePhase(.inactive)
        await f.clock.advance(100)
        require(f.live.count == 1, "Inactive phase pauses heartbeats")
        f.sender.handleScenePhase(.background)
        f.sender.handleScenePhase(.background)
        await f.clock.settle()
        require(f.live.count == 2 && f.live.last?.body["status"] as? String == "offline", "Background sends one best effort offline")
        await f.clock.advance(1_000)
        require(f.live.count == 2 && f.tickets.count == 1, "Background causes no timer traffic or ticket renewal")
        f.sender.setScreen("/app/resumed")
        f.sender.handleScenePhase(.active)
        await f.clock.settle()
        require(f.live.count == 3 && f.tickets.count == 2, "Foreground renews expired ticket and publishes latest state")
        require(f.tickets[0].body["sessionId"] as? String == f.tickets[1].body["sessionId"] as? String, "Foreground/background retain the authentication session ID")
        f.sender.stop()
        await f.clock.settle()
        let count = f.calls.count
        await f.clock.advance(1_000)
        f.sender.setScreen("/app/stopped")
        await f.clock.settle()
        require(f.calls.count == count, "Stopped sender must disable timers and navigation events")
        await f.finish()
    }

    @MainActor
    static func retryAndRateLimit() async {
        let f = LiveFixture()
        f.statuses = [(200, nil), (500, nil), (500, nil), (429, "40"), (500, nil), (500, nil), (200, nil)]
        f.signIn()
        f.sender.start()
        await f.clock.settle()
        require(f.live.count == 1, "First event is attempted")
        f.sender.setScreen("/app/new")
        await f.clock.advance(1)
        require(f.live.count == 1, "Page changes cannot bypass error backoff")
        await f.clock.advance(1)
        require(f.live.count == 2, "First retry after two seconds")
        await f.clock.advance(4)
        require(f.live.count == 2, "Second failure waits five seconds")
        await f.clock.advance(1)
        require(f.live.count == 3, "Second retry runs at five seconds")
        f.sender.handleScenePhase(.inactive)
        f.sender.handleScenePhase(.active)
        await f.clock.advance(39)
        require(f.live.count == 3, "429 Retry-After persists across foreground transitions")
        await f.clock.advance(1)
        require(f.live.count == 4, "429 honors Retry-After40seconds")
        await f.clock.advance(30)
        require(f.live.count == 5, "Fourth failure waits30seconds")
        await f.clock.advance(59)
        require(f.live.count == 5, "Fifth failure waits60seconds")
        await f.clock.advance(1)
        require(f.live.count == 6, "Backoff caps at60seconds and recovers")
        await f.clock.advance(30)
        require(f.live.count == 7, "Successful recovery returns to30second heartbeat")
        require(f.tickets.count == 1, "Broadcast failures do not repeatedly mint tickets")
        await f.finish()
    }

    @MainActor
    static func unauthorizedRenewalIsBounded() async {
        let f = LiveFixture()
        f.statuses = [(200, nil), (401, nil), (200, nil), (401, nil)]
        f.signIn()
        f.sender.start()
        await f.clock.settle()
        require(f.tickets.count == 2 && f.live.count == 2, "An unauthorized live event may renew its ticket exactly once immediately")
        await f.clock.advance(1)
        require(f.calls.count == 4, "Repeated401 must back off instead of looping")
        await f.clock.advance(1)
        require(f.live.count == 3, "401 retries follow bounded normal backoff")
        require(f.live[0].bearer != f.live[1].bearer, "Unauthorized retry must use renewed ticket")
        await f.finish()
    }

    @MainActor
    static func ticketRenewal() async {
        let f = LiveFixture()
        f.signIn()
        f.sender.start()
        await f.clock.settle()
        for _ in 0..<18 { await f.clock.advance(30) }
        require(f.tickets.count == 1, "The ten minute ticket is reused throughout its valid cache window")
        await f.clock.advance(30)
        require(f.tickets.count == 2, "Ticket renews only when a foreground event reaches expiry minus30seconds")
        require(f.tickets[0].body["connectedAt"] as? String == f.tickets[1].body["connectedAt"] as? String, "Ticket renewal preserves connection history origin")
        await f.finish()
    }

    @MainActor
    static func accountSwitchDuringCredentialRead() async {
        let f = LiveFixture()
        f.signIn()
        f.holdCredentialsNext = true
        f.sender.start()
        await f.clock.settle()
        require(f.heldCredentials != nil, "JWT lookup should suspend across the actor boundary")
        f.sender.signOut()
        f.signIn("member-b")
        f.heldCredentials?.resume()
        f.heldCredentials = nil
        await f.clock.settle()
        require(f.tickets.count == 1 && f.tickets[0].bearer == "Bearer jwt-member-b", "An identity change during JWT lookup must never mint a stale ticket")
        require(f.live.count == 1, "Only the new identity may become live after suspended credential lookup")
        await f.finish()
    }

    @MainActor
    static func accountSwitchDuringTicketRequest() async {
        let f = LiveFixture()
        f.signIn()
        f.holdNext = true
        f.sender.start()
        await f.clock.settle()
        require(f.held != nil, "Old member ticket request should be inflight")
        f.sender.signOut()
        f.signIn("member-b")
        f.sender.setScreen("/app/member-b")
        await f.clock.settle()
        require(f.calls.count == 1, "Switching identities must wait for the old request")
        f.release()
        await f.clock.settle()
        require(f.tickets.count == 2 && f.live.count == 1, "A stale ticket response cannot publish the old or new identity")
        require(f.tickets[1].bearer == "Bearer jwt-member-b" && f.live[0].bearer == "Bearer ticket-2", "New member must use their own JWT and newly minted ticket")
        require(f.tickets[0].body["sessionId"] as? String != f.tickets[1].body["sessionId"] as? String, "Different authentications receive distinct sessions")
        require(f.maxInFlight == 1, "Identity changes preserve the single inflight budget")
        await f.finish()
    }

    @MainActor
    static func logoutDuringLiveRequest() async {
        let f = LiveFixture()
        f.signIn()
        f.sender.start()
        await f.clock.settle()
        f.holdNext = true
        f.sender.setScreen("/app/last")
        await f.clock.advance(1)
        f.sender.signOut()
        f.auth = nil
        await f.clock.advance(100)
        require(f.live.count == 2, "Logout must wait for pending online before publishing offline")
        f.release()
        await f.clock.settle()
        require(f.live.count == 4 && f.live[2].body["status"] as? String == "offline", "Captured cached ticket closes the departed member before the guest becomes online")
        require(f.live[3].body["status"] as? String == "online" && f.live[3].bearer != f.live[2].bearer, "Guest presence must use a distinct guest ticket")
        require(f.tickets.count == 1 && f.guestTickets.count == 1, "Logout must not renew a member ticket")
        await f.clock.advance(1_000)
        require(f.live.filter { $0.bearer == "Bearer ticket-1" }.count == 3, "The departed member must never resume heartbeats")
        await f.finish()
    }

    @MainActor
    static func backgroundDuringTicketRequest() async {
        let f = LiveFixture()
        f.signIn()
        f.holdNext = true
        f.sender.start()
        await f.clock.settle()
        f.sender.handleScenePhase(.background)
        f.release()
        await f.clock.settle()
        require(!f.live.contains { $0.body["status"] as? String == "online" }, "A ticket completing after background cannot bring the member online")
        let count = f.calls.count
        await f.clock.advance(1_000)
        require(f.calls.count == count, "No work is scheduled by a stale foreground ticket completion")
        await f.finish()
    }

    @MainActor
    static func clearedAuthenticationCanResume() async {
        let f = LiveFixture()
        f.signIn()
        f.sender.start()
        await f.clock.settle()
        f.auth = nil
        await f.clock.advance(30)
        require(f.live.count == 1, "Cleared authentication must stop periodic live events")
        f.signIn()
        await f.clock.settle()
        require(f.live.count == 2, "Restoring the same member must resume live presence")
        await f.finish()
    }

    @MainActor
    static func independentDatabaseBudget() async {
        let f = LiveFixture()
        f.signIn()
        let db = SupabaseService.shared
        db.reset(clock: f.clock)
        AuthStore.shared.currentUser = .init(id: "member-a")
        let store = NativeAppTrackingStore.makeLive(clock: f.clock, sender: f.sender)
        store.start()
        await f.clock.settle()
        f.statuses = Array(repeating: (503, nil), count: 50)
        for index in 1...89 {
            store.setScreen("/app/page/\(index)")
            await f.clock.advance(1)
        }
        require(db.requests.count == 1, "Live navigation and realtime failures must not add database writes")
        await f.clock.advance(1)
        require(db.requests.count == 2 && db.requests.last?.screen == "/app/page/89", "Persisted history retains90second writes and latest page")
        require(f.live.count < 10, "Repeated navigation cannot bypass failing live sender backoff")
        store.finishForTest()
        await f.finish()
    }
}

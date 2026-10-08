import Foundation

private let contestID = "aaaaaaaa-1111-2222-3333-444444444444"
private let userID = "bbbbbbbb-1111-2222-3333-444444444444"
private let otherUserID = "cccccccc-1111-2222-3333-444444444444"

private func jsonData(_ value: Any) -> Data { try! JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]) }

private func contestJSON(mode: String = "on") -> [String: Any] {
    ["id": contestID, "title": "Voyage", "description": "Description", "image_url": NSNull(),
     "rules_text": "Règlement", "publication_mode": mode, "starts_at": "2026-09-01T00:00:00.123456+00:00",
     "ends_at": "2026-10-01T00:00:00Z", "entry_points": 1, "referral_points": 2, "max_referrals": NSNull(), "min_age": 15]
}

private func entryJSON(contest: String = contestID, user: String = userID) -> [String: Any] {
    ["id": "dddddddd-1111-2222-3333-444444444444", "contest_id": contest, "user_id": user,
     "referral_code": "ABCDEF123456", "referred_by_code": NSNull(), "status": "valid",
     "disqualification_reason": NSNull(), "points": 5, "referral_count": 2]
}

private func token(_ id: String, anonymous: Bool = false, version: Int = 1) -> String {
    let payload = jsonData(["sub": id, "role": "authenticated", "is_anonymous": anonymous, "v": version])
        .base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    return "header.\(payload).signature"
}

private final class MockURLProtocol: URLProtocol {
    static let lock = NSLock()
    static var requests: [URLRequest] = []
    static var replies: [(Int, Data)] = []
    static var waiting: [() -> Void] = []
    static var paused = false

    static func reset(_ responses: [(Int, Data)], paused: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        requests = []; replies = responses; waiting = []; self.paused = paused
    }

    static var captured: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return requests
    }

    static func releaseResponses() {
        lock.lock(); let pending = waiting; waiting = []; lock.unlock()
        pending.forEach { $0() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.lock.lock()
        let index = Self.requests.count
        Self.requests.append(request)
        let (status, data) = index < Self.replies.count ? Self.replies[index] : (500, Data())
        let deliver = {
            let response = HTTPURLResponse(url: self.request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        }
        if Self.paused { Self.waiting.append(deliver) }
        let paused = Self.paused
        Self.lock.unlock()
        if !paused { deliver() }
    }
}

@MainActor private final class FetchGate {
    var calls = 0
    var pending: [CheckedContinuation<[Contest], Error>] = []
    func fetch() async throws -> [Contest] {
        calls += 1
        return try await withCheckedThrowingContinuation { pending.append($0) }
    }
    func resolve(_ value: [Contest]) { pending.removeFirst().resume(returning: value) }
    func fail() { pending.removeFirst().resume(throwing: ContestError.unavailable) }
}

@main @MainActor struct ContestTests {
    static var assertions = 0
    static func expect(_ value: Bool, _ message: String) {
        assertions += 1
        guard value else { fatalError("FAIL: \(message)") }
    }

    static func expectError(_ expected: ContestError, _ operation: () async throws -> Void) async {
        do { try await operation(); fatalError("Expected \(expected)") }
        catch { expect((error as? ContestError) == expected, "Expected \(expected), received \(error)") }
    }

    static func eventually(_ condition: () -> Bool) async {
        for _ in 0..<400 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        fatalError("Timed out waiting for test condition")
    }

    static func main() async throws {
        try testModelsAndInvitations()
        try await testService()
        try await testVisibleContestService()
        await testStore()
        await testAccountScopedStore()
        testRouter()
        print("PASS: \(assertions) contest assertions (models, strict links, auth/RPC, session races, lifecycle, date boundaries and persisted routing)")
    }

    static func testModelsAndInvitations() throws {
        let contest = try ContestJSON.decoder().decode(Contest.self, from: jsonData(contestJSON()))
        expect(contest.imageURL == nil && contest.maxReferrals == nil && contest.rulesText == "Règlement", "Decode SQL snake_case and null fields")
        expect(contest.phase(at: contest.startsAt.addingTimeInterval(-0.001)) == .upcoming, "Before start")
        expect(contest.phase(at: contest.startsAt) == .open, "Start inclusive")
        expect(contest.phase(at: contest.endsAt) == .ended, "End exclusive")
        let off = try ContestJSON.decoder().decode(Contest.self, from: jsonData(contestJSON(mode: "off")))
        expect(off.phase(at: contest.startsAt) == .hidden, "OFF never visible")
        let unknown = try ContestJSON.decoder().decode(Contest.self, from: jsonData(contestJSON(mode: "future-mode")))
        expect(unknown.phase() == .hidden, "Unknown publication mode fail closed")
        let announced = try ContestJSON.decoder().decode(Contest.self, from: jsonData(contestJSON(mode: "upcoming")))
        expect(announced.phase(at: announced.startsAt) == .open, "Upcoming publication opens automatically")
        let base = Date(timeIntervalSince1970: 1000)
        let early = makeContest("b", start: base.addingTimeInterval(-50), end: base.addingTimeInterval(50))
        let tie = makeContest("a", start: early.startsAt, end: early.endsAt)
        let late = makeContest("c", start: base.addingTimeInterval(-100), end: base.addingTimeInterval(100))
        let future = makeContest("d", start: base.addingTimeInterval(1), end: base.addingTimeInterval(2))
        let values = [off, late, early, future, tie]
        expect(Contest.featured(in: values, at: base)?.id == "a", "Open priority, earliest end, stable id tie")
        expect(values.map(\.id) == [off.id, "c", "b", "d", "a"], "Selection preserves caller array")
        expect(Contest.featured(in: [future, makeContest("later", start: base.addingTimeInterval(5), end: base.addingTimeInterval(6))], at: base)?.id == "d", "Earliest announcement")
        expect(Contest.featured(in: [early, off], at: base.addingTimeInterval(500)) == nil, "Ended and OFF excluded")

        let valid = [
            "https://www.busconnect.fr/concours/\(contestID)?ref=abcdef123456",
            "https://busconnect.fr/concours/\(contestID)/?ref=%20ABCDEF123456%20",
            "https://BUSCONNECT.FR:443/concours/\(contestID.uppercased())?ref=ABCDEF123456",
            "busconnect://contest?contestId=\(contestID)&ref=ABCDEF123456"
        ]
        for url in valid {
            let parsed = ContestInvitation.parse(URL(string: url)!)
            expect(parsed?.contestID == contestID && parsed?.referralCode == "ABCDEF123456", "Valid invitation \(url)")
        }
        let invalid = [
            "http://busconnect.fr/concours/\(contestID)",
            "https://busconnect.fr.evil.test/concours/\(contestID)",
            "https://evil.test@busconnect.fr/concours/\(contestID)",
            "https://busconnect.fr:444/concours/\(contestID)",
            "https://busconnect.fr./concours/\(contestID)",
            "https://busconnect.fr/concours/../concours/\(contestID)",
            "https://busconnect.fr/concours/%2e%2e/\(contestID)",
            "https://busconnect.fr/concours/%61aaaaaaa-1111-2222-3333-444444444444",
            "https://busconnect.fr/concours/\(contestID)/extra",
            "https://busconnect.fr/concours/\(contestID)?contestId=\(contestID)",
            "https://busconnect.fr/concours/\(contestID)?ref=A&ref=B",
            "https://busconnect.fr/concours/\(contestID)?ref=%0AABCDEF123456",
            "https://busconnect.fr/concours/\(contestID)?ref=%3Cscript%3E",
            "https://busconnect.fr/concours/\(contestID)#ref=ABCDEF123456",
            "busconnect://contest:443?contestId=\(contestID)",
            "busconnect://user@contest?contestId=\(contestID)",
            "busconnect://contest?contestId=\(contestID)&contestId=\(contestID)",
            "busconnect://contest/extra?contestId=\(contestID)",
            "busconnect://stop?stopId=123", "busconnect://contest?contestId=bad"
        ]
        for value in invalid {
            expect(URL(string: value).flatMap(ContestInvitation.parse) == nil, "Reject unsafe or unrelated link \(value)")
        }
        let share = ContestInvitation.shareURL(contestID: contestID, referralCode: "ABCDEF123456")
        expect(ContestInvitation.parse(share) == ContestInvitation(contestID: contestID, referralCode: "ABCDEF123456"), "Share roundtrip")
    }

    static func makeContest(_ id: String, start: Date, end: Date) -> Contest {
        Contest(id: id, title: "Concours", description: "Test", imageURL: nil, rulesText: "Règlement", publicationMode: "on", startsAt: start, endsAt: end, entryPoints: 1, referralPoints: 1, maxReferrals: nil, minAge: 15)
    }

    static func signIn(_ id: String = userID, anonymous: Bool = false) async {
        AuthStore.shared.isAuthenticated = true
        AuthStore.shared.currentUser = TestUser(id: id)
        await SupabaseService.shared.configure(token: token(id, anonymous: anonymous))
    }

    static func testService() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let service = ContestService(session: session)

        await signIn()
        let visibilityToken = token(userID)
        await SupabaseService.shared.configure(token: visibilityToken)
        MockURLProtocol.reset([(200, jsonData([contestJSON(), contestJSON(mode: "off")]))])
        let contests = try await service.fetchContests()
        expect(contests.count == 1, "Public service filters OFF even if returned")
        let publicRequest = MockURLProtocol.captured[0]
        expect(publicRequest.value(forHTTPHeaderField: "Authorization") == "Bearer \(visibilityToken)", "Visibility uses the initiating member session, including admin sessions")
        expect(publicRequest.url?.path == "/rest/v1/rpc/get_visible_contests" && publicRequest.httpMethod == "POST", "Visibility uses the account-filtered RPC")
        let visibilityBody = try JSONSerialization.jsonObject(with: requestBody(publicRequest)) as! [String: Any]
        expect(visibilityBody.isEmpty, "Visibility cannot target another account")
        expect(publicRequest.cachePolicy == .reloadIgnoringLocalCacheData, "Public query bypasses stale cache")

        MockURLProtocol.reset([])
        AuthStore.shared.isAuthenticated = false
        await expectError(.authenticationRequired) { _ = try await service.fetchEntry(contestID: contestID) }
        await expectError(.authenticationRequired) { _ = try await service.enter(contestID: contestID, referralCode: "", acceptedRules: true, ageAttested: true) }
        await signIn(anonymous: true)
        await expectError(.authenticationRequired) { _ = try await service.fetchEntry(contestID: contestID) }
        await signIn()
        await expectError(.consentRequired) { _ = try await service.enter(contestID: contestID, referralCode: "", acceptedRules: false, ageAttested: true) }
        await expectError(.consentRequired) { _ = try await service.enter(contestID: contestID, referralCode: "", acceptedRules: true, ageAttested: false) }
        await expectError(.invalidInvitation) { _ = try await service.fetchEntry(contestID: "bad") }
        await expectError(.invalidInvitation) { _ = try await service.enter(contestID: contestID, referralCode: "<script>", acceptedRules: true, ageAttested: true) }
        expect(MockURLProtocol.captured.isEmpty, "Rejected auth/consent/invitations send no private request")

        MockURLProtocol.reset([(200, Data("null".utf8)), (200, jsonData(entryJSON()))])
        let absent = try await service.fetchEntry(contestID: contestID)
        expect(absent == nil, "Missing entry JSON null is valid")
        let entry = try await service.enter(contestID: contestID, referralCode: " abcdef123456 ", acceptedRules: true, ageAttested: true)
        expect(entry.points == 5 && entry.referralCount == 2, "Server is source of points and referrals")
        let enroll = MockURLProtocol.captured[1]
        expect(enroll.url?.path == "/rest/v1/rpc/enter_contest" && enroll.httpMethod == "POST", "Enrollment invokes authoritative RPC")
        let body = try JSONSerialization.jsonObject(with: requestBody(enroll)) as! [String: Any]
        expect(Set(body.keys) == Set(["p_contest_id", "p_referral_code", "p_accept_rules", "p_age_attested"]), "Client sends no points or target account")
        expect(body["p_referral_code"] as? String == "ABCDEF123456" && body["p_accept_rules"] as? Bool == true && body["p_age_attested"] as? Bool == true, "Explicit consents and normalized prefilled referral reach RPC")

        MockURLProtocol.reset([(200, jsonData(entryJSON(user: otherUserID)))])
        await expectError(.invalidResponse) { _ = try await service.fetchEntry(contestID: contestID) }
        MockURLProtocol.reset([(200, jsonData(entryJSON(contest: otherUserID)))])
        await expectError(.invalidResponse) { _ = try await service.fetchEntry(contestID: contestID) }
        MockURLProtocol.reset([(400, jsonData(["code": "22023", "message": "Ce concours est terminé."]))])
        await expectError(.server("Ce concours est terminé.")) { _ = try await service.enter(contestID: contestID, referralCode: "", acceptedRules: true, ageAttested: true) }

        let refreshed = token(userID, version: 2)
        await SupabaseService.shared.configure(token: token(userID), refreshToken: refreshed)
        MockURLProtocol.reset([(401, Data()), (200, jsonData(entryJSON()))])
        _ = try await service.fetchEntry(contestID: contestID)
        expect(await SupabaseService.shared.refreshCount == 1, "401 refreshes shared session once")
        expect(MockURLProtocol.captured[1].value(forHTTPHeaderField: "Authorization") == "Bearer \(refreshed)", "Retry uses renewed token")

        MockURLProtocol.reset([(200, jsonData(entryJSON()))], paused: true)
        let pending = Task { try await service.fetchEntry(contestID: contestID) }
        await eventually { MockURLProtocol.captured.count == 1 }
        await signIn(otherUserID)
        MockURLProtocol.releaseResponses()
        await expectError(.sessionChanged) { _ = try await pending.value }
        expect(MockURLProtocol.captured.count == 1, "Account switch never retries as the new account")

        await signIn()
        MockURLProtocol.reset([(401, Data())], paused: true)
        let afterSignOut = Task { try await service.enter(contestID: contestID, referralCode: "", acceptedRules: true, ageAttested: true) }
        await eventually { MockURLProtocol.captured.count == 1 }
        AuthStore.shared.isAuthenticated = false
        AuthStore.shared.currentUser = nil
        await SupabaseService.shared.configure(token: nil)
        MockURLProtocol.releaseResponses()
        await expectError(.sessionChanged) { _ = try await afterSignOut.value }
        expect(await SupabaseService.shared.refreshCount == 0, "Signout prevents 401 refresh/retry")
    }

    static func testVisibleContestService() async throws {
        expect(ContestAccountContext(isAuthenticated: false, userID: nil) == .signedOut, "Only absent auth and absent user form a guest")
        expect(ContestAccountContext(isAuthenticated: false, userID: userID) == .unavailable, "Partially restored account is not a guest")
        expect(ContestAccountContext(isAuthenticated: true, userID: nil) == .unavailable, "Missing signed-in identity fails closed")
        expect(ContestAccountContext(isAuthenticated: true, userID: "invalid") == .unavailable, "Invalid signed-in identity fails closed")
        expect(ContestAccountContext(isAuthenticated: true, userID: userID.uppercased()) == .member(userID), "Account identity is normalized")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let service = ContestService(session: session)

        AuthStore.shared.isAuthenticated = false
        AuthStore.shared.currentUser = nil
        await SupabaseService.shared.configure(token: nil)
        MockURLProtocol.reset([(200, jsonData([contestJSON()]))])
        expect(try await service.fetchContests().count == 1, "A true guest can read public contests")
        let guestRequest = MockURLProtocol.captured[0]
        expect(guestRequest.url?.path == "/rest/v1/rpc/get_visible_contests" && guestRequest.httpMethod == "POST", "Guests use the same visibility RPC")
        expect(guestRequest.value(forHTTPHeaderField: "Authorization") == "Bearer test-public-key", "Only true guest requests use the anonymous key")

        for (authenticated, id) in [(true, Optional<String>.none), (false, Optional(userID)), (true, Optional("invalid"))] {
            AuthStore.shared.isAuthenticated = authenticated
            AuthStore.shared.currentUser = id.map(TestUser.init)
            MockURLProtocol.reset([])
            await expectError(.authenticationRequired) { _ = try await service.fetchContests() }
            expect(MockURLProtocol.captured.isEmpty, "Incomplete auth never sends an anonymous request")
        }
        await signIn(anonymous: true)
        MockURLProtocol.reset([])
        await expectError(.authenticationRequired) { _ = try await service.fetchContests() }
        expect(MockURLProtocol.captured.isEmpty, "An anonymous Supabase user cannot impersonate a signed-in visibility context")
        await signIn()
        await SupabaseService.shared.configure(token: nil)
        await expectError(.authenticationRequired) { _ = try await service.fetchContests() }
        expect(MockURLProtocol.captured.isEmpty, "Missing member token has no anonymous fallback")

        await signIn()
        MockURLProtocol.reset([(200, jsonData([]))])
        expect(try await service.fetchContests().isEmpty, "An excluded account receives an empty visible catalogue")
        MockURLProtocol.reset([(403, Data())])
        await expectError(.authenticationRequired) { _ = try await service.fetchContests() }
        expect(MockURLProtocol.captured.count == 1, "403 does not retry anonymously")
        MockURLProtocol.reset([(500, Data())])
        await expectError(.unavailable) { _ = try await service.fetchContests() }
        expect(MockURLProtocol.captured.count == 1, "RPC failure does not fall back to the unfiltered table")
        MockURLProtocol.reset([(200, Data("null".utf8))])
        await expectError(.invalidResponse) { _ = try await service.fetchContests() }

        let refreshed = token(userID, version: 2)
        await SupabaseService.shared.configure(token: token(userID), refreshToken: refreshed)
        MockURLProtocol.reset([(401, Data()), (200, jsonData([]))])
        expect(try await service.fetchContests().isEmpty, "Token refresh retains account-filtered visibility")
        expect(MockURLProtocol.captured.count == 2 && MockURLProtocol.captured[1].value(forHTTPHeaderField: "Authorization") == "Bearer \(refreshed)", "Visibility retries with renewed member credentials only")
        await SupabaseService.shared.configure(token: token(userID))
        MockURLProtocol.reset([(401, Data())])
        await expectError(.authenticationRequired) { _ = try await service.fetchContests() }
        expect(MockURLProtocol.captured.count == 1, "Failed member refresh never retries anonymously")

        await signIn()
        MockURLProtocol.reset([(200, jsonData([contestJSON()]))], paused: true)
        let beforeSwitch = Task { try await service.fetchContests() }
        await eventually { MockURLProtocol.captured.count == 1 }
        await signIn(otherUserID)
        MockURLProtocol.releaseResponses()
        await expectError(.sessionChanged) { _ = try await beforeSwitch.value }
        expect(MockURLProtocol.captured.count == 1, "Visibility request is pinned to its original account")

        AuthStore.shared.isAuthenticated = false
        AuthStore.shared.currentUser = nil
        await SupabaseService.shared.configure(token: nil)
        MockURLProtocol.reset([(200, jsonData([contestJSON()]))], paused: true)
        let beforeLogin = Task { try await service.fetchContests() }
        await eventually { MockURLProtocol.captured.count == 1 }
        await signIn()
        MockURLProtocol.releaseResponses()
        await expectError(.sessionChanged) { _ = try await beforeLogin.value }

        MockURLProtocol.reset([(200, jsonData([contestJSON()]))], paused: true)
        let beforeLogout = Task { try await service.fetchContests() }
        await eventually { MockURLProtocol.captured.count == 1 }
        AuthStore.shared.isAuthenticated = false
        AuthStore.shared.currentUser = nil
        await SupabaseService.shared.configure(token: nil)
        MockURLProtocol.releaseResponses()
        await expectError(.sessionChanged) { _ = try await beforeLogout.value }
    }

    static func testAccountScopedStore() async {
        let gate = FetchGate()
        var account = ContestAccountContext.signedOut
        let store = ContestStore(fetchContests: { try await gate.fetch() }, account: { account })
        let visible = makeContest(contestID, start: Date().addingTimeInterval(-5), end: Date().addingTimeInterval(60))
        store.start()
        await eventually { gate.calls == 1 }
        gate.resolve([visible])
        await eventually { store.hasVisibleContests }
        account = .member(userID)
        expect(store.contests.isEmpty && store.featured == nil && !store.hasVisibleContests, "Auth context mismatch hides catalogue, banner and menu before root callback")
        store.handleAccountChange(account)
        expect(store.contests.isEmpty && store.featured == nil, "Login immediately clears guest content")
        await eventually { gate.calls == 2 }
        gate.resolve([])
        await eventually { !store.isLoading }
        expect(store.contests.first(where: { $0.id == contestID }) == nil, "A direct invitation cannot find an excluded contest after login")
        let calls = gate.calls
        store.handleAccountChange(account)
        await Task.yield()
        expect(gate.calls == calls, "Unchanged account does not clear or reload for profile/token updates")

        account = .member(otherUserID)
        store.handleAccountChange(account)
        await eventually { gate.calls == 3 }
        gate.resolve([visible])
        await eventually { store.featured != nil }
        let oldAccountRequest = Task { await store.refresh() }
        await eventually { gate.calls == 4 }
        account = .member(userID)
        store.handleAccountChange(account)
        expect(store.contests.isEmpty && store.featured == nil, "Account switch removes old content synchronously")
        await eventually { gate.calls == 5 }
        gate.resolve([visible])
        await oldAccountRequest.value
        expect(store.contests.isEmpty && store.featured == nil, "A late old-account response cannot reveal the excluded contest")
        gate.resolve([])
        await eventually { !store.isLoading }
        expect(!store.hasVisibleContests, "Excluded account keeps menu and promotion hidden")

        account = .signedOut
        store.handleAccountChange(account)
        expect(store.contests.isEmpty, "Logout waits for a fresh anonymous catalogue")
        await eventually { gate.calls == 6 }
        gate.resolve([visible])
        await eventually { store.hasVisibleContests }
        store.handleScenePhase(.background)
        account = .member(userID)
        store.handleAccountChange(account)
        await Task.yield()
        expect(gate.calls == 6 && store.contests.isEmpty, "Background account changes do not start requests")
        store.handleScenePhase(.active)
        await eventually { gate.calls == 7 }
        gate.resolve([])
        await eventually { !store.isLoading }
        expect(store.featured == nil && !store.hasVisibleContests, "Foreground loads the latest account context")
        store.stop()

        let roundTrip = FetchGate()
        account = .signedOut
        let roundTripStore = ContestStore(fetchContests: { try await roundTrip.fetch() }, account: { account })
        roundTripStore.start()
        await eventually { roundTrip.calls == 1 }
        account = .member(userID)
        roundTripStore.handleAccountChange(account)
        await eventually { roundTrip.calls == 2 }
        account = .signedOut
        roundTripStore.handleAccountChange(account)
        await eventually { roundTrip.calls == 3 }
        roundTrip.resolve([visible])
        for _ in 0..<10 { await Task.yield() }
        expect(roundTripStore.contests.isEmpty, "Guest-login-logout round trip invalidates the first guest response")
        roundTrip.resolve([visible])
        for _ in 0..<10 { await Task.yield() }
        expect(roundTripStore.contests.isEmpty, "Intermediate member response is discarded after logout")
        roundTrip.resolve([])
        await eventually { !roundTripStore.isLoading }
        expect(roundTripStore.contests.isEmpty && roundTripStore.error == nil, "Only the last account generation can publish its catalogue")
        roundTripStore.stop()
    }

    static func requestBody(_ request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }

    static func testRouter() {
        let suite = "BusConnect.ContestRouterTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "contests.pendingInvitationURL"
        let firstURL = ContestInvitation.shareURL(contestID: contestID, referralCode: "ABCDEF123456")
        let secondURL = ContestInvitation.shareURL(contestID: otherUserID, referralCode: "FEDCBA654321")
        let router = ContestRouter(defaults: defaults)
        expect(router.destination == nil, "Empty defaults open no contest")
        expect(router.open(firstURL), "Router accepts invitation A")
        let firstID = router.destination!.id
        expect(router.destination?.contestID == contestID && router.destination?.referralCode == "ABCDEF123456", "Router preserves invitation A and referral")
        expect(defaults.string(forKey: key) == firstURL.absoluteString, "Invitation is persisted for launch/auth")
        let relaunched = ContestRouter(defaults: defaults)
        expect(relaunched.destination?.contestID == contestID && relaunched.destination?.referralCode == "ABCDEF123456", "Relaunch restores exact pending invitation")
        expect(router.open(firstURL) && router.destination?.id == firstID, "Duplicate URL keeps existing presentation identity")
        expect(!router.open(URL(string: "https://evil.test/concours/\(contestID)")!), "Router rejects unrelated URL")
        expect(router.destination?.id == firstID && defaults.string(forKey: key) == firstURL.absoluteString, "Invalid URL leaves pending route unchanged")
        expect(router.open(secondURL), "Router accepts replacement invitation B")
        let secondID = router.destination!.id
        router.dismiss(ifMatching: firstID)
        expect(router.destination?.id == secondID && defaults.string(forKey: key) == secondURL.absoluteString, "Late dismissal of A preserves B and its persisted referral")
        router.dismiss(ifMatching: secondID)
        expect(router.destination == nil && defaults.string(forKey: key) == nil, "Matching dismissal clears presentation and persistence")
        _ = router.open(firstURL)
        router.show()
        expect(router.destination != nil && router.destination?.contestID == nil && router.destination?.referralCode == nil, "Showing the contest list clears the invitation contents")
        expect(defaults.string(forKey: key) == nil && ContestRouter(defaults: defaults).destination == nil, "Showing the list removes pending invitation from next launch")
        defaults.set("https://evil.test/concours/\(contestID)", forKey: key)
        expect(ContestRouter(defaults: defaults).destination == nil, "Invalid persisted URL never opens")
    }

    static func testStore() async {
        let gate = FetchGate()
        let store = ContestStore(fetchContests: { try await gate.fetch() })
        store.start()
        await eventually { gate.calls == 1 }
        let duplicate = Task { await store.refresh() }
        for _ in 0..<10 { await Task.yield() }
        expect(gate.calls == 1, "Root/banner/detail refreshes coalesce")
        let current = makeContest("current", start: Date().addingTimeInterval(-5), end: Date().addingTimeInterval(60))
        gate.resolve([current])
        await duplicate.value
        await eventually { store.featured != nil }
        expect(store.hasVisibleContests && !store.isLoading, "Successful refresh populates promotion and menu")

        let failure = Task { await store.refresh() }
        await eventually { gate.calls == 2 }
        gate.fail()
        await failure.value
        expect(store.featured == nil && store.contests.isEmpty && store.error != nil, "Refresh failure removes stale contest and menu")

        let stale = Task { await store.refresh() }
        await eventually { gate.calls == 3 }
        store.handleScenePhase(.background)
        expect(store.contests.isEmpty && store.featured == nil && !store.isLoading, "Background clears immediately")
        gate.resolve([current])
        await stale.value
        expect(store.contests.isEmpty, "Response arriving after background is discarded")
        await store.refresh()
        expect(gate.calls == 3, "No background fetch")
        store.handleScenePhase(.active)
        await eventually { gate.calls == 4 }
        gate.resolve([current])
        await eventually { store.featured != nil }
        store.stop()
        await store.refresh()
        expect(gate.calls == 4 && store.featured == nil, "Stopping clears and prevents refresh")

        let start = Date().addingTimeInterval(0.10)
        let boundaryContest = makeContest("boundary", start: start, end: start.addingTimeInterval(0.15))
        let boundaries = ContestStore(fetchContests: { [boundaryContest] })
        boundaries.start()
        await eventually { boundaries.featured != nil }
        expect(boundaries.featured?.phase(at: boundaries.now) == .upcoming, "Scheduled promotion initially upcoming")
        await eventually { boundaries.featured?.phase(at: boundaries.now) == .open }
        expect(boundaries.featured?.id == "boundary", "Timer opens at exact start without polling")
        await eventually { boundaries.featured == nil }
        expect(boundaries.hasVisibleContests, "End hides promotion while retaining visible contest history")
        boundaries.stop()
    }
}

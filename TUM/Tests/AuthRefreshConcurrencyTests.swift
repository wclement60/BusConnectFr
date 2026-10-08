import Foundation
import Darwin

// EXTRACTED_LOCK
// EXTRACTED_ERRORS

private enum TestConfiguration {
    static let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    static let suite = CommandLine.arguments[2]
    static let shared = FixtureDefaults(url: directory.appendingPathComponent("shared-session.json"))
    static let local = FixtureDefaults(url: directory.appendingPathComponent("local-session.json"))
    static let lockURL = directory.appendingPathComponent("refresh.lock")
}

// File-backed test preferences make each separate executable see the same fake
// credentials without opening the real app group or macOS preference domains.
private final class FixtureDefaults: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    init(url: URL) { self.url = url }
    private func read() -> [String: Any] {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }
    func string(forKey key: String) -> String? {
        lock.lock(); defer { lock.unlock() }; return read()[key] as? String
    }
    func bool(forKey key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }; return read()[key] as? Bool ?? false
    }
    func double(forKey key: String) -> Double {
        lock.lock(); defer { lock.unlock() }; return read()[key] as? Double ?? 0
    }
    func set(_ value: Any?, forKey key: String) {
        lock.lock(); defer { lock.unlock() }
        var object = read(); object[key] = value
        try! JSONSerialization.data(withJSONObject: object).write(to: url, options: .atomic)
    }
    func removeObject(forKey key: String) { set(nil, forKey: key) }
    func removePersistentDomain(forName name: String) { try? FileManager.default.removeItem(at: url) }
    @discardableResult func synchronize() -> Bool { true }
}

@MainActor private final class DeviceTokenService {
    static let shared = DeviceTokenService()
    func uploadCurrentToken() async {}
}

private actor FakeRefreshEndpoint {
    enum Reply { case success, permanentFailure, offline, throttled, serverError }
    var count = 0
    var delay: TimeInterval
    var reply: Reply
    let countFile: URL?

    init(delay: TimeInterval = 0.05, reply: Reply = .success, countFile: URL? = nil) {
        self.delay = delay
        self.reply = reply
        self.countFile = countFile
    }

    func exchange(token: String) async throws -> Data {
        precondition(token.hasPrefix("fake-refresh-"), "Only synthetic credentials are allowed")
        count += 1
        if let countFile {
            let previous = Int((try? String(contentsOf: countFile, encoding: .utf8)) ?? "0") ?? 0
            try String(previous + 1).write(to: countFile, atomically: true, encoding: .utf8)
        }
        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        switch reply {
        case .permanentFailure:
            throw SupabaseError.apiError(statusCode: 400, code: "refresh_token_already_used", message: "Already Used", details: nil)
        case .offline: throw URLError(.notConnectedToInternet)
        case .throttled: throw SupabaseError.apiError(statusCode: 429, code: "over_request_rate_limit", message: nil, details: nil)
        case .serverError: throw SupabaseError.apiError(statusCode: 503, code: "unexpected_failure", message: nil, details: nil)
        case .success:
            return try JSONSerialization.data(withJSONObject: [
                "access_token": "fake-access-new", "refresh_token": "fake-refresh-new", "expires_in": 3600,
            ])
        }
    }
}

private actor SupabaseService {
    private static var sessionDefaults: FixtureDefaults { TestConfiguration.shared }
    private static var localDefaults: FixtureDefaults { TestConfiguration.local }
    private let accessTokenKey = "auth_access_token"
    private let refreshTokenKey = "auth_refresh_token"
    private let accessTokenExpiryKey = "auth_access_token_expires_at"
    private let authURL = "https://example.invalid/auth/v1"
    private var refreshLockURL: URL? = TestConfiguration.lockURL
    private var accessToken: String?
    private var refreshToken: String?
    private var accessTokenExpiresAt: Date?
    private var sessionGeneration = 0
    private var locallySignedOut = false
    private var rejectedRefreshToken: String?
    private var ongoingRefresh: Task<Bool, Never>?
    private var invalidations = 0
    private let endpoint: FakeRefreshEndpoint

    init(endpoint: FakeRefreshEndpoint) {
        self.endpoint = endpoint
        locallySignedOut = Self.localDefaults.bool(forKey: "auth_local_sign_out_pending")
        guard !locallySignedOut else { return }
        Self.sessionDefaults.synchronize()
        accessToken = Self.sessionDefaults.string(forKey: "auth_access_token")
        refreshToken = Self.sessionDefaults.string(forKey: "auth_refresh_token")
        accessTokenExpiresAt = Self.readStoredExpiry()
    }

    // EXTRACTED_REFRESH

    private func post(path: String, body: [String: String], auth: Bool) async throws -> Data {
        precondition(path == authURL + "/token?grant_type=refresh_token")
        return try await endpoint.exchange(token: body["refresh_token"]!)
    }
    private func clearPersistedUserSession() { invalidations += 1; clearSessionUnderLock() }
    func refresh(rejected: String? = nil) async -> Bool { await refreshAccessTokenIfPossible(rejectedAccessToken: rejected) }
    func login() async throws { try await commitNewAuthSession(accessToken: "fake-access-login", refreshToken: "fake-refresh-login", expiresAt: Date().addingTimeInterval(3600)) }
    func unavailableContainer() { refreshLockURL = nil }
    func state() -> (String?, String?, Int) { (accessToken, refreshToken, invalidations) }
}

private var assertions = 0
private func require(_ value: Bool, _ message: String) {
    assertions += 1
    precondition(value, message)
}

private func seed(expired: Bool = true) {
    for defaults in [TestConfiguration.shared, TestConfiguration.local] {
        defaults.removeObject(forKey: "auth_local_sign_out_pending")
        defaults.set("fake-access-old", forKey: "auth_access_token")
        defaults.set("fake-refresh-old", forKey: "auth_refresh_token")
        defaults.set(Date().addingTimeInterval(expired ? -100 : 3600).timeIntervalSince1970,
                     forKey: "auth_access_token_expires_at")
        defaults.synchronize()
    }
}

@main private struct AuthRefreshTests {
    static func main() async throws {
        let mode = CommandLine.arguments[3]
        if mode == "seed" { seed(); return }
        if mode == "cleanup" {
            TestConfiguration.shared.removePersistentDomain(forName: TestConfiguration.suite)
            TestConfiguration.local.removePersistentDomain(forName: TestConfiguration.suite + ".local")
            return
        }
        if mode == "mutation" {
            let service = SupabaseService(endpoint: FakeRefreshEndpoint())
            if CommandLine.arguments[4] == "logout" { await service.signOut() }
            else { try await service.login() }
            return
        }
        if mode == "inspect" {
            let service = SupabaseService(endpoint: FakeRefreshEndpoint())
            let state = await service.state()
            if CommandLine.arguments[4] == "logout" {
                require(state.0 == nil && state.1 == nil, "A cross-process logout is never resurrected")
            } else {
                require(state.0 == "fake-access-login" && state.1 == "fake-refresh-login",
                        "A cross-process login wins over the preceding refresh")
            }
            return
        }
        if mode == "hold" {
            let lock = await SupabaseRefreshFileLock.acquire(at: TestConfiguration.lockURL)!
            defer { lock.release() }
            try "held".write(to: TestConfiguration.directory.appendingPathComponent("lock-held"), atomically: true, encoding: .utf8)
            try await Task.sleep(nanoseconds: 60_000_000_000)
            return
        }
        if mode == "check-lock" {
            let lock = await SupabaseRefreshFileLock.acquire(at: TestConfiguration.lockURL, timeout: 0)
            require(lock != nil, "The kernel releases a lock when its process dies")
            lock?.release()
            return
        }
        if mode == "worker" {
            let endpoint = FakeRefreshEndpoint(delay: Double(CommandLine.arguments[4])!,
                countFile: TestConfiguration.directory.appendingPathComponent("fake-post-count"))
            let service = SupabaseService(endpoint: endpoint)
            require(await service.refresh(), "Cross-process refresh must succeed or adopt")
            let state = await service.state()
            require(state.0 == "fake-access-new" && state.1 == "fake-refresh-new", "Both processes see the same pair")
            return
        }

        seed()
        let endpoint = FakeRefreshEndpoint(delay: 0.15)
        let service = SupabaseService(endpoint: endpoint)
        let outcomes = await withTaskGroup(of: Bool.self, returning: [Bool].self) { group in
            for _ in 0..<30 { group.addTask { await service.refresh() } }
            var values: [Bool] = []
            for await result in group { values.append(result) }
            return values
        }
        require(outcomes.count == 30 && outcomes.allSatisfy { $0 }, "Concurrent callers share success")
        require(await endpoint.count == 1, "Only one POST within the actor")
        await service.refreshSessionAfterReconnect()
        await service.refreshSessionAfterReconnect()
        require(await endpoint.count == 1, "A valid JWT is not proactively rotated again")
        require(await service.refresh(rejected: "fake-access-old"), "A late 401 reuses the current session")
        require(await endpoint.count == 1, "Late 401 does not trigger another rotation")

        let held = await SupabaseRefreshFileLock.acquire(at: TestConfiguration.lockURL)!
        let begin = ProcessInfo.processInfo.systemUptime
        let timedOut = await SupabaseRefreshFileLock.acquire(at: TestConfiguration.lockURL, timeout: 0.1)
        require(timedOut == nil, "An occupied lock times out without entering")
        require(ProcessInfo.processInfo.systemUptime - begin >= 0.1, "The test exercises the waiting path")
        let cancelledWait = Task { await SupabaseRefreshFileLock.acquire(at: TestConfiguration.lockURL, timeout: nil) }
        try await Task.sleep(nanoseconds: 50_000_000)
        cancelledWait.cancel()
        require(await cancelledWait.value == nil, "Cancellation abandons a lock waiter without entering")
        held.release()
        let reacquired = await SupabaseRefreshFileLock.acquire(at: TestConfiguration.lockURL, timeout: 0)
        require(reacquired != nil, "A released lock can be reacquired")
        reacquired?.release()
        let missing = await SupabaseRefreshFileLock.acquire(at: TestConfiguration.directory.appendingPathComponent("missing/refresh.lock"))
        require(missing == nil, "An unavailable shared container fails closed")

        // A delayed failure or success must not undo an explicit new login or logout.
        for reply: FakeRefreshEndpoint.Reply in [.success, .permanentFailure] {
            seed()
            let endpoint = FakeRefreshEndpoint(delay: 0.2, reply: reply)
            let service = SupabaseService(endpoint: endpoint)
            let task = Task { await service.refresh() }
            while await endpoint.count == 0 { try await Task.sleep(nanoseconds: 1_000_000) }
            try await service.login()
            require(!(await task.value), "An obsolete response cannot commit to a newer login")
            let state = await service.state()
            require(state.0 == "fake-access-login" && state.1 == "fake-refresh-login" && state.2 == 0,
                    "New login survives old success and old permanent rejection")
        }
        seed()
        let logoutEndpoint = FakeRefreshEndpoint(delay: 0.2)
        let logoutService = SupabaseService(endpoint: logoutEndpoint)
        let logoutTask = Task { await logoutService.refresh() }
        while await logoutEndpoint.count == 0 { try await Task.sleep(nanoseconds: 1_000_000) }
        await logoutService.signOut()
        require(!(await logoutTask.value), "Signout wins against delayed refresh success")
        let loggedOut = await logoutService.state()
        require(loggedOut.0 == nil && loggedOut.1 == nil, "Refresh cannot resurrect the signed-out session")

        seed()
        let failedLockEndpoint = FakeRefreshEndpoint()
        let failedLockService = SupabaseService(endpoint: failedLockEndpoint)
        await failedLockService.unavailableContainer()
        await failedLockService.signOut()
        let failedLockState = await failedLockService.state()
        require(failedLockState.0 == nil && failedLockState.1 == nil, "Missing app group still clears local credentials")
        require(!(await failedLockService.refresh()), "Local logout cannot adopt an old shared session")
        let restarted = SupabaseService(endpoint: failedLockEndpoint)
        require(!(await restarted.refresh()), "The persisted local logout survives a restart")
        require(await failedLockEndpoint.count == 0, "No old refresh token is posted after local logout")
        try await restarted.login()
        require(await restarted.state().0 == "fake-access-login", "An explicit login removes the local logout marker")

        seed()
        let heldForLogout = await SupabaseRefreshFileLock.acquire(at: TestConfiguration.lockURL)!
        let cancelledLogoutService = SupabaseService(endpoint: FakeRefreshEndpoint())
        let cancelledLogout = Task { await cancelledLogoutService.signOut() }
        try await Task.sleep(nanoseconds: 50_000_000)
        cancelledLogout.cancel()
        await cancelledLogout.value
        let cancelledLogoutState = await cancelledLogoutService.state()
        require(cancelledLogoutState.0 == nil && cancelledLogoutState.1 == nil, "Cancelled lock wait still clears local credentials")
        require(TestConfiguration.shared.string(forKey: "auth_refresh_token") == "fake-refresh-old",
                "Cancelled logout never bypasses an occupied lock to mutate shared credentials")
        heldForLogout.release()

        seed(expired: false)
        let rejectedEndpoint = FakeRefreshEndpoint(reply: .permanentFailure)
        let rejectedService = SupabaseService(endpoint: rejectedEndpoint)
        require(!(await rejectedService.refresh()), "A reused refresh token is rejected")
        require(!(await rejectedService.refresh()), "The rejected token is never retried")
        require(await rejectedEndpoint.count == 1, "Permanent 400 sends at most one POST")
        require(await rejectedService.state().2 == 1, "A permanent rejection invalidates only once, even if JWT not yet expired")

        for reply: FakeRefreshEndpoint.Reply in [.offline, .throttled, .serverError] {
            seed()
            let endpoint = FakeRefreshEndpoint(reply: reply)
            let service = SupabaseService(endpoint: endpoint)
            require(!(await service.refresh()), "Transient failure stays a failure")
            let state = await service.state()
            require(state.0 == "fake-access-old" && state.1 == "fake-refresh-old" && state.2 == 0,
                    "Offline, 429 and 503 preserve the user's session")
        }
        print("Auth refresh concurrency tests passed: \(assertions) assertions")
    }
}

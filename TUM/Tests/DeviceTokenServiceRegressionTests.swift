// Executed by run_device_token_regression_tests.py with the real service source.
// Only UIKit, UserNotifications, authentication and transport are replaced.
// No real Keychain, APNs, Supabase or application UserDefaults are accessed.
import Foundation

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message)
}

@MainActor
final class UserDefaults {
    static let standard = UserDefaults()
    private var values: [String: Any] = [:]
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func string(forKey key: String) -> String? { values[key] as? String }
    func removeObject(forKey key: String) { values.removeValue(forKey: key) }
}

@MainActor
final class UIApplication {
    static let shared = UIApplication()
    var registrationCount = 0
    func registerForRemoteNotifications() { registrationCount += 1 }
}

enum UNAuthorizationStatus { case denied, authorized, provisional, ephemeral }
struct UNNotificationSettings { let authorizationStatus: UNAuthorizationStatus }

@MainActor
final class UNUserNotificationCenter {
    static let instance = UNUserNotificationCenter()
    static func current() -> UNUserNotificationCenter { instance }
    var status = UNAuthorizationStatus.authorized
    func notificationSettings() async -> UNNotificationSettings {
        .init(authorizationStatus: status)
    }
}

@MainActor
final class AuthStore {
    struct User { let id: String }
    static let shared = AuthStore()
    var currentUser: User?
}

@MainActor
final class SupabaseService {
    struct Upload: Equatable { let userId: String; let token: String }
    enum Failure: Error { case unavailable }
    static let shared = SupabaseService()
    var attempts: [Upload] = []
    var completed: [Upload] = []
    var deleted: [Upload] = []
    var operations: [String] = []
    var failuresRemaining = 0
    var heldToken: String?
    var heldRequest: CheckedContinuation<Void, Never>?

    func upsertDeviceToken(userId: String, token: String) async throws {
        let upload = Upload(userId: userId, token: token)
        attempts.append(upload)
        if heldToken == token {
            await withCheckedContinuation { heldRequest = $0 }
        }
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            throw Failure.unavailable
        }
        completed.append(upload)
        operations.append("upload:\(token)")
    }

    func deleteDeviceToken(userId: String, token: String) async throws {
        deleted.append(.init(userId: userId, token: token))
        operations.append("delete:\(token)")
    }
}

// This extension is concatenated into the production source's temporary file;
// it only lets each check await completion without adding production test hooks.
extension DeviceTokenService {
    fileprivate func waitForUploads() async { await uploadTask?.value }
}

@main
struct DeviceTokenServiceRegressionTests {
    @MainActor
    static func main() async throws {
        let service = DeviceTokenService.shared
        let transport = SupabaseService.shared
        let auth = AuthStore.shared
        let application = UIApplication.shared
        UserDefaults.standard.set("copied-from-another-device", forKey: "apns_device_token")
        defer { UserDefaults.standard.removeObject(forKey: "apns_device_token") }

        auth.currentUser = .init(id: "account-a")
        await service.uploadCurrentToken()
        require(application.registrationCount == 1, "Launch must request a fresh APNs token")
        require(transport.attempts.isEmpty, "A restored token from disk must never be uploaded")
        await service.deleteCurrentToken(userId: "account-a", afterSignOut: true)
        require(transport.deleted.isEmpty, "Logout must never delete a token restored from another device")

        auth.currentUser = nil
        service.didRegisterToken(Data([0xaa]))
        await service.waitForUploads()
        require(transport.attempts.isEmpty, "A token callback before login must await authentication")
        auth.currentUser = .init(id: "account-a")
        await service.uploadCurrentToken()
        require(application.registrationCount == 2, "Login must re-register with APNs")
        require(transport.completed == [.init(userId: "account-a", token: "aa")],
                "Login must upload the live token received before authentication")

        auth.currentUser = .init(id: "account-b")
        await service.uploadCurrentToken()
        require(application.registrationCount == 3, "Another account login must re-register")
        require(transport.completed.last == .init(userId: "account-b", token: "aa"),
                "The same token must be reassociated with the newly logged-in account")

        let callsBeforeDenied = transport.attempts.count
        UNUserNotificationCenter.current().status = .denied
        await service.uploadCurrentToken()
        require(application.registrationCount == 3 && transport.attempts.count == callsBeforeDenied,
                "Refresh must respect denied notification permission")
        UNUserNotificationCenter.current().status = .authorized

        transport.heldToken = "bb"
        service.didRegisterToken(Data([0xbb]))
        await eventually { transport.heldRequest != nil }
        service.didRegisterToken(Data([0xcc]))
        service.didRegisterToken(Data([0xdd]))
        await Task.yield()
        require(!transport.attempts.contains { $0.token == "cc" || $0.token == "dd" },
                "Renewed tokens must wait for the preceding in-flight upload")
        transport.heldToken = nil
        transport.heldRequest?.resume()
        transport.heldRequest = nil
        await service.waitForUploads()
        require(!transport.attempts.contains { $0.token == "cc" },
                "A queued token that has already been superseded must be skipped")
        require(transport.completed.suffix(2).map(\.token) == ["bb", "dd"],
                "The newest token must be the final server write")

        transport.failuresRemaining = 10
        service.didRegisterToken(Data([0xee]))
        await service.waitForUploads()
        require(transport.attempts.filter { $0.token == "ee" }.count == 3,
                "A persistent failure must stop after exactly three attempts")
        require(!transport.completed.contains { $0.token == "ee" },
                "A failed registration must not count as successful")

        transport.failuresRemaining = 2
        service.didRegisterToken(Data([0xff]))
        await service.waitForUploads()
        require(transport.attempts.filter { $0.token == "ff" }.count == 3,
                "A transient failure must be retried")
        require(transport.completed.last?.token == "ff", "The third attempt must be able to recover")

        transport.failuresRemaining = 10
        service.didRegisterToken(Data([0x11]))
        await eventually { transport.attempts.contains { $0.token == "11" } }
        transport.failuresRemaining = 0
        service.didRegisterToken(Data([0x22]))
        await service.waitForUploads()
        require(transport.attempts.filter { $0.token == "11" }.count == 1,
                "An obsolete token must not be retried after APNs replaces it")
        require(transport.completed.last?.token == "22", "The replacement token must upload after backoff")

        transport.heldToken = "33"
        service.didRegisterToken(Data([0x33]))
        await eventually { transport.heldRequest != nil }
        auth.currentUser = nil
        let logout = Task { await service.deleteCurrentToken(userId: "account-b", afterSignOut: true) }
        await Task.yield()
        require(transport.deleted.isEmpty, "Logout must wait for the outstanding upload")
        transport.heldToken = nil
        transport.heldRequest?.resume()
        transport.heldRequest = nil
        await logout.value
        let pendingUploadIndex = transport.operations.firstIndex(of: "upload:33")!
        let logoutDeleteIndex = transport.operations.firstIndex(of: "delete:33")!
        require(logoutDeleteIndex > pendingUploadIndex,
                "Logout must delete after the last upload so the device cannot reappear")
        require(transport.deleted.contains(.init(userId: "account-b", token: "33")),
                "Logout deletion must be scoped to the signed-out account")
        let deletionCountAfterLogout = transport.deleted.count

        auth.currentUser = .init(id: "account-b")
        transport.heldToken = "44"
        service.didRegisterToken(Data([0x44]))
        await eventually { transport.heldRequest != nil }
        auth.currentUser = nil
        let supersededLogout = Task {
            await service.deleteCurrentToken(userId: "account-b", afterSignOut: true)
        }
        await Task.yield()
        auth.currentUser = .init(id: "account-c")
        let login = Task { await service.uploadCurrentToken() }
        await Task.yield()
        transport.heldToken = nil
        transport.heldRequest?.resume()
        transport.heldRequest = nil
        await supersededLogout.value
        await login.value
        require(transport.deleted.count == deletionCountAfterLogout,
                "A new login must supersede a queued stale logout")
        require(transport.completed.last == .init(userId: "account-c", token: "44"),
                "The newly logged-in account must own the final token registration")

        transport.heldToken = "55"
        service.didRegisterToken(Data([0x55]))
        await eventually { transport.heldRequest != nil }
        auth.currentUser = nil
        service.didRegisterToken(Data([0x66]))
        let rotatingLogout = Task {
            await service.deleteCurrentToken(userId: "account-c", afterSignOut: true)
        }
        await Task.yield()
        transport.heldToken = nil
        transport.heldRequest?.resume()
        transport.heldRequest = nil
        await rotatingLogout.value
        require(transport.deleted.contains(.init(userId: "account-c", token: "55")),
                "Logout must remove the token actually committed even if APNs rotated during the upload")

        auth.currentUser = .init(id: "account-d")
        service.didRegisterToken(Data([0x77]))
        await service.waitForUploads()
        transport.failuresRemaining = 10
        service.didRegisterToken(Data([0x88]))
        await eventually { transport.attempts.contains { $0.token == "88" } }
        auth.currentUser = nil
        await service.deleteCurrentToken(userId: "account-d", afterSignOut: true)
        require(transport.deleted.contains(.init(userId: "account-d", token: "77")),
                "Logout must also remove the previously registered token when its replacement upload failed")
        require(transport.deleted.contains(.init(userId: "account-d", token: "88")),
                "Logout must cover ambiguous transport failure after a replacement may have committed")

        print("DeviceTokenService regression checks passed (restore, login, ordering, permission, retries, logout).")
    }

    @MainActor
    private static func eventually(_ condition: () -> Bool) async {
        for _ in 0..<10_000 {
            if condition() { return }
            await Task.yield()
        }
        preconditionFailure("An expected async operation did not start")
    }
}

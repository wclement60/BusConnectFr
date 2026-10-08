// The runner extracts the actual production store and server snapshot model.
// All requests below are isolated fixtures. No account or server is contacted.
import Foundation
import Combine

// EXTRACTED_SNAPSHOT

struct AdminRole { let id: String; let displayName: String; let level: Int }
struct AdminRoleBadgeItem { let id: String; let displayName: String; let level: Int }
enum FixtureError: Error { case offline }

@MainActor final class AuthStore {
    struct User { let id: String }
    static let shared = AuthStore()
    var isAuthenticated = true
    var currentUser: User? = .init(id: "account-a")
}

@MainActor final class Gate {
    private(set) var entered = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async {
        entered = true
        await withCheckedContinuation { continuation = $0 }
    }
    func release() { continuation?.resume(); continuation = nil }
    func waitUntilEntered() async {
        for _ in 0..<10_000 {
            if entered { return }
            await Task.yield()
        }
        preconditionFailure("Expected fixture request did not start")
    }
}

@MainActor final class SupabaseService {
    struct Plan {
        let snapshot: SupabaseAdminAccessSnapshot?
        var gate: Gate? = nil
    }
    static let shared = SupabaseService()
    var plans: [Plan] = []
    var requests = 0
    func fetchMyAdminAccessSnapshot() async throws -> SupabaseAdminAccessSnapshot {
        precondition(!plans.isEmpty, "Unexpected extra permission RPC")
        let plan = plans.removeFirst()
        requests += 1
        if let gate = plan.gate { await gate.wait() }
        guard let snapshot = plan.snapshot else { throw FixtureError.offline }
        return snapshot
    }
}

@MainActor enum AdminPermissionsAPI {
    struct Plan { var roles: [AdminRole] = []; var gate: Gate? = nil }
    static var plans: [String: Plan] = [:]
    static var requests: [String] = []
    static func fetchAssignedRoles(userId: String) async -> [AdminRole] {
        requests.append(userId)
        let plan = plans[userId] ?? Plan()
        if let gate = plan.gate { await gate.wait() }
        return plan.roles
    }
}

// EXTRACTED_STORE

@main struct AdminPermissionsStoreRegressionTests {
    @MainActor static func main() async throws {
        var count = 0
        func check(_ value: @autoclosure () -> Bool, _ reason: String) {
            count += 1
            precondition(value(), reason)
        }
        let store = AdminPermissionsStore.shared
        let api = SupabaseService.shared
        func reset() {
            store.clear()
            AuthStore.shared.isAuthenticated = true
            AuthStore.shared.currentUser = .init(id: "account-a")
            api.plans = []
            api.requests = 0
            AdminPermissionsAPI.plans = [:]
            AdminPermissionsAPI.requests = []
        }
        func access(_ allowed: Bool, _ codes: [String]) -> SupabaseAdminAccessSnapshot {
            .init(allowed: allowed, codes: codes)
        }
        func denied(_ reason: String) {
            check(!store.hasAdminAccess && store.permissions.isEmpty
                  && !store.hasPermission("admin.trips.manage") && !store.hasPermission("admin.all"), reason)
        }

        let decoded = try JSONDecoder().decode(SupabaseAdminAccessSnapshot.self,
            from: Data(#"{"allowed":true,"codes":["admin.trips.manage"]}"#.utf8))
        check(decoded.allowed && decoded.codes == ["admin.trips.manage"], "The server snapshot decodes its authoritative access and codes")

        reset()
        AuthStore.shared.isAuthenticated = false
        AuthStore.shared.currentUser = nil
        await store.load(userId: "account-a", modtools: 1)
        denied("An unauthenticated invocation cannot infer permissions from a profile flag")
        check(api.requests == 0 && !store.isLoading, "An unauthenticated invocation does not issue a permission request")

        reset()
        api.plans = [.init(snapshot: access(true, ["admin.trips.manage"]))]
        await store.load(userId: "account-a", modtools: nil)
        check(store.hasAdminAccess && store.hasPermission("admin.trips.manage"), "The server's trip permission enables the shield")
        check(!store.hasPermission("admin.users.manage"), "A trip manager is not promoted to unrelated permissions")
        check(api.requests == 1 && !store.isLoading, "One authoritative snapshot completes the permission load")

        reset()
        api.plans = [.init(snapshot: access(true, ["admin.all"]))]
        await store.load(userId: "account-a", modtools: nil)
        check(store.hasAdminAccess && store.hasPermission("admin.trips.manage")
              && store.hasPermission("admin.users.manage"), "The server's admin.all grants existing permission checks")

        reset()
        api.plans = [.init(snapshot: access(true, []))]
        await store.load(userId: "account-a", modtools: nil)
        check(store.hasAdminAccess && !store.hasPermission("admin.trips.manage"), "General admin access without a code does not grant trip management")

        reset()
        api.plans = [.init(snapshot: access(false, ["admin.all", "admin.trips.manage"]))]
        await store.load(userId: "account-a", modtools: 1)
        denied("Server denial overrides contradictory permission codes and legacy profile flags")
        check(store.roleBadges.isEmpty && store.assignedRoles.isEmpty, "A denied account receives no admin identity badge")
        check(!store.isLoading, "A denial finishes its loading state")

        reset()
        api.plans = [.init(snapshot: access(true, ["admin.all"])), .init(snapshot: nil)]
        await store.load(userId: "account-a", modtools: nil)
        check(store.hasPermission("admin.trips.manage"), "The error fixture begins with a previously valid grant")
        await store.load(userId: "account-a", modtools: 1)
        denied("A permission RPC error cannot keep old grants or infer them from modtools")
        check(store.assignedRoles.isEmpty && !store.isLoading, "A failed reload clears obsolete role presentation")

        reset()
        let rolesGate = Gate()
        api.plans = [.init(snapshot: access(true, ["admin.trips.manage"]))]
        AdminPermissionsAPI.plans["account-a"] = .init(roles: [.init(id: "driver", displayName: "Gestion des courses", level: 50)], gate: rolesGate)
        let loadingBadges = Task { await store.load(userId: "account-a", modtools: nil) }
        await rolesGate.waitUntilEntered()
        check(store.hasAdminAccess && store.hasPermission("admin.trips.manage"), "Trip permissions publish before the optional role badges finish loading")
        check(store.assignedRoles.isEmpty, "Pending badge metadata is not fabricated")
        rolesGate.release()
        await loadingBadges.value
        check(store.assignedRoles.map(\.id) == ["driver"] && !store.isLoading, "Badges can finish without changing the validated permissions")

        reset()
        let clearGate = Gate()
        api.plans = [.init(snapshot: access(true, ["admin.all"]), gate: clearGate)]
        let beforeClear = Task { await store.load(userId: "account-a", modtools: nil) }
        await clearGate.waitUntilEntered()
        store.clear()
        denied("Signing out clears permissions immediately while the RPC is pending")
        clearGate.release()
        await beforeClear.value
        denied("A response arriving after clear cannot restore the previous account's permission")
        check(AdminPermissionsAPI.requests.isEmpty && !store.isLoading, "An obsolete response cannot start role requests or revive loading")

        reset()
        let switchedAccountGate = Gate()
        api.plans = [.init(snapshot: access(true, ["admin.all"])),
                     .init(snapshot: access(false, []), gate: switchedAccountGate)]
        AdminPermissionsAPI.plans["account-a"] = .init(roles: [.init(id: "owner-a", displayName: "Compte A", level: 100)])
        await store.load(userId: "account-a", modtools: 1)
        check(store.hasPermission("admin.trips.manage") && !store.assignedRoles.isEmpty,
              "The account-switch fixture starts with an existing grant and role badge")
        AuthStore.shared.currentUser = .init(id: "account-b")
        let switchedAccount = Task { await store.load(userId: "account-b", modtools: nil) }
        await switchedAccountGate.waitUntilEntered()
        denied("Loading another account clears the previous account's grant before the pending RPC returns")
        check(store.assignedRoles.isEmpty && store.roleBadges.isEmpty && store.isLoading,
              "The new account cannot inherit old badges while its permissions are loading")
        switchedAccountGate.release()
        await switchedAccount.value
        denied("The new account's server denial keeps the old account's privilege cleared")
        check(!store.isLoading, "The new account completes its own permission loading")

        reset()
        let oldGate = Gate(), newGate = Gate()
        api.plans = [.init(snapshot: access(true, ["admin.all"]), gate: oldGate),
                     .init(snapshot: access(false, []), gate: newGate)]
        let oldAccount = Task { await store.load(userId: "account-a", modtools: nil) }
        await oldGate.waitUntilEntered()
        AuthStore.shared.currentUser = .init(id: "account-b")
        let newAccount = Task { await store.load(userId: "account-b", modtools: nil) }
        await newGate.waitUntilEntered()
        oldGate.release()
        await oldAccount.value
        denied("An old account's response cannot grant access while the new account is being verified")
        check(store.isLoading, "Finishing an obsolete load cannot clear the current account's loading state")
        newGate.release()
        await newAccount.value
        denied("The newest account's denial remains authoritative")
        check(!store.isLoading, "The newest response owns completion of loading")

        reset()
        let staleRoles = Gate()
        api.plans = [.init(snapshot: access(true, ["admin.all"])),
                     .init(snapshot: access(true, ["admin.trips.manage"]))]
        AdminPermissionsAPI.plans["account-a"] = .init(roles: [.init(id: "old-owner", displayName: "Ancien compte", level: 100)], gate: staleRoles)
        AdminPermissionsAPI.plans["account-b"] = .init(roles: [.init(id: "current-manager", displayName: "Compte actuel", level: 50)])
        let oldBadges = Task { await store.load(userId: "account-a", modtools: nil) }
        await staleRoles.waitUntilEntered()
        AuthStore.shared.currentUser = .init(id: "account-b")
        await store.load(userId: "account-b", modtools: nil)
        check(store.permissions == ["admin.trips.manage"] && store.assignedRoles.map(\.id) == ["current-manager"],
              "The newly selected account replaces permissions and badge metadata")
        staleRoles.release()
        await oldBadges.value
        check(store.permissions == ["admin.trips.manage"] && store.assignedRoles.map(\.id) == ["current-manager"],
              "Late role metadata cannot overwrite a new account's badges or privileges")

        reset()
        let clearRoles = Gate()
        api.plans = [.init(snapshot: access(true, ["admin.all"]))]
        AdminPermissionsAPI.plans["account-a"] = .init(roles: [.init(id: "old-owner", displayName: "Ancien compte", level: 100)], gate: clearRoles)
        let clearedBadges = Task { await store.load(userId: "account-a", modtools: nil) }
        await clearRoles.waitUntilEntered()
        store.clear()
        clearRoles.release()
        await clearedBadges.value
        denied("Clearing during badge loading invalidates the old permission load as well")
        check(store.assignedRoles.isEmpty && store.roleBadges.isEmpty, "Late badges cannot restore a signed-out admin identity")

        reset()
        api.plans = [.init(snapshot: access(true, ["admin.all"]))]
        await store.load(userId: "account-a", modtools: nil)
        store.clear()
        AuthStore.shared.currentUser = .init(id: "account-b")
        api.plans = [.init(snapshot: access(true, ["admin.trips.manage"]))]
        AdminPermissionsAPI.plans["account-b"] = .init(roles: [.init(id: "current-manager", displayName: "Compte B", level: 50)])
        await store.load(userId: "account-b", modtools: nil)
        let countBeforeObsoleteInvocation = api.requests
        await store.load(userId: "account-a", modtools: 1)
        check(store.permissions == ["admin.trips.manage"] && store.assignedRoles.map(\.id) == ["current-manager"],
              "An old task starting after account B signs in cannot clear or replace B's permissions")
        check(api.requests == countBeforeObsoleteInvocation && !store.isLoading,
              "An obsolete account invocation is rejected before changing generation or calling the server")

        reset()
        let changedIdentity = Gate()
        api.plans = [.init(snapshot: access(true, ["admin.all"]), gate: changedIdentity)]
        let capturedIdentity = Task { await store.load(userId: "account-a", modtools: nil) }
        await changedIdentity.waitUntilEntered()
        AuthStore.shared.currentUser = .init(id: "account-b")
        changedIdentity.release()
        await capturedIdentity.value
        denied("Even without a newer load, a response for another authenticated account cannot grant access")
        check(AdminPermissionsAPI.requests.isEmpty, "An identity change during the permission RPC prevents role fetches")

        reset()
        let signedOut = Gate()
        api.plans = [.init(snapshot: access(true, ["admin.all"]), gate: signedOut)]
        let beforeSignOut = Task { await store.load(userId: "account-a", modtools: nil) }
        await signedOut.waitUntilEntered()
        AuthStore.shared.isAuthenticated = false
        AuthStore.shared.currentUser = nil
        signedOut.release()
        await beforeSignOut.value
        denied("A response received after authentication ends cannot publish permissions")
        check(AdminPermissionsAPI.requests.isEmpty && !store.isLoading, "A signed-out response ends cleanly without loading badges")

        print("AdminPermissionsStore: \(count) regression checks PASS")
    }
}

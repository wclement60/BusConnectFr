// Minimal dependencies for typechecking the real tracker against an actor-isolated JWT.
// The actual SupabaseService is an actor; the deterministic transport test is @MainActor.
import Foundation
import SwiftUI

enum AdminDestination: String { case onlineUsers }
@MainActor final class AuthStore {
    struct User { let id: String }
    static let shared = AuthStore()
    var currentUser: User?
}
@MainActor final class GoogleAnalyticsService {
    static let shared = GoogleAnalyticsService()
    func logScreenView(_ path: String) {}
    func syncUserId(_ user: String?) {}
}
actor SupabaseService {
    static let shared = SupabaseService()
    private var token: String?
    func setToken(_ value: String?) { token = value }
    var userJwt: String? { token }
    func rpcVoid(_ name: String, params: [String: Any]) async throws {}
}

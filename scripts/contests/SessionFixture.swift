import Foundation

// This executable compiles the real contest files and the real appended auth
// extension. Only the existing app/session surroundings are replaced here.
enum Config {
    static let supabaseURL = "https://contest-tests.invalid"
    static let supabaseAnonKey = "test-public-key"
}

struct TestUser { let id: String }

@MainActor final class AuthStore {
    static let shared = AuthStore()
    var isAuthenticated = false
    var currentUser: TestUser?
}

actor SupabaseService {
    static let shared = SupabaseService()
    private var userJwt: String?
    private var isTokenExpiredOrExpiringSoon = false
    private var replacementToken: String?
    private(set) var refreshCount = 0

    func configure(token: String?, expiresSoon: Bool = false, refreshToken: String? = nil) {
        userJwt = token
        isTokenExpiredOrExpiringSoon = expiresSoon
        replacementToken = refreshToken
        refreshCount = 0
    }

    private func refreshAccessTokenIfPossible(rejectedAccessToken: String? = nil) async -> Bool {
        refreshCount += 1
        guard let replacementToken else { return false }
        userJwt = replacementToken
        isTokenExpiredOrExpiringSoon = false
        return true
    }
}

import Foundation

/// Uses the existing signed-in Supabase session; no separate contest account or token storage.
@MainActor
final class ContestService {
    static let shared = ContestService()
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func fetchContests() async throws -> [Contest] {
        let account = ContestAccountContext.current
        var request = makeRequest(url: URL(string: Config.supabaseURL + "/rest/v1/rpc/get_visible_contests")!)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        let data: Data
        switch account {
        case .member(let userID):
            // The RPC excludes OFF and account-specific exclusions, including for admins.
            // A failed/expired member session must never retry with anonymous visibility.
            data = try await SupabaseService.shared.contestAuthenticatedRequest(request, expectedUserID: userID, session: session)
        case .signedOut:
            request.setValue("Bearer \(Config.supabaseAnonKey)", forHTTPHeaderField: "Authorization")
            let (body, response) = try await session.data(for: request)
            try Task.checkCancellation()
            guard ContestAccountContext.current == account else { throw ContestError.sessionChanged }
            try ContestHTTP.validate(response, data: body)
            data = body
        case .unavailable:
            throw ContestError.authenticationRequired
        }
        guard ContestAccountContext.current == account else { throw ContestError.sessionChanged }
        do {
            return try ContestJSON.decoder().decode([Contest].self, from: data)
                .filter { $0.phase() != .hidden }
        } catch { throw ContestError.invalidResponse }
    }

    func fetchEntry(contestID: String) async throws -> ContestEntry? {
        let userID = try authenticatedUserID()
        let data = try await rpc("get_contest_entry", body: ["p_contest_id": contestID], contestID: contestID, userID: userID)
        let entry: ContestEntry?
        do { entry = try ContestJSON.decoder().decode(ContestEntry?.self, from: data) }
        catch { throw ContestError.invalidResponse }
        if let entry { try validate(entry: entry, contestID: contestID, userID: userID) }
        return entry
    }

    func enter(contestID: String, referralCode: String, acceptedRules: Bool, ageAttested: Bool) async throws -> ContestEntry {
        guard acceptedRules, ageAttested else { throw ContestError.consentRequired }
        let userID = try authenticatedUserID()
        let code = referralCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard code.isEmpty || code.range(of: "^[A-Z0-9-]{1,64}$", options: .regularExpression) != nil else { throw ContestError.invalidInvitation }
        let body: [String: Any] = [
            "p_contest_id": contestID,
            "p_referral_code": code.isEmpty ? NSNull() : code as Any,
            "p_accept_rules": acceptedRules,
            "p_age_attested": ageAttested
        ]
        let data = try await rpc("enter_contest", body: body, contestID: contestID, userID: userID)
        let entry: ContestEntry
        do { entry = try ContestJSON.decoder().decode(ContestEntry.self, from: data) }
        catch { throw ContestError.invalidResponse }
        try validate(entry: entry, contestID: contestID, userID: userID)
        return entry
    }

    private func authenticatedUserID() throws -> String {
        guard AuthStore.shared.isAuthenticated,
              let id = AuthStore.shared.currentUser?.id, ContestInvitation.validID(id) else {
            throw ContestError.authenticationRequired
        }
        return id.lowercased()
    }

    private func rpc(_ name: String, body: [String: Any], contestID: String, userID: String) async throws -> Data {
        guard ContestInvitation.validID(contestID) else { throw ContestError.invalidInvitation }
        var request = makeRequest(url: URL(string: Config.supabaseURL + "/rest/v1/rpc/" + name)!)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data = try await SupabaseService.shared.contestAuthenticatedRequest(request, expectedUserID: userID, session: session)
        guard AuthStore.shared.isAuthenticated,
              AuthStore.shared.currentUser?.id.lowercased() == userID else { throw ContestError.sessionChanged }
        return data
    }

    private func makeRequest(url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue(Config.supabaseAnonKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        return request
    }

    private func validate(entry: ContestEntry, contestID: String, userID: String) throws {
        guard entry.contestID.lowercased() == contestID.lowercased(),
              entry.userID?.lowercased() == userID else { throw ContestError.invalidResponse }
    }
}

enum ContestHTTP {
    /// Do not log response bodies: participation responses contain personal referral codes.
    static func validate(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw ContestError.invalidResponse }
        guard !(200..<300).contains(http.statusCode) else { return }
        if http.statusCode == 401 || http.statusCode == 403 { throw ContestError.authenticationRequired }
        if http.statusCode == 404 { throw ContestError.unavailable }
        if let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           body["code"] as? String == "22023", let message = body["message"] as? String, !message.isEmpty {
            throw ContestError.server(String(message.prefix(1000)))
        }
        throw ContestError.unavailable
    }
}

@MainActor
extension ContestAccountContext {
    static var current: ContestAccountContext {
        ContestAccountContext(isAuthenticated: AuthStore.shared.isAuthenticated, userID: AuthStore.shared.currentUser?.id)
    }
}

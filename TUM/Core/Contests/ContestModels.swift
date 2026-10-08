import Foundation

/// Distinguish a true guest from an account whose session is still changing.
enum ContestAccountContext: Equatable, Sendable {
    case signedOut
    case member(String)
    case unavailable

    init(isAuthenticated: Bool, userID: String?) {
        if isAuthenticated, let userID, ContestInvitation.validID(userID) {
            self = .member(userID.lowercased())
        } else if !isAuthenticated && userID == nil {
            self = .signedOut
        } else {
            self = .unavailable
        }
    }
}

enum ContestPhase: String, Codable, Sendable {
    case hidden, upcoming, open, ended
}

struct Contest: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let description: String
    let imageURL: String?
    let rulesText: String
    let publicationMode: String
    let startsAt: Date
    let endsAt: Date
    let entryPoints: Int
    let referralPoints: Int
    let maxReferrals: Int?
    let minAge: Int

    enum CodingKeys: String, CodingKey {
        case id, title, description
        case imageURL = "image_url", rulesText = "rules_text", publicationMode = "publication_mode"
        case startsAt = "starts_at", endsAt = "ends_at", entryPoints = "entry_points"
        case referralPoints = "referral_points", maxReferrals = "max_referrals", minAge = "min_age"
    }

    func phase(at now: Date = Date()) -> ContestPhase {
        guard publicationMode == "on" || publicationMode == "upcoming",
              startsAt.timeIntervalSince1970.isFinite, endsAt.timeIntervalSince1970.isFinite,
              endsAt > startsAt else { return .hidden }
        if now >= endsAt { return .ended }
        return now < startsAt ? .upcoming : .open
    }

    /// Prefer an open contest ending soon, then the next announcement. Preserve input order.
    static func featured(in contests: [Contest], at now: Date = Date()) -> Contest? {
        contests.filter { [.open, .upcoming].contains($0.phase(at: now)) }.sorted { left, right in
            let leftOpen = left.phase(at: now) == .open
            let rightOpen = right.phase(at: now) == .open
            if leftOpen != rightOpen { return leftOpen }
            let leftDate = leftOpen ? left.endsAt : left.startsAt
            let rightDate = rightOpen ? right.endsAt : right.startsAt
            return leftDate == rightDate ? left.id < right.id : leftDate < rightDate
        }.first
    }
}

struct ContestEntry: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let contestID: String
    let userID: String?
    let referralCode: String
    let referredByCode: String?
    let status: String
    let disqualificationReason: String?
    let points: Int
    let referralCount: Int

    enum CodingKeys: String, CodingKey {
        case id, status, points
        case contestID = "contest_id", userID = "user_id", referralCode = "referral_code"
        case referredByCode = "referred_by_code", disqualificationReason = "disqualification_reason"
        case referralCount = "referral_count"
    }
}

struct ContestInvitation: Identifiable, Equatable, Sendable {
    let contestID: String
    let referralCode: String?
    var id: String { contestID + ":" + (referralCode ?? "") }

    init(contestID: String, referralCode: String? = nil) {
        self.contestID = contestID.lowercased()
        self.referralCode = referralCode
    }

    init?(url: URL) {
        guard let parsed = Self.parse(url) else { return nil }
        self = parsed
    }

    static func parse(_ url: URL) -> ContestInvitation? {
        let raw = url.absoluteString
        guard !raw.contains("\\"), !raw.contains("#"),
              !raw.unicodeScalars.contains(where: { $0.value <= 32 || $0.value == 127 }),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil,
              let scheme = components.scheme?.lowercased(),
              let separator = raw.range(of: "://") else { return nil }
        let tail = raw[separator.upperBound...]
        let authority = String(tail.prefix { $0 != "/" && $0 != "?" && $0 != "#" })
        let items = components.queryItems ?? []
        let refs = items.filter { $0.name == "ref" }
        guard refs.count <= 1 else { return nil }

        let contestID: String
        if scheme == "https" {
            guard ["www.busconnect.fr", "busconnect.fr"].contains(components.host?.lowercased() ?? ""),
                  components.port == nil || components.port == 443,
                  authority.range(of: "^(?:www\\.)?busconnect\\.fr(?::443)?$", options: [.regularExpression, .caseInsensitive]) != nil,
                  !items.contains(where: { $0.name == "contestId" }) else { return nil }
            let rawPath = components.percentEncodedPath
            // Inspect encoded path rather than URL.path, which decodes escapes.
            let pieces = rawPath.split(separator: "/", omittingEmptySubsequences: false)
            guard pieces.count == 3 || (pieces.count == 4 && pieces[3].isEmpty),
                  pieces[0].isEmpty, pieces[1] == "concours" else { return nil }
            contestID = String(pieces[2])
        } else if scheme == "busconnect" {
            guard components.host == "contest", authority == "contest", components.port == nil,
                  components.percentEncodedPath.isEmpty || components.percentEncodedPath == "/" else { return nil }
            let ids = items.filter { $0.name == "contestId" }
            guard ids.count == 1, let value = ids[0].value else { return nil }
            contestID = value
        } else { return nil }

        guard validID(contestID) else { return nil }
        let rawRef = refs.first?.value ?? ""
        guard !rawRef.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { return nil }
        let code = rawRef.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard code.isEmpty || code.range(of: "^[A-Z0-9-]{1,64}$", options: .regularExpression) != nil else { return nil }
        return ContestInvitation(contestID: contestID, referralCode: code.isEmpty ? nil : code)
    }

    static func shareURL(contestID: String, referralCode: String) -> URL {
        var components = URLComponents(string: "https://www.busconnect.fr")!
        components.path = "/concours/" + contestID.lowercased()
        components.queryItems = [URLQueryItem(name: "ref", value: referralCode)]
        return components.url!
    }

    static func validID(_ value: String) -> Bool {
        value.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", options: [.regularExpression, .caseInsensitive]) != nil
    }
}

enum ContestJSON {
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: value) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            if let date = formatter.date(from: value) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Date de concours invalide.")
        }
        return decoder
    }
}

enum ContestError: LocalizedError, Equatable {
    case authenticationRequired, sessionChanged, consentRequired, invalidInvitation, invalidResponse
    case unavailable, server(String)

    var errorDescription: String? {
        switch self {
        case .authenticationRequired: return "Connectez-vous ou créez un compte pour participer."
        case .sessionChanged: return "Votre session a changé. Actualisez le concours avant de continuer."
        case .consentRequired: return "Acceptez le règlement et confirmez votre âge avant de participer."
        case .invalidInvitation: return "Ce lien ou ce code de parrainage est invalide."
        case .invalidResponse: return "La réponse du concours est invalide. Veuillez réessayer."
        case .unavailable: return "Les concours sont indisponibles. Réessayez dans quelques instants."
        case .server(let message): return message
        }
    }
}

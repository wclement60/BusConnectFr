import Foundation

// MARK: - Modèle

struct SpecialModal: Decodable, Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String?
    let isActive: Bool
    let campaignVersion: Int
    let lastTriggeredAt: Date?
    let lastTriggeredBy: String?
    let updatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, title, subtitle
        case isActive, campaignVersion, lastTriggeredAt, lastTriggeredBy, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        isActive = try c.decodeIfPresent(Bool.self, forKey: .isActive) ?? false
        campaignVersion = try c.decodeIfPresent(Int.self, forKey: .campaignVersion) ?? 0
        lastTriggeredBy = try c.decodeIfPresent(String.self, forKey: .lastTriggeredBy)
        lastTriggeredAt = Self.decodeDate(from: c, forKey: .lastTriggeredAt)
        updatedAt = Self.decodeDate(from: c, forKey: .updatedAt)
    }

    private static func decodeDate(from c: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) -> Date? {
        if let date = try? c.decodeIfPresent(Date.self, forKey: key) { return date }
        guard let raw = try? c.decodeIfPresent(String.self, forKey: key), !raw.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: raw) { return d }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: raw)
    }
}

enum SpecialModalID {
    static let facebookFollow = "facebook_follow"
}

// MARK: - API

enum SpecialModalsAPI {
    private static let select = """
    id,title,subtitle,is_active,campaign_version,last_triggered_at,last_triggered_by,updated_at
    """

    static func loadAll() async throws -> [SpecialModal] {
        try await SupabaseService.shared.fetch(
            from: "special_modals",
            select: select,
            order: "id"
        )
    }

    static func load(id: String) async throws -> SpecialModal? {
        let rows: [SpecialModal] = try await SupabaseService.shared.fetch(
            from: "special_modals",
            query: ["id": "eq.\(id)"],
            select: select,
            limit: 1
        )
        return rows.first
    }

    static func trigger(id: String) async throws -> SpecialModal {
        let rows: [SpecialModal] = try await SupabaseService.shared.rpc(
            "trigger_special_modal",
            params: ["p_id": id]
        )
        guard let row = rows.first else {
            throw SupabaseError.decodingError("Réponse vide (trigger_special_modal)")
        }
        return row
    }

    static func deactivate(id: String) async throws -> SpecialModal {
        let rows: [SpecialModal] = try await SupabaseService.shared.rpc(
            "deactivate_special_modal",
            params: ["p_id": id]
        )
        guard let row = rows.first else {
            throw SupabaseError.decodingError("Réponse vide (deactivate_special_modal)")
        }
        return row
    }
}

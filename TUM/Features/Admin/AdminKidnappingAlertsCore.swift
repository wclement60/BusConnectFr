import Foundation
import SwiftUI

// MARK: - Modèles

struct KidnappingAlert: Decodable, Identifiable, Hashable {
    let id: String
    let title: String
    let message: String
    let details: String?
    let location: String
    let timeLastSeen: String
    let contactInfo: String
    let priority: String
    let isActive: Bool
    let childDescription: String?
    let circumstances: String?
    let photoUrls: [String]?
    let mainPhotoUrl: String?
    let createdAt: Date?
    let updatedAt: Date?
    let expiresAt: Date?
}

struct KidnappingAlertStats {
    var total = 0
    var active = 0
    var views = 0
}

struct KidnappingAlertForm: Equatable {
    var title = "ALERTE ENLÈVEMENT"
    var message = ""
    var details = ""
    var location = ""
    var timeLastSeen = ""
    var contactInfo = ""
    var priority = "critical"
    var childDescription = ""
    var circumstances = ""
    var mainPhotoUrl = ""
    var photoUrls: [String] = []
    var isActive = true
    var expiresAt: Date?

    init() {}

    init(alert: KidnappingAlert) {
        title = alert.title
        message = alert.message
        details = alert.details ?? ""
        location = alert.location
        timeLastSeen = alert.timeLastSeen
        contactInfo = alert.contactInfo
        priority = alert.priority
        childDescription = alert.childDescription ?? ""
        circumstances = alert.circumstances ?? ""
        mainPhotoUrl = alert.mainPhotoUrl ?? ""
        photoUrls = alert.photoUrls ?? []
        isActive = alert.isActive
        expiresAt = alert.expiresAt
    }

    var isValid: Bool {
        !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !timeLastSeen.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !contactInfo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var cleanedPhotoUrls: [String] {
        photoUrls.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}

enum KidnappingAlertPriority: String, CaseIterable, Identifiable {
    case critical, high, medium, low

    var id: String { rawValue }

    var label: String {
        switch self {
        case .critical: return "Critique"
        case .high: return "Élevée"
        case .medium: return "Moyenne"
        case .low: return "Faible"
        }
    }

    var color: Color {
        switch self {
        case .critical: return .red
        case .high: return .orange
        case .medium: return .yellow
        case .low: return .blue
        }
    }
}

// MARK: - Payloads

private struct KidnappingAlertInsertPayload: Encodable {
    let title: String
    let message: String
    let details: String?
    let location: String
    let timeLastSeen: String
    let contactInfo: String
    let priority: String
    let isActive: Bool
    let childDescription: String?
    let circumstances: String?
    let photoUrls: [String]
    let mainPhotoUrl: String?
    let expiresAt: String?
    let createdBy: String?

    enum CodingKeys: String, CodingKey {
        case title, message, details, location, priority
        case timeLastSeen = "time_last_seen"
        case contactInfo = "contact_info"
        case isActive = "is_active"
        case childDescription = "child_description"
        case circumstances
        case photoUrls = "photo_urls"
        case mainPhotoUrl = "main_photo_url"
        case expiresAt = "expires_at"
        case createdBy = "created_by"
    }
}

private struct KidnappingAlertUpdatePayload: Encodable {
    let title: String
    let message: String
    let details: String?
    let location: String
    let timeLastSeen: String
    let contactInfo: String
    let priority: String
    let isActive: Bool
    let childDescription: String?
    let circumstances: String?
    let photoUrls: [String]
    let mainPhotoUrl: String?
    let expiresAt: String?
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case title, message, details, location, priority
        case timeLastSeen = "time_last_seen"
        case contactInfo = "contact_info"
        case isActive = "is_active"
        case childDescription = "child_description"
        case circumstances
        case photoUrls = "photo_urls"
        case mainPhotoUrl = "main_photo_url"
        case expiresAt = "expires_at"
        case updatedAt = "updated_at"
    }
}

private struct KidnappingActivePatch: Encodable {
    let isActive: Bool
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case isActive = "is_active"
        case updatedAt = "updated_at"
    }
}

private struct KidnappingAlertStatusRow: Decodable {
    let isActive: Bool?
}

// MARK: - Helpers

enum KidnappingAlertFormatting {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    static func date(_ value: Date?) -> String {
        guard let value else { return "—" }
        return formatter.string(from: value)
    }

    static func iso8601(_ date: Date?) -> String? {
        guard let date else { return nil }
        return ISO8601DateFormatter().string(from: date)
    }

    static func priorityLabel(_ value: String) -> String {
        KidnappingAlertPriority(rawValue: value)?.label ?? value.capitalized
    }

    static func priorityColor(_ value: String) -> Color {
        KidnappingAlertPriority(rawValue: value)?.color ?? .red
    }
}

// MARK: - API

enum AdminKidnappingAlertsAPI {
    static func loadAlerts() async throws -> [KidnappingAlert] {
        try await SupabaseService.shared.fetch(
            from: "kidnapping_alerts",
            select: """
            id,title,message,details,location,time_last_seen,contact_info,priority,is_active,\
            child_description,circumstances,photo_urls,main_photo_url,created_at,updated_at,expires_at
            """,
            order: "created_at.desc"
        )
    }

    static func loadStats() async throws -> KidnappingAlertStats {
        async let alertsTask: [KidnappingAlertStatusRow] = SupabaseService.shared.fetch(
            from: "kidnapping_alerts",
            select: "is_active"
        )
        async let viewsTask = SupabaseService.shared.count(from: "alert_views", selectColumn: "id")
        let alerts = try await alertsTask
        let views = try await viewsTask
        return KidnappingAlertStats(
            total: alerts.count,
            active: alerts.filter { $0.isActive == true }.count,
            views: views
        )
    }

    static func createAlert(form: KidnappingAlertForm, createdBy: String?) async throws {
        try await SupabaseService.shared.insert(
            into: "kidnapping_alerts",
            values: payload(from: form, createdBy: createdBy)
        )
    }

    static func updateAlert(id: String, form: KidnappingAlertForm) async throws {
        try await SupabaseService.shared.update(
            from: "kidnapping_alerts",
            query: ["id": "eq.\(id)"],
            values: updatePayload(from: form)
        )
    }

    static func deleteAlert(id: String) async throws {
        try await SupabaseService.shared.delete(
            from: "kidnapping_alerts",
            query: ["id": "eq.\(id)"]
        )
    }

    static func toggleActive(id: String, isActive: Bool) async throws {
        try await SupabaseService.shared.update(
            from: "kidnapping_alerts",
            query: ["id": "eq.\(id)"],
            values: KidnappingActivePatch(
                isActive: isActive,
                updatedAt: ISO8601DateFormatter().string(from: Date())
            )
        )
    }

    private static func payload(from form: KidnappingAlertForm, createdBy: String?) -> KidnappingAlertInsertPayload {
        KidnappingAlertInsertPayload(
            title: form.title.trimmingCharacters(in: .whitespacesAndNewlines),
            message: form.message.trimmingCharacters(in: .whitespacesAndNewlines),
            details: form.details.nilIfEmpty,
            location: form.location.trimmingCharacters(in: .whitespacesAndNewlines),
            timeLastSeen: form.timeLastSeen.trimmingCharacters(in: .whitespacesAndNewlines),
            contactInfo: form.contactInfo.trimmingCharacters(in: .whitespacesAndNewlines),
            priority: form.priority,
            isActive: form.isActive,
            childDescription: form.childDescription.nilIfEmpty,
            circumstances: form.circumstances.nilIfEmpty,
            photoUrls: form.cleanedPhotoUrls,
            mainPhotoUrl: form.mainPhotoUrl.nilIfEmpty,
            expiresAt: KidnappingAlertFormatting.iso8601(form.expiresAt),
            createdBy: createdBy
        )
    }

    private static func updatePayload(from form: KidnappingAlertForm) -> KidnappingAlertUpdatePayload {
        KidnappingAlertUpdatePayload(
            title: form.title.trimmingCharacters(in: .whitespacesAndNewlines),
            message: form.message.trimmingCharacters(in: .whitespacesAndNewlines),
            details: form.details.nilIfEmpty,
            location: form.location.trimmingCharacters(in: .whitespacesAndNewlines),
            timeLastSeen: form.timeLastSeen.trimmingCharacters(in: .whitespacesAndNewlines),
            contactInfo: form.contactInfo.trimmingCharacters(in: .whitespacesAndNewlines),
            priority: form.priority,
            isActive: form.isActive,
            childDescription: form.childDescription.nilIfEmpty,
            circumstances: form.circumstances.nilIfEmpty,
            photoUrls: form.cleanedPhotoUrls,
            mainPhotoUrl: form.mainPhotoUrl.nilIfEmpty,
            expiresAt: KidnappingAlertFormatting.iso8601(form.expiresAt),
            updatedAt: ISO8601DateFormatter().string(from: Date())
        )
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Service utilisateur

enum KidnappingAlertsService {
    private static let selectColumns = """
    id,title,message,details,location,time_last_seen,contact_info,priority,is_active,\
    child_description,circumstances,photo_urls,main_photo_url,created_at,updated_at,expires_at
    """

    private static let priorityRank: [String: Int] = [
        "critical": 0,
        "high": 1,
        "medium": 2,
        "low": 3
    ]

    static func loadActive() async throws -> [KidnappingAlert] {
        let alerts: [KidnappingAlert] = try await SupabaseService.shared.fetch(
            from: "kidnapping_alerts",
            query: ["is_active": "eq.true"],
            select: selectColumns,
            order: "created_at.desc"
        )
        return alerts.sorted { lhs, rhs in
            let lp = priorityRank[lhs.priority] ?? 99
            let rp = priorityRank[rhs.priority] ?? 99
            if lp != rp { return lp < rp }
            return (lhs.createdAt ?? .distantPast) > (rhs.createdAt ?? .distantPast)
        }
    }

    static func loadById(_ id: String) async throws -> KidnappingAlert? {
        let alerts: [KidnappingAlert] = try await SupabaseService.shared.fetch(
            from: "kidnapping_alerts",
            query: ["id": "eq.\(id)"],
            select: selectColumns,
            limit: 1
        )
        return alerts.first
    }

    static func markAsViewed(alertId: String, userId: String?) async {
        let payload = KidnappingAlertViewInsert(
            alertId: alertId,
            viewedAt: ISO8601DateFormatter().string(from: Date()),
            userId: userId
        )
        do {
            try await SupabaseService.shared.insert(into: "alert_views", values: payload)
        } catch {
            print("⚠️ Tracking vue alerte enlèvement:", error.localizedDescription)
        }
    }
}

private struct KidnappingAlertViewInsert: Encodable {
    let alertId: String
    let viewedAt: String
    let userId: String?

    enum CodingKeys: String, CodingKey {
        case alertId = "alert_id"
        case viewedAt = "viewed_at"
        case userId = "user_id"
    }
}

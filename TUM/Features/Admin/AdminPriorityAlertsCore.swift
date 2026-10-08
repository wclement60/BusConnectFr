import Foundation
import SwiftUI

// MARK: - Modèles

struct PriorityAlertUser: Decodable {
    let id: String?
    let firstName: String?
    let lastName: String?
    let email: String?
    let avatarUrl: String?

    var displayName: String {
        let name = [firstName, lastName].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if !name.isEmpty { return name }
        return email ?? "Utilisateur"
    }
}

struct PriorityAlertItem: Decodable, Identifiable {
    let id: String
    let userId: String
    let alertType: String
    let title: String
    let message: String
    let severity: String
    let isActive: Bool
    let canAppeal: Bool?
    let createdAt: Date?
    let expiresAt: Date?
    let acknowledgedAt: Date?
    let resolvedAt: Date?
    let user: PriorityAlertUser?
    let createdByUser: PriorityAlertUser?
    let resolvedByUser: PriorityAlertUser?
}

struct PriorityAlertAppealSummary: Decodable {
    let id: String?
    let title: String?
    let alertType: String?
    let severity: String?
    let message: String?
}

struct PriorityAlertAppeal: Decodable, Identifiable {
    let id: String
    let alertId: String
    let userId: String
    let reason: String
    let additionalInfo: String?
    let status: String
    let adminResponse: String?
    let reviewedAt: Date?
    let createdAt: Date?
    let user: PriorityAlertUser?
    let alert: PriorityAlertAppealSummary?
    let reviewedByUser: PriorityAlertUser?
}

struct PriorityAlertStats {
    var activeAlerts = 0
    var pendingAppeals = 0
}

struct PriorityAlertSearchUser: Decodable, Identifiable {
    let id: String
    let firstName: String?
    let lastName: String?
    let email: String?
    let avatarUrl: String?

    var displayName: String {
        let name = [firstName, lastName].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if !name.isEmpty { return name }
        return email ?? id
    }
}

struct PriorityAlertCreateForm: Equatable {
    var userId = ""
    var userLabel = ""
    var alertType = "warning"
    var title = ""
    var message = ""
    var severity = "high"
    var canAppeal = true

    var isValid: Bool {
        !userId.isEmpty && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum PriorityAlertType: String, CaseIterable, Identifiable {
    case error, warning, violation, suspension

    var id: String { rawValue }

    var label: String {
        switch self {
        case .error: return "Erreur"
        case .warning: return "Avertissement"
        case .violation: return "Violation"
        case .suspension: return "Suspension"
        }
    }
}

enum PriorityAlertSeverity: String, CaseIterable, Identifiable {
    case low, medium, high, critical

    var id: String { rawValue }

    var label: String {
        switch self {
        case .low: return "Faible"
        case .medium: return "Moyenne"
        case .high: return "Élevée"
        case .critical: return "Critique"
        }
    }

    var color: Color {
        switch self {
        case .low: return .green
        case .medium: return .yellow
        case .high: return .orange
        case .critical: return .red
        }
    }
}

enum PriorityAppealStatus: String {
    case pending, underReview = "under_review", approved, rejected

    var label: String {
        switch self {
        case .pending: return "En attente"
        case .underReview: return "En cours"
        case .approved: return "Approuvé"
        case .rejected: return "Rejeté"
        }
    }

    var color: Color {
        switch self {
        case .pending: return .orange
        case .underReview: return .blue
        case .approved: return .green
        case .rejected: return .red
        }
    }
}

enum PriorityAlertFilter: String, CaseIterable, Identifiable {
    case active
    case resolved

    var id: String { rawValue }

    var label: String {
        switch self {
        case .active: return "Actives"
        case .resolved: return "Résolues"
        }
    }

    var isActiveValue: Bool {
        self == .active
    }
}

// MARK: - Payloads

private struct PriorityAlertResolvePatch: Encodable {
    let isActive: Bool
    let resolvedAt: String
    let resolvedBy: String

    enum CodingKeys: String, CodingKey {
        case isActive = "is_active"
        case resolvedAt = "resolved_at"
        case resolvedBy = "resolved_by"
    }
}

private struct PriorityAppealProcessPatch: Encodable {
    let status: String
    let reviewedBy: String
    let reviewedAt: String
    let adminResponse: String

    enum CodingKeys: String, CodingKey {
        case status
        case reviewedBy = "reviewed_by"
        case reviewedAt = "reviewed_at"
        case adminResponse = "admin_response"
    }
}

// MARK: - Helpers

enum PriorityAlertFormatting {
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
}

// MARK: - API

enum AdminPriorityAlertsAPI {
    private static let alertSelect = """
    id,user_id,alert_type,title,message,severity,is_active,can_appeal,created_at,expires_at,\
    acknowledged_at,resolved_at,\
    user:users!priority_alerts_user_id_fkey(id,first_name,last_name,email,avatar_url),\
    created_by_user:users!priority_alerts_created_by_fkey(first_name,last_name),\
    resolved_by_user:users!priority_alerts_resolved_by_fkey(first_name,last_name)
    """

    private static let appealSelect = """
    id,alert_id,user_id,reason,additional_info,status,admin_response,reviewed_at,created_at,\
    user:users!alert_appeals_user_id_fkey(id,first_name,last_name,email,avatar_url),\
    alert:priority_alerts(id,title,alert_type,severity,message),\
    reviewed_by_user:users!alert_appeals_reviewed_by_fkey(first_name,last_name)
    """

    static func loadAlerts(
        isActive: Bool,
        alertType: String?,
        severity: String?
    ) async throws -> [PriorityAlertItem] {
        var query: [String: String] = ["is_active": "eq.\(isActive)"]
        if let alertType, !alertType.isEmpty {
            query["alert_type"] = "eq.\(alertType)"
        }
        if let severity, !severity.isEmpty {
            query["severity"] = "eq.\(severity)"
        }
        return try await SupabaseService.shared.fetch(
            from: "priority_alerts",
            query: query,
            select: alertSelect,
            order: "created_at.desc"
        )
    }

    static func loadAppeals() async throws -> [PriorityAlertAppeal] {
        try await SupabaseService.shared.fetch(
            from: "alert_appeals",
            select: appealSelect,
            order: "created_at.desc"
        )
    }

    static func loadStats() async throws -> PriorityAlertStats {
        async let active = SupabaseService.shared.count(
            from: "priority_alerts",
            query: ["is_active": "eq.true"]
        )
        async let pending = SupabaseService.shared.count(
            from: "alert_appeals",
            query: ["status": "eq.pending"]
        )
        return PriorityAlertStats(
            activeAlerts: try await active,
            pendingAppeals: try await pending
        )
    }

    static func searchUsers(term: String) async throws -> [PriorityAlertSearchUser] {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
        return try await SupabaseService.shared.fetch(
            from: "users",
            query: ["or": "(first_name.ilike.%\(encoded)%,last_name.ilike.%\(encoded)%,email.ilike.%\(encoded)%)"],
            select: "id,first_name,last_name,email,avatar_url",
            limit: 10
        )
    }

    static func createAlert(form: PriorityAlertCreateForm) async throws {
        var params: [String: Any] = [
            "p_user_id": form.userId,
            "p_alert_type": form.alertType,
            "p_title": form.title.trimmingCharacters(in: .whitespacesAndNewlines),
            "p_message": form.message.trimmingCharacters(in: .whitespacesAndNewlines),
            "p_severity": form.severity,
            "p_can_appeal": form.canAppeal,
            "p_metadata": [:] as [String: String]
        ]
        params["p_expires_at"] = NSNull()
        let _: String = try await SupabaseService.shared.rpcOne("create_priority_alert", params: params)
    }

    static func resolveAlert(id: String, adminUserId: String) async throws {
        try await SupabaseService.shared.update(
            from: "priority_alerts",
            query: ["id": "eq.\(id)"],
            values: PriorityAlertResolvePatch(
                isActive: false,
                resolvedAt: ISO8601DateFormatter().string(from: Date()),
                resolvedBy: adminUserId
            )
        )
    }

    static func processAppeal(
        appeal: PriorityAlertAppeal,
        decision: String,
        adminResponse: String,
        adminUserId: String
    ) async throws {
        try await SupabaseService.shared.update(
            from: "alert_appeals",
            query: ["id": "eq.\(appeal.id)"],
            values: PriorityAppealProcessPatch(
                status: decision,
                reviewedBy: adminUserId,
                reviewedAt: ISO8601DateFormatter().string(from: Date()),
                adminResponse: adminResponse
            )
        )
        if decision == "approved" {
            try await resolveAlert(
                id: appeal.alertId,
                adminUserId: adminUserId
            )
        }
    }
}

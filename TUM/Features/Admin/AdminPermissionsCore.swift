import Foundation
import SwiftUI

// MARK: - Modèles

struct AdminRole: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let displayName: String
    let description: String?
    let level: Int
    let createdAt: String?
    let updatedAt: String?

    var isProtected: Bool { name == "super_admin" || name == "admin" }
}

struct AdminPermission: Decodable, Identifiable, Hashable {
    let id: String
    let code: String
    let name: String
    let description: String?
    let category: String
    let createdAt: String?
}

struct AdminUserWithRoles: Identifiable, Hashable {
    let id: String
    let email: String
    let firstName: String?
    let lastName: String?
    let avatarUrl: String?
    var roles: [AdminRole]

    var displayName: String {
        let parts = [firstName, lastName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? email : parts.joined(separator: " ")
    }

    var initials: String {
        if let first = firstName?.first, let last = lastName?.first {
            return "\(first)\(last)".uppercased()
        }
        if let first = firstName?.first { return String(first).uppercased() }
        if let first = email.first { return String(first).uppercased() }
        return "?"
    }

    var resolvedAvatarURL: URL? {
        guard let raw = AdminSupportTicketHelpers.resolveAvatarURL(avatarUrl) else { return nil }
        return URL(string: raw)
    }
}

struct AdminRoleForm: Equatable {
    var name = ""
    var displayName = ""
    var description = ""
    var level = 50

    init() {}

    init(role: AdminRole) {
        name = role.name
        displayName = role.displayName
        description = role.description ?? ""
        level = role.level
    }

    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

enum AdminPermissionsFormatting {
    static func categoryLabel(_ category: String) -> String {
        switch category.lowercased() {
        case "admin": return "Administration"
        case "gtfs": return "GTFS"
        case "messaging": return "Messagerie"
        case "reports": return "Signalements"
        case "support": return "Support"
        case "vehicles": return "Véhicules"
        case "alerts": return "Alertes"
        default: return category.capitalized
        }
    }

    static func roleAccent(level: Int) -> Color {
        switch level {
        case 90...: return .purple
        case 70..<90: return .indigo
        case 40..<70: return .blue
        case 1..<40: return .teal
        default: return .secondary
        }
    }

    static func permissionLabel(_ code: String) -> String {
        switch code {
        case "admin.gtfs.manage": return "Gestion GTFS"
        case "admin.gtfs.view": return "Consultation GTFS"
        case "admin.reports.view": return "Consultation des signalements"
        case "admin.reports.manage": return "Gestion des signalements"
        case "admin.alerts.manage": return "Gestion des alertes"
        case "admin.network_alerts.manage": return "Alertes réseau"
        case "manage_alertes_conditionnelles": return "Alertes conditionnelles"
        case "admin.kidnapping.view": return "Alertes enlèvement"
        case "admin.mouvement_social.view": return "Mouvement social"
        case "admin.events.view": return "Événements"
        case "admin.trips.manage": return "Gestion des voyages"
        case "admin.stops.manage": return "Gestion des arrêts"
        case "admin.terminus.manage": return "Terminus exceptionnels"
        case "admin.departures.manage": return "Départs exceptionnels"
        case "admin.schedules.manage": return "Horaires spéciaux"
        case "admin.traffic.view": return "Info trafic"
        case "admin.info_images.manage": return "Générateur d'images"
        case "admin.vehicles.manage": return "Gestion des véhicules"
        case "admin.vehicles.monitoring": return "Surveillance véhicules"
        case "admin.lines.manage": return "Gestion des lignes"
        case "admin.users.view": return "Consultation des membres"
        case "admin.presence.view": return "Utilisateurs en ligne"
        case "admin.roles.manage": return "Gestion des rôles"
        case "admin.support.view": return "Tickets support"
        case "admin.survey.view": return "Résultats sondage"
        case "admin.all": return "Accès administrateur complet"
        default: return code.replacingOccurrences(of: ".", with: " ").capitalized
        }
    }

    static func categoryIcon(_ category: String) -> String {
        switch category.lowercased() {
        case "admin": return "shield.lefthalf.filled"
        case "gtfs": return "tram.fill"
        case "messaging": return "bubble.left.and.bubble.right.fill"
        case "reports": return "flag.fill"
        case "support": return "lifepreserver.fill"
        case "vehicles": return "bus.fill"
        case "alerts": return "bell.badge.fill"
        default: return "lock.fill"
        }
    }

    static func roleGradient(level: Int) -> LinearGradient {
        let accent = roleAccent(level: level)
        return LinearGradient(
            colors: [accent, accent.opacity(0.65)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

// MARK: - Payloads

private struct AdminRoleInsertPayload: Encodable {
    let name: String
    let display_name: String
    let description: String?
    let level: Int
}

private struct AdminRoleUpdatePayload: Encodable {
    let display_name: String
    let description: String?
    let level: Int
    let updated_at: String
}

private struct RolePermissionInsertPayload: Encodable {
    let role_id: String
    let permission_id: String
}

private struct RoleAssignmentInsertPayload: Encodable {
    let user_id: String
    let role_id: String
    let assigned_by: String?
}

// MARK: - API

struct AdminRoleBadgeItem: Identifiable, Hashable {
    let id: String
    let displayName: String
    let level: Int
}

enum AdminPermissionsAPI {
    static func fetchAssignedRoles(userId: String) async -> [AdminRole] {
        struct AssignmentRow: Decodable {
            let userRoles: AdminRole?
        }
        let assignments: [AssignmentRow] = (try? await SupabaseService.shared.fetch(
            from: "user_role_assignments",
            query: ["user_id": "eq.\(userId)"],
            select: "user_roles(id,name,display_name,description,level,created_at,updated_at)"
        )) ?? []
        return assignments
            .compactMap(\.userRoles)
            .sorted { $0.level > $1.level }
    }

    static func fetchRoles() async throws -> [AdminRole] {
        try await SupabaseService.shared.fetch(
            from: "user_roles",
            select: "id,name,display_name,description,level,created_at,updated_at",
            order: "level.desc"
        )
    }

    static func fetchPermissions() async throws -> [AdminPermission] {
        try await SupabaseService.shared.fetch(
            from: "permissions",
            select: "id,code,name,description,category,created_at",
            order: "category.asc,name.asc"
        )
    }

    static func fetchRolePermissionIds(roleId: String) async throws -> [String] {
        struct Row: Decodable {
            let permissionId: String
        }
        let rows: [Row] = try await SupabaseService.shared.fetch(
            from: "role_permissions",
            query: ["role_id": "eq.\(roleId)"],
            select: "permission_id"
        )
        return rows.map(\.permissionId)
    }

    static func createRole(_ form: AdminRoleForm) async throws {
        let payload = AdminRoleInsertPayload(
            name: form.name.trimmingCharacters(in: .whitespacesAndNewlines),
            display_name: form.displayName.trimmingCharacters(in: .whitespacesAndNewlines),
            description: form.description.nilIfEmpty,
            level: form.level
        )
        try await SupabaseService.shared.insert(into: "user_roles", values: payload)
    }

    static func updateRole(id: String, form: AdminRoleForm) async throws {
        let payload = AdminRoleUpdatePayload(
            display_name: form.displayName.trimmingCharacters(in: .whitespacesAndNewlines),
            description: form.description.nilIfEmpty,
            level: form.level,
            updated_at: ISO8601DateFormatter().string(from: Date())
        )
        try await SupabaseService.shared.update(
            from: "user_roles",
            query: ["id": "eq.\(id)"],
            values: payload
        )
    }

    static func deleteRole(id: String) async throws {
        try await SupabaseService.shared.delete(from: "user_roles", query: ["id": "eq.\(id)"])
    }

    static func replaceRolePermissions(roleId: String, permissionIds: [String]) async throws {
        try await SupabaseService.shared.delete(
            from: "role_permissions",
            query: ["role_id": "eq.\(roleId)"]
        )
        for permissionId in permissionIds {
            let payload = RolePermissionInsertPayload(role_id: roleId, permission_id: permissionId)
            try await SupabaseService.shared.insert(into: "role_permissions", values: payload)
        }
    }

    static func assignRole(userId: String, roleId: String) async throws {
        let assignedBy = await MainActor.run { AuthStore.shared.currentUser?.id }
        let payload = RoleAssignmentInsertPayload(
            user_id: userId,
            role_id: roleId,
            assigned_by: assignedBy
        )
        try await SupabaseService.shared.insert(into: "user_role_assignments", values: payload)
    }

    static func removeRole(userId: String, roleId: String) async throws {
        try await SupabaseService.shared.delete(
            from: "user_role_assignments",
            query: ["user_id": "eq.\(userId)", "role_id": "eq.\(roleId)"]
        )
    }

    static func fetchUsersWithAssignedRoles(limit: Int = 200) async throws -> [AdminUserWithRoles] {
        struct AssignmentRow: Decodable {
            let userId: String
            let userRoles: AdminRole?
        }

        let assignments: [AssignmentRow] = try await SupabaseService.shared.fetch(
            from: "user_role_assignments",
            select: "user_id,user_roles(id,name,display_name,description,level,created_at,updated_at)"
        )

        var rolesByUser: [String: [AdminRole]] = [:]
        var userIds: [String] = []
        var seenUsers = Set<String>()

        for row in assignments {
            guard let role = row.userRoles else { continue }
            rolesByUser[row.userId, default: []].append(role)
            if seenUsers.insert(row.userId).inserted {
                userIds.append(row.userId)
            }
        }

        guard !userIds.isEmpty else { return [] }

        let limitedIds = Array(userIds.prefix(limit))
        let users = try await fetchUsers(ids: limitedIds)

        let result = users.map { user in
            AdminUserWithRoles(
                id: user.id,
                email: user.email,
                firstName: user.firstName,
                lastName: user.lastName,
                avatarUrl: user.avatarUrl,
                roles: rolesByUser[user.id] ?? []
            )
        }

        return result.sorted { lhs, rhs in
            if lhs.roles.count != rhs.roles.count {
                return lhs.roles.count > rhs.roles.count
            }
            return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
        }
    }

    static func searchUsersWithRoles(query: String, limit: Int = 100) async throws -> [AdminUserWithRoles] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }

        struct UserRow: Decodable {
            let id: String
            let email: String
            let firstName: String?
            let lastName: String?
            let avatarUrl: String?
        }

        let encoded = term.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? term
        let users: [UserRow] = try await SupabaseService.shared.fetch(
            from: "users",
            query: ["or": "(first_name.ilike.%\(encoded)%,last_name.ilike.%\(encoded)%,email.ilike.%\(encoded)%)"],
            select: "id,email,first_name,last_name,avatar_url",
            order: "created_at.desc",
            limit: limit
        )

        guard !users.isEmpty else { return [] }

        let ids = users.map(\.id)
        let rolesByUser = try await fetchRolesGrouped(for: ids)

        return users.map { user in
            AdminUserWithRoles(
                id: user.id,
                email: user.email,
                firstName: user.firstName,
                lastName: user.lastName,
                avatarUrl: user.avatarUrl,
                roles: rolesByUser[user.id] ?? []
            )
        }
    }

    private static func fetchUsers(ids: [String]) async throws -> [UserRowLite] {
        guard !ids.isEmpty else { return [] }
        let joined = ids.joined(separator: ",")
        return try await SupabaseService.shared.fetch(
            from: "users",
            query: ["id": "in.(\(joined))"],
            select: "id,email,first_name,last_name,avatar_url"
        )
    }

    private static func fetchRolesGrouped(for userIds: [String]) async throws -> [String: [AdminRole]] {
        guard !userIds.isEmpty else { return [:] }

        struct AssignmentRow: Decodable {
            let userId: String
            let userRoles: AdminRole?
        }

        let joined = userIds.joined(separator: ",")
        let assignments: [AssignmentRow] = try await SupabaseService.shared.fetch(
            from: "user_role_assignments",
            query: ["user_id": "in.(\(joined))"],
            select: "user_id,user_roles(id,name,display_name,description,level,created_at,updated_at)"
        )

        var grouped: [String: [AdminRole]] = [:]
        for row in assignments {
            guard let role = row.userRoles else { continue }
            grouped[row.userId, default: []].append(role)
        }
        return grouped
    }
}

private struct UserRowLite: Decodable {
    let id: String
    let email: String
    let firstName: String?
    let lastName: String?
    let avatarUrl: String?
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

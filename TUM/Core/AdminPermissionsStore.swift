import Foundation
import Combine
import SwiftUI

/// Droits admin (RPC Supabase + permissions, comme bus-connect).
@MainActor
final class AdminPermissionsStore: ObservableObject {
    static let shared = AdminPermissionsStore()

    @Published private(set) var hasAdminAccess = false
    @Published private(set) var permissions: Set<String> = []
    @Published private(set) var assignedRoles: [AdminRole] = []
    @Published private(set) var isLoading = false

    private var isLegacyModtools = false
    private var loadGeneration = 0
    private var loadedUserId: String?

    var roleBadges: [AdminRoleBadgeItem] {
        if !assignedRoles.isEmpty {
            return assignedRoles.map {
                AdminRoleBadgeItem(id: $0.id, displayName: $0.displayName, level: $0.level)
            }
        }
        if isLegacyModtools {
            return [AdminRoleBadgeItem(id: "modtools", displayName: "Administrateur", level: 90)]
        }
        if permissions.contains("admin.all") {
            return [AdminRoleBadgeItem(id: "admin.all", displayName: "Accès complet", level: 90)]
        }
        if hasAdminAccess {
            return [AdminRoleBadgeItem(id: "admin", displayName: "Administrateur", level: 50)]
        }
        return []
    }

    private init() {}

    func hasPermission(_ code: String?) -> Bool {
        guard let code, !code.isEmpty else { return true }
        if permissions.contains("admin.all") { return true }
        return permissions.contains(code)
    }

    func load(userId: String, modtools: Int?) async {
        guard AuthStore.shared.isAuthenticated, AuthStore.shared.currentUser?.id == userId else { return }
        if loadedUserId != userId {
            clear()
            loadedUserId = userId
        }
        loadGeneration &+= 1
        let generation = loadGeneration
        isLoading = true
        defer { if generation == loadGeneration { isLoading = false } }

        // Same authenticated, server-authorized snapshot as the website. The
        // profile's legacy modtools flag never grants a missing permission.
        let snapshot = try? await SupabaseService.shared.fetchMyAdminAccessSnapshot()
        guard !Task.isCancelled, generation == loadGeneration,
              AuthStore.shared.isAuthenticated, AuthStore.shared.currentUser?.id == userId else { return }
        let allowed = snapshot?.allowed == true
        hasAdminAccess = allowed
        permissions = allowed ? Set(snapshot?.codes ?? []) : []
        isLegacyModtools = allowed && modtools == 1
        assignedRoles = []

        // Role badges are decorative; the shield need not wait for their fetch.
        guard allowed else { return }
        let roles = await AdminPermissionsAPI.fetchAssignedRoles(userId: userId)
        guard !Task.isCancelled, generation == loadGeneration,
              AuthStore.shared.isAuthenticated, AuthStore.shared.currentUser?.id == userId else { return }
        assignedRoles = roles
    }

    func clear() {
        loadGeneration &+= 1
        loadedUserId = nil
        hasAdminAccess = false
        permissions = []
        assignedRoles = []
        isLegacyModtools = false
        isLoading = false
    }
}

// MARK: - Badges rôle (accueil admin + menu)

struct AdminRoleBadgesRow: View {
    enum Style {
        case profile
        case adminBanner
    }

    let badges: [AdminRoleBadgeItem]
    var style: Style = .profile

    var body: some View {
        if !badges.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(badges) { badge in
                        badgeLabel(badge)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func badgeLabel(_ badge: AdminRoleBadgeItem) -> some View {
        let accent = AdminPermissionsFormatting.roleAccent(level: badge.level)
        switch style {
        case .profile:
            Text(badge.displayName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(accent.opacity(0.14), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(accent.opacity(0.25), lineWidth: 1)
                }
        case .adminBanner:
            Text(badge.displayName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.white.opacity(0.22), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(.white.opacity(0.35), lineWidth: 1)
                }
        }
    }
}

/// Badge rôle en coin supérieur droit d’une carte (menu).
struct AdminRoleCornerBadge: View {
    let badges: [AdminRoleBadgeItem]

    private var primary: AdminRoleBadgeItem? { badges.first }
    private var extraCount: Int { max(0, badges.count - 1) }

    var body: some View {
        if let primary {
            let accent = AdminPermissionsFormatting.roleAccent(level: primary.level)
            HStack(spacing: 3) {
                Text(primary.displayName)
                    .lineLimit(1)
                if extraCount > 0 {
                    Text("+\(extraCount)")
                }
            }
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                LinearGradient(
                    colors: [accent, accent.opacity(0.75)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: Capsule()
            )
            .shadow(color: accent.opacity(0.35), radius: 4, y: 2)
        }
    }
}

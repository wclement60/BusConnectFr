import SwiftUI

// MARK: - ViewModel

enum AdminPermissionsTab: String, CaseIterable, Identifiable {
    case roles, permissions, users

    var id: String { rawValue }

    var label: String {
        switch self {
        case .roles: return "Rôles"
        case .permissions: return "Permissions"
        case .users: return "Utilisateurs"
        }
    }
}

@MainActor
final class AdminPermissionsViewModel: ObservableObject {
    @Published var activeTab: AdminPermissionsTab = .roles
    @Published var roles: [AdminRole] = []
    @Published var permissions: [AdminPermission] = []
    @Published var users: [AdminUserWithRoles] = []
    @Published var isLoading = false
    @Published var usersLoading = false
    @Published var actionLoading = false
    @Published var errorMessage: String?
    @Published var successMessage: String?

    @Published var permissionCategory = "all"
    @Published var userSearchText = ""

    @Published var showRoleEditor = false
    @Published var editingRole: AdminRole?
    @Published var roleForm = AdminRoleForm()
    @Published var rolePendingDelete: AdminRole?

    @Published var showPermissionsEditor = false
    @Published var permissionsRole: AdminRole?
    @Published var selectedPermissionIds: Set<String> = []
    @Published var permissionsEditorCategory = "all"

    private var userSearchTask: Task<Void, Never>?

    var permissionCategories: [String] {
        let cats = Set(permissions.map(\.category)).sorted()
        return ["all"] + cats
    }

    var filteredPermissions: [AdminPermission] {
        guard permissionCategory != "all" else { return permissions }
        return permissions.filter { $0.category == permissionCategory }
    }

    var permissionsEditorList: [AdminPermission] {
        guard permissionsEditorCategory != "all" else { return permissions }
        return permissions.filter { $0.category == permissionsEditorCategory }
    }

    var groupedPermissions: [(category: String, items: [AdminPermission])] {
        let source = filteredPermissions
        let grouped = Dictionary(grouping: source, by: \.category)
        return grouped.keys.sorted().map { key in
            (category: key, items: grouped[key]!.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
        }
    }

    func reloadCoreData() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            async let rolesTask = AdminPermissionsAPI.fetchRoles()
            async let permissionsTask = AdminPermissionsAPI.fetchPermissions()
            roles = try await rolesTask
            permissions = try await permissionsTask
        } catch {
            errorMessage = error.localizedDescription
            roles = []
            permissions = []
        }
    }

    func loadUsersIfNeeded() async {
        guard userSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        usersLoading = true
        errorMessage = nil
        defer { usersLoading = false }
        do {
            users = try await AdminPermissionsAPI.fetchUsersWithAssignedRoles()
        } catch {
            errorMessage = error.localizedDescription
            users = []
        }
    }

    func scheduleUserSearch() {
        userSearchTask?.cancel()
        let query = userSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        userSearchTask = Task {
            if query.isEmpty {
                await loadUsersIfNeeded()
                return
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            usersLoading = true
            defer { usersLoading = false }
            do {
                users = try await AdminPermissionsAPI.searchUsersWithRoles(query: query)
            } catch {
                if !Task.isCancelled {
                    errorMessage = error.localizedDescription
                    users = []
                }
            }
        }
    }

    func beginCreateRole() {
        editingRole = nil
        roleForm = AdminRoleForm()
        showRoleEditor = true
    }

    func beginEditRole(_ role: AdminRole) {
        editingRole = role
        roleForm = AdminRoleForm(role: role)
        showRoleEditor = true
    }

    func saveRoleEditor() async -> Bool {
        guard roleForm.isValid else {
            errorMessage = "Remplissez le nom technique et le nom affiché."
            return false
        }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            if let editingRole {
                try await AdminPermissionsAPI.updateRole(id: editingRole.id, form: roleForm)
                successMessage = "Rôle mis à jour."
            } else {
                try await AdminPermissionsAPI.createRole(roleForm)
                successMessage = "Rôle créé."
            }
            showRoleEditor = false
            await reloadCoreData()
            if activeTab == .users { await loadUsersIfNeeded() }
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func deleteRole(_ role: AdminRole) async {
        guard !role.isProtected else {
            errorMessage = "Ce rôle système ne peut pas être supprimé."
            return
        }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminPermissionsAPI.deleteRole(id: role.id)
            rolePendingDelete = nil
            successMessage = "Rôle supprimé."
            await reloadCoreData()
            if activeTab == .users { await loadUsersIfNeeded() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func beginEditPermissions(for role: AdminRole) async {
        permissionsRole = role
        permissionsEditorCategory = "all"
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            let ids = try await AdminPermissionsAPI.fetchRolePermissionIds(roleId: role.id)
            selectedPermissionIds = Set(ids)
            showPermissionsEditor = true
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func togglePermissionSelection(_ permissionId: String) {
        if selectedPermissionIds.contains(permissionId) {
            selectedPermissionIds.remove(permissionId)
        } else {
            selectedPermissionIds.insert(permissionId)
        }
    }

    func saveRolePermissions() async {
        guard let permissionsRole else { return }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminPermissionsAPI.replaceRolePermissions(
                roleId: permissionsRole.id,
                permissionIds: Array(selectedPermissionIds)
            )
            showPermissionsEditor = false
            self.permissionsRole = nil
            selectedPermissionIds = []
            successMessage = "Permissions mises à jour."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func assignRole(userId: String, roleId: String) async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminPermissionsAPI.assignRole(userId: userId, roleId: roleId)
            successMessage = "Rôle assigné."
            scheduleUserSearch()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func removeRole(userId: String, roleId: String) async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminPermissionsAPI.removeRole(userId: userId, roleId: roleId)
            successMessage = "Rôle retiré."
            scheduleUserSearch()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Vue principale

struct AdminPermissionsView: View {
    @StateObject private var vm = AdminPermissionsViewModel()

    var body: some View {
        VStack(spacing: 0) {
            Picker("Section", selection: $vm.activeTab) {
                ForEach(AdminPermissionsTab.allCases) { tab in
                    Text(tab.label).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.top, 12)

            AdminPermissionsStatsBar(
                rolesCount: vm.roles.count,
                permissionsCount: vm.permissions.count,
                usersCount: vm.users.count,
                activeTab: vm.activeTab
            )
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Group {
                switch vm.activeTab {
                case .roles: rolesTab
                case .permissions: permissionsTab
                case .users: usersTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Permissions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if vm.activeTab == .roles {
                    Button { vm.beginCreateRole() } label: {
                        Image(systemName: "plus")
                    }
                } else {
                    Button { Task { await refreshCurrentTab() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
        }
        .task { await vm.reloadCoreData() }
        .onChange(of: vm.activeTab) { tab in
            if tab == .users {
                Task { await vm.loadUsersIfNeeded() }
            }
        }
        .onChange(of: vm.userSearchText) { _ in
            vm.scheduleUserSearch()
        }
        .refreshable { await refreshCurrentTab() }
        .overlay(alignment: .top) {
            if let message = vm.successMessage ?? vm.errorMessage {
                AdminPermissionsBanner(
                    text: message,
                    isError: vm.errorMessage != nil
                ) {
                    vm.successMessage = nil
                    vm.errorMessage = nil
                }
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: vm.successMessage)
        .animation(.easeInOut(duration: 0.2), value: vm.errorMessage)
        .sheet(isPresented: $vm.showRoleEditor) {
            AdminRoleEditorSheet(
                title: vm.editingRole == nil ? "Nouveau rôle" : "Modifier le rôle",
                form: $vm.roleForm,
                isEditing: vm.editingRole != nil,
                isSaving: vm.actionLoading,
                onCancel: { vm.showRoleEditor = false },
                onSave: { await vm.saveRoleEditor() }
            )
        }
        .sheet(isPresented: $vm.showPermissionsEditor) {
            AdminRolePermissionsSheet(
                role: vm.permissionsRole,
                permissions: vm.permissionsEditorList,
                categories: vm.permissionCategories,
                selectedCategory: $vm.permissionsEditorCategory,
                selectedIds: vm.selectedPermissionIds,
                isSaving: vm.actionLoading,
                onToggle: vm.togglePermissionSelection,
                onCancel: {
                    vm.showPermissionsEditor = false
                    vm.permissionsRole = nil
                },
                onSave: { await vm.saveRolePermissions() }
            )
        }
        .alert("Supprimer ce rôle ?", isPresented: Binding(
            get: { vm.rolePendingDelete != nil },
            set: { if !$0 { vm.rolePendingDelete = nil } }
        )) {
            Button("Supprimer", role: .destructive) {
                if let role = vm.rolePendingDelete {
                    Task { await vm.deleteRole(role) }
                }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Cette action est irréversible.")
        }
    }

    private func refreshCurrentTab() async {
        await vm.reloadCoreData()
        if vm.activeTab == .users {
            vm.scheduleUserSearch()
        }
    }

    @ViewBuilder
    private var rolesTab: some View {
        if vm.isLoading && vm.roles.isEmpty {
            ProgressView("Chargement…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if vm.roles.isEmpty {
            ContentUnavailableCompat(
                title: "Aucun rôle",
                subtitle: "Créez un rôle pour commencer.",
                systemImage: "shield"
            )
        } else {
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 280), spacing: 12)],
                    spacing: 12
                ) {
                    ForEach(vm.roles) { role in
                        AdminRoleCard(
                            role: role,
                            onEdit: { vm.beginEditRole(role) },
                            onPermissions: { Task { await vm.beginEditPermissions(for: role) } },
                            onDelete: { vm.rolePendingDelete = role }
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 20)
            }
        }
    }

    @ViewBuilder
    private var permissionsTab: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    AdminPermissionsCategoryChip(
                        title: "Toutes",
                        isSelected: vm.permissionCategory == "all",
                        action: { vm.permissionCategory = "all" }
                    )
                    ForEach(vm.permissionCategories.filter { $0 != "all" }, id: \.self) { cat in
                        AdminPermissionsCategoryChip(
                            title: AdminPermissionsFormatting.categoryLabel(cat),
                            isSelected: vm.permissionCategory == cat,
                            action: { vm.permissionCategory = cat }
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            }

            if vm.isLoading && vm.permissions.isEmpty {
                Spacer()
                ProgressView("Chargement…")
                Spacer()
            } else if vm.filteredPermissions.isEmpty {
                ContentUnavailableCompat(
                    title: "Aucune permission",
                    subtitle: "Aucune permission dans cette catégorie.",
                    systemImage: "lock.shield"
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(vm.groupedPermissions, id: \.category) { group in
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 8) {
                                    Image(systemName: AdminPermissionsFormatting.categoryIcon(group.category))
                                        .foregroundStyle(Color.accentColor)
                                    Text(AdminPermissionsFormatting.categoryLabel(group.category))
                                        .font(.subheadline.weight(.semibold))
                                    Text("\(group.items.count)")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background(Color(.tertiarySystemFill), in: Capsule())
                                }
                                .padding(.horizontal, 4)

                                LazyVStack(spacing: 10) {
                                    ForEach(group.items) { permission in
                                        AdminPermissionCard(permission: permission)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                }
            }
        }
    }

    @ViewBuilder
    private var usersTab: some View {
        VStack(spacing: 0) {
            if vm.usersLoading && vm.users.isEmpty {
                Spacer()
                ProgressView("Chargement…")
                Spacer()
            } else if vm.users.isEmpty {
                ContentUnavailableCompat(
                    title: vm.userSearchText.isEmpty ? "Aucun utilisateur" : "Aucun résultat",
                    subtitle: vm.userSearchText.isEmpty
                        ? "Recherchez un utilisateur ou assignez des rôles."
                        : "Essayez une autre recherche.",
                    systemImage: "person.2"
                )
            } else {
                HStack {
                    Text("\(vm.users.count) utilisateur\(vm.users.count > 1 ? "s" : "")")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)

                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 300), spacing: 12)],
                        spacing: 12
                    ) {
                        ForEach(vm.users) { user in
                            AdminUserRolesCard(
                                user: user,
                                availableRoles: vm.roles,
                                isBusy: vm.actionLoading,
                                onAssign: { roleId in
                                    Task { await vm.assignRole(userId: user.id, roleId: roleId) }
                                },
                                onRemove: { roleId in
                                    Task { await vm.removeRole(userId: user.id, roleId: roleId) }
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                }
            }
        }
        .searchable(text: $vm.userSearchText, prompt: "Nom ou email…")
    }
}

// MARK: - Composants

private struct AdminPermissionsStatsBar: View {
    let rolesCount: Int
    let permissionsCount: Int
    let usersCount: Int
    let activeTab: AdminPermissionsTab

    var body: some View {
        HStack(spacing: 10) {
            AdminPermissionsStatPill(
                value: rolesCount,
                label: "Rôles",
                icon: "shield.fill",
                isHighlighted: activeTab == .roles
            )
            AdminPermissionsStatPill(
                value: permissionsCount,
                label: "Permissions",
                icon: "lock.shield.fill",
                isHighlighted: activeTab == .permissions
            )
            AdminPermissionsStatPill(
                value: usersCount,
                label: "Utilisateurs",
                icon: "person.2.fill",
                isHighlighted: activeTab == .users
            )
        }
    }
}

private struct AdminPermissionsStatPill: View {
    let value: Int
    let label: String
    let icon: String
    let isHighlighted: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isHighlighted ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(value)")
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(
            isHighlighted
                ? Color.accentColor.opacity(0.1)
                : Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isHighlighted ? Color.accentColor.opacity(0.35) : Color.clear,
                    lineWidth: 1
                )
        }
    }
}

private struct AdminPermissionsCategoryChip: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    isSelected ? Color.accentColor : Color(.secondarySystemGroupedBackground),
                    in: Capsule()
                )
                .foregroundStyle(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }
}

private struct AdminPermissionsUserAvatar: View {
    let user: AdminUserWithRoles
    var size: CGFloat = 56

    var body: some View {
        Group {
            if let url = user.resolvedAvatarURL {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    case .failure, .empty:
                        initialsView
                    @unknown default:
                        initialsView
                    }
                }
            } else {
                initialsView
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay {
            Circle()
                .strokeBorder(Color(.separator).opacity(0.35), lineWidth: 2)
        }
    }

    private var initialsView: some View {
        Circle()
            .fill(
                LinearGradient(
                    colors: [Color.blue.opacity(0.85), Color.indigo.opacity(0.9)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay {
                Text(user.initials)
                    .font(.system(size: size * 0.32, weight: .semibold))
                    .foregroundStyle(.white)
            }
    }
}

private struct AdminRoleCard: View {
    let role: AdminRole
    let onEdit: () -> Void
    let onPermissions: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Circle()
                    .fill(AdminPermissionsFormatting.roleGradient(level: role.level))
                    .frame(width: 44, height: 44)
                    .overlay {
                        Image(systemName: "shield.fill")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                    }

                VStack(alignment: .leading, spacing: 4) {
                    Text(role.displayName)
                        .font(.headline)
                        .lineLimit(2)
                    Text(role.name)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                if !role.isProtected {
                    Menu {
                        Button("Modifier", action: onEdit)
                        Button("Permissions", action: onPermissions)
                        Button("Supprimer", role: .destructive, action: onDelete)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("Protégé")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.orange.opacity(0.15), in: Capsule())
                        .foregroundStyle(.orange)
                }
            }

            HStack(spacing: 8) {
                Label("Niv. \(role.level)", systemImage: "chart.bar.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AdminPermissionsFormatting.roleAccent(level: role.level))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        AdminPermissionsFormatting.roleAccent(level: role.level).opacity(0.12),
                        in: Capsule()
                    )
                Spacer()
            }

            if let description = role.description, !description.isEmpty {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }

            HStack(spacing: 8) {
                Button("Modifier", action: onEdit)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                Button("Permissions", action: onPermissions)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.04), radius: 8, y: 2)
    }
}

private struct AdminPermissionCard: View {
    let permission: AdminPermission

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.accentColor.opacity(0.12))
                .frame(width: 40, height: 40)
                .overlay {
                    Image(systemName: AdminPermissionsFormatting.categoryIcon(permission.category))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }

            VStack(alignment: .leading, spacing: 4) {
                Text(permission.name)
                    .font(.subheadline.weight(.semibold))
                Text(permission.code)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                if let description = permission.description, !description.isEmpty {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct AdminUserRolesCard: View {
    let user: AdminUserWithRoles
    let availableRoles: [AdminRole]
    let isBusy: Bool
    let onAssign: (String) -> Void
    let onRemove: (String) -> Void

    @State private var selectedRoleId = ""

    private var assignableRoles: [AdminRole] {
        let assigned = Set(user.roles.map(\.id))
        return availableRoles.filter { !assigned.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                AdminPermissionsUserAvatar(user: user, size: 56)

                VStack(alignment: .leading, spacing: 3) {
                    Text(user.displayName)
                        .font(.headline)
                        .lineLimit(1)
                    Text(user.email)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("RÔLES ASSIGNÉS (\(user.roles.count))")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .tracking(0.4)

                if user.roles.isEmpty {
                    Text("Aucun rôle")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .italic()
                } else {
                    FlowLayoutRoles(spacing: 8) {
                        ForEach(user.roles) { role in
                            HStack(spacing: 6) {
                                Text(role.displayName)
                                    .font(.caption.weight(.semibold))
                                Button {
                                    onRemove(role.id)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .bold))
                                }
                                .buttonStyle(.plain)
                                .disabled(isBusy)
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                AdminPermissionsFormatting.roleGradient(level: role.level),
                                in: Capsule()
                            )
                        }
                    }
                }
            }

            if !assignableRoles.isEmpty {
                Divider()

                HStack(spacing: 8) {
                    Picker("Rôle", selection: $selectedRoleId) {
                        Text("+ Ajouter un rôle").tag("")
                        ForEach(assignableRoles) { role in
                            Text(role.displayName).tag(role.id)
                        }
                    }
                    .labelsHidden()

                    Button("Ajouter") {
                        guard !selectedRoleId.isEmpty else { return }
                        onAssign(selectedRoleId)
                        selectedRoleId = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isBusy || selectedRoleId.isEmpty)
                }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.04), radius: 8, y: 2)
    }
}

private struct AdminRoleEditorSheet: View {
    let title: String
    @Binding var form: AdminRoleForm
    let isEditing: Bool
    let isSaving: Bool
    let onCancel: () -> Void
    let onSave: () async -> Bool

    var body: some View {
        NavigationStack {
            Form {
                Section("Identité") {
                    if isEditing {
                        LabeledContent("Nom technique", value: form.name)
                    } else {
                        TextField("Nom technique (ex: moderator)", text: $form.name)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    TextField("Nom affiché", text: $form.displayName)
                    TextField("Description", text: $form.description, axis: .vertical)
                        .lineLimit(2...4)
                }

                Section("Niveau") {
                    Stepper(value: $form.level, in: 0...100, step: 5) {
                        Text("Niveau : \(form.level)")
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") {
                        Task { _ = await onSave() }
                    }
                    .disabled(isSaving || !form.isValid)
                }
            }
        }
    }
}

private struct AdminRolePermissionsSheet: View {
    let role: AdminRole?
    let permissions: [AdminPermission]
    let categories: [String]
    @Binding var selectedCategory: String
    let selectedIds: Set<String>
    let isSaving: Bool
    let onToggle: (String) -> Void
    let onCancel: () -> Void
    let onSave: () async -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let role {
                    Text(role.displayName)
                        .font(.subheadline.weight(.semibold))
                        .padding(.top, 8)
                }

                Picker("Catégorie", selection: $selectedCategory) {
                    Text("Toutes").tag("all")
                    ForEach(categories.filter { $0 != "all" }, id: \.self) { cat in
                        Text(AdminPermissionsFormatting.categoryLabel(cat)).tag(cat)
                    }
                }
                .pickerStyle(.menu)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                List {
                    ForEach(permissions) { permission in
                        Button {
                            onToggle(permission.id)
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: selectedIds.contains(permission.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedIds.contains(permission.id) ? Color.accentColor : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(permission.name)
                                        .foregroundStyle(.primary)
                                    Text(permission.code)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
            .navigationTitle("Permissions du rôle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") {
                        Task { await onSave() }
                    }
                    .disabled(isSaving)
                }
            }
        }
    }
}

private struct AdminPermissionsBanner: View {
    let text: String
    let isError: Bool
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            Text(text)
                .font(.subheadline)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(isError ? Color.red : Color.green)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            (isError ? Color.red : Color.green).opacity(0.12),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .padding(.horizontal, 16)
    }
}

private struct FlowLayoutRoles: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let result = arrange(proposal: proposal, subviews: subviews)
        return result.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(proposal: proposal, subviews: subviews)
        for (index, frame) in result.frames.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func arrange(proposal: ProposedViewSize, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        let maxWidth = proposal.width ?? UIScreen.main.bounds.width
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var frames: [CGRect] = []

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }

        return (CGSize(width: maxWidth, height: y + rowHeight), frames)
    }
}

private struct ContentUnavailableCompat: View {
    let title: String
    let subtitle: String
    let systemImage: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.headline)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

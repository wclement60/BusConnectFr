import SwiftUI

// MARK: - ViewModel

enum AdminPriorityTab: String, CaseIterable, Identifiable {
    case alerts
    case appeals

    var id: String { rawValue }

    var label: String {
        switch self {
        case .alerts: return "Alertes"
        case .appeals: return "Appels"
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

@MainActor
final class AdminPriorityAlertsViewModel: ObservableObject {
    @Published var alerts: [PriorityAlertItem] = []
    @Published var appeals: [PriorityAlertAppeal] = []
    @Published var stats = PriorityAlertStats()
    @Published var isLoading = false
    @Published var actionLoading = false
    @Published var errorMessage: String?
    @Published var successMessage: String?

    @Published var selectedTab: AdminPriorityTab = .alerts
    @Published var statusFilter: PriorityAlertFilter = .active
    @Published var typeFilter = ""
    @Published var severityFilter = ""

    @Published var showCreateSheet = false
    @Published var createForm = PriorityAlertCreateForm()
    @Published var userSearchText = ""
    @Published var userSearchResults: [PriorityAlertSearchUser] = []

    @Published var appealToProcess: PriorityAlertAppeal?
    @Published var appealResponse = ""

    func reload() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            async let alertsTask = AdminPriorityAlertsAPI.loadAlerts(
                isActive: statusFilter.isActiveValue,
                alertType: typeFilter.nilIfEmpty,
                severity: severityFilter.nilIfEmpty
            )
            async let appealsTask = AdminPriorityAlertsAPI.loadAppeals()
            async let statsTask = AdminPriorityAlertsAPI.loadStats()
            alerts = try await alertsTask
            appeals = try await appealsTask
            stats = try await statsTask
        } catch {
            errorMessage = error.localizedDescription
            alerts = []
            appeals = []
        }
    }

    func searchUsers() async {
        let term = userSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term.count >= 2 else {
            userSearchResults = []
            return
        }
        userSearchResults = (try? await AdminPriorityAlertsAPI.searchUsers(term: term)) ?? []
    }

    func createAlert() async -> Bool {
        guard createForm.isValid else {
            errorMessage = "Remplissez tous les champs obligatoires."
            return false
        }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminPriorityAlertsAPI.createAlert(form: createForm)
            showCreateSheet = false
            resetCreateForm()
            successMessage = "Alerte créée."
            await reload()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func resolveAlert(_ alert: PriorityAlertItem) async {
        guard let adminId = AuthStore.shared.currentUser?.id else {
            errorMessage = "Session invalide."
            return
        }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminPriorityAlertsAPI.resolveAlert(id: alert.id, adminUserId: adminId)
            successMessage = "Alerte résolue."
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func processAppeal(decision: String) async -> Bool {
        guard let appeal = appealToProcess else { return false }
        let response = appealResponse.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !response.isEmpty else {
            errorMessage = "Ajoutez une réponse admin."
            return false
        }
        guard let adminId = AuthStore.shared.currentUser?.id else {
            errorMessage = "Session invalide."
            return false
        }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminPriorityAlertsAPI.processAppeal(
                appeal: appeal,
                decision: decision,
                adminResponse: response,
                adminUserId: adminId
            )
            appealToProcess = nil
            appealResponse = ""
            successMessage = decision == "approved" ? "Appel approuvé." : "Appel rejeté."
            await reload()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func resetCreateForm() {
        createForm = PriorityAlertCreateForm()
        userSearchText = ""
        userSearchResults = []
    }
}

// MARK: - Vue principale

struct AdminPriorityAlertsView: View {
    @StateObject private var vm = AdminPriorityAlertsViewModel()

    var body: some View {
        Group {
            if vm.isLoading && vm.alerts.isEmpty && vm.appeals.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .navigationTitle("Alertes prioritaires")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await vm.reload() } } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    vm.resetCreateForm()
                    vm.showCreateSheet = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .task { await vm.reload() }
        .refreshable { await vm.reload() }
        .onChange(of: vm.statusFilter) { _ in Task { await vm.reload() } }
        .onChange(of: vm.typeFilter) { _ in Task { await vm.reload() } }
        .onChange(of: vm.severityFilter) { _ in Task { await vm.reload() } }
        .sheet(isPresented: $vm.showCreateSheet) {
            AdminPriorityAlertCreateSheet(
                form: $vm.createForm,
                searchText: $vm.userSearchText,
                results: vm.userSearchResults,
                isSaving: vm.actionLoading,
                onSearch: { await vm.searchUsers() },
                onCancel: { vm.showCreateSheet = false },
                onSave: { await vm.createAlert() }
            )
        }
        .sheet(item: $vm.appealToProcess) { appeal in
            AdminPriorityAppealProcessSheet(
                appeal: appeal,
                response: $vm.appealResponse,
                isSaving: vm.actionLoading,
                onCancel: {
                    vm.appealToProcess = nil
                    vm.appealResponse = ""
                },
                onApprove: { await vm.processAppeal(decision: "approved") },
                onReject: { await vm.processAppeal(decision: "rejected") }
            )
        }
        .alert("Résoudre l'alerte ?", isPresented: resolveAlertBinding) {
            Button("Résoudre", role: .destructive) {
                if let alert = alertPendingResolve {
                    Task { await vm.resolveAlert(alert) }
                }
            }
            Button("Annuler", role: .cancel) { alertPendingResolve = nil }
        } message: {
            Text("Cette alerte sera marquée comme résolue.")
        }
    }

    @State private var alertPendingResolve: PriorityAlertItem?

    private var resolveAlertBinding: Binding<Bool> {
        Binding(
            get: { alertPendingResolve != nil },
            set: { if !$0 { alertPendingResolve = nil } }
        )
    }

    @ViewBuilder
    private var content: some View {
        List {
            statsSection
            if let error = vm.errorMessage {
                Section { Text(error).foregroundStyle(.red).font(.subheadline) }
            }
            if let success = vm.successMessage {
                Section { Text(success).foregroundStyle(.green).font(.subheadline) }
            }

            Section {
                Picker("Section", selection: $vm.selectedTab) {
                    ForEach(AdminPriorityTab.allCases) { tab in
                        Text(tab.label).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            }

            if vm.selectedTab == .alerts {
                filtersSection
                alertsSection
            } else {
                appealsSection
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if vm.actionLoading {
                ProgressView().padding(16).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var statsSection: some View {
        Section {
            HStack(spacing: 16) {
                statCard(title: "Actives", value: vm.stats.activeAlerts, color: .red, icon: "exclamationmark.triangle.fill")
                statCard(title: "Appels", value: vm.stats.pendingAppeals, color: .blue, icon: "text.bubble.fill")
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        }
    }

    private func statCard(title: String, value: Int, color: Color, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.caption).foregroundStyle(color)
            Text("\(value)").font(.title2.bold())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private var filtersSection: some View {
        Section("Filtres") {
            Picker("Statut", selection: $vm.statusFilter) {
                ForEach(PriorityAlertFilter.allCases) { filter in
                    Text(filter.label).tag(filter)
                }
            }
            Picker("Type", selection: $vm.typeFilter) {
                Text("Tous").tag("")
                ForEach(PriorityAlertType.allCases) { type in
                    Text(type.label).tag(type.rawValue)
                }
            }
            Picker("Sévérité", selection: $vm.severityFilter) {
                Text("Toutes").tag("")
                ForEach(PriorityAlertSeverity.allCases) { severity in
                    Text(severity.label).tag(severity.rawValue)
                }
            }
        }
    }

    @ViewBuilder
    private var alertsSection: some View {
        if vm.alerts.isEmpty {
            Section {
                EmptyStateView(
                    icon: "bell.slash",
                    title: "Aucune alerte",
                    subtitle: "Aucune alerte ne correspond aux filtres."
                )
            }
        } else {
            Section("Alertes (\(vm.alerts.count))") {
                ForEach(vm.alerts) { alert in
                    AdminPriorityAlertRow(alert: alert) {
                        alertPendingResolve = alert
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var appealsSection: some View {
        if vm.appeals.isEmpty {
            Section {
                EmptyStateView(
                    icon: "text.bubble",
                    title: "Aucun appel",
                    subtitle: "Aucun appel utilisateur enregistré."
                )
            }
        } else {
            Section("Appels (\(vm.appeals.count))") {
                ForEach(vm.appeals) { appeal in
                    AdminPriorityAppealRow(appeal: appeal) {
                        vm.appealToProcess = appeal
                        vm.appealResponse = ""
                    }
                }
            }
        }
    }
}

// MARK: - Lignes

private struct AdminPriorityAlertRow: View {
    let alert: PriorityAlertItem
    let onResolve: () -> Void

    private var severity: PriorityAlertSeverity {
        PriorityAlertSeverity(rawValue: alert.severity) ?? .high
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(alert.title).font(.headline)
                Spacer()
                Text(severity.label.uppercased())
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(severity.color.opacity(0.15), in: Capsule())
                    .foregroundStyle(severity.color)
            }

            if let user = alert.user {
                Text(user.displayName).font(.subheadline).foregroundStyle(.secondary)
                if let email = user.email {
                    Text(email).font(.caption).foregroundStyle(.secondary)
                }
            }

            Text(alert.message).font(.subheadline)

            HStack(spacing: 8) {
                Text(PriorityAlertType(rawValue: alert.alertType)?.label ?? alert.alertType)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                if alert.canAppeal == true {
                    Label("Appel autorisé", systemImage: "text.bubble")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Text("Créée le \(PriorityAlertFormatting.date(alert.createdAt))")
                .font(.caption)
                .foregroundStyle(.secondary)

            if alert.isActive {
                Button(action: onResolve) {
                    Label("Résoudre", systemImage: "checkmark.circle")
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderless)
                .foregroundStyle(.green)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct AdminPriorityAppealRow: View {
    let appeal: PriorityAlertAppeal
    let onProcess: () -> Void

    private var status: PriorityAppealStatus {
        PriorityAppealStatus(rawValue: appeal.status) ?? .pending
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(appeal.alert?.title ?? "Appel")
                    .font(.headline)
                Spacer()
                Text(status.label)
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(status.color.opacity(0.15), in: Capsule())
                    .foregroundStyle(status.color)
            }

            if let user = appeal.user {
                Text(user.displayName).font(.subheadline).foregroundStyle(.secondary)
            }

            Text("Raison : \(appeal.reason)").font(.subheadline)
            if let info = appeal.additionalInfo, !info.isEmpty {
                Text(info).font(.caption).foregroundStyle(.secondary)
            }

            Text("Soumis le \(PriorityAlertFormatting.date(appeal.createdAt))")
                .font(.caption)
                .foregroundStyle(.secondary)

            if appeal.status == "pending" {
                Button(action: onProcess) {
                    Label("Traiter", systemImage: "hand.raised")
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Sheets

private struct AdminPriorityAlertCreateSheet: View {
    @Binding var form: PriorityAlertCreateForm
    @Binding var searchText: String
    let results: [PriorityAlertSearchUser]
    let isSaving: Bool
    let onSearch: () async -> Void
    let onCancel: () -> Void
    let onSave: () async -> Bool

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Utilisateur") {
                    TextField("Rechercher un utilisateur…", text: $searchText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: searchText) { _ in Task { await onSearch() } }

                    if !form.userLabel.isEmpty {
                        Text(form.userLabel).font(.subheadline.weight(.medium))
                    }

                    ForEach(results) { user in
                        Button {
                            form.userId = user.id
                            form.userLabel = user.displayName
                            searchText = user.displayName
                        } label: {
                            VStack(alignment: .leading) {
                                Text(user.displayName)
                                if let email = user.email {
                                    Text(email).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                Section("Alerte") {
                    Picker("Type", selection: $form.alertType) {
                        ForEach(PriorityAlertType.allCases) { type in
                            Text(type.label).tag(type.rawValue)
                        }
                    }
                    Picker("Sévérité", selection: $form.severity) {
                        ForEach(PriorityAlertSeverity.allCases) { severity in
                            Text(severity.label).tag(severity.rawValue)
                        }
                    }
                    TextField("Titre", text: $form.title)
                    TextField("Message", text: $form.message, axis: .vertical)
                        .lineLimit(4...8)
                    Toggle("Permettre l'appel", isOn: $form.canAppeal)
                }
            }
            .navigationTitle("Nouvelle alerte")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "…" : "Créer") {
                        Task {
                            if await onSave() { dismiss() }
                        }
                    }
                    .disabled(isSaving || !form.isValid)
                }
            }
        }
    }
}

private struct AdminPriorityAppealProcessSheet: View {
    let appeal: PriorityAlertAppeal
    @Binding var response: String
    let isSaving: Bool
    let onCancel: () -> Void
    let onApprove: () async -> Bool
    let onReject: () async -> Bool

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Appel") {
                    Text(appeal.alert?.title ?? "Alerte")
                    Text(appeal.reason)
                    if let info = appeal.additionalInfo, !info.isEmpty {
                        Text(info).foregroundStyle(.secondary)
                    }
                }
                Section("Réponse admin") {
                    TextField("Votre réponse…", text: $response, axis: .vertical)
                        .lineLimit(3...6)
                }
            }
            .navigationTitle("Traiter l'appel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler", action: onCancel)
                }
                ToolbarItem(placement: .bottomBar) {
                    HStack {
                        Button("Rejeter") {
                            Task {
                                if await onReject() { dismiss() }
                            }
                        }
                        .disabled(isSaving || response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()

                        Button("Approuver") {
                            Task {
                                if await onApprove() { dismiss() }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isSaving || response.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }
}

extension PriorityAlertAppeal: Hashable {
    static func == (lhs: PriorityAlertAppeal, rhs: PriorityAlertAppeal) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

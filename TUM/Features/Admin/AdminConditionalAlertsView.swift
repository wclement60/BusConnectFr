import SwiftUI

// MARK: - ViewModel

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

enum ConditionalAlertStateFilter: String, CaseIterable, Identifiable {
    case all, active, inactive

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "Tous"
        case .active: return "Actives"
        case .inactive: return "Inactives"
        }
    }

    var etatQuery: String? {
        switch self {
        case .all: return nil
        case .active: return "1"
        case .inactive: return "0"
        }
    }
}

@MainActor
final class AdminConditionalAlertsViewModel: ObservableObject {
    @Published var alerts: [ConditionalAlert] = []
    @Published var networks: [BusNetwork] = []
    @Published var stats = ConditionalAlertStats(
        total: 0, actives: 0, inactives: 0, enCours: 0, aVenir: 0, expirees: 0
    )
    @Published var isLoading = false
    @Published var actionLoading = false
    @Published var errorMessage: String?
    @Published var successMessage: String?

    @Published var networkFilter = ""
    @Published var stateFilter: ConditionalAlertStateFilter = .all

    @Published var showEditor = false
    @Published var editingAlert: ConditionalAlert?
    @Published var form = ConditionalAlertForm()
    @Published var alertPendingDelete: ConditionalAlert?

    func reload() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            async let alertsTask = AdminConditionalAlertsAPI.loadAlerts(
                networkId: networkFilter.nilIfEmpty,
                etat: stateFilter.etatQuery
            )
            async let statsTask = AdminConditionalAlertsAPI.loadStats()
            async let networksTask = AdminConditionalAlertsAPI.loadNetworks()
            alerts = try await alertsTask
            stats = try await statsTask
            networks = try await networksTask
        } catch {
            errorMessage = error.localizedDescription
            alerts = []
        }
    }

    func beginCreate() {
        editingAlert = nil
        form = ConditionalAlertForm()
        showEditor = true
    }

    func beginEdit(_ alert: ConditionalAlert) {
        editingAlert = alert
        form = ConditionalAlertForm(alert: alert)
        showEditor = true
    }

    func saveEditor() async -> Bool {
        guard form.isValid else {
            errorMessage = "Remplissez tous les champs obligatoires. La date de fin doit être après la date de début."
            return false
        }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            if let editingAlert {
                try await AdminConditionalAlertsAPI.updateAlert(id: editingAlert.id, form: form)
                if form.networkIds.count > 1 {
                    let extra = form.networkIds.subtracting([editingAlert.networkId])
                    var extraForm = form
                    for networkId in extra {
                        extraForm.networkIds = [networkId]
                        try await AdminConditionalAlertsAPI.createAlerts(
                            form: extraForm,
                            createdBy: AuthStore.shared.currentUser?.id
                        )
                    }
                }
                successMessage = "Alerte mise à jour."
            } else {
                try await AdminConditionalAlertsAPI.createAlerts(
                    form: form,
                    createdBy: AuthStore.shared.currentUser?.id
                )
                let count = form.networkIds.count
                successMessage = count > 1 ? "\(count) alertes créées." : "Alerte créée."
            }
            showEditor = false
            await reload()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func toggleEtat(_ alert: ConditionalAlert) async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminConditionalAlertsAPI.toggleEtat(id: alert.id, currentEtat: alert.etat ?? 0)
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteAlert(_ alert: ConditionalAlert) async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminConditionalAlertsAPI.deleteAlert(id: alert.id)
            alertPendingDelete = nil
            successMessage = "Alerte supprimée."
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Vue principale

struct AdminConditionalAlertsView: View {
    @StateObject private var vm = AdminConditionalAlertsViewModel()

    var body: some View {
        Group {
            if vm.isLoading && vm.alerts.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .navigationTitle("Alertes conditionnelles")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await vm.reload() } } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: vm.beginCreate) {
                    Image(systemName: "plus")
                }
            }
        }
        .task { await vm.reload() }
        .refreshable { await vm.reload() }
        .onChange(of: vm.networkFilter) { _ in Task { await vm.reload() } }
        .onChange(of: vm.stateFilter) { _ in Task { await vm.reload() } }
        .sheet(isPresented: $vm.showEditor) {
            AdminConditionalAlertEditorSheet(
                form: $vm.form,
                networks: vm.networks,
                isEditing: vm.editingAlert != nil,
                isSaving: vm.actionLoading,
                onCancel: { vm.showEditor = false },
                onSave: { await vm.saveEditor() }
            )
        }
        .alert("Supprimer l'alerte ?", isPresented: Binding(
            get: { vm.alertPendingDelete != nil },
            set: { if !$0 { vm.alertPendingDelete = nil } }
        )) {
            Button("Supprimer", role: .destructive) {
                if let alert = vm.alertPendingDelete {
                    Task { await vm.deleteAlert(alert) }
                }
            }
            Button("Annuler", role: .cancel) { vm.alertPendingDelete = nil }
        } message: {
            if let alert = vm.alertPendingDelete {
                Text("Supprimer « \(alert.title) » ?")
            }
        }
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
            filtersSection

            if vm.alerts.isEmpty {
                Section {
                    EmptyStateView(
                        icon: "calendar.badge.exclamationmark",
                        title: "Aucune alerte",
                        subtitle: "Créez une alerte conditionnelle avec dates et icône personnalisée."
                    )
                }
            } else {
                Section("Alertes (\(vm.alerts.count))") {
                    ForEach(vm.alerts) { alert in
                        AdminConditionalAlertRow(
                            alert: alert,
                            networkName: vm.networks.first { $0.networkId == alert.networkId }?.networkName ?? alert.networkId,
                            onToggleEtat: { Task { await vm.toggleEtat(alert) } },
                            onEdit: { vm.beginEdit(alert) },
                            onDelete: { vm.alertPendingDelete = alert }
                        )
                    }
                }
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
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    miniStat("Total", vm.stats.totalCount, .blue)
                    miniStat("Actives", vm.stats.activeCount, .green)
                    miniStat("En cours", vm.stats.runningCount, .mint)
                }
                HStack(spacing: 12) {
                    miniStat("À venir", vm.stats.upcomingCount, .cyan)
                    miniStat("Expirées", vm.stats.expiredCount, .secondary)
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        }
    }

    private func miniStat(_ title: String, _ value: Int, _ color: Color) -> some View {
        VStack(spacing: 4) {
            Text("\(value)").font(.title3.bold())
            Text(title).font(.caption).foregroundStyle(color)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private var filtersSection: some View {
        Section("Filtres") {
            Picker("Réseau", selection: $vm.networkFilter) {
                Text("Tous les réseaux").tag("")
                ForEach(vm.networks) { network in
                    Text(network.networkName).tag(network.networkId)
                }
            }
            Picker("État", selection: $vm.stateFilter) {
                ForEach(ConditionalAlertStateFilter.allCases) { filter in
                    Text(filter.label).tag(filter)
                }
            }
        }
    }
}

// MARK: - Ligne

private struct AdminConditionalAlertRow: View {
    let alert: ConditionalAlert
    let networkName: String
    let onToggleEtat: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    private var iconOption: ConditionalAlertIcon {
        ConditionalAlertFormatting.icon(for: alert.icon)
    }

    private var period: ConditionalAlert.PeriodStatus {
        alert.periodStatus()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2)
                .fill(alert.alertColor)
                .frame(width: 4)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: iconOption.systemImage)
                        .foregroundStyle(alert.alertColor)
                    Text(alert.title).font(.headline)
                    Spacer()
                    Text(period.label)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(period.color.opacity(0.15), in: Capsule())
                        .foregroundStyle(period.color)
                }

                Label(networkName, systemImage: "network")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text(alert.description)
                    .font(.subheadline)
                    .lineLimit(3)

                HStack(spacing: 12) {
                    Label(ConditionalAlertFormatting.date(alert.dateDebut), systemImage: "calendar")
                    Label(ConditionalAlertFormatting.date(alert.dateFin), systemImage: "clock")
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                alertPreview

                HStack(spacing: 12) {
                    Button(action: onToggleEtat) {
                        Label(alert.isEnabled ? "Désactiver" : "Activer", systemImage: alert.isEnabled ? "pause.circle" : "play.circle")
                    }
                    Button(action: onEdit) {
                        Label("Modifier", systemImage: "pencil")
                    }
                    Button(role: .destructive, action: onDelete) {
                        Image(systemName: "trash")
                    }
                }
                .font(.caption.weight(.medium))
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 4)
    }

    private var alertPreview: some View {
        HStack(spacing: 8) {
            Image(systemName: iconOption.systemImage)
            Text(alert.description)
                .lineLimit(1)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alert.alertColor, in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Éditeur

private struct AdminConditionalAlertEditorSheet: View {
    @Binding var form: ConditionalAlertForm
    let networks: [BusNetwork]
    let isEditing: Bool
    let isSaving: Bool
    let onCancel: () -> Void
    let onSave: () async -> Bool

    @Environment(\.dismiss) private var dismiss

    private var selectedIcon: ConditionalAlertIcon {
        ConditionalAlertIcon(rawValue: form.icon) ?? .exclamation
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Réseau(x)") {
                    if isEditing {
                        ForEach(networks) { network in
                            Toggle(network.networkName, isOn: Binding(
                                get: { form.networkIds.contains(network.networkId) },
                                set: { checked in
                                    if checked {
                                        form.networkIds.insert(network.networkId)
                                    } else {
                                        form.networkIds.remove(network.networkId)
                                    }
                                }
                            ))
                        }
                    } else {
                        ForEach(networks) { network in
                            Toggle(network.networkName, isOn: Binding(
                                get: { form.networkIds.contains(network.networkId) },
                                set: { checked in
                                    if checked {
                                        form.networkIds.insert(network.networkId)
                                    } else {
                                        form.networkIds.remove(network.networkId)
                                    }
                                }
                            ))
                        }
                    }
                }

                Section("Contenu") {
                    TextField("Nom de l'alerte", text: $form.nom)
                    TextField("Description", text: $form.description, axis: .vertical)
                        .lineLimit(3...6)
                }

                Section("Période d'affichage") {
                    DatePicker("Début", selection: $form.dateDebut)
                    DatePicker("Fin", selection: $form.dateFin)
                }

                Section("Apparence") {
                    Picker("Icône", selection: $form.icon) {
                        ForEach(ConditionalAlertIcon.allCases) { option in
                            Label(option.label, systemImage: option.systemImage)
                                .tag(option.rawValue)
                        }
                    }
                    Picker("Couleur", selection: $form.color) {
                        ForEach(ConditionalAlertColorOption.allCases) { option in
                            HStack {
                                Circle().fill(option.color).frame(width: 14, height: 14)
                                Text(option.label)
                            }
                            .tag(option.rawValue)
                        }
                    }
                    Toggle("Active à la création", isOn: Binding(
                        get: { form.etat == 1 },
                        set: { form.etat = $0 ? 1 : 0 }
                    ))
                }

                Section("Aperçu") {
                    HStack(spacing: 8) {
                        Image(systemName: selectedIcon.systemImage)
                        Text(form.description.isEmpty ? form.nom : form.description)
                            .lineLimit(2)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background((Color(hex: form.color) ?? .red), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .navigationTitle(isEditing ? "Modifier" : "Nouvelle alerte")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "…" : "Enregistrer") {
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

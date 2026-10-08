import SwiftUI

// MARK: - ViewModel

@MainActor
final class AdminKidnappingAlertsViewModel: ObservableObject {
    @Published var alerts: [KidnappingAlert] = []
    @Published var stats = KidnappingAlertStats()
    @Published var isLoading = false
    @Published var actionLoading = false
    @Published var errorMessage: String?
    @Published var successMessage: String?

    @Published var showEditor = false
    @Published var editingAlert: KidnappingAlert?
    @Published var form = KidnappingAlertForm()
    @Published var alertPendingDelete: KidnappingAlert?

    func reload() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            async let alertsTask = AdminKidnappingAlertsAPI.loadAlerts()
            async let statsTask = AdminKidnappingAlertsAPI.loadStats()
            alerts = try await alertsTask
            stats = try await statsTask
        } catch {
            errorMessage = error.localizedDescription
            alerts = []
        }
    }

    func beginCreate() {
        editingAlert = nil
        form = KidnappingAlertForm()
        showEditor = true
    }

    func beginEdit(_ alert: KidnappingAlert) {
        editingAlert = alert
        form = KidnappingAlertForm(alert: alert)
        showEditor = true
    }

    func saveEditor() async -> Bool {
        guard form.isValid else {
            errorMessage = "Remplissez les champs obligatoires (message, lieu, heure, contact)."
            return false
        }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            if let editingAlert {
                try await AdminKidnappingAlertsAPI.updateAlert(id: editingAlert.id, form: form)
                successMessage = "Alerte mise à jour."
            } else {
                try await AdminKidnappingAlertsAPI.createAlert(
                    form: form,
                    createdBy: AuthStore.shared.currentUser?.id
                )
                successMessage = "Alerte créée."
            }
            showEditor = false
            await reload()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func toggleActive(_ alert: KidnappingAlert) async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminKidnappingAlertsAPI.toggleActive(id: alert.id, isActive: !alert.isActive)
            successMessage = alert.isActive ? "Alerte désactivée." : "Alerte activée."
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteAlert(_ alert: KidnappingAlert) async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminKidnappingAlertsAPI.deleteAlert(id: alert.id)
            alertPendingDelete = nil
            successMessage = "Alerte supprimée."
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Vue principale

struct AdminKidnappingAlertsView: View {
    @StateObject private var vm = AdminKidnappingAlertsViewModel()

    var body: some View {
        Group {
            if vm.isLoading && vm.alerts.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .navigationTitle("Alertes enlèvement")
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
        .sheet(isPresented: $vm.showEditor) {
            AdminKidnappingAlertEditorSheet(
                form: $vm.form,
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
                Text("Supprimer « \(alert.title) » ? Cette action est irréversible.")
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        List {
            headerSection
            statsSection
            if let error = vm.errorMessage {
                Section { Text(error).foregroundStyle(.red).font(.subheadline) }
            }
            if let success = vm.successMessage {
                Section { Text(success).foregroundStyle(.green).font(.subheadline) }
            }

            if vm.alerts.isEmpty {
                Section {
                    EmptyStateView(
                        icon: "figure.child",
                        title: "Aucune alerte",
                        subtitle: "Créez une alerte enlèvement diffusée sur l'application."
                    )
                }
            } else {
                Section("Alertes (\(vm.alerts.count))") {
                    ForEach(vm.alerts) { alert in
                        AdminKidnappingAlertRow(
                            alert: alert,
                            onToggleActive: { Task { await vm.toggleActive(alert) } },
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

    private var headerSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Label("Gestion des alertes enlèvement", systemImage: "figure.child")
                    .font(.headline)
                Text("Alertes diffusées sur l'ensemble de l'application Bus Connect.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    private var statsSection: some View {
        Section {
            HStack(spacing: 12) {
                miniStat("Actives", vm.stats.active, .green)
                miniStat("Total", vm.stats.total, .blue)
                miniStat("Vues", vm.stats.views, .purple)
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
}

// MARK: - Ligne

private struct AdminKidnappingAlertRow: View {
    let alert: KidnappingAlert
    let onToggleActive: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(alert.title).font(.headline)
                Spacer()
                Text(alert.isActive ? "Active" : "Inactive")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background((alert.isActive ? Color.green : Color.secondary).opacity(0.15), in: Capsule())
                    .foregroundStyle(alert.isActive ? .green : .secondary)
            }

            Text(alert.message)
                .font(.subheadline)
                .lineLimit(2)

            HStack(spacing: 12) {
                Label(alert.location, systemImage: "mappin.and.ellipse")
                Label(alert.timeLastSeen, systemImage: "clock")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            Text(KidnappingAlertFormatting.priorityLabel(alert.priority))
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(KidnappingAlertFormatting.priorityColor(alert.priority).opacity(0.15), in: Capsule())
                .foregroundStyle(KidnappingAlertFormatting.priorityColor(alert.priority))

            Text(KidnappingAlertFormatting.date(alert.createdAt))
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button(action: onToggleActive) {
                    Label(alert.isActive ? "Désactiver" : "Activer", systemImage: alert.isActive ? "eye.slash" : "eye")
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
        .padding(.vertical, 4)
    }
}

// MARK: - Éditeur

private struct AdminKidnappingAlertEditorSheet: View {
    @Binding var form: KidnappingAlertForm
    let isEditing: Bool
    let isSaving: Bool
    let onCancel: () -> Void
    let onSave: () async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var hasExpiry = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Informations principales") {
                    TextField("Titre", text: $form.title)
                    TextField("Message *", text: $form.message, axis: .vertical)
                        .lineLimit(2...4)
                    TextField("Détails", text: $form.details, axis: .vertical)
                        .lineLimit(2...5)
                }

                Section("Localisation & contact") {
                    TextField("Lieu *", text: $form.location)
                    TextField("Heure dernière observation *", text: $form.timeLastSeen)
                    TextField("Contact (téléphone) *", text: $form.contactInfo)
                }

                Section("Description de l'enfant") {
                    TextField("Description physique", text: $form.childDescription, axis: .vertical)
                        .lineLimit(3...6)
                    TextField("Circonstances", text: $form.circumstances, axis: .vertical)
                        .lineLimit(3...6)
                }

                Section("Priorité & statut") {
                    Picker("Priorité", selection: $form.priority) {
                        ForEach(KidnappingAlertPriority.allCases) { priority in
                            Text(priority.label).tag(priority.rawValue)
                        }
                    }
                    Toggle("Alerte active", isOn: $form.isActive)
                }

                Section("Photos") {
                    TextField("Photo principale (URL)", text: $form.mainPhotoUrl)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    ForEach(Array(form.photoUrls.enumerated()), id: \.offset) { index, _ in
                        HStack {
                            TextField("URL photo \(index + 1)", text: Binding(
                                get: { form.photoUrls.indices.contains(index) ? form.photoUrls[index] : "" },
                                set: { newValue in
                                    guard form.photoUrls.indices.contains(index) else { return }
                                    form.photoUrls[index] = newValue
                                }
                            ))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            Button(role: .destructive) {
                                form.photoUrls.remove(at: index)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Button {
                        form.photoUrls.append("")
                    } label: {
                        Label("Ajouter une photo", systemImage: "plus.circle")
                    }
                }

                Section("Expiration") {
                    Toggle("Date d'expiration", isOn: $hasExpiry)
                    if hasExpiry {
                        DatePicker("Expire le", selection: Binding(
                            get: { form.expiresAt ?? Date() },
                            set: { form.expiresAt = $0 }
                        ))
                    }
                }
            }
            .navigationTitle(isEditing ? "Modifier l'alerte" : "Nouvelle alerte")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                hasExpiry = form.expiresAt != nil
            }
            .onChange(of: hasExpiry) { enabled in
                if !enabled { form.expiresAt = nil }
                else if form.expiresAt == nil { form.expiresAt = Date() }
            }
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

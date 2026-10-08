import SwiftUI

// MARK: - ViewModel

@MainActor
final class AdminInfoModalsViewModel: ObservableObject {
    @Published var modals: [InfoModal] = []
    @Published var networks: [BusNetwork] = []
    @Published var statsByModal: [String: InfoModalStats] = [:]
    @Published var isLoading = false
    @Published var actionLoading = false
    @Published var errorMessage: String?
    @Published var successMessage: String?

    @Published var showEditor = false
    @Published var editingModal: InfoModal?
    @Published var form = InfoModalForm()
    @Published var modalPendingDelete: InfoModal?
    @Published var showPreview = false

    func reload() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            async let modalsTask = AdminInfoModalsAPI.loadModals()
            async let networksTask = AdminInfoModalsAPI.loadNetworks()
            modals = try await modalsTask
            networks = try await networksTask
            var stats: [String: InfoModalStats] = [:]
            for modal in modals {
                if let s = try? await AdminInfoModalsAPI.loadStats(modalId: modal.id) {
                    stats[modal.id] = s
                }
            }
            statsByModal = stats
        } catch {
            errorMessage = error.localizedDescription
            modals = []
        }
    }

    func beginCreate() {
        editingModal = nil
        form = InfoModalForm()
        showEditor = true
    }

    func beginEdit(_ modal: InfoModal) {
        editingModal = modal
        form = InfoModalForm(modal: modal)
        showEditor = true
    }

    func saveEditor() async -> Bool {
        guard form.isValid else {
            errorMessage = "La description est obligatoire."
            return false
        }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            let userId = AuthStore.shared.currentUser?.id
            if let editingModal {
                try await AdminInfoModalsAPI.updateModal(id: editingModal.id, form: form, userId: userId)
                successMessage = "Modal mis à jour."
            } else {
                try await AdminInfoModalsAPI.createModals(form: form, userId: userId)
                let count = max(form.networkIds.count, 1)
                successMessage = count > 1 ? "\(count) modals créés." : "Modal créé."
            }
            showEditor = false
            await reload()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func toggleActive(_ modal: InfoModal) async {
        actionLoading = true
        defer { actionLoading = false }
        do {
            let userId = AuthStore.shared.currentUser?.id
            let newValue = !(modal.isActive ?? true)
            try await AdminInfoModalsAPI.toggleActive(id: modal.id, isActive: newValue, userId: userId)
            successMessage = newValue ? "Modal activé." : "Modal désactivé."
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteModal(_ modal: InfoModal) async {
        actionLoading = true
        defer { actionLoading = false }
        do {
            try await AdminInfoModalsAPI.deleteModal(id: modal.id)
            successMessage = "Modal supprimé."
            modalPendingDelete = nil
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Vue principale

struct AdminInfoModalsView: View {
    @StateObject private var vm = AdminInfoModalsViewModel()

    var body: some View {
        Group {
            if vm.isLoading && vm.modals.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                listContent
            }
        }
        .navigationTitle("Modals d'information")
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
            AdminInfoModalEditorSheet(
                form: $vm.form,
                networks: vm.networks,
                isEditing: vm.editingModal != nil,
                isSaving: vm.actionLoading,
                onPreview: { vm.showPreview = true },
                onCancel: { vm.showEditor = false },
                onSave: { await vm.saveEditor() }
            )
        }
        .fullScreenCover(isPresented: $vm.showPreview) {
            InfoModalPreviewSheet(form: vm.form, onClose: { vm.showPreview = false })
        }
        .alert("Supprimer ce modal ?", isPresented: Binding(
            get: { vm.modalPendingDelete != nil },
            set: { if !$0 { vm.modalPendingDelete = nil } }
        )) {
            Button("Supprimer", role: .destructive) {
                if let modal = vm.modalPendingDelete {
                    Task { await vm.deleteModal(modal) }
                }
            }
            Button("Annuler", role: .cancel) { vm.modalPendingDelete = nil }
        } message: {
            if let modal = vm.modalPendingDelete {
                Text("Supprimer « \(modal.title ?? "Sans titre") » ?")
            }
        }
    }

    private var listContent: some View {
        List {
            if let error = vm.errorMessage {
                Section { Text(error).foregroundStyle(.red).font(.subheadline) }
            }
            if let success = vm.successMessage {
                Section { Text(success).foregroundStyle(.green).font(.subheadline) }
            }

            if vm.modals.isEmpty {
                Section {
                    EmptyStateView(
                        icon: "rectangle.on.rectangle.angled",
                        title: "Aucun modal",
                        subtitle: "Créez une fenêtre d'information avec le bouton « Compris ! » pour les usagers."
                    )
                }
            } else {
                Section("Modals (\(vm.modals.count))") {
                    ForEach(vm.modals) { modal in
                        AdminInfoModalRow(
                            modal: modal,
                            networkName: modal.networkId.flatMap { id in
                                vm.networks.first { $0.networkId == id }?.networkName
                            },
                            stats: vm.statsByModal[modal.id],
                            onToggle: { Task { await vm.toggleActive(modal) } },
                            onEdit: { vm.beginEdit(modal) },
                            onDelete: { vm.modalPendingDelete = modal }
                        )
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if vm.actionLoading {
                ProgressView()
                    .padding(16)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}

// MARK: - Ligne liste

private struct AdminInfoModalRow: View {
    let modal: InfoModal
    let networkName: String?
    let stats: InfoModalStats?
    let onToggle: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    private var style: InfoModalColorStyle {
        InfoModalColorStyle.resolve(modal.modalColor)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(style.gradient)
                    .frame(width: 4, height: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(modal.title?.isEmpty == false ? modal.title! : "Sans titre")
                        .font(.subheadline.weight(.semibold))
                    Text(modal.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                if modal.isActive == true {
                    Text("Actif")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.green.opacity(0.12), in: Capsule())
                } else {
                    Text("Inactif")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                }
            }

            HStack(spacing: 12) {
                Label(
                    InfoModalNetworkTargeting.displayLabel(
                        networkId: modal.networkId,
                        networkName: networkName
                    ),
                    systemImage: InfoModalNetworkTargeting.targetsAllNetworks(modal) ? "globe" : "network"
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
                Label(
                    InfoModalFormatting.frequencyLabel(modal.displayFrequency),
                    systemImage: "clock"
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            if let stats {
                Text("\(stats.totalViews) vues · \(stats.uniqueUsers) utilisateurs")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: 16) {
                Button("Modifier", action: onEdit)
                Button(modal.isActive == true ? "Désactiver" : "Activer", action: onToggle)
                Button("Supprimer", role: .destructive, action: onDelete)
            }
            .font(.caption.weight(.medium))
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Éditeur

private struct AdminInfoModalEditorSheet: View {
    @Binding var form: InfoModalForm
    let networks: [BusNetwork]
    let isEditing: Bool
    let isSaving: Bool
    let onPreview: () -> Void
    let onCancel: () -> Void
    let onSave: () async -> Bool

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "globe")
                            .foregroundStyle(form.targetsAllNetworks ? .green : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Tous les réseaux")
                                .font(.subheadline.weight(.semibold))
                            Text("Aucune case cochée ci-dessous")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if form.targetsAllNetworks {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        }
                    }
                } header: {
                    Text("Réseaux ciblés")
                } footer: {
                    if form.targetsAllNetworks {
                        Text("Ce modal s'affichera sur chaque réseau de l'application.")
                    } else {
                        Text("\(form.networkIds.count) réseau(x) sélectionné(s). Le modal ne s'affichera que sur ces réseaux.")
                    }
                }

                if !networks.isEmpty {
                    Section("Réseaux spécifiques (optionnel)") {
                        ForEach(networks) { network in
                            Toggle(isOn: Binding(
                                get: { form.networkIds.contains(network.networkId) },
                                set: { on in
                                    if on { form.networkIds.insert(network.networkId) }
                                    else { form.networkIds.remove(network.networkId) }
                                }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(network.networkName)
                                        .font(.subheadline.weight(.medium))
                                    if let region = network.region, !region.isEmpty {
                                        Text(region)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }

                Section("Contenu") {
                    TextField("Titre (optionnel)", text: $form.title)
                    TextField("Message", text: $form.description, axis: .vertical)
                        .lineLimit(4...10)
                }

                Section("Apparence") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Couleur")
                            .font(.subheadline.weight(.medium))
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                            ForEach(InfoModalColorOption.allCases) { option in
                                Button {
                                    form.modalColor = option.rawValue
                                } label: {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(option.gradient)
                                        .frame(height: 44)
                                        .overlay {
                                            if form.modalColor == option.rawValue {
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .strokeBorder(Color.primary.opacity(0.35), lineWidth: 3)
                                            }
                                        }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(option.label)
                            }
                        }
                    }
                    .padding(.vertical, 4)

                    Picker("Icône", selection: $form.iconType) {
                        ForEach(InfoModalIconType.allCases) { option in
                            Label(option.label, systemImage: option.systemImage).tag(option.rawValue)
                        }
                    }
                }

                Section("Affichage") {
                    Picker("Fréquence", selection: $form.displayFrequency) {
                        ForEach(InfoModalDisplayFrequency.allCases) { freq in
                            Text(freq.label).tag(freq.rawValue)
                        }
                    }
                    DatePicker("Début", selection: $form.startDate, displayedComponents: .date)
                    Toggle("Date de fin", isOn: Binding(
                        get: { form.endDate != nil },
                        set: { on in form.endDate = on ? Calendar.current.date(byAdding: .day, value: 7, to: form.startDate) : nil }
                    ))
                    if form.endDate != nil {
                        DatePicker("Fin", selection: Binding(
                            get: { form.endDate ?? form.startDate },
                            set: { form.endDate = $0 }
                        ), displayedComponents: .date)
                    }
                    Toggle("Actif", isOn: $form.isActive)
                }
            }
            .navigationTitle(isEditing ? "Modifier le modal" : "Nouveau modal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler", action: onCancel)
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Aperçu", action: onPreview)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isEditing ? "Enregistrer" : "Créer") {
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

// MARK: - Aperçu

private struct InfoModalPreviewSheet: View {
    let form: InfoModalForm
    let onClose: () -> Void

    private var style: InfoModalColorStyle {
        InfoModalColorStyle.resolve(form.modalColor)
    }

    private var icon: InfoModalIconType {
        InfoModalIconType.resolve(form.iconType)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.5).ignoresSafeArea()

            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(style.gradient)

                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Image(systemName: icon.systemImage)
                            .foregroundStyle(.white)
                        if !form.title.isEmpty {
                            Text(form.title)
                                .font(.title3.bold())
                                .foregroundStyle(.white)
                        }
                        Spacer()
                    }
                    .padding(20)

                    Text(form.description.isEmpty ? "Votre message apparaîtra ici…" : form.description)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.9))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 20)

                    Button("Compris !", action: onClose)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(style.buttonTextColor)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .padding(.horizontal, 20)
                        .padding(.bottom, 20)
                }
            }
            .frame(maxWidth: 400)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
            .padding(24)
        }
    }
}

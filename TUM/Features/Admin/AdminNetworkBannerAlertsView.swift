import SwiftUI
import UniformTypeIdentifiers
import PhotosUI

// MARK: - ViewModel

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

@MainActor
final class AdminNetworkBannerAlertsViewModel: ObservableObject {
    @Published var alerts: [NetworkBannerAlert] = []
    @Published var networks: [BusNetwork] = []
    @Published var stats = NetworkBannerAlertStats()
    @Published var isLoading = false
    @Published var actionLoading = false
    @Published var errorMessage: String?
    @Published var successMessage: String?

    @Published var networkFilter = ""
    @Published var stateFilter: NetworkBannerStateFilter = .all
    @Published var selectedIds: Set<Int> = []

    @Published var showEditor = false
    @Published var editingAlert: NetworkBannerAlert?
    @Published var form = NetworkBannerAlertForm()
    @Published var alertPendingDelete: NetworkBannerAlert?

    func reload() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            async let alertsTask = AdminNetworkBannerAlertsAPI.loadAlerts(
                networkId: networkFilter.nilIfEmpty,
                etat: stateFilter.etatQuery
            )
            async let statsTask = AdminNetworkBannerAlertsAPI.loadStats()
            async let networksTask = AdminNetworkBannerAlertsAPI.loadNetworks()
            alerts = try await alertsTask
            stats = try await statsTask
            networks = try await networksTask
            selectedIds = selectedIds.intersection(Set(alerts.map(\.id)))
        } catch {
            errorMessage = error.localizedDescription
            alerts = []
        }
    }

    func beginCreate() {
        editingAlert = nil
        form = NetworkBannerAlertForm()
        showEditor = true
    }

    func beginEdit(_ alert: NetworkBannerAlert) {
        editingAlert = alert
        form = NetworkBannerAlertForm(alert: alert)
        showEditor = true
    }

    func saveEditor() async -> Bool {
        guard form.isValid else {
            errorMessage = "Remplissez tous les champs obligatoires."
            return false
        }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            if let editingAlert {
                try await AdminNetworkBannerAlertsAPI.updateAlert(id: editingAlert.id, form: form)
                successMessage = "Alerte mise à jour."
            } else {
                try await AdminNetworkBannerAlertsAPI.createAlerts(form: form)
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

    func toggleEtat(_ alert: NetworkBannerAlert) async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminNetworkBannerAlertsAPI.toggleEtat(id: alert.id, currentEtat: alert.etat ?? 0)
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteAlert(_ alert: NetworkBannerAlert) async {
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            try await AdminNetworkBannerAlertsAPI.deleteAlert(id: alert.id)
            alertPendingDelete = nil
            successMessage = "Alerte supprimée."
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteSelected() async {
        guard !selectedIds.isEmpty else { return }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            for id in selectedIds {
                try await AdminNetworkBannerAlertsAPI.deleteAlert(id: id)
            }
            let count = selectedIds.count
            selectedIds.removeAll()
            successMessage = "\(count) alerte(s) supprimée(s)."
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func toggleSelection(_ id: Int) {
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
    }

    func toggleSelectAll() {
        if selectedIds.count == alerts.count {
            selectedIds.removeAll()
        } else {
            selectedIds = Set(alerts.map(\.id))
        }
    }
}

// MARK: - Vue principale

struct AdminNetworkBannerAlertsView: View {
    @StateObject private var vm = AdminNetworkBannerAlertsViewModel()

    var body: some View {
        Group {
            if vm.isLoading && vm.alerts.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .navigationTitle("Alerte réseau")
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
            AdminNetworkBannerEditorSheet(
                form: $vm.form,
                networks: vm.networks,
                isEditing: vm.editingAlert != nil,
                alertId: vm.editingAlert?.id,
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
        .alert("Supprimer la sélection ?", isPresented: $showBulkDeleteConfirm) {
            Button("Supprimer", role: .destructive) {
                Task { await vm.deleteSelected() }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Supprimer \(vm.selectedIds.count) alerte(s) ?")
        }
    }

    @State private var showBulkDeleteConfirm = false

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
                        icon: "speaker.wave.2",
                        title: "Aucune alerte",
                        subtitle: "Créez un bandeau d'information pour un réseau."
                    )
                }
            } else {
                if !vm.selectedIds.isEmpty {
                    Section {
                        Button(role: .destructive) {
                            showBulkDeleteConfirm = true
                        } label: {
                            Label("Supprimer (\(vm.selectedIds.count))", systemImage: "trash")
                        }
                    }
                }

                Section {
                    Toggle(isOn: Binding(
                        get: { !vm.alerts.isEmpty && vm.selectedIds.count == vm.alerts.count },
                        set: { _ in vm.toggleSelectAll() }
                    )) {
                        Text("Tout sélectionner")
                    }
                }

                Section("Bandeaux (\(vm.alerts.count))") {
                    ForEach(vm.alerts) { alert in
                        AdminNetworkBannerAlertRow(
                            alert: alert,
                            networkName: vm.networks.first { $0.networkId == alert.networkId }?.networkName ?? alert.networkId ?? "—",
                            isSelected: vm.selectedIds.contains(alert.id),
                            onToggleSelect: { vm.toggleSelection(alert.id) },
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
            HStack(spacing: 12) {
                miniStat("Total", vm.stats.total, .blue)
                miniStat("Actives", vm.stats.actives, .green)
                miniStat("Inactives", vm.stats.inactives, .secondary)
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
                ForEach(NetworkBannerStateFilter.allCases) { filter in
                    Text(filter.label).tag(filter)
                }
            }
        }
    }
}

// MARK: - Ligne

private struct AdminNetworkBannerAlertRow: View {
    let alert: NetworkBannerAlert
    let networkName: String
    let isSelected: Bool
    let onToggleSelect: () -> Void
    let onToggleEtat: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button(action: onToggleSelect) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? .blue : .secondary)
            }
            .buttonStyle(.plain)

            RoundedRectangle(cornerRadius: 2)
                .fill(alert.bannerColor)
                .frame(width: 4)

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

                Label(networkName, systemImage: "network")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text(alert.message ?? "")
                    .font(.subheadline)
                    .lineLimit(3)

                bannerPreview

                Text(NetworkBannerAlertFormatting.date(alert.createdAt))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 12) {
                    Button(action: onToggleEtat) {
                        Label(alert.isActive ? "Désactiver" : "Activer", systemImage: alert.isActive ? "pause.circle" : "play.circle")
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

    private var bannerPreview: some View {
        HStack {
            Image(systemName: "speaker.wave.2.fill")
            Text(alert.message ?? alert.title)
                .lineLimit(1)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alert.bannerColor, in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Éditeur

private struct AdminNetworkBannerEditorSheet: View {
    @Binding var form: NetworkBannerAlertForm
    let networks: [BusNetwork]
    let isEditing: Bool
    let alertId: Int?
    let isSaving: Bool
    let onCancel: () -> Void
    let onSave: () async -> Bool

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Réseau(x)") {
                    if isEditing {
                        Picker("Réseau", selection: Binding(
                            get: { form.networkIds.first ?? "" },
                            set: { form.networkIds = $0.isEmpty ? [] : [$0] }
                        )) {
                            Text("Choisir…").tag("")
                            ForEach(networks) { network in
                                Text(network.networkName).tag(network.networkId)
                            }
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
                    TextField("Message du bandeau", text: $form.message, axis: .vertical)
                        .lineLimit(3...6)
                }

                Section("Apparence") {
                    Picker("Couleur", selection: $form.color) {
                        ForEach(NetworkBannerColorOption.allCases) { option in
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
                    HStack {
                        Image(systemName: "speaker.wave.2.fill")
                        Text(form.message.isEmpty ? form.nom : form.message)
                            .lineLimit(2)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background((Color(hex: form.color) ?? .yellow), in: RoundedRectangle(cornerRadius: 8))
                }

                if let alertId {
                    Section("Pièces jointes") {
                        AdminNetworkBannerAttachmentsPanel(alertId: alertId)
                    }
                } else {
                    Section("Pièces jointes") {
                        Text("Enregistrez le bandeau pour ajouter des PDF ou images.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(isEditing ? "Modifier" : "Nouveau bandeau")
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

// MARK: - Pièces jointes admin

private struct AdminNetworkBannerAttachmentsPanel: View {
    let alertId: Int

    @Environment(\.openURL) private var openURL

    @State private var attachments: [NetworkBannerAlertAttachment] = []
    @State private var isLoading = false
    @State private var isUploading = false
    @State private var errorMessage: String?
    @State private var showFileImporter = false
    @State private var photoPickerItem: PhotosPickerItem?
    @State private var attachmentPendingDelete: NetworkBannerAlertAttachment?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(attachments.count) fichier(s)")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                PhotosPicker(selection: $photoPickerItem, matching: .images) {
                    Image(systemName: "photo.on.rectangle")
                }
                .disabled(isUploading)
                Button {
                    showFileImporter = true
                } label: {
                    Label("Fichier", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .disabled(isUploading)
            }

            if isUploading {
                ProgressView("Envoi en cours…")
            }

            if isLoading {
                ProgressView("Chargement…")
            } else if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if attachments.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "paperclip")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("PDF, images… visibles au tap sur le bandeau.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            } else {
                ForEach(attachments) { attachment in
                    HStack(spacing: 10) {
                        Image(systemName: MouvementSocialAttachmentRules.icon(for: attachment.resolvedMimeType))
                            .foregroundStyle(.blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(attachment.fileName)
                                .font(.caption.weight(.medium))
                                .lineLimit(2)
                            Text("\(MouvementSocialFormatting.fileSize(attachment.resolvedFileSize)) • \(attachment.resolvedMimeType)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Button {
                            openAttachment(attachment)
                        } label: {
                            Image(systemName: "arrow.up.right.square")
                        }
                        Button(role: .destructive) {
                            attachmentPendingDelete = attachment
                        } label: {
                            Image(systemName: "trash")
                        }
                    }
                    .padding(10)
                    .background(Color(.tertiarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .task(id: alertId) {
            await reload()
        }
        .onChange(of: photoPickerItem) { item in
            guard let item else { return }
            Task {
                await uploadPhoto(item)
                photoPickerItem = nil
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: MouvementSocialAttachmentRules.importerContentTypes,
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .failure(let error):
                if (error as NSError).code == NSUserCancelledError { return }
                errorMessage = error.localizedDescription
            case .success(let urls):
                guard let url = urls.first else { return }
                importFileImmediately(from: url)
            }
        }
        .alert("Supprimer la pièce jointe ?", isPresented: Binding(
            get: { attachmentPendingDelete != nil },
            set: { if !$0 { attachmentPendingDelete = nil } }
        )) {
            Button("Supprimer", role: .destructive) {
                if let attachment = attachmentPendingDelete {
                    Task { await deleteAttachment(attachment) }
                }
            }
            Button("Annuler", role: .cancel) { attachmentPendingDelete = nil }
        } message: {
            Text(attachmentPendingDelete?.fileName ?? "")
        }
    }

    private func reload() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            attachments = try await AdminNetworkBannerAlertsAPI.loadAttachments(alertReseauId: alertId)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importFileImmediately(from url: URL) {
        let fileName = url.lastPathComponent
        let mimeType = MouvementSocialAttachmentRules.mimeType(for: url)
        let fileData: Data
        do {
            fileData = try MouvementSocialAttachmentRules.readImportedFile(from: url)
        } catch {
            errorMessage = "Impossible de lire le fichier : \(error.localizedDescription)"
            return
        }
        Task { await upload(data: fileData, fileName: fileName, mimeType: mimeType) }
    }

    private func uploadPhoto(_ item: PhotosPickerItem) async {
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                errorMessage = "Impossible de charger l'image sélectionnée."
                return
            }
            let fileName = "photo_\(Int(Date().timeIntervalSince1970)).jpg"
            await upload(data: data, fileName: fileName, mimeType: "image/jpeg")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func upload(data: Data, fileName: String, mimeType: String) async {
        guard data.count <= MouvementSocialAttachmentRules.maxFileSize else {
            errorMessage = "Fichier trop volumineux (max 10 Mo)."
            return
        }
        isUploading = true
        errorMessage = nil
        defer { isUploading = false }
        do {
            try await AdminNetworkBannerAlertsAPI.uploadAttachment(
                alertReseauId: alertId,
                fileName: fileName,
                data: data,
                mimeType: mimeType,
                uploadedBy: AuthStore.shared.currentUser?.id
            )
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func openAttachment(_ attachment: NetworkBannerAlertAttachment) {
        guard let url = NetworkBannerAttachmentRules.resolvedURL(for: attachment.fileUrl) else { return }
        openURL(url)
    }

    private func deleteAttachment(_ attachment: NetworkBannerAlertAttachment) async {
        isUploading = true
        errorMessage = nil
        defer { isUploading = false }
        do {
            try await AdminNetworkBannerAlertsAPI.deleteAttachment(id: attachment.id)
            attachmentPendingDelete = nil
            await reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

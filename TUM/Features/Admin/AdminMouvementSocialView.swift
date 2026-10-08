import SwiftUI
import UniformTypeIdentifiers
import PhotosUI

// MARK: - ViewModel

@MainActor
final class AdminMouvementSocialViewModel: ObservableObject {
    @Published var events: [MouvementSocialEvent] = []
    @Published var selectedEvent: MouvementSocialEvent?
    @Published var networks: [MSNetworkItem] = []
    @Published var globalMessage: GlobalMessage?
    @Published var stats = MouvementSocialStats()

    @Published var isLoading = false
    @Published var actionLoading = false
    @Published var errorMessage: String?
    @Published var successMessage: String?

    @Published var searchText = ""
    @Published var statusFilter = "all"

    @Published var showCreateEvent = false
    @Published var createEventForm = CreateMouvementSocialEventForm()

    @Published var isEditingGlobalMessage = false
    @Published var globalMessageForm = GlobalMessageForm()

    var filteredNetworks: [MSNetworkItem] {
        networks.filter { network in
            let term = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let matchesSearch = term.isEmpty
                || network.networkName.lowercased().contains(term)
                || network.agencyName.lowercased().contains(term)
                || network.region.lowercased().contains(term)
            let matchesStatus = statusFilter == "all" || network.entry.status.rawValue == statusFilter
            return matchesSearch && matchesStatus
        }
    }

    var networksByRegion: [(region: String, items: [MSNetworkItem])] {
        let grouped = Dictionary(grouping: filteredNetworks, by: \.region)
        return grouped.keys.sorted { lhs, rhs in
            if lhs == "Autres" { return false }
            if rhs == "Autres" { return true }
            return lhs.localizedCompare(rhs) == .orderedAscending
        }.map { region in
            let items = (grouped[region] ?? []).sorted { $0.networkName.localizedCompare($1.networkName) == .orderedAscending }
            return (region, items)
        }
    }

    func reloadAll() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            events = try await AdminMouvementSocialAPI.loadEvents()
            if selectedEvent == nil {
                selectedEvent = events.first(where: { $0.status == "active" }) ?? events.first
            } else if let current = selectedEvent {
                selectedEvent = events.first(where: { $0.id == current.id }) ?? events.first
            }
            async let messageTask = AdminMouvementSocialAPI.loadGlobalMessage()
            globalMessage = try await messageTask
            if let globalMessage, !isEditingGlobalMessage {
                globalMessageForm = GlobalMessageForm(
                    title: globalMessage.title,
                    content: globalMessage.content,
                    pageTitle: globalMessage.pageTitle ?? "Mouvement Social",
                    pageDate: globalMessage.pageDate ?? ""
                )
            }
            await reloadNetworks()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reloadNetworks() async {
        guard let eventId = selectedEvent?.id else {
            networks = []
            stats = MouvementSocialStats()
            return
        }
        do {
            networks = try await AdminMouvementSocialAPI.loadNetworks(eventId: eventId)
            stats = AdminMouvementSocialAPI.computeStats(from: networks)
        } catch {
            errorMessage = error.localizedDescription
            networks = []
        }
    }

    func selectEvent(_ event: MouvementSocialEvent) async {
        selectedEvent = event
        await reloadNetworks()
    }

    func createEvent() async -> Bool {
        let slug = createEventForm.slug.trimmingCharacters(in: .whitespacesAndNewlines)
        let pageDate = createEventForm.pageDate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !slug.isEmpty, !pageDate.isEmpty else {
            errorMessage = "Veuillez remplir tous les champs obligatoires."
            return false
        }
        guard slug.count == 4, slug.allSatisfy(\.isNumber) else {
            errorMessage = "Le slug doit contenir exactement 4 chiffres (ex: 1909)."
            return false
        }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            let created = try await AdminMouvementSocialAPI.createEvent(form: createEventForm)
            events.append(created)
            selectedEvent = created
            showCreateEvent = false
            createEventForm = CreateMouvementSocialEventForm()
            successMessage = "Événement créé avec succès."
            await reloadNetworks()
            return true
        } catch {
            let message = error.localizedDescription.lowercased()
            if message.contains("duplicate") || message.contains("23505") {
                errorMessage = "Ce slug existe déjà."
            } else {
                errorMessage = error.localizedDescription
            }
            return false
        }
    }

    func saveGlobalMessage() async -> Bool {
        guard let globalMessage else { return false }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            self.globalMessage = try await AdminMouvementSocialAPI.updateGlobalMessage(
                id: globalMessage.id,
                form: globalMessageForm
            )
            isEditingGlobalMessage = false
            successMessage = "Message global mis à jour."
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func cancelGlobalMessageEdit() {
        if let globalMessage {
            globalMessageForm = GlobalMessageForm(
                title: globalMessage.title,
                content: globalMessage.content,
                pageTitle: globalMessage.pageTitle ?? "Mouvement Social",
                pageDate: globalMessage.pageDate ?? ""
            )
        }
        isEditingGlobalMessage = false
    }

    func updateNetwork(_ network: MSNetworkItem, status: MouvementSocialStatus, message: String) async -> Bool {
        guard let eventId = selectedEvent?.id else {
            errorMessage = "Veuillez sélectionner un événement."
            return false
        }
        actionLoading = true
        errorMessage = nil
        defer { actionLoading = false }
        do {
            _ = try await AdminMouvementSocialAPI.updateNetwork(
                networkId: network.networkId,
                status: status,
                message: message,
                eventId: eventId
            )
            successMessage = "Statut mis à jour pour \(network.networkName)."
            await reloadNetworks()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}

// MARK: - Vue principale

struct AdminMouvementSocialView: View {
    @StateObject private var vm = AdminMouvementSocialViewModel()

    var body: some View {
        Group {
            if vm.isLoading && vm.events.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = vm.errorMessage, vm.events.isEmpty && vm.networks.isEmpty {
                errorView(error)
            } else {
                content
            }
        }
        .navigationTitle("Mouvement Social")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await vm.reloadAll() } } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
        }
        .task { await vm.reloadAll() }
        .refreshable { await vm.reloadAll() }
        .alert("Succès", isPresented: successBinding) {
            Button("OK", role: .cancel) { vm.successMessage = nil }
        } message: {
            Text(vm.successMessage ?? "")
        }
        .alert("Erreur", isPresented: errorBinding) {
            Button("OK", role: .cancel) { vm.errorMessage = nil }
        } message: {
            Text(vm.errorMessage ?? "")
        }
    }

    private var successBinding: Binding<Bool> {
        Binding(get: { vm.successMessage != nil }, set: { if !$0 { vm.successMessage = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { vm.errorMessage != nil && !vm.events.isEmpty },
            set: { if !$0 { vm.errorMessage = nil } }
        )
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(.red)
            Text("Erreur de chargement")
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Réessayer") { Task { await vm.reloadAll() } }
                .buttonStyle(.borderedProminent)
        }
        .padding()
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                eventSelectorSection
                headerSection
                globalMessageSection
                statsSection
                filtersSection
                networksSection
            }
            .padding()
        }
    }

    private var eventSelectorSection: some View {
        AdminMSEventSelector(
            events: vm.events,
            selectedEvent: vm.selectedEvent,
            showCreateForm: $vm.showCreateEvent,
            createForm: $vm.createEventForm,
            isSaving: vm.actionLoading,
            onSelect: { event in Task { await vm.selectEvent(event) } },
            onCreate: { await vm.createEvent() }
        )
    }

    private var headerSection: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Label("Gestion Mouvement Social", systemImage: "burst.fill")
                    .font(.title2.bold())
                Text(vm.selectedEvent.map { "\($0.pageDate) - Gestion des statuts par réseau" } ?? "Gestion des statuts par réseau")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let event = vm.selectedEvent, event.status == "active",
               let url = MouvementSocialFormatting.publicPageURL(slug: event.slug) {
                Link(destination: url) {
                    Label("Page publique", systemImage: "safari")
                        .font(.caption)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var globalMessageSection: some View {
        AdminMSGlobalMessageCard(
            message: vm.globalMessage,
            isEditing: $vm.isEditingGlobalMessage,
            form: $vm.globalMessageForm,
            isSaving: vm.actionLoading,
            onSave: { await vm.saveGlobalMessage() },
            onCancel: vm.cancelGlobalMessageEdit
        )
    }

    private var statsSection: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            statCard(title: "Total réseaux", value: "\(vm.stats.total)", color: .primary)
            statCard(title: "En attente", value: "\(vm.stats.enAttente)", color: .yellow)
            statCard(title: "Aucune perturbation", value: "\(vm.stats.aucunePerturbation)", color: .green)
            statCard(title: "Perturbations", value: "\(vm.stats.perturbations)", color: .red)
        }
    }

    private func statCard(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.title.bold())
                .foregroundStyle(color)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var filtersSection: some View {
        VStack(spacing: 12) {
            TextField("Rechercher par nom, agence ou région…", text: $vm.searchText)
                .textFieldStyle(.roundedBorder)
            Picker("Statut", selection: $vm.statusFilter) {
                Text("Tous les statuts").tag("all")
                ForEach(MouvementSocialStatus.allCases) { status in
                    Text(status.label).tag(status.rawValue)
                }
            }
            .pickerStyle(.menu)
        }
    }

    @ViewBuilder
    private var networksSection: some View {
        if vm.filteredNetworks.isEmpty {
            Text("Aucun réseau ne correspond aux critères de recherche.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
        } else {
            ForEach(vm.networksByRegion, id: \.region) { group in
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Text(group.region)
                            .font(.headline)
                        Text("\(group.items.count) réseau\(group.items.count > 1 ? "x" : "")")
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color(.tertiarySystemFill))
                            .clipShape(Capsule())
                    }
                    LazyVGrid(columns: [GridItem(.flexible())], spacing: 12) {
                        ForEach(group.items) { network in
                            AdminMSNetworkCard(
                                network: network,
                                eventId: vm.selectedEvent?.id,
                                isUpdating: vm.actionLoading,
                                onSave: { status, message in
                                    await vm.updateNetwork(network, status: status, message: message)
                                }
                            )
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Sélecteur d'événement

private struct AdminMSEventSelector: View {
    let events: [MouvementSocialEvent]
    let selectedEvent: MouvementSocialEvent?
    @Binding var showCreateForm: Bool
    @Binding var createForm: CreateMouvementSocialEventForm
    let isSaving: Bool
    let onSelect: (MouvementSocialEvent) -> Void
    let onCreate: () async -> Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Sélectionner un événement")
                    .font(.headline)
                Spacer()
                Button(showCreateForm ? "Annuler" : "Nouvel événement") {
                    showCreateForm.toggle()
                }
                .buttonStyle(.borderedProminent)
            }

            if showCreateForm {
                createFormView
            }

            if events.isEmpty {
                Text("Aucun événement configuré.")
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(events) { event in
                        Button { onSelect(event) } label: {
                            eventCard(event)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if let selectedEvent {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Événement sélectionné : \(selectedEvent.pageTitle) (\(selectedEvent.pageDate))")
                        .font(.subheadline.weight(.semibold))
                    Text("Les perturbations ci-dessous seront associées à cet événement.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.blue.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var createFormView: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Slug (ex: 1909 pour /ms/1909) *")
                        .font(.caption)
                    TextField("1909", text: $createForm.slug)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: createForm.slug) { newValue in
                            createForm.slug = String(newValue.filter(\.isNumber).prefix(4))
                        }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Date *")
                        .font(.caption)
                    TextField("Vendredi 19 septembre 2025", text: $createForm.pageDate)
                        .textFieldStyle(.roundedBorder)
                }
            }
            HStack {
                Button("Créer") {
                    Task { _ = await onCreate() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSaving)
                Button("Annuler") { showCreateForm = false }
            }
        }
        .padding()
        .background(Color(.tertiarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func eventCard(_ event: MouvementSocialEvent) -> some View {
        let isSelected = selectedEvent?.id == event.id
        let status = MouvementSocialEventStatus(rawValue: event.status) ?? .draft
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("/ms/\(event.slug)")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(status.label)
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(status.color.opacity(0.15))
                    .foregroundStyle(status.color)
                    .clipShape(Capsule())
            }
            Text(event.pageTitle)
                .font(.caption.weight(.medium))
            Text(event.pageDate)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isSelected ? Color.blue.opacity(0.12) : Color(.systemBackground))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(isSelected ? Color.blue : Color(.separator), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Message global

private struct AdminMSGlobalMessageCard: View {
    let message: GlobalMessage?
    @Binding var isEditing: Bool
    @Binding var form: GlobalMessageForm
    let isSaving: Bool
    let onSave: () async -> Bool
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Message global de la page", systemImage: "info.circle.fill")
                    .font(.headline)
                Spacer()
                if !isEditing, message != nil {
                    Button("Modifier") { isEditing = true }
                        .buttonStyle(.bordered)
                }
            }

            if isEditing {
                editingContent
            } else if let message {
                readContent(message)
            } else {
                Text("Aucun message global configuré.")
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var editingContent: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Titre de la page (Header)").font(.caption)
                    TextField("Mouvement Social", text: $form.pageTitle)
                        .textFieldStyle(.roundedBorder)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Date (Header)").font(.caption)
                    TextField("Jeudi 18 septembre 2025", text: $form.pageDate)
                        .textFieldStyle(.roundedBorder)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Titre du message (Carte d'information)").font(.caption)
                TextField("Mouvement social national", text: $form.title)
                    .textFieldStyle(.roundedBorder)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Contenu du message").font(.caption)
                TextEditor(text: $form.content)
                    .frame(minHeight: 100)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(.separator)))
            }
            HStack {
                Button {
                    Task { _ = await onSave() }
                } label: {
                    Label("Sauvegarder", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSaving)
                Button("Annuler", action: onCancel)
            }
        }
    }

    private func readContent(_ message: GlobalMessage) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Titre de la page").font(.caption).foregroundStyle(.secondary)
                    Text(message.pageTitle ?? "Mouvement Social").font(.subheadline.weight(.semibold))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Date").font(.caption).foregroundStyle(.secondary)
                    Text(message.pageDate ?? "—").font(.subheadline.weight(.semibold))
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Message dans la carte d'information").font(.caption).foregroundStyle(.secondary)
                Text(message.title).font(.subheadline.weight(.semibold))
                Text(message.content)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let updatedAt = message.updatedAt {
                Text("Modifié le \(MouvementSocialFormatting.date(updatedAt))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Carte réseau

private enum AdminMSNetworkTab: String, CaseIterable, Identifiable {
    case status
    case attachments

    var id: String { rawValue }

    var label: String {
        switch self {
        case .status: return "Statut & Message"
        case .attachments: return "Pièces jointes"
        }
    }
}

private struct AdminMSNetworkCard: View {
    let network: MSNetworkItem
    let eventId: String?
    let isUpdating: Bool
    let onSave: (MouvementSocialStatus, String) async -> Bool

    @State private var tab: AdminMSNetworkTab = .status
    @State private var status: MouvementSocialStatus
    @State private var message: String

    init(
        network: MSNetworkItem,
        eventId: String?,
        isUpdating: Bool,
        onSave: @escaping (MouvementSocialStatus, String) async -> Bool
    ) {
        self.network = network
        self.eventId = eventId
        self.isUpdating = isUpdating
        self.onSave = onSave
        _status = State(initialValue: network.entry.status)
        _message = State(initialValue: network.entry.message)
    }

    private var hasChanges: Bool {
        status != network.entry.status || message != network.entry.message
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(network.networkName)
                    .font(.headline)
                Text("\(network.agencyName) • \(network.region)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                AdminMSStatusBadge(status: network.entry.status, small: true)
            }
            .padding()

            Picker("Onglet", selection: $tab) {
                ForEach(AdminMSNetworkTab.allCases) { item in
                    Text(item.label).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)

            Group {
                switch tab {
                case .status:
                    statusTab
                case .attachments:
                    AdminMSAttachmentsPanel(
                        network: network,
                        eventId: eventId
                    )
                }
            }
            .padding()
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onChange(of: network.entry.status) { newValue in
            status = newValue
            message = network.entry.message
        }
    }

    private var statusTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Statut").font(.caption.weight(.medium))
                Picker("Statut", selection: $status) {
                    ForEach(MouvementSocialStatus.allCases) { item in
                        Text(item.label).tag(item)
                    }
                }
                .pickerStyle(.menu)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Message (optionnel)").font(.caption.weight(.medium))
                TextEditor(text: $message)
                    .frame(minHeight: 80)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(.separator)))
            }
            if hasChanges {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Aperçu").font(.caption.weight(.semibold))
                    AdminMSStatusBadge(status: status)
                    if !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("\"\(message)\"")
                            .font(.caption)
                            .italic()
                            .foregroundStyle(.secondary)
                    }
                }
                .padding()
                .background(Color.blue.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))

                HStack {
                    Button {
                        Task { _ = await onSave(status, message) }
                    } label: {
                        Label("Sauvegarder", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isUpdating)
                    Button("Annuler") {
                        status = network.entry.status
                        message = network.entry.message
                    }
                }
            }
        }
    }
}

private struct AdminMSStatusBadge: View {
    let status: MouvementSocialStatus
    var small = false

    var body: some View {
        Label(status.label, systemImage: status.icon)
            .font(small ? .caption2.weight(.medium) : .caption.weight(.medium))
            .padding(.horizontal, small ? 8 : 10)
            .padding(.vertical, small ? 4 : 6)
            .background(status.color.opacity(0.15))
            .foregroundStyle(status.color)
            .clipShape(Capsule())
    }
}

// MARK: - Pièces jointes

private struct AdminMSAttachmentsPanel: View {
    let network: MSNetworkItem
    let eventId: String?

    @Environment(\.openURL) private var openURL

    @State private var mouvementSocialId: Int?
    @State private var attachments: [MouvementSocialAttachment] = []
    @State private var isLoading = false
    @State private var isUploading = false
    @State private var errorMessage: String?
    @State private var showFileImporter = false
    @State private var photoPickerItem: PhotosPickerItem?
    @State private var attachmentPendingDelete: MouvementSocialAttachment?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Pièces jointes (\(attachments.count))")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                PhotosPicker(selection: $photoPickerItem, matching: .images) {
                    Image(systemName: "photo.on.rectangle")
                }
                .disabled(mouvementSocialId == nil || isUploading)
                Button {
                    showFileImporter = true
                } label: {
                    Label("Fichier", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .disabled(mouvementSocialId == nil || isUploading)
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
                    Text("Aucune pièce jointe pour \(network.networkName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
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
                        Spacer()
                        Button {
                            openAttachment(attachment)
                        } label: {
                            Image(systemName: "arrow.down.circle")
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
        .task(id: "\(network.networkId)-\(eventId ?? "")") {
            await bootstrap()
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

    private func bootstrap() async {
        guard let eventId else {
            errorMessage = "Sélectionnez un événement pour gérer les pièces jointes."
            return
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let id = try await AdminMouvementSocialAPI.ensureMouvementSocial(
                networkId: network.networkId,
                eventId: eventId
            )
            mouvementSocialId = id
            attachments = try await AdminMouvementSocialAPI.loadAttachments(mouvementSocialId: id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Lit le fichier tout de suite dans le callback du picker (accès sécurisé iOS).
    private func importFileImmediately(from url: URL) {
        guard mouvementSocialId != nil else {
            errorMessage = "Initialisation en cours, réessayez dans un instant."
            return
        }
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
        guard mouvementSocialId != nil else { return }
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
        guard let mouvementSocialId else { return }
        guard data.count <= MouvementSocialAttachmentRules.maxFileSize else {
            errorMessage = "Fichier trop volumineux (max 10 Mo)."
            return
        }
        isUploading = true
        errorMessage = nil
        defer { isUploading = false }
        do {
            try await AdminMouvementSocialAPI.uploadAttachment(
                mouvementSocialId: mouvementSocialId,
                fileName: fileName,
                data: data,
                mimeType: mimeType,
                uploadedBy: AuthStore.shared.currentUser?.id
            )
            attachments = try await AdminMouvementSocialAPI.loadAttachments(mouvementSocialId: mouvementSocialId)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func openAttachment(_ attachment: MouvementSocialAttachment) {
        guard let url = URL(string: attachment.fileUrl) else { return }
        openURL(url)
    }

    private func deleteAttachment(_ attachment: MouvementSocialAttachment) async {
        guard let mouvementSocialId else { return }
        do {
            try await AdminMouvementSocialAPI.deleteAttachment(id: attachment.id)
            attachmentPendingDelete = nil
            attachments = try await AdminMouvementSocialAPI.loadAttachments(mouvementSocialId: mouvementSocialId)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

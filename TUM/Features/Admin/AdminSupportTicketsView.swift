import SwiftUI
import PhotosUI

// MARK: - Filtres

enum AdminTicketFilter: String, CaseIterable, Identifiable {
    case all
    case open
    case inProgress = "in_progress"
    case waiting
    case urgent
    case high

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "Tous"
        case .open: return "Ouverts"
        case .inProgress: return "En cours"
        case .waiting: return "En attente"
        case .urgent: return "Urgents"
        case .high: return "Priorité haute"
        }
    }

    var statusParam: String? {
        switch self {
        case .open: return "open"
        case .inProgress: return "in_progress"
        case .waiting: return "waiting_user"
        default: return nil
        }
    }

    var priorityParam: String? {
        switch self {
        case .urgent: return "urgent"
        case .high: return "high"
        default: return nil
        }
    }
}

// MARK: - ViewModel liste

@MainActor
final class AdminSupportTicketsViewModel: ObservableObject {
    @Published var tickets: [AdminSupportTicket] = []
    @Published var stats: AdminTicketStats?
    @Published var isLoading = false
    @Published var isLoadingMore = false
    @Published var error: String?
    @Published var filter: AdminTicketFilter = .all
    @Published var searchText = ""

    private var totalCount = 0
    private let pageSize = 20

    var hasMore: Bool { tickets.count < totalCount }

    var filteredTickets: [AdminSupportTicket] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return tickets }
        return tickets.filter {
            $0.ticketNumber.lowercased().contains(query)
                || $0.subject.lowercased().contains(query)
                || ($0.userUsername?.lowercased().contains(query) ?? false)
                || ($0.userEmail?.lowercased().contains(query) ?? false)
        }
    }

    func reload() async {
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            async let statsTask = SupabaseService.shared.adminGetTicketStats()
            async let listTask = SupabaseService.shared.adminGetAllTickets(
                status: filter.statusParam,
                priority: filter.priorityParam,
                limit: pageSize,
                offset: 0
            )
            stats = try await statsTask
            let response = try await listTask
            tickets = response.tickets
            totalCount = response.total ?? response.tickets.count
        } catch {
            self.error = error.localizedDescription
        }
    }

    func loadMore() async {
        guard hasMore, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let response = try await SupabaseService.shared.adminGetAllTickets(
                status: filter.statusParam,
                priority: filter.priorityParam,
                limit: pageSize,
                offset: tickets.count
            )
            tickets.append(contentsOf: response.tickets)
            totalCount = response.total ?? tickets.count
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Liste admin

struct AdminSupportTicketsView: View {
    var initialTicketId: Int? = nil

    @StateObject private var vm = AdminSupportTicketsViewModel()
    @State private var selectedTicket: AdminSupportTicket?

    var body: some View {
        Group {
            if vm.isLoading && vm.tickets.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = vm.error, vm.tickets.isEmpty {
                adminEmptyState(
                    icon: "exclamationmark.triangle",
                    title: "Erreur",
                    subtitle: error,
                    actionLabel: "Réessayer"
                ) { Task { await vm.reload() } }
            } else {
                listContent
            }
        }
        .navigationTitle("Tickets support")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $vm.searchText, prompt: "Rechercher un ticket, un usager…")
        .refreshable { await vm.reload() }
        .task { await vm.reload() }
        .onChange(of: vm.filter) { _ in Task { await vm.reload() } }
        .onChange(of: vm.tickets.count) { _ in openInitialTicketIfNeeded() }
        .onAppear { openInitialTicketIfNeeded() }
        .sheet(item: $selectedTicket) { ticket in
            AdminSupportTicketDetailView(ticketId: ticket.id, ticketNumber: ticket.ticketNumber) {
                Task { await vm.reload() }
            }
        }
        .onDisappear {
            NotificationRouter.shared.pendingAdminTicket = nil
        }
    }

    private func openInitialTicketIfNeeded() {
        guard selectedTicket == nil,
              let ticketId = initialTicketId ?? NotificationRouter.shared.pendingAdminTicket?.ticketId,
              let ticket = vm.tickets.first(where: { $0.id == ticketId }) else { return }
        selectedTicket = ticket
    }

    private var listContent: some View {
        List {
            if let stats = vm.stats {
                Section {
                    statsRow(stats)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }

            Section {
                filterChips
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .listRowBackground(Color.clear)

            if vm.filteredTickets.isEmpty {
                Section {
                    adminEmptyState(
                        icon: "tray",
                        title: "Aucun ticket",
                        subtitle: vm.searchText.isEmpty
                            ? "Aucun ticket ne correspond à ce filtre."
                            : "Aucun résultat pour « \(vm.searchText) ».",
                        actionLabel: nil
                    ) {}
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(vm.filteredTickets) { ticket in
                        Button {
                            selectedTicket = ticket
                        } label: {
                            AdminSupportTicketRow(ticket: ticket)
                        }
                        .buttonStyle(.plain)
                    }

                    if vm.hasMore && vm.searchText.isEmpty {
                        HStack {
                            Spacer()
                            if vm.isLoadingMore {
                                ProgressView()
                            } else {
                                Button("Charger plus") {
                                    Task { await vm.loadMore() }
                                }
                                .font(.subheadline)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 8)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func statsRow(_ stats: AdminTicketStats) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                statChip("Total", value: stats.total ?? 0, color: .blue)
                statChip("Ouverts", value: stats.open ?? 0, color: .green)
                statChip("En cours", value: stats.inProgress ?? 0, color: .orange)
                statChip("Attente", value: stats.waitingUser ?? 0, color: .purple)
                statChip("Urgents", value: stats.highPriority ?? 0, color: .red)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
    }

    private func statChip(_ label: String, value: Int, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(color)
            Text("\(value)")
                .font(.headline.weight(.bold))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(AdminTicketFilter.allCases) { item in
                    Button {
                        vm.filter = item
                    } label: {
                        Text(item.label)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                vm.filter == item ? Color.pink : Color(.secondarySystemGroupedBackground),
                                in: Capsule()
                            )
                            .foregroundStyle(vm.filter == item ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }
}

// MARK: - Ligne ticket

private struct AdminSupportTicketRow: View {
    let ticket: AdminSupportTicket

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateStyle = .short
        f.timeStyle = .none
        return f
    }()

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            avatar
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(ticket.ticketNumber)
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(.purple)
                    Spacer()
                    statusBadge
                }
                Text(ticket.subject)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    Text(ticket.userUsername ?? ticket.userEmail ?? "Usager")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let count = ticket.messageCount, count > 0 {
                        Label("\(count)", systemImage: "bubble.left.and.bubble.right")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    priorityBadge
                }
                HStack {
                    Label(ticket.categoryDisplay, systemImage: "tag")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let date = ticket.createdAt {
                        Text(Self.dateFormatter.string(from: date))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var avatar: some View {
        if let urlStr = ticket.resolvedAvatarURL, let url = URL(string: urlStr) {
            AsyncImage(url: url) { phase in
                if case .success(let image) = phase {
                    image.resizable().scaledToFill()
                } else {
                    initialsCircle
                }
            }
            .frame(width: 40, height: 40)
            .clipShape(Circle())
        } else {
            initialsCircle
        }
    }

    private var initialsCircle: some View {
        Circle()
            .fill(Color.purple.opacity(0.15))
            .frame(width: 40, height: 40)
            .overlay {
                Text(ticket.userUsername?.first.map(String.init) ?? "?")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.purple)
            }
    }

    private var statusBadge: some View {
        Text(ticket.statusDisplay)
            .font(.caption2.bold())
            .foregroundStyle(ticket.statusColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(ticket.statusColor.opacity(0.12), in: Capsule())
    }

    private var priorityBadge: some View {
        Text(ticket.priorityDisplay)
            .font(.caption2.bold())
            .foregroundStyle(ticket.priorityColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(ticket.priorityColor.opacity(0.12), in: Capsule())
    }
}

// MARK: - Détail admin

@MainActor
final class AdminSupportTicketDetailViewModel: ObservableObject {
    @Published var ticket: AdminSupportTicketDetail?
    @Published var messages: [TicketMessage] = []
    @Published var networkName: String?
    @Published var route: BusRoute?
    @Published var isLoading = false
    @Published var isSending = false
    @Published var error: String?

    let ticketId: Int

    init(ticketId: Int) {
        self.ticketId = ticketId
    }

    func load() async {
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            let details = try await SupabaseService.shared.adminGetTicketDetails(ticketId: ticketId)
            ticket = details.ticket
            messages = details.messages
            await loadNetworkAndRoute(for: details.ticket)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func updateStatus(_ status: String) async throws {
        try await SupabaseService.shared.adminUpdateTicketStatus(ticketId: ticketId, status: status)
        await load()
    }

    func sendMessage(_ text: String, isInternalNote: Bool, images: [UIImage]) async throws {
        isSending = true
        defer { isSending = false }
        var urls: [String] = []
        for image in images {
            if let data = image.jpegData(compressionQuality: 0.8) {
                let url = try await SupabaseService.shared.uploadTicketAttachment(
                    ticketId: ticketId,
                    imageData: data,
                    mimeType: "image/jpeg"
                )
                urls.append(url)
            }
        }
        try await SupabaseService.shared.addTicketMessage(
            ticketId: ticketId,
            message: text,
            isInternalNote: isInternalNote,
            attachmentURLs: urls
        )
        await load()
    }

    func editMessage(messageId: Int, newText: String) async throws {
        try await SupabaseService.shared.updateTicketMessage(messageId: messageId, newMessage: newText)
        await load()
    }

    func deleteMessage(messageId: Int) async throws {
        try await SupabaseService.shared.deleteTicketMessage(messageId: messageId)
        await load()
    }

    private func loadNetworkAndRoute(for ticket: AdminSupportTicketDetail) async {
        guard let networkId = ticket.networkId else { return }
        let networks: [BusNetwork] = (try? await SupabaseService.shared.fetch(
            from: "networks",
            query: ["network_id": "eq.\(networkId)"],
            select: "network_id,network_name,network_description,region",
            limit: 1
        )) ?? []
        networkName = networks.first?.networkName
        if let routeId = ticket.routeId {
            do {
                if try await GTFSAppSource.resolve(networkId: networkId) {
                    route = try await GTFSAppDataService.shared.routes(networkId: networkId).first { $0.routeId == routeId }
                    return
                }
            } catch {
                route = nil
                return
            }
            let routes: [BusRoute] = (try? await SupabaseService.shared.fetch(
                from: "routes",
                query: ["network_id": "eq.\(networkId)", "route_id": "eq.\(routeId)"],
                select: "route_id,network_id,route_short_name,route_long_name,route_desc,route_type,route_color,route_text_color,etat,display_order,route_sort_order",
                limit: 1
            )) ?? []
            route = routes.first
        }
    }
}

struct AdminSupportTicketDetailView: View {
    let ticketId: Int
    let ticketNumber: String
    var onUpdated: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @StateObject private var vm: AdminSupportTicketDetailViewModel
    @State private var messageText = ""
    @State private var isInternalNote = false
    @State private var selectedItems: [PhotosPickerItem] = []
    @State private var selectedImages: [UIImage] = []
    @State private var editingMessageId: Int?
    @State private var editedText = ""
    @State private var sendError: String?

    init(ticketId: Int, ticketNumber: String, onUpdated: @escaping () -> Void = {}) {
        self.ticketId = ticketId
        self.ticketNumber = ticketNumber
        self.onUpdated = onUpdated
        _vm = StateObject(wrappedValue: AdminSupportTicketDetailViewModel(ticketId: ticketId))
    }

    private var isClosed: Bool {
        vm.ticket?.status == "closed" || vm.ticket?.status == "resolved"
    }

    var body: some View {
        NavigationStack {
            Group {
                if vm.isLoading && vm.ticket == nil {
                    ProgressView("Chargement…")
                } else if let error = vm.error, vm.ticket == nil {
                    adminEmptyState(icon: "exclamationmark.triangle", title: "Erreur", subtitle: error, actionLabel: "Réessayer") {
                        Task { await vm.load() }
                    }
                } else {
                    detailContent
                }
            }
            .navigationTitle(ticketNumber)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Fermer") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await vm.load() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(vm.isLoading)
                }
            }
            .task { await vm.load() }
        }
    }

    private var detailContent: some View {
        VStack(spacing: 0) {
            if let ticket = vm.ticket {
                ticketHeader(ticket)
                statusBar(ticket)
                Divider()
            }

            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(vm.messages) { msg in
                        if editingMessageId == msg.id {
                            editMessageRow(msg)
                        } else {
                            AdminTicketMessageRow(
                                message: msg,
                                canEdit: msg.isAdmin,
                                onEdit: {
                                    editingMessageId = msg.id
                                    editedText = msg.message
                                },
                                onDelete: {
                                    Task {
                                        try? await vm.deleteMessage(messageId: msg.id)
                                        onUpdated()
                                    }
                                }
                            )
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 16)
            }
            .background(Color(.systemGroupedBackground))

            if !isClosed {
                replyBar
            }
        }
    }

    private func ticketHeader(_ ticket: AdminSupportTicketDetail) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if let urlStr = ticket.resolvedAvatarURL, let url = URL(string: urlStr) {
                    AsyncImage(url: url) { phase in
                        if case .success(let image) = phase {
                            image.resizable().scaledToFill()
                        } else {
                            Circle().fill(Color.purple.opacity(0.15))
                        }
                    }
                    .frame(width: 36, height: 36)
                    .clipShape(Circle())
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(ticket.userUsername ?? "Usager")
                        .font(.subheadline.weight(.semibold))
                    if let email = ticket.userEmail {
                        Text(email)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text(ticket.statusDisplay)
                        .font(.caption2.bold())
                        .foregroundStyle(ticket.statusColor)
                    Text(ticket.priorityDisplay)
                        .font(.caption2)
                        .foregroundStyle(ticket.priorityColor)
                }
            }
            Text(ticket.subject)
                .font(.headline)
            Label(ticket.categoryDisplay, systemImage: "tag")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let networkName = vm.networkName {
                Label(networkName, systemImage: "network")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let route = vm.route {
                Text("Ligne \(route.displayName)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(route.badgeTextColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(route.badgeColor, in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private func statusBar(_ ticket: AdminSupportTicketDetail) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach([
                    ("open", "Ouvert"),
                    ("in_progress", "En cours"),
                    ("waiting_user", "Attente usager"),
                    ("resolved", "Résolu"),
                    ("closed", "Fermé")
                ], id: \.0) { status, label in
                    Button {
                        Task {
                            try? await vm.updateStatus(status)
                            onUpdated()
                        }
                    } label: {
                        Text(label)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                ticket.status == status ? ticket.statusColor : Color(.tertiarySystemFill),
                                in: Capsule()
                            )
                            .foregroundStyle(ticket.status == status ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private func editMessageRow(_ msg: TicketMessage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Message", text: $editedText, axis: .vertical)
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("Annuler") { editingMessageId = nil }
                Spacer()
                Button("Enregistrer") {
                    Task {
                        try? await vm.editMessage(messageId: msg.id, newText: editedText)
                        editingMessageId = nil
                        onUpdated()
                    }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(10)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private var replyBar: some View {
        VStack(spacing: 8) {
            if !selectedImages.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(selectedImages.indices, id: \.self) { i in
                            Image(uiImage: selectedImages[i])
                                .resizable()
                                .scaledToFill()
                                .frame(width: 56, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }
            if let sendError {
                Text(sendError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 12)
            }
            HStack(spacing: 8) {
                Toggle(isOn: $isInternalNote) {
                    Image(systemName: "note.text")
                }
                .toggleStyle(.button)
                .tint(.orange)
                PhotosPicker(selection: $selectedItems, maxSelectionCount: 3, matching: .images) {
                    Image(systemName: "paperclip")
                }
                TextField(isInternalNote ? "Note interne…" : "Répondre…", text: $messageText, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                Button {
                    Task { await send() }
                } label: {
                    Image(systemName: "paperplane.fill")
                        .foregroundStyle(canSend ? .pink : .secondary)
                }
                .disabled(!canSend)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color(.systemBackground))
        }
        .onChange(of: selectedItems) { items in
            Task {
                var loaded: [UIImage] = []
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        loaded.append(image)
                    }
                }
                selectedImages = loaded
            }
        }
    }

    private var canSend: Bool {
        let hasText = !messageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return (hasText || !selectedImages.isEmpty) && !vm.isSending
    }

    private func send() async {
        let text = messageText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend else { return }
        sendError = nil
        let images = selectedImages
        messageText = ""
        selectedImages = []
        selectedItems = []
        do {
            try await vm.sendMessage(
                text.isEmpty ? " " : text,
                isInternalNote: isInternalNote,
                images: images
            )
            isInternalNote = false
            onUpdated()
        } catch {
            sendError = error.localizedDescription
        }
    }
}

// MARK: - Message admin

private struct AdminTicketMessageRow: View {
    let message: TicketMessage
    let canEdit: Bool
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: message.isAdmin ? .trailing : .leading, spacing: 4) {
            HStack {
                if message.isAdmin { Spacer(minLength: 40) }
                VStack(alignment: message.isAdmin ? .trailing : .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if message.isInternalNote {
                            Label("Note interne", systemImage: "lock.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.orange)
                        }
                        if let name = message.username {
                            Text(name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(message.isAdmin ? .indigo : .secondary)
                        }
                    }
                    Text(message.message.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.subheadline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            message.isInternalNote
                                ? Color.orange.opacity(0.12)
                                : (message.isAdmin ? Color.indigo.opacity(0.12) : Color(.secondarySystemGroupedBackground)),
                            in: RoundedRectangle(cornerRadius: 12)
                        )
                    if let attachments = message.attachments, !attachments.isEmpty {
                        ForEach(attachments, id: \.url) { att in
                            if let url = URL(string: att.url) {
                                AsyncImage(url: url) { phase in
                                    if case .success(let image) = phase {
                                        image.resizable().scaledToFit()
                                    } else {
                                        ProgressView()
                                    }
                                }
                                .frame(maxWidth: 220, maxHeight: 160)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                    if let date = message.createdAt {
                        Text(date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                if !message.isAdmin { Spacer(minLength: 40) }
            }
            if canEdit {
                HStack(spacing: 12) {
                    Spacer()
                    Button("Modifier", action: onEdit)
                    Button("Supprimer", role: .destructive, action: onDelete)
                }
                .font(.caption)
            }
        }
    }
}

// MARK: - Helpers UI

private func adminEmptyState(
    icon: String,
    title: String,
    subtitle: String,
    actionLabel: String?,
    action: @escaping () -> Void
) -> some View {
    VStack(spacing: 16) {
        Image(systemName: icon)
            .font(.system(size: 44))
            .foregroundStyle(.secondary)
        VStack(spacing: 6) {
            Text(title).font(.headline)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        if let actionLabel {
            Button(actionLabel, action: action)
                .buttonStyle(.borderedProminent)
        }
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 32)
}

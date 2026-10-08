import SwiftUI
import PhotosUI

// MARK: - ViewModel

@MainActor
final class TicketDetailViewModel: ObservableObject {
    @Published var ticket: SupportTicketDetail? = nil
    @Published var messages: [TicketMessage] = []
    @Published var networkName: String? = nil
    @Published var route: BusRoute? = nil
    @Published var isLoading = false
    @Published var isSending = false
    @Published var error: String? = nil

    let ticketId: Int

    init(ticketId: Int) {
        self.ticketId = ticketId
    }

    func load() async {
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            let details = try await SupabaseService.shared.getTicketDetails(ticketId: ticketId)
            ticket = details.ticket
            messages = Self.fillMissingAvatars(in: details.messages.filter { !$0.isInternalNote })
            try? await SupabaseService.shared.markTicketAsRead(ticketId: ticketId)
            await loadNetworkAndRoute(for: details.ticket)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Pour les messages d'un même userId dont certains ont avatarUrl nil (messages anciens),
    /// on propage l'URL trouvée dans d'autres messages du même utilisateur.
    private static func fillMissingAvatars(in messages: [TicketMessage]) -> [TicketMessage] {
        var avatarMap: [String: String] = [:]
        for msg in messages {
            if let userId = msg.userId, let url = msg.avatarUrl, !url.isEmpty {
                avatarMap[userId] = url
            }
        }
        return messages.map { msg in
            guard let userId = msg.userId,
                  (msg.avatarUrl == nil || msg.avatarUrl!.isEmpty),
                  let fallback = avatarMap[userId] else { return msg }
            return TicketMessage(
                id: msg.id, ticketId: msg.ticketId, userId: msg.userId,
                message: msg.message, isAdmin: msg.isAdmin,
                isInternalNote: msg.isInternalNote, createdAt: msg.createdAt,
                username: msg.username, avatarUrl: fallback,
                attachments: msg.attachments
            )
        }
    }

    private func loadNetworkAndRoute(for ticket: SupportTicketDetail) async {
        guard let networkId = ticket.networkId else { return }

        async let networkFetch: [BusNetwork] = (try? await SupabaseService.shared.fetch(
            from: "networks",
            query: ["network_id": "eq.\(networkId)"],
            select: "network_id,network_name,network_description,region",
            limit: 1
        )) ?? []

        if let routeId = ticket.routeId {
            async let routeFetch: [BusRoute] = (try? await SupabaseService.shared.fetch(
                from: "routes",
                query: ["network_id": "eq.\(networkId)", "route_id": "eq.\(routeId)"],
                select: "route_id,network_id,route_short_name,route_long_name,route_desc,route_type,route_color,route_text_color,etat,display_order,route_sort_order",
                limit: 1
            )) ?? []
            let (nets, routes) = await (networkFetch, routeFetch)
            networkName = nets.first?.networkName
            route = routes.first
        } else {
            let nets = await networkFetch
            networkName = nets.first?.networkName
        }
    }

    func sendMessage(_ text: String, images: [UIImage]) async throws {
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
            attachmentURLs: urls
        )
        await load()
    }
}

// MARK: - Main view

struct TicketDetailView: View {
    let ticketId: Int
    let ticketNumber: String

    @StateObject private var vm: TicketDetailViewModel
    @State private var messageText = ""
    @State private var sendError: String? = nil
    @State private var selectedItems: [PhotosPickerItem] = []
    @State private var selectedImages: [UIImage] = []
    @State private var isUploading = false
    @State private var fullscreenURL: URL? = nil
    @FocusState private var isTextFieldFocused: Bool

    init(ticketId: Int, ticketNumber: String) {
        self.ticketId = ticketId
        self.ticketNumber = ticketNumber
        _vm = StateObject(wrappedValue: TicketDetailViewModel(ticketId: ticketId))
    }

    private var currentUserId: String? {
        AuthStore.shared.currentUser?.id
    }

    private var isClosed: Bool {
        vm.ticket?.status == "closed" || vm.ticket?.status == "resolved"
    }

    var body: some View {
        VStack(spacing: 0) {
            if vm.isLoading && vm.ticket == nil {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = vm.error {
                VStack(spacing: 20) {
                    Spacer()
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 48))
                        .foregroundStyle(.secondary)
                    VStack(spacing: 6) {
                        Text("Erreur").font(.title3.bold())
                        Text(error)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                    Button("Réessayer") { Task { await vm.load() } }
                        .buttonStyle(.bordered)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    if let ticket = vm.ticket {
                        ticketHeader(ticket)
                        Divider()
                    }

                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 16) {
                                ForEach(vm.messages) { msg in
                                    MessageBubble(
                                        message: msg,
                                        isCurrentUser: !msg.isAdmin
                                    )
                                    .id(msg.id)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 16)
                        }
                        .background(Color(.systemGroupedBackground))
                        .onChange(of: vm.messages.count) { _ in
                            if let last = vm.messages.last {
                                withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                            }
                        }
                        .onAppear {
                            if let last = vm.messages.last {
                                proxy.scrollTo(last.id, anchor: .bottom)
                            }
                        }
                    }

                    if !isClosed {
                        replyBar
                    } else {
                        closedBanner
                    }
                }
            }
        }
        .navigationTitle(ticketNumber)
        .navigationBarTitleDisplayMode(.inline)
        .task { await vm.load() }
        .refreshable { await vm.load() }
        .sheet(item: Binding(
            get: { fullscreenURL.map { IdentifiableURL(url: $0) } },
            set: { fullscreenURL = $0?.url }
        )) { item in
            FullscreenImageView(url: item.url)
        }
    }

    // MARK: - Header

    private func ticketHeader(_ ticket: SupportTicketDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(ticket.subject)
                .font(.headline)
                .foregroundStyle(.primary)

            HStack(spacing: 8) {
                statusBadge(ticket)
                priorityBadge(ticket)
                Spacer()
                if let date = ticket.createdAt {
                    Text(date, style: .date)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }

            HStack(spacing: 6) {
                Label(ticket.categoryDisplay, systemImage: ticket.category == "retard_avance" ? "clock.badge.exclamationmark" : ticket.category == "technique" ? "wrench.and.screwdriver" : ticket.category == "partenariat" ? "briefcase" : "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            // Réseau et ligne associés
            if vm.networkName != nil || vm.route != nil {
                Divider()
                HStack(spacing: 10) {
                    if let name = vm.networkName {
                        Label(name, systemImage: "network")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let route = vm.route {
                        HStack(spacing: 5) {
                            Text(route.displayName)
                                .font(.caption2.bold())
                                .foregroundStyle(route.badgeTextColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(route.badgeColor, in: RoundedRectangle(cornerRadius: 5))
                            if let long = route.routeLongName, !long.isEmpty {
                                Text(long)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(.systemGroupedBackground))
    }

    private func statusBadge(_ ticket: SupportTicketDetail) -> some View {
        Text(ticket.statusDisplay)
            .font(.caption2.bold())
            .foregroundStyle(ticket.statusColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(ticket.statusColor.opacity(0.12), in: Capsule())
            .overlay(Capsule().strokeBorder(ticket.statusColor.opacity(0.3), lineWidth: 0.5))
    }

    private func priorityBadge(_ ticket: SupportTicketDetail) -> some View {
        Text(ticket.priorityDisplay)
            .font(.caption2)
            .foregroundStyle(ticket.priorityColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(ticket.priorityColor.opacity(0.1), in: Capsule())
    }

    // MARK: - Reply bar

    private var replyBar: some View {
        VStack(spacing: 0) {
            Divider()

            if let err = sendError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
            }

            // Préview des images sélectionnées
            if !selectedImages.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(selectedImages.indices, id: \.self) { i in
                            ZStack(alignment: .topTrailing) {
                                Image(uiImage: selectedImages[i])
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 72, height: 72)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(.separator), lineWidth: 0.5))
                                Button {
                                    selectedImages.remove(at: i)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 18))
                                        .foregroundStyle(.white)
                                        .background(Color.black.opacity(0.5), in: Circle())
                                }
                                .offset(x: 6, y: -6)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
            }

            HStack(alignment: .bottom, spacing: 8) {
                // Bouton image
                PhotosPicker(
                    selection: $selectedItems,
                    maxSelectionCount: 5,
                    matching: .images
                ) {
                    Image(systemName: "photo")
                        .font(.system(size: 22))
                        .foregroundStyle(selectedImages.isEmpty ? Color(.systemGray2) : .blue)
                        .frame(width: 36, height: 36)
                }
                .onChange(of: selectedItems) { items in
                    Task { await loadImages(from: items) }
                }

                // Champ texte
                TextField("Votre message…", text: $messageText, axis: .vertical)
                    .lineLimit(1...5)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
                    .focused($isTextFieldFocused)

                // Bouton envoyer
                Button {
                    Task { await send() }
                } label: {
                    if vm.isSending || isUploading {
                        ProgressView()
                            .frame(width: 32, height: 32)
                    } else {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(canSend ? .blue : Color(.systemGray4))
                    }
                }
                .disabled(!canSend)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color(.systemBackground))
        }
    }

    private func loadImages(from items: [PhotosPickerItem]) async {
        var loaded: [UIImage] = []
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self),
               let image = UIImage(data: data) {
                loaded.append(image)
            }
        }
        selectedImages = loaded
    }

    private var closedBanner: some View {
        HStack {
            Image(systemName: "lock.fill")
                .foregroundStyle(.secondary)
            Text("Ce ticket est clôturé et ne peut plus recevoir de réponses.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private var canSend: Bool {
        let hasText = !messageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasImages = !selectedImages.isEmpty
        return (hasText || hasImages) && !vm.isSending && !isUploading
    }

    private func send() async {
        let text = messageText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend else { return }
        sendError = nil
        let imagesToSend = selectedImages
        messageText = ""
        selectedImages = []
        selectedItems = []
        isTextFieldFocused = false
        isUploading = !imagesToSend.isEmpty
        do {
            try await vm.sendMessage(text.isEmpty ? " " : text, images: imagesToSend)
        } catch {
            sendError = error.localizedDescription
        }
        isUploading = false
    }
}

// MARK: - Relative time view

private struct TimeAgoText: View {
    let date: Date
    @State private var text: String = ""
    @State private var timer: Timer? = nil

    private static let formatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.unitsStyle = .full
        return f
    }()

    private func refreshText() {
        text = Self.formatter.localizedString(for: date, relativeTo: Date())
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let age = abs(date.timeIntervalSinceNow)
        let interval: TimeInterval = age < 60 ? 5 : age < 3600 ? 30 : 60
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
            refreshText()
        }
    }

    var body: some View {
        Text(text)
            .onAppear {
                refreshText()
                scheduleTimer()
            }
            .onDisappear { timer?.invalidate() }
    }
}

// MARK: - Message bubble

private struct MessageBubble: View {
    let message: TicketMessage
    let isCurrentUser: Bool

    private static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.unitsStyle = .full
        return f
    }()

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            if isCurrentUser { Spacer(minLength: 60) }

            if !isCurrentUser {
                avatarView.padding(.bottom, 18)
            }

            VStack(alignment: isCurrentUser ? .trailing : .leading, spacing: 4) {
                if let name = message.username {
                    Text(isCurrentUser ? "Vous" : name)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isCurrentUser ? Color.blue.opacity(0.8) : (message.isAdmin ? Color.indigo : Color.secondary))
                        .padding(isCurrentUser ? .trailing : .leading, 6)
                }

                VStack(alignment: isCurrentUser ? .trailing : .leading, spacing: 4) {
                    // Images
                    if let attachments = message.attachments, !attachments.isEmpty {
                        attachmentsGrid(attachments.map { $0.url })
                    }

                    // Texte (masqué si vide ou juste un espace)
                    let trimmed = message.message.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        Text(trimmed)
                            .font(.subheadline)
                            .foregroundStyle(isCurrentUser ? Color.white : Color.primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background {
                                if isCurrentUser {
                                    RoundedCornerBubble(isCurrentUser: true)
                                        .fill(LinearGradient(
                                            colors: [Color(red: 0.20, green: 0.47, blue: 1.0),
                                                     Color(red: 0.35, green: 0.25, blue: 0.95)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ))
                                } else {
                                    RoundedCornerBubble(isCurrentUser: false)
                                        .fill(Color(.secondarySystemGroupedBackground))
                                        .shadow(color: .black.opacity(0.06), radius: 4, x: 0, y: 2)
                                }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let date = message.createdAt {
                    TimeAgoText(date: date)
                        .font(.caption2)
                        .foregroundStyle(Color(.tertiaryLabel))
                        .padding(isCurrentUser ? .trailing : .leading, 6)
                }
            }

            if !isCurrentUser { Spacer(minLength: 60) }

            if isCurrentUser {
                avatarView.padding(.bottom, 18)
            }
        }
    }

    @ViewBuilder
    private var avatarView: some View {
        if let urlStr = AdminSupportTicketHelpers.resolveAvatarURL(message.avatarUrl), let url = URL(string: urlStr) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                        .frame(width: 34, height: 34)
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(Color(.separator).opacity(0.3), lineWidth: 0.5))
                default:
                    initialsCircle
                }
            }
            .frame(width: 34, height: 34)
        } else {
            initialsCircle
        }
    }

    private var initialsCircle: some View {
        ZStack {
            Circle()
                .fill(message.isAdmin
                    ? LinearGradient(colors: [Color(red: 0.20, green: 0.47, blue: 1.0),
                                              Color(red: 0.35, green: 0.25, blue: 0.95)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing)
                    : LinearGradient(colors: [Color(.systemGray3), Color(.systemGray4)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: 34, height: 34)
            Text(initial)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
        }
    }

    @ViewBuilder
    private func attachmentsGrid(_ urls: [String]) -> some View {
        let columns = min(urls.count, 2)
        let size: CGFloat = columns == 1 ? 200 : 120
        LazyVGrid(
            columns: Array(repeating: GridItem(.fixed(size), spacing: 4), count: columns),
            spacing: 4
        ) {
            ForEach(urls, id: \.self) { urlStr in
                AttachmentThumbnail(urlStr: urlStr, size: size)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.08), radius: 4, x: 0, y: 2)
    }

    private var initial: String {
        String(message.username?.prefix(1) ?? (message.isAdmin ? "S" : "?")).uppercased()
    }
}

// MARK: - Custom bubble shape

private struct RoundedCornerBubble: Shape {
    let isCurrentUser: Bool
    private let r: CGFloat = 18
    private let tail: CGFloat = 4

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let tl = r
        let tr = r
        let bl: CGFloat = isCurrentUser ? r : tail
        let br: CGFloat = isCurrentUser ? tail : r

        path.move(to: CGPoint(x: rect.minX + tl, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
        path.addArc(center: CGPoint(x: rect.maxX - tr, y: rect.minY + tr),
                    radius: tr, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
        path.addArc(center: CGPoint(x: rect.maxX - br, y: rect.maxY - br),
                    radius: br, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        path.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
        path.addArc(center: CGPoint(x: rect.minX + bl, y: rect.maxY - bl),
                    radius: bl, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tl))
        path.addArc(center: CGPoint(x: rect.minX + tl, y: rect.minY + tl),
                    radius: tl, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        path.closeSubpath()
        return path
    }
}

// MARK: - Attachment thumbnail

private struct AttachmentThumbnail: View {
    let urlStr: String
    let size: CGFloat
    @State private var showFullscreen = false

    var body: some View {
        Button {
            showFullscreen = true
        } label: {
            AsyncImage(url: URL(string: urlStr)) { phase in
                switch phase {
                case .success(let img):
                    img.resizable().scaledToFill()
                        .frame(width: size, height: size)
                        .clipped()
                case .failure:
                    ZStack {
                        Color(.systemGray5)
                        Image(systemName: "photo")
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: size, height: size)
                default:
                    ZStack {
                        Color(.systemGray6)
                        ProgressView()
                    }
                    .frame(width: size, height: size)
                }
            }
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showFullscreen) {
            FullscreenImageView(url: URL(string: urlStr)!)
        }
    }
}

// MARK: - Fullscreen image viewer

private struct FullscreenImageView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let img):
                        img.resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .scaleEffect(scale)
                            .gesture(
                                MagnificationGesture()
                                    .onChanged { value in scale = lastScale * value }
                                    .onEnded { value in lastScale = scale }
                            )
                    case .failure:
                        Image(systemName: "photo.slash")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    default:
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .background(Color.black)
            .navigationTitle("Photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fermer") { dismiss() }
                        .foregroundStyle(.white)
                }
            }
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
    }
}

// MARK: - Identifiable URL helper

private struct IdentifiableURL: Identifiable {
    let id = UUID()
    let url: URL
}

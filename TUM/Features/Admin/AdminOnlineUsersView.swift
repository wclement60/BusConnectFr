import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - ViewModel

@MainActor
final class AdminOnlineUsersViewModel: ObservableObject {
    @Published var users: [OnlineUserRow] = []
    @Published var stats: PresenceStatsRow?
    @Published var history: [PresenceHistoryHour] = []
    @Published var networks: [BusNetwork] = []

    @Published var viewMode: OnlineUsersViewMode = .online
    @Published var historyDate = Date()
    @Published var userFilter: OnlineUsersUserFilter = .all
    @Published var networkFilter = "all"
    @Published var searchText = ""
    @Published var currentPage = 1
    @Published var itemsPerPage = 20
    @Published var autoRefresh = true
    @Published var selectedUser: OnlineUserRow?
    @Published var lastUpdate = Date()
    @Published var now = Date()

    @Published var isLoading = false
    @Published var isRefreshing = false
    @Published var errorMessage: String?

    private var refreshTask: Task<Void, Never>?
    private var clockTask: Task<Void, Never>?
    private var reloadTask: Task<Void, Never>?
    private var isVisible = false
    private var isSceneActive = true
    private var hasLoadedSnapshot = false

    var filteredUsers: [OnlineUserRow] {
        users.filter { user in
            if userFilter == .members && user.isAnonymous == true { return false }
            if userFilter == .anonymous && user.isAnonymous != true { return false }

            if networkFilter != "all" {
                if networkFilter == "none" {
                    if user.effectiveNetworkId != nil { return false }
                } else if user.effectiveNetworkId?.lowercased() != networkFilter.lowercased() {
                    return false
                }
            }

            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !query.isEmpty {
                let haystack = [
                    user.displayName,
                    user.email,
                    user.sessionId,
                    user.currentPage,
                    user.effectiveNetworkName,
                ]
                .compactMap { $0?.lowercased() }
                .joined(separator: " ")
                if !haystack.contains(query) { return false }
            }
            return true
        }
        .sorted { ($0.lastSeen ?? .distantPast) > ($1.lastSeen ?? .distantPast) }
    }

    var totalPages: Int {
        max(1, Int(ceil(Double(filteredUsers.count) / Double(itemsPerPage))))
    }

    var pagedUsers: [OnlineUserRow] {
        let start = (currentPage - 1) * itemsPerPage
        guard start < filteredUsers.count else { return [] }
        return Array(filteredUsers[start..<min(start + itemsPerPage, filteredUsers.count)])
    }

    func start(isSceneActive: Bool = true) {
        isVisible = true
        self.isSceneActive = isSceneActive
        guard isSceneActive else { return }
        clockTask?.cancel()
        clockTask = Task {
            while !Task.isCancelled {
                now = Date()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        scheduleRefreshLoop()
        if !hasLoadedSnapshot || Date().timeIntervalSince(lastUpdate) >= 60 {
            Task { await reload() }
        }
    }

    func stop() {
        isVisible = false
        suspendRefresh()
    }

    func handleScenePhase(_ phase: ScenePhase) {
        let active = phase == .active
        guard active != isSceneActive else { return }
        isSceneActive = active
        if active, isVisible {
            start()
        } else {
            suspendRefresh()
        }
    }

    private func suspendRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
        clockTask?.cancel()
        clockTask = nil
        reloadTask?.cancel()
    }

    func reload(includeSecondary: Bool = true) async {
        guard isVisible, isSceneActive else { return }
        reloadTask?.cancel()
        let task = Task {
            await performReload(includeSecondary: includeSecondary)
        }
        reloadTask = task
        await task.value
    }

    private func performReload(includeSecondary: Bool) async {
        if isRefreshing { return }
        isRefreshing = true
        if users.isEmpty { isLoading = true }
        defer {
            isLoading = false
            isRefreshing = false
        }

        do {
            let loadedUsers: [OnlineUserRow]
            switch viewMode {
            case .online:
                loadedUsers = try await AdminOnlineUsersAPI.loadOnlineUsers(activeOnly: true)
            case .history:
                loadedUsers = try await AdminOnlineUsersAPI.loadSessions(for: historyDate)
            }
            try Task.checkCancellation()
            guard isVisible, isSceneActive else { return }
            users = loadedUsers

            if includeSecondary {
                if networks.isEmpty {
                    networks = (try? await AdminTripsAPI.loadNetworks()) ?? networks
                }
                try Task.checkCancellation()
                if let loadedStats = await AdminOnlineUsersAPI.loadStats() {
                    stats = loadedStats
                }
                try Task.checkCancellation()
                if history.isEmpty {
                    history = await AdminOnlineUsersAPI.loadHistory24h()
                }
            } else if stats == nil {
                stats = await AdminOnlineUsersAPI.loadStats()
            }

            if currentPage > totalPages {
                currentPage = max(1, totalPages)
            }
            lastUpdate = Date()
            hasLoadedSnapshot = true
            errorMessage = nil
        } catch is CancellationError {
            // L'écran est masqué ou l'app passe en arrière-plan.
        } catch {
            if !Task.isCancelled { errorMessage = friendlyError(error) }
        }
    }

    private func friendlyError(_ error: Error) -> String {
        let message = error.localizedDescription
        if message.contains("57014") || message.localizedCaseInsensitiveContains("timeout") {
            return "La requête a expiré — réessayez dans quelques secondes."
        }
        if message.contains("PGRST202") || message.contains("404") || message.localizedCaseInsensitiveContains("does not exist") {
            return "Migration Supabase requise : appliquez la nouvelle migration native_app_presence.sql."
        }
        return message
    }

    func onViewModeChanged() async {
        currentPage = 1
        await reload()
    }

    private func scheduleRefreshLoop() {
        refreshTask?.cancel()
        guard isVisible, isSceneActive else { return }
        refreshTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard autoRefresh, !Task.isCancelled, isVisible, isSceneActive else { continue }
                // Les anciennes journées sont figées : seule la consultation du jour se rafraîchit.
                guard viewMode == .online || Calendar.current.isDateInToday(historyDate) else { continue }
                await reload(includeSecondary: false)
            }
        }
    }

    func setAutoRefresh(_ enabled: Bool) {
        autoRefresh = enabled
        scheduleRefreshLoop()
    }
}

// MARK: - Vue

struct AdminOnlineUsersView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var vm = AdminOnlineUsersViewModel()

    var body: some View {
        Group {
            if vm.isLoading && vm.users.isEmpty {
                ProgressView("Chargement…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .navigationTitle("Apps iOS / Android")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await vm.reload() } } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
        }
        .onAppear { vm.start(isSceneActive: scenePhase == .active) }
        .onDisappear { vm.stop() }
        .onChange(of: scenePhase) { phase in vm.handleScenePhase(phase) }
        .refreshable { await vm.reload() }
        .sheet(item: $vm.selectedUser) { user in
            AdminOnlineUserDetailSheet(user: user, now: vm.now)
        }
        .alert("Erreur", isPresented: Binding(
            get: { vm.errorMessage != nil },
            set: { if !$0 { vm.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { vm.errorMessage = nil }
        } message: {
            Text(vm.errorMessage ?? "")
        }
    }

    private var content: some View {
        List {
            if let stats = vm.stats {
                Section("Statistiques") {
                    statsGrid(stats)
                }
            }

            if !vm.history.isEmpty {
                Section("Activité 24 h") {
                    ForEach(vm.history.suffix(8)) { hour in
                        HStack {
                            Text(hour.hourLabel ?? "—")
                                .font(.caption.monospacedDigit())
                            Spacer()
                            Text("\(hour.onlineCount ?? 0) en ligne")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section {
                Picker("Mode", selection: $vm.viewMode) {
                    ForEach(OnlineUsersViewMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: vm.viewMode) { _ in Task { await vm.onViewModeChanged() } }

                if vm.viewMode == .history {
                    DatePicker("Date", selection: $vm.historyDate, displayedComponents: .date)
                        .onChange(of: vm.historyDate) { _ in Task { await vm.reload() } }
                }

                Toggle("Actualisation auto (30 s)", isOn: Binding(
                    get: { vm.autoRefresh },
                    set: { vm.setAutoRefresh($0) }
                ))

                Text("Dernière MAJ : \(vm.lastUpdate.formatted(date: .omitted, time: .standard))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Filtres") {
                Picker("Type", selection: $vm.userFilter) {
                    ForEach(OnlineUsersUserFilter.allCases, id: \.self) { filter in
                        Text(filter.title).tag(filter)
                    }
                }
                .onChange(of: vm.userFilter) { _ in vm.currentPage = 1 }

                Picker("Réseau", selection: $vm.networkFilter) {
                    Text("Tous").tag("all")
                    Text("Sans réseau").tag("none")
                    ForEach(vm.networks) { network in
                        Text(network.networkName).tag(network.networkId)
                    }
                }
                .onChange(of: vm.networkFilter) { _ in vm.currentPage = 1 }

                TextField("Rechercher…", text: $vm.searchText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: vm.searchText) { _ in vm.currentPage = 1 }
            }

            Section("Sessions (\(vm.filteredUsers.count))") {
                if vm.pagedUsers.isEmpty {
                    Text(vm.viewMode == .online ? "Aucun utilisateur actif." : "Aucune session pour cette date.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Par page", selection: $vm.itemsPerPage) {
                        Text("10").tag(10)
                        Text("20").tag(20)
                        Text("50").tag(50)
                    }
                    .onChange(of: vm.itemsPerPage) { _ in vm.currentPage = 1 }

                    ForEach(vm.pagedUsers) { user in
                        Button {
                            vm.selectedUser = user
                        } label: {
                            userRow(user)
                        }
                        .buttonStyle(.plain)
                    }

                    if vm.totalPages > 1 {
                        HStack {
                            Button("Précédent") { vm.currentPage = max(1, vm.currentPage - 1) }
                                .disabled(vm.currentPage <= 1)
                            Spacer()
                            Text("\(vm.currentPage)/\(vm.totalPages)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Suivant") { vm.currentPage = min(vm.totalPages, vm.currentPage + 1) }
                                .disabled(vm.currentPage >= vm.totalPages)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func statsGrid(_ stats: PresenceStatsRow) -> some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            statTile("En ligne", value: stats.totalOnline ?? 0, color: .green)
            statTile("Actifs", value: stats.totalActive ?? 0, color: .blue)
            statTile("iOS", value: stats.iosCount ?? 0, color: .indigo)
            statTile("Android", value: stats.androidCount ?? 0, color: .green)
        }
        .padding(.vertical, 4)
    }

    private func statTile(_ title: String, value: Int, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("\(value)")
                .font(.title2.bold())
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(color.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func userRow(_ user: OnlineUserRow) -> some View {
        HStack(alignment: .top, spacing: 12) {
            avatar(for: user)
                .id(user.presenceId)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(user.displayName)
                        .font(.subheadline.weight(.semibold))
                    if user.isAnonymous == true {
                        Text("Anonyme")
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.purple.opacity(0.15))
                            .clipShape(Capsule())
                    }
                    Spacer()
                    statusDot(user)
                }

                if user.isAnonymous == true, let session = user.sessionId {
                    Text("Session \(session.prefix(12))…")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                } else if let email = user.email {
                    Text(email)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 12) {
                    Label(
                        OnlineUsersFormatting.platformLabel(
                            clientPlatform: user.clientPlatform,
                            deviceType: user.deviceType
                        ),
                        systemImage: OnlineUsersFormatting.platformSymbol(
                            clientPlatform: user.clientPlatform,
                            deviceType: user.deviceType
                        )
                    )
                    .font(.caption2)

                    if let network = user.effectiveNetworkName {
                        Label(network, systemImage: "bus")
                            .font(.caption2)
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(.secondary)

                Text(OnlineUsersFormatting.pageLabel(user.currentPage))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                HStack {
                    Text(OnlineUsersFormatting.relativeTime(since: user.lastSeen, now: vm.now))
                        .font(.caption2)
                    Spacer()
                    Text("Session \(OnlineUsersFormatting.formatDuration(user.sessionDuration))")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.indigo)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func avatar(for user: OnlineUserRow) -> some View {
        AdminOnlineUserAvatarView(
            cacheKey: user.presenceId,
            avatarUrl: user.avatarUrl,
            displayName: user.displayName,
            size: 44
        )
    }

    private func initialsAvatar(_ user: OnlineUserRow) -> some View {
        Circle()
            .fill(LinearGradient(colors: [.indigo, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: 44, height: 44)
            .overlay {
                Text(String(user.displayName.prefix(1)).uppercased())
                    .font(.headline)
                    .foregroundStyle(.white)
            }
    }

    @ViewBuilder
    private func statusDot(_ user: OnlineUserRow) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(statusColor(user))
                .frame(width: 8, height: 8)
            Text(OnlineUsersFormatting.statusLabel(status: user.status, isActive: user.isActive))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func statusColor(_ user: OnlineUserRow) -> Color {
        if user.status == "offline" { return .gray }
        if user.isActive == true { return .green }
        if user.status != "offline" { return .orange }
        return .gray
    }
}

// MARK: - Avatar admin (cache + rechargement fiable)

private struct AdminOnlineUserAvatarView: View {
    let cacheKey: String
    let avatarUrl: String?
    let displayName: String
    let size: CGFloat

    @State private var image: UIImage?

    private var loadKey: String {
        "\(cacheKey)|\(avatarUrl ?? "")"
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                initialsAvatar
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: loadKey) {
            await loadAvatar()
        }
    }

    private var initialsAvatar: some View {
        Circle()
            .fill(LinearGradient(colors: [.indigo, .purple], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                Text(String(displayName.prefix(1)).uppercased())
                    .font(.headline)
                    .foregroundStyle(.white)
            }
    }

    private func loadAvatar() async {
        image = nil
        guard let urlString = AdminSupportTicketHelpers.resolveAvatarURL(avatarUrl),
              let url = URL(string: urlString) else { return }

        var request = URLRequest(url: url)
        request.cachePolicy = .returnCacheDataElseLoad

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let uiImage = UIImage(data: data) else { return }
            image = uiImage
        } catch {
            image = nil
        }
    }
}

// MARK: - Détail

private struct AdminOnlineUserDetailSheet: View {
    let user: OnlineUserRow
    let now: Date
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Utilisateur") {
                    LabeledContent("Nom", value: user.displayName)
                    if user.isAnonymous == true, let session = user.sessionId {
                        LabeledContent("Session", value: session)
                    } else if let email = user.email {
                        LabeledContent("Email", value: email)
                    }
                    LabeledContent("Statut", value: OnlineUsersFormatting.statusLabel(status: user.status, isActive: user.isActive))
                }

                Section("Session") {
                    if let connected = user.connectedAt {
                        LabeledContent("Connexion", value: connected.formatted(date: .abbreviated, time: .standard))
                    }
                    if let disconnected = user.disconnectedAt {
                        LabeledContent("Déconnexion", value: disconnected.formatted(date: .abbreviated, time: .standard))
                    }
                    LabeledContent("Dernière activité", value: OnlineUsersFormatting.relativeTime(since: user.lastSeen, now: now))
                    LabeledContent("Durée", value: OnlineUsersFormatting.formatDuration(user.sessionDuration))
                }

                Section("Contexte") {
                    LabeledContent("Page", value: OnlineUsersFormatting.pageLabel(user.currentPage))
                    LabeledContent(
                        "Appareil",
                        value: OnlineUsersFormatting.platformLabel(
                            clientPlatform: user.clientPlatform,
                            deviceType: user.deviceType
                        )
                    )
                    LabeledContent("Réseau", value: user.effectiveNetworkName ?? "—")
                }
            }
            .navigationTitle("Détail session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
            }
        }
    }
}

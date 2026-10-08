import SwiftUI

private enum ProfileNav: Hashable { case support, connectPlusSupporters, auth, blogs }

struct ProfileView: View {
    private static let accentCyan = Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255)
    private static let accentPink = Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255)

    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var favorites = FavoritesStore.shared
    @ObservedObject private var notificationPrefs = NotificationPreferencesStore.shared
    @ObservedObject private var router = NotificationRouter.shared
    @State private var showSignOutConfirm = false
    @State private var showDeleteAccountSheet = false
    @State private var deleteConfirmText = ""
    @State private var isDeletingAccount = false
    @State private var deleteAccountError: String?
    @State private var pendingTicketCount: Int = 0
    @State private var profilePath: [ProfileNav] = []

    var body: some View {
        NavigationStack(path: $profilePath) {
            ScrollView {
                VStack(spacing: 28) {
                    profileHeader
                        .padding(.top, 8)

                    if auth.isAuthenticated {
                        ConnectPlusMembershipCard(style: .profileSection)
                    }

                    profileMenuSection(title: "Favoris") {
                        favoritesRow
                    }

                    if auth.isAuthenticated {
                        profileMenuSection(title: "Notifications") {
                            notificationPreferencesSection
                        }
                    }

                    if auth.isAuthenticated {
                        profileMenuSection(title: "Aide") {
                            supportRow
                        }
                    }

                    profileMenuSection(title: "Application") {
                        if Config.busStoragePilotEnabled {
                            BusSchedulePilotStatusView()
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                            profileMenuDivider
                            NavigationLink {
                                StorageNetworkTestView()
                            } label: {
                                ProfileMenuRow(
                                    icon: "externaldrive.fill.badge.checkmark",
                                    iconTint: Self.accentCyan,
                                    title: "Test réseaux Storage",
                                    subtitle: "Lignes et horaires beta (bucket)",
                                    showsChevron: false
                                )
                            }
                            .buttonStyle(.plain)
                            profileMenuDivider
                        }
                        blogsRow
                        profileMenuDivider
                        connectPlusSupportersRow
                        profileMenuDivider
                        guideRow
                        profileMenuDivider
                        versionRow
                    }

                    if auth.isAuthenticated {
                        accountActions
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 36)
            }
            .background(Color(.systemGroupedBackground))
            .confirmAlert(
                isPresented: $showSignOutConfirm,
                title: "Se déconnecter ?",
                message: "Vous serez redirigé vers l'écran d'accueil. Vos favoris et préférences resteront sauvegardés.",
                icon: "rectangle.portrait.and.arrow.right",
                iconColor: .red,
                confirmLabel: "Se déconnecter",
                confirmIsDestructive: true,
                onConfirm: { auth.signOut() }
            )
            .sheet(isPresented: $showDeleteAccountSheet) {
                deleteAccountSheet
            }
            .alert("Erreur", isPresented: Binding(
                get: { deleteAccountError != nil },
                set: { if !$0 { deleteAccountError = nil } }
            )) {
                Button("OK", role: .cancel) { deleteAccountError = nil }
            } message: {
                Text(deleteAccountError ?? "")
            }
            .navigationTitle("Mon profil")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: ProfileNav.self) { dest in
                switch dest {
                case .support:
                    SupportTicketsView()
                case .connectPlusSupporters:
                    ConnectPlusSupportersView()
                case .auth:
                    AuthView()
                case .blogs:
                    BlogsListView()
                }
            }
            .task(id: auth.isAuthenticated) {
                guard auth.isAuthenticated else { pendingTicketCount = 0; return }
                let tickets = (try? await SupabaseService.shared.getUserTickets()) ?? []
                pendingTicketCount = tickets.filter { $0.status == "waiting_user" || $0.status == "open" || $0.status == "in_progress" }.count
            }
            .onAppear {
                navigateToTicketIfNeeded()
                if let userId = auth.currentUser?.id {
                    Task {
                        await auth.reloadProfileIfNeeded()
                        await NotificationPreferencesStore.shared.syncFromServer(userId: userId)
                    }
                }
            }
            .onChange(of: router.selectedTab) { tab in
                guard tab == 3 else { return }
                navigateToTicketIfNeeded()
            }
            .onChange(of: router.pendingTicket?.ticketId) { _ in
                navigateToTicketIfNeeded()
            }
            .onReceive(NotificationCenter.default.publisher(for: .networkDidBecomeAvailable)) { _ in
                Task {
                    guard auth.isAuthenticated else { pendingTicketCount = 0; return }
                    let tickets = (try? await SupabaseService.shared.getUserTickets()) ?? []
                    pendingTicketCount = tickets.filter {
                        $0.status == "waiting_user" || $0.status == "open" || $0.status == "in_progress"
                    }.count
                }
            }
            .trackNativeScreen(NativeAppScreen.profile.path)
        }
    }

    // MARK: - Deep link ticket

    private func navigateToTicketIfNeeded() {
        guard router.pendingTicket != nil else { return }
        guard profilePath.last != .support else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard router.pendingTicket != nil else { return }
            profilePath = [.support]
        }
    }

    private func profileEmailMatchesRemembered(_ current: String?, _ remembered: String) -> Bool {
        guard let current else { return false }
        return current.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            == remembered.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    // MARK: - Header

    @ViewBuilder
    private var profileHeader: some View {
        if auth.isAuthenticated {
            authenticatedHeader
        } else {
            guestHeader
        }
    }

    private var authenticatedHeader: some View {
        VStack(spacing: 14) {
            EditableProfileAvatar(size: 88, onConnectPlusBadgeTap: { profilePath.append(.connectPlusSupporters) })

            VStack(spacing: 4) {
                if let profile = auth.profile {
                    Text(profile.displayName)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(profile.email)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else if let remembered = RememberedAccountStore.account,
                          profileEmailMatchesRemembered(auth.currentUser?.email, remembered.email) {
                    Text(remembered.displayName)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(remembered.email)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text(auth.currentUser?.email ?? "")
                        .font(.title3.weight(.semibold))
                    ProgressView()
                        .scaleEffect(0.8)
                        .padding(.top, 4)
                }
            }
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    private var guestHeader: some View {
        Button { profilePath.append(.auth) } label: {
            HStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(Color(.tertiarySystemGroupedBackground))
                        .frame(width: 56, height: 56)
                    Image(systemName: "person.crop.circle")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Se connecter")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text("Synchronisez vos favoris sur tous vos appareils")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Menu

    private func profileMenuSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                content()
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private var profileMenuDivider: some View {
        Divider()
            .padding(.leading, 52)
    }

    private var notificationPreferencesSection: some View {
        Group {
            ProfileNotificationToggleRow(
                icon: "xmark.circle.fill",
                iconTint: .red,
                title: "Bus supprimé",
                subtitle: "Quand un départ est annulé sur une ligne que vous suivez",
                isOn: Binding(
                    get: { notificationPrefs.tripCancelled },
                    set: { notificationPrefs.setTripCancelled($0) }
                )
            )
            profileMenuDivider
            ProfileNotificationToggleRow(
                icon: "clock.badge.exclamationmark",
                iconTint: .orange,
                title: "Bus en retard",
                subtitle: "Quand un départ accuse un retard important",
                isOn: Binding(
                    get: { notificationPrefs.tripDelay },
                    set: { notificationPrefs.setTripDelay($0) }
                )
            )
            profileMenuDivider
            BusApproachingNotificationRow()
            profileMenuDivider
            ProfileNotificationToggleRow(
                icon: "exclamationmark.triangle.fill",
                iconTint: .yellow,
                title: "Alertes trafic",
                subtitle: "Réseaux favoris + info trafic sur vos lignes favorites",
                isOn: Binding(
                    get: { notificationPrefs.networkAlerts },
                    set: { notificationPrefs.setNetworkAlerts($0) }
                )
            )
        }
    }

    private var favoritesRow: some View {
        NavigationLink {
            FavoritesManagementView()
        } label: {
            ProfileMenuRow(
                icon: "star.fill",
                iconTint: .yellow,
                title: "Mes favoris",
                subtitle: favoritesSubtitle,
                showsChevron: false
            )
        }
        .buttonStyle(.plain)
    }

    private var favoritesSubtitle: String {
        if auth.isAuthenticated {
            "Réseaux, lignes et \(favorites.stops.count) arrêt\(favorites.stops.count != 1 ? "s" : "")"
        } else {
            "\(favorites.stops.count) arrêt\(favorites.stops.count != 1 ? "s" : "") sauvegardé\(favorites.stops.count != 1 ? "s" : "") localement"
        }
    }

    private var supportRow: some View {
        NavigationLink(value: ProfileNav.support) {
            ProfileMenuRow(
                icon: "bubble.left.and.bubble.right",
                iconTint: Self.accentCyan,
                title: "Tickets support",
                subtitle: pendingTicketCount > 0
                    ? "\(pendingTicketCount) ticket\(pendingTicketCount > 1 ? "s" : "") en cours"
                    : "Contacter notre équipe",
                subtitleTint: pendingTicketCount > 0 ? .orange : .secondary,
                badge: pendingTicketCount > 0 ? "\(pendingTicketCount)" : nil,
                showsChevron: false
            )
        }
        .buttonStyle(.plain)
    }

    private var blogsRow: some View {
        NavigationLink(value: ProfileNav.blogs) {
            ProfileMenuRow(
                icon: "newspaper.fill",
                iconTint: Self.accentPink,
                title: "Blogs",
                subtitle: "Actualités, guides et coulisses",
                showsChevron: false
            )
        }
        .buttonStyle(.plain)
    }

    private var connectPlusSupportersRow: some View {
        NavigationLink(value: ProfileNav.connectPlusSupporters) {
            ProfileMenuRow(
                icon: "heart.fill",
                iconTint: .red,
                title: "Ils soutiennent le projet",
                subtitle: "Membres CONNECT+ actifs",
                showsChevron: false
            )
        }
        .buttonStyle(.plain)
    }

    private var guideRow: some View {
        Button {
            router.selectedTab = 0
            NotificationCenter.default.post(name: .showHomeOnboarding, object: nil)
        } label: {
            ProfileMenuRow(
                icon: "sparkles",
                iconTint: Self.accentPink,
                title: "Guide de l'application",
                showsChevron: false
            )
        }
        .buttonStyle(.plain)
    }

    private var versionRow: some View {
        Button {
            router.selectedTab = 0
            NotificationCenter.default.post(name: .showWhatsNew, object: nil)
        } label: {
            HStack(spacing: 14) {
                ProfileMenuIcon(systemName: "info.circle", tint: .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Version")
                        .font(.body)
                        .foregroundStyle(.primary)
                    Text("Voir les nouveautés")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text("v. \(AppVersion.display)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Compte

    private var accountActions: some View {
        VStack(spacing: 16) {
            Button {
                showSignOutConfirm = true
            } label: {
                Text("Se déconnecter")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)

            Button {
                deleteConfirmText = ""
                showDeleteAccountSheet = true
            } label: {
                Text("Supprimer mon compte")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 4)
    }

    private var deleteAccountSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Label("Action irréversible", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.red)

                Text("Toutes vos données seront définitivement supprimées :")
                    .font(.subheadline)

                VStack(alignment: .leading, spacing: 6) {
                    Text("• Votre profil et vos informations personnelles")
                    Text("• Vos réseaux, lignes et arrêts favoris")
                    Text("• Vos préférences et notifications")
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                HStack(spacing: 0) {
                    Text("Pour confirmer, tapez ")
                    Text("SUPPRIMER")
                        .fontWeight(.bold)
                        .foregroundColor(.red)
                    Text(" ci-dessous :")
                }
                .font(.subheadline)

                TextField("SUPPRIMER", text: $deleteConfirmText)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))

                Spacer()
            }
            .padding()
            .navigationTitle("Supprimer le compte")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") {
                        showDeleteAccountSheet = false
                        deleteConfirmText = ""
                    }
                    .disabled(isDeletingAccount)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Supprimer définitivement", role: .destructive) {
                        Task { await confirmDeleteAccount() }
                    }
                    .disabled(deleteConfirmText != "SUPPRIMER" || isDeletingAccount)
                }
            }
            .overlay {
                if isDeletingAccount {
                    ProgressView("Suppression…")
                        .padding(24)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(isDeletingAccount)
    }

    private func confirmDeleteAccount() async {
        isDeletingAccount = true
        await auth.deleteAccount()
        isDeletingAccount = false
        if let err = auth.error {
            deleteAccountError = err
        } else {
            showDeleteAccountSheet = false
            deleteConfirmText = ""
        }
    }
}

// MARK: - Profile menu components

private struct ProfileMenuIcon: View {
    let systemName: String
    var tint: Color = .secondary

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(0.12))
                .frame(width: 32, height: 32)
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(tint)
        }
    }
}

private struct ProfileMenuRow: View {
    let icon: String
    var iconTint: Color = .secondary
    let title: String
    var subtitle: String? = nil
    var subtitleTint: Color = .secondary
    var badge: String? = nil
    var showsChevron: Bool = true

    var body: some View {
        HStack(spacing: 14) {
            ProfileMenuIcon(systemName: icon, tint: iconTint)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(subtitleTint)
                }
            }

            Spacer(minLength: 0)

            if let badge {
                Text(badge)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.orange, in: Capsule())
            }

            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }
}

private struct ProfileNotificationToggleRow: View {
    let icon: String
    var iconTint: Color = .secondary
    let title: String
    var subtitle: String? = nil
    var showsConnectPlusBadge: Bool = false
    var isEnabled: Bool = true
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 14) {
            ProfileMenuIcon(systemName: icon, tint: isEnabled ? iconTint : .secondary)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(isEnabled ? .primary : .secondary)
                    if showsConnectPlusBadge {
                        Text("CONNECT+")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    }
                }
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 0)

            Toggle("", isOn: $isOn)
                .labelsHidden()
                .disabled(!isEnabled)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .contentShape(Rectangle())
        .opacity(isEnabled ? 1 : 0.72)
    }
}

// MARK: - Favorites management

struct FavoritesManagementView: View {
    private static let accentCyan = Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255)

    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var favorites = FavoritesStore.shared
    @StateObject private var vm = FavoritesManagementViewModel()
    @State private var selectedTab: FavoritesTab = .networks
    @State private var pendingNetworkDeletionMessage: String?
    @State private var pendingNetworkDeletionOffsets: IndexSet?
    @State private var showAuth = false
    @State private var showRegister = false

    var body: some View {
        VStack(spacing: 0) {
            tabSelector
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 16)

            favoritesMainContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(.systemGroupedBackground))
        .task(id: auth.currentUser?.id) { await vm.load() }
        .navigationTitle("Mes favoris")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showAuth) { AuthView() }
        .navigationDestination(isPresented: $showRegister) { RegisterView() }
        .alert("Retirer ce réseau ?", isPresented: Binding(
            get: { pendingNetworkDeletionOffsets != nil },
            set: { newValue in
                if !newValue {
                    pendingNetworkDeletionOffsets = nil
                    pendingNetworkDeletionMessage = nil
                }
            }
        )) {
            Button("Retirer", role: .destructive) {
                if let offsets = pendingNetworkDeletionOffsets {
                    pendingNetworkDeletionOffsets = nil
                    pendingNetworkDeletionMessage = nil
                    Task { await vm.removeNetworks(at: offsets) }
                }
            }
            Button("Annuler", role: .cancel) {
                pendingNetworkDeletionOffsets = nil
                pendingNetworkDeletionMessage = nil
            }
        } message: {
            Text(pendingNetworkDeletionMessage ?? "")
        }
    }

    private func requestRemoveNetworks(at offsets: IndexSet) async {
        let nets = offsets.map { vm.favoriteNetworks[$0] }
        let lineCount = nets.reduce(0) { $0 + vm.favoriteLineCount(forNetworkId: $1.networkId) }
        if lineCount == 0 {
            await vm.removeNetworks(at: offsets)
            return
        }
        let n = lineCount
        let word = n == 1 ? "ligne" : "lignes"
        let message: String
        if nets.count == 1 {
            message =
                "Êtes-vous sûr de vouloir retirer le réseau \(nets[0].networkName) des favoris ? Vous avez \(n) \(word) en favori sur ce réseau ; elles seront retirées avec le réseau."
        } else {
            message =
                "Êtes-vous sûr de vouloir retirer ces \(nets.count) réseaux des favoris ? Vous avez \(n) \(word) en favori sur ces réseaux ; elles seront retirées avec les réseaux."
        }
        pendingNetworkDeletionMessage = message
        pendingNetworkDeletionOffsets = offsets
    }

    // MARK: - Tabs

    private var tabSelector: some View {
        HStack(spacing: 4) {
            ForEach(FavoritesTab.allCases, id: \.self) { tab in
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        selectedTab = tab
                    }
                } label: {
                    Text(tab.title)
                        .font(.subheadline.weight(selectedTab == tab ? .semibold : .regular))
                        .foregroundStyle(selectedTab == tab ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            selectedTab == tab
                                ? Color(.secondarySystemGroupedBackground)
                                : Color.clear,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
    }

    @ViewBuilder
    private var favoritesMainContent: some View {
        if auth.currentUser == nil && (selectedTab != .stops || favorites.stops.isEmpty) {
            favGuestState
        } else if selectedTab == .stops {
            stopsContent
        } else if vm.isLoading {
            VStack(spacing: 12) {
                ProgressView()
                Text("Chargement…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch selectedTab {
            case .networks: networkContent
            case .lines: linesContent
            case .stops: EmptyView()
            }
        }
    }

    // MARK: - Networks

    @ViewBuilder
    private var networkContent: some View {
        if vm.favoriteNetworks.isEmpty {
            favEmptyState(
                icon: "network",
                title: "Aucun réseau favori",
                subtitle: "Ajoutez des réseaux en appuyant sur l'étoile depuis l'écran d'accueil."
            )
        } else {
            favoritesList {
                ForEach(vm.favoriteNetworks) { network in
                    NavigationLink {
                        LinesView(network: makeBusNetwork(from: network), presentInterstitialOnOpen: true)
                    } label: {
                        networkRow(network)
                    }
                }
                .onDelete { indexSet in
                    Task { await requestRemoveNetworks(at: IndexSet(indexSet)) }
                }
            }
        }
    }

    private func networkRow(_ network: FavoriteNetwork) -> some View {
        HStack(spacing: 14) {
            BundleLogoImage(url: network.logoURL, maxHeight: 32, horizontalPadding: 4, verticalPadding: 4)
                .frame(maxWidth: 48, minHeight: 40)
                .padding(6)
                .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(network.agencyName)
                    .font(.body)
                    .foregroundStyle(.primary)
                HStack(spacing: 4) {
                    Text(network.networkName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let region = network.region {
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                        Text(region)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    // MARK: - Lines

    @ViewBuilder
    private var linesContent: some View {
        if vm.favoriteLines.isEmpty {
            favEmptyState(
                icon: "tram.fill",
                title: "Aucune ligne favorite",
                subtitle: "Ajoutez des lignes en appuyant sur l'étoile depuis la page d'un réseau."
            )
        } else {
            let grouped = Dictionary(grouping: vm.favoriteLines, by: \.networkId)
            let sortedNetworks = grouped.keys.sorted()

            ScrollView {
                VStack(spacing: 16) {
                    ForEach(sortedNetworks, id: \.self) { networkId in
                        let lines = vm.sortedLines(grouped[networkId] ?? [])

                        VStack(spacing: 0) {
                            networkCardHeader(networkId)
                            favoriteCardDivider

                            ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                                if index > 0 {
                                    favoriteCardDivider
                                }

                                NavigationLink {
                                    FavoriteLineDirectionsView(favoriteLine: line)
                                } label: {
                                    favoriteLineRow(line)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("Retirer des favoris", role: .destructive) {
                                        Task { await removeLine(line) }
                                    }
                                }
                            }
                        }
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(Color(.separator).opacity(0.12), lineWidth: 0.5)
                        )
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func removeLine(_ line: FavoriteLine) async {
        guard let index = vm.favoriteLines.firstIndex(where: { $0.id == line.id }) else { return }
        await vm.removeLines(at: IndexSet(integer: index))
    }

    @ViewBuilder
    private func favoriteLineRow(_ line: FavoriteLine) -> some View {
        if let category = vm.transportCategory(for: line) {
            VStack(alignment: .leading, spacing: 0) {
                Label(category.title, systemImage: category.symbol)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                FavoriteLineRow(line: line)
            }
        } else {
            FavoriteLineRow(line: line)
        }
    }

    // MARK: - Stops

    @ViewBuilder
    private var stopsContent: some View {
        if favorites.stops.isEmpty {
            favEmptyState(
                icon: "signpost.right",
                title: "Aucun arrêt favori",
                subtitle: auth.isAuthenticated
                    ? "Appuyez sur l'étoile depuis la fiche horaires d'un arrêt pour l'ajouter ici."
                    : "Connectez-vous et appuyez sur l'étoile depuis la fiche horaires d'un arrêt."
            )
        } else {
            let grouped = Dictionary(grouping: favorites.stops, by: \.networkId)
            let sortedNetworks = grouped.keys.sorted()

            ScrollView {
                VStack(spacing: 16) {
                    ForEach(sortedNetworks, id: \.self) { networkId in
                        VStack(spacing: 0) {
                            networkCardHeader(networkId)
                            favoriteCardDivider

                            ForEach(Array((grouped[networkId] ?? []).enumerated()), id: \.element.id) { index, fav in
                                if index > 0 {
                                    favoriteCardDivider
                                }

                                NavigationLink {
                                    StopScheduleView(
                                        stopId: fav.stopId,
                                        stopName: fav.stopName,
                                        city: fav.city,
                                        networkId: fav.networkId
                                    )
                                } label: {
                                    stopRow(fav)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button("Retirer des favoris", role: .destructive) {
                                        removeStop(fav)
                                    }
                                }
                            }
                        }
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func removeStop(_ stop: FavoriteStop) {
        if auth.isAuthenticated, let userId = auth.currentUser?.id {
            Task {
                try? await SupabaseService.shared.removeFavoriteStop(
                    userId: userId,
                    stopId: stop.stopId,
                    networkId: stop.networkId
                )
            }
        }
        favorites.remove(stopId: stop.stopId, networkId: stop.networkId)
    }

    @ViewBuilder
    private func networkCardHeader(_ networkId: String) -> some View {
        Group {
            if let logoURL = BusNetwork.logoURL(for: networkId) {
                BundleLogoImage(url: logoURL, maxHeight: 32, horizontalPadding: 4, verticalPadding: 6)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            } else {
                Text(IDFMTransportSource.matches(networkId)
                     ? IDFMTransportSource.configuredNetwork(from: vm.metadata(for: networkId)).networkName
                     : networkId.uppercased())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var favoriteCardDivider: some View {
        Divider()
            .padding(.leading, 16)
    }

    private func stopRow(_ fav: FavoriteStop) -> some View {
        let title = TimetableStopCity.displayStopName(fav.stopName, city: fav.city)
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                if let city = fav.city, !city.isEmpty, city.caseInsensitiveCompare(title) != .orderedSame {
                    Text(city)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }

    // MARK: - List wrapper

    private func favoritesList<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        List {
            content()
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color(.systemGroupedBackground))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Helpers

    private var favGuestState: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 16) {
                    ZStack {
                        Circle()
                            .fill(Color(.tertiarySystemGroupedBackground))
                            .frame(width: 72, height: 72)
                        Image(systemName: "star")
                            .font(.system(size: 30, weight: .light))
                            .foregroundStyle(.secondary)
                    }

                    VStack(spacing: 8) {
                        Text("Connectez-vous pour accéder à vos favoris")
                            .font(.title3.weight(.semibold))
                            .multilineTextAlignment(.center)
                        Text("Retrouvez vos réseaux, lignes et arrêts préférés sur tous vos appareils.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.top, 48)

                VStack(spacing: 12) {
                    Button { showAuth = true } label: {
                        Text("Se connecter")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(Color.primary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button { showRegister = true } label: {
                        Text("Créer un compte")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Self.accentCyan)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 32)
        }
    }

    private func favEmptyState(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.tertiary)

            VStack(spacing: 6) {
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 36)
        .padding(.bottom, 48)
    }

    private func makeBusNetwork(from favorite: FavoriteNetwork) -> BusNetwork {
        var network = BusNetwork(
            networkId: favorite.networkId,
            networkName: favorite.networkName,
            networkDescription: nil,
            region: favorite.region
        )
        network.agencyName = favorite.agencyName
        if IDFMTransportSource.matches(favorite.networkId) {
            return IDFMTransportSource.configuredNetwork(from: vm.metadata(for: favorite.networkId) ?? network)
        }
        return network
    }
}

private enum FavoritesTab: CaseIterable {
    case networks
    case lines
    case stops

    var title: String {
        switch self {
        case .networks: return "Réseaux"
        case .lines: return "Lignes"
        case .stops: return "Arrêts"
        }
    }

    var icon: String {
        switch self {
        case .networks: return "network"
        case .lines: return "tram.fill"
        case .stops: return "mappin.circle.fill"
        }
    }
}

private struct FavoriteLineDirectionsView: View {
    let favoriteLine: FavoriteLine

    @State private var route: BusRoute? = nil
    @State private var directions: [RouteDirection] = []
    @State private var isLoading = false
    @State private var error: String? = nil

    var body: some View {
        Group {
            if isLoading {
                LoadingView()
            } else if let error {
                ErrorView(message: error) { Task { await load() } }
            } else if let route {
                DirectionView(
                    route: route, directions: directionsForDisplay,
                    networkType: IDFMTransportSource.matches(route.networkId) ? "CITYWAY" : nil,
                    isCitywayNetwork: IDFMTransportSource.matches(route.networkId) ? true : nil
                )
            } else {
                EmptyStateView(
                    icon: "tram.fill",
                    title: "Ligne introuvable",
                    subtitle: "Cette ligne favorite n'est plus disponible."
                )
            }
        }
        .navigationTitle(favoriteLine.lineName)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private var directionsForDisplay: [RouteDirection] {
        if directions.isEmpty {
            let isIDFM = IDFMTransportSource.matches(favoriteLine.networkId)
            return [
                RouteDirection(directionId: 0, terminusNames: [isIDFM ? "Aller" : "Direction 0"]),
                RouteDirection(directionId: 1, terminusNames: [isIDFM ? "Retour" : "Direction 1"])
            ]
        }
        return directions
    }

    private func load() async {
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            let firstRoute: BusRoute?
            if try await GTFSAppSource.resolve(networkId: favoriteLine.networkId) {
                firstRoute = try await GTFSAppDataService.shared.routes(networkId: favoriteLine.networkId)
                    .first { $0.routeId == favoriteLine.lineId }
            } else if IDFMTransportSource.matches(favoriteLine.networkId) {
                firstRoute = try await IDFMTransportService.shared.route(id: favoriteLine.lineId)
            } else if await BusScheduleService.shared.supportsStorage(networkId: favoriteLine.networkId) {
                firstRoute = await BusScheduleService.shared.loadRoute(
                    networkId: favoriteLine.networkId,
                    routeId: favoriteLine.lineId
                )
            } else {
                let routes: [BusRoute] = try await SupabaseService.shared.fetch(
                    from: "routes",
                    query: [
                        "network_id": "eq.\(favoriteLine.networkId)",
                        "route_id": "eq.\(favoriteLine.lineId)"
                    ],
                    limit: 1
                )
                firstRoute = routes.first
            }
            guard let firstRoute else {
                route = nil
                return
            }
            route = firstRoute
            if try await GTFSAppSource.resolve(networkId: firstRoute.networkId) {
                directions = try await GTFSAppDataService.shared.directions(
                    networkId: firstRoute.networkId, routeId: firstRoute.routeId)
            } else if IDFMTransportSource.matches(firstRoute.networkId) {
                directions = await CitywayDirectionTermini.resolved(
                    gtfs: [], route: firstRoute, networkType: "CITYWAY", isCitywayNetwork: true
                )
            } else {
                directions = try await SupabaseService.shared.rpc(
                    "get_route_directions",
                    params: [
                        "route_id_param": firstRoute.routeId,
                        "network_id_param": firstRoute.networkId
                    ]
                )
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

@MainActor
private final class FavoritesManagementViewModel: ObservableObject {
    @Published var favoriteNetworks: [FavoriteNetwork] = []
    @Published var favoriteLines: [FavoriteLine] = []
    @Published var isLoading = false
    @Published private var idfmCategories: [String: IDFMTransportCategory] = [:]
    @Published private var networkMetadata: [String: BusNetwork] = [:]
    private var loadGeneration = UUID()
    private var loadedUserId: String?

    func transportCategory(for line: FavoriteLine) -> IDFMTransportCategory? {
        guard IDFMTransportSource.matches(line.networkId) else { return nil }
        return idfmCategories[line.lineId]
    }

    func sortedLines(_ lines: [FavoriteLine]) -> [FavoriteLine] {
        lines.sorted { lhs, rhs in
            if IDFMTransportSource.matches(lhs.networkId), IDFMTransportSource.matches(rhs.networkId) {
                let categories = IDFMTransportCategory.allCases
                let left = transportCategory(for: lhs).flatMap { categories.firstIndex(of: $0) } ?? categories.count
                let right = transportCategory(for: rhs).flatMap { categories.firstIndex(of: $0) } ?? categories.count
                if left != right { return left < right }
            }
            let comparison = lhs.lineName.localizedStandardCompare(rhs.lineName)
            if comparison != .orderedSame { return comparison == .orderedAscending }
            return lhs.lineId < rhs.lineId
        }
    }

    func favoriteLineCount(forNetworkId networkId: String) -> Int {
        favoriteLines.filter { $0.networkId == networkId }.count
    }

    func metadata(for networkId: String) -> BusNetwork? {
        if IDFMTransportSource.matches(networkId) {
            return networkMetadata[networkId] ?? networkMetadata.values.first { IDFMTransportSource.matches($0.networkId) }
        }
        return networkMetadata[networkId]
    }

    func load() async {
        let generation = UUID()
        loadGeneration = generation
        guard let userId = AuthStore.shared.currentUser?.id else {
            favoriteNetworks = []
            favoriteLines = []
            idfmCategories = [:]
            networkMetadata = [:]
            loadedUserId = nil
            isLoading = false
            return
        }
        if loadedUserId != userId {
            favoriteNetworks = []
            favoriteLines = []
            idfmCategories = [:]
            networkMetadata = [:]
        }
        loadedUserId = userId
        isLoading = true
        defer { if loadGeneration == generation { isLoading = false } }

        do {
            async let networkIdsTask = SupabaseService.shared.fetchFavoriteNetworkIds(userId: userId)
            async let linesTask = SupabaseService.shared.fetchFavoriteLines(userId: userId)
            async let networksTask = try? fetchNetworksWithAgency()
            async let stopsTask = SupabaseService.shared.fetchFavoriteStops(userId: userId)

            let (networkIds, lines, allNetworks, stopRows) = try await (networkIdsTask, linesTask, networksTask, stopsTask)
            guard !Task.isCancelled, loadGeneration == generation, AuthStore.shared.currentUser?.id == userId else { return }

            let idfmRouteIds = Set(lines.filter { IDFMTransportSource.matches($0.networkId) }.map(\.lineId))
            let routes: [BusRoute]
            if !idfmRouteIds.isEmpty {
                do {
                    if try await GTFSAppSource.resolve(networkId: IDFMTransportSource.networkId) {
                        routes = try await GTFSAppDataService.shared.routes(networkId: IDFMTransportSource.networkId)
                    } else {
                        routes = await IDFMTransportService.shared.cachedRoutes() ?? []
                    }
                } catch {
                    // The catalogue decorates account favorites. An outage must
                    // neither erase them nor revive a migrated Cityway source.
                    routes = []
                }
            } else {
                routes = []
            }
            guard !Task.isCancelled, loadGeneration == generation, AuthStore.shared.currentUser?.id == userId else { return }
            idfmCategories = routes.reduce(into: [:]) { result, route in
                guard idfmRouteIds.contains(route.routeId) else { return }
                result[route.routeId] = IDFMTransportSource.category(for: route)
            }

            let map = Dictionary(uniqueKeysWithValues: (allNetworks ?? []).map { ($0.networkId, $0) })
            networkMetadata = map
            favoriteNetworks = networkIds.map { id in
                let n = IDFMTransportSource.matches(id)
                    ? IDFMTransportSource.configuredNetwork(from: metadata(for: id)) : map[id]
                return FavoriteNetwork(
                    networkId: id,
                    networkName: n?.networkName ?? id,
                    agencyName: n?.agencyName ?? id,
                    region: n?.region
                )
            }
            favoriteLines = lines
            isLoading = false
            var networkNames = map.mapValues(\.networkName)
            networkNames[IDFMTransportSource.networkId] = IDFMTransportSource.configuredNetwork(
                from: metadata(for: IDFMTransportSource.networkId)
            ).networkName
            FavoritesStore.shared.replaceFromServer(stopRows, networkNameMap: networkNames)

            // Publier les favoris du compte avant l'enrichissement API. Celui-ci
            // ne doit pas réintroduire un arrêt supprimé pendant la requête.
            let metaMap = await SupabaseService.shared.fetchCitiesForFavoriteStops(stopRows)
            guard !Task.isCancelled, loadGeneration == generation, AuthStore.shared.currentUser?.id == userId else { return }
            FavoritesStore.shared.enrichMetadata(metaMap, networkNameMap: networkNames)
        } catch {
            guard !Task.isCancelled, loadGeneration == generation, AuthStore.shared.currentUser?.id == userId else { return }
            favoriteNetworks = []
            favoriteLines = []
            idfmCategories = [:]
            networkMetadata = [:]
        }
    }

    func removeNetworks(at offsets: IndexSet) async {
        guard let userId = AuthStore.shared.currentUser?.id else { return }
        let toRemove = offsets.map { favoriteNetworks[$0] }
        favoriteNetworks.remove(atOffsets: offsets)
        favoriteLines.removeAll { line in toRemove.contains(where: { $0.networkId == line.networkId }) }
        for network in toRemove {
            try? await SupabaseService.shared.removeFavoriteNetworkAndAssociatedLines(
                userId: userId,
                networkId: network.networkId
            )
        }
        NotificationCenter.default.post(name: .favoriteNetworksDidChange, object: nil)
    }

    func removeLines(at offsets: IndexSet) async {
        guard let userId = AuthStore.shared.currentUser?.id else { return }
        let toRemove = offsets.map { favoriteLines[$0] }
        favoriteLines.remove(atOffsets: offsets)
        for line in toRemove {
            try? await SupabaseService.shared.removeFavoriteLine(
                userId: userId,
                networkId: line.networkId,
                lineId: line.lineId
            )
        }
    }

    func removeStops(at offsets: IndexSet) async {
        guard let userId = AuthStore.shared.currentUser?.id else { return }
        let toRemove = offsets.map { FavoritesStore.shared.stops[$0] }
        FavoritesStore.shared.stops.remove(atOffsets: offsets)
        for stop in toRemove {
            try? await SupabaseService.shared.removeFavoriteStop(
                userId: userId,
                stopId: stop.stopId,
                networkId: stop.networkId
            )
        }
    }

    private func fetchNetworksWithAgency() async throws -> [BusNetwork] {
        let nets = try await FavoriteTripCatalogService.shared.networks()
        let logoURLs = nets.compactMap(\.logoURL)
        Task.detached(priority: .utility) {
            await LogoFileLoader.prefetchRemoteLogos(logoURLs)
        }
        return nets
    }
}

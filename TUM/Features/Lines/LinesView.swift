import SwiftUI

enum LinesViewTab: String, CaseIterable, Identifiable {
    case lines
    case timetables

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lines: return "Lignes"
        case .timetables: return "Fiches horaires"
        }
    }
}

struct LinesView: View {
    let network: BusNetwork
    /// Appelé quand l'utilisateur quitte le réseau par défaut (retour ou « Changer de réseau »)
    /// pour éviter la redirection automatique immédiate vers l'accueil lignes.
    private let onChangeNetwork: (() -> Void)?
    private let initialExpandedNetworkBannerId: Int?
    /// Affiche l'interstitiel une seule fois à l'ouverture (clic réseau), pas au retour arrière.
    private let presentInterstitialOnOpen: Bool

    @StateObject private var vm: LinesViewModel
    @ObservedObject private var auth = AuthStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("hasSeenChangeNetworkTip") private var hasSeenTip = false
    @State private var showTip = false
    @State private var toast: InlineToast? = nil
    @State private var isDefaultNetwork = false
    @State private var isDefaultNetworkLoading = false
    @State private var isNetworkFavorite = false
    @State private var isNetworkFavoriteToggling = false
    @State private var showRemoveNetworkFavoriteConfirm = false
    @State private var removeNetworkFavoriteLinesCount = 0
    @State private var pendingLineFavoriteRemoval: BusRoute?
    @State private var showRemoveDefaultNetworkConfirm = false
    @State private var showInteractiveMap = false
    @State private var conditionalAlerts: [ConditionalAlert] = []
    @State private var expandedAlertIds: Set<String> = []
    @State private var networkBannerAlerts: [NetworkBannerAlert] = []
    @State private var networkBannerAttachments: [Int: [NetworkBannerAlertAttachment]] = [:]
    @State private var networkBannerReactions: [Int: NetworkBannerReactionSummary] = [:]
    @State private var selectedNetworkBannerAlert: NetworkBannerAlert?
    @State private var showNetworkBannerDetail = false
    @State private var didAutoPresentNetworkBanner = false
    @State private var disruptedRouteShortNames: Set<String> = []
    @State private var showConditionalSupport = false
    @State private var showConditionalAuth = false
    @State private var conditionalSupportSubject = ""
    @State private var selectedTab: LinesViewTab = .lines
    @State private var hasCompletedInitialAppearance = false
    @State private var interstitialPresentationID = UUID()
    @State private var showAuthForFavorite = false
    @State private var showAuthForNetworkFavorite = false
    @State private var showAuthForDefaultNetwork = false
    @State private var showCitywayServerRModal = false
    @State private var citywayServerRModalMounted = false

    private var isIDFM: Bool { IDFMTransportSource.matches(network.networkId) }

    init(
        network: BusNetwork,
        onChangeNetwork: (() -> Void)? = nil,
        initialIsDefaultNetwork: Bool = false,
        initialNetworkBannerAlerts: [NetworkBannerAlert] = [],
        initialIsNetworkFavorite: Bool = false,
        initialExpandedNetworkBannerId: Int? = nil,
        presentInterstitialOnOpen: Bool = false
    ) {
        self.network = network
        self.onChangeNetwork = onChangeNetwork
        self.initialExpandedNetworkBannerId = initialExpandedNetworkBannerId
        self.presentInterstitialOnOpen = presentInterstitialOnOpen
        _vm = StateObject(wrappedValue: LinesViewModel(
            networkId: network.networkId,
            networkType: network.networkType
        ))
        _isDefaultNetwork = State(initialValue: initialIsDefaultNetwork)
        _networkBannerAlerts = State(initialValue: initialNetworkBannerAlerts)
        _isNetworkFavorite = State(initialValue: initialIsNetworkFavorite)
    }

    var body: some View {
        linesNavigationShell
            .overlay {
                ZStack {
                    if showCitywayServerRModal {
                        citywayServerRModalOverlay
                    }
                    if hasCompletedInitialAppearance {
                        InfoModalOverlay(networkId: network.networkId)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background {
                LinesScreenAppearanceObserver(
                    onAppear: handleCompletedAppearance,
                    onDisappear: {
                        InterstitialAdManager.shared.cancelPendingPresentation(id: interstitialPresentationID)
                    }
                )
            }
            .trackNativeScreen(NativeAppScreen.networkLines(network.networkId))
    }

    private func handleCompletedAppearance(_ controller: UIViewController) {
        // SwiftUI onAppear démarre pendant le push ; UIKit confirme ici sa fin.
        guard !hasCompletedInitialAppearance else { return }
        hasCompletedInitialAppearance = true
        presentCitywayServerRModalIfNeeded()
        guard presentInterstitialOnOpen else { return }
        InterstitialAdManager.shared.tryPresentIfEligible(
            id: interstitialPresentationID,
            from: controller
        )
    }

    private var citywayServerRModalOverlay: some View {
        let accentTeal = Color(red: 13 / 255, green: 148 / 255, blue: 136 / 255)
        let accentCyan = Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255)

        return ZStack {
            Color.black.opacity(citywayServerRModalMounted ? 0.5 : 0)
                .ignoresSafeArea()
                .onTapGesture { dismissCitywayServerRModal() }

            VStack(spacing: 0) {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "bolt.horizontal.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                    Text("Actualisation en temps réel")
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { dismissCitywayServerRModal() } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(8)
                            .background(.white.opacity(0.15), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 12)

                Text(
                    "Ce réseau bénéficie désormais d’une actualisation en temps réel.\n\n"
                    + "Les positions des véhicules et les informations de trajet sont mises à jour "
                    + "en quelques secondes, contre environ une minute auparavant."
                )
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.92))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.bottom, 20)

                Button { dismissCitywayServerRModal() } label: {
                    Text("Compris !")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(accentTeal)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
            .frame(maxWidth: 400)
            .background(
                LinearGradient(
                    colors: [accentTeal, accentCyan],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
            .padding(24)
            .scaleEffect(citywayServerRModalMounted ? 1 : 0.95)
            .opacity(citywayServerRModalMounted ? 1 : 0)
        }
        .animation(.easeOut(duration: 0.3), value: citywayServerRModalMounted)
    }

    private func presentCitywayServerRModalIfNeeded() {
        guard !isIDFM else { return }
        guard CitywayServerRRealtimeModalStore.shouldShow(networkId: network.networkId) else { return }
        guard !showCitywayServerRModal else { return }
        showCitywayServerRModal = true
        citywayServerRModalMounted = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            withAnimation { citywayServerRModalMounted = true }
        }
    }

    private func dismissCitywayServerRModal() {
        CitywayServerRRealtimeModalStore.markSeen(networkId: network.networkId)
        withAnimation { citywayServerRModalMounted = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
            showCitywayServerRModal = false
        }
    }

    private var linesNavigationShell: some View {
        linesLifecycleShell
            .overlay(alignment: .top) {
                if let toast {
                    toastView(toast)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .navigationDestination(isPresented: $vm.goToDirections) {
                if let route = vm.selectedRoute, let dirs = vm.directions {
                    DirectionView(
                        route: route,
                        directions: dirs,
                        networkType: network.networkType,
                        isCitywayNetwork: vm.usesCitywayMap,
                        hideGtfsUntilResolved: true
                    )
                }
            }
            .navigationDestination(isPresented: $vm.goDirectlyToTimetable) {
                if let route = vm.selectedRoute, let dir = vm.singleDirection {
                    LineScheduleDestination(
                        route: route,
                        directionId: dir.directionId,
                        directionName: dir.displayName,
                        preloadedDirections: [dir],
                        networkType: network.networkType
                    )
                }
            }
            .alert("Retirer cette ligne ?", isPresented: Binding(
                get: { pendingLineFavoriteRemoval != nil },
                set: { if !$0 { pendingLineFavoriteRemoval = nil } }
            ), presenting: pendingLineFavoriteRemoval) { route in
                Button("Retirer", role: .destructive) {
                    pendingLineFavoriteRemoval = nil
                    Task {
                        guard vm.favoriteRouteIds.contains(route.routeId) else { return }
                        await applyLineFavoriteToggle(route)
                    }
                }
                Button("Annuler", role: .cancel) {
                    pendingLineFavoriteRemoval = nil
                }
            } message: { route in
                Text("Êtes-vous sûr de vouloir retirer la ligne \(route.routeShortName ?? route.displayName) des favoris ?")
            }
            .alert("Retirer ce réseau ?", isPresented: $showRemoveNetworkFavoriteConfirm) {
                Button("Retirer", role: .destructive) {
                    Task { await confirmRemoveNetworkFavorite() }
                }
                Button("Annuler", role: .cancel) {}
            } message: {
                Text(removeNetworkFavoriteAlertMessage)
            }
            .alert("Retirer le réseau par défaut ?", isPresented: $showRemoveDefaultNetworkConfirm) {
                Button("Retirer", role: .destructive) {
                    Task { await applyDefaultNetworkChange(setAsDefault: false) }
                }
                Button("Annuler", role: .cancel) {}
            } message: {
                Text("Ce réseau ne s'ouvrira plus automatiquement au lancement de l'application.")
            }
            .navigationDestination(isPresented: $showInteractiveMap) {
                // Shell léger d’abord : monter NetworkInteractiveMapView pendant le push
                // fige le main thread sur iOS 18 (VM + MapKit + filtres).
                NetworkInteractiveMapLoader(network: network, routes: vm.routes)
            }
            .navigationDestination(isPresented: $showNetworkBannerDetail) {
                if let alert = selectedNetworkBannerAlert {
                    NetworkBannerAlertDetailView(
                        alert: alert,
                        networkName: network.networkName,
                        siblingAlerts: networkBannerAlerts,
                        attachmentsById: networkBannerAttachments
                    )
                }
            }
            .onChange(of: showNetworkBannerDetail) { isPresented in
                guard !isPresented else { return }
                Task {
                    networkBannerReactions = await NetworkBannerAlertsService.loadReactionSummaries(
                        alertIds: networkBannerAlerts.map(\.id)
                    )
                }
            }
            .authRequiredAlert(
                isPresented: $showAuthForNetworkFavorite,
                message: "Connectez-vous pour ajouter ce réseau à vos favoris.",
                onSignIn: { showConditionalAuth = true },
                onRegister: { showConditionalAuth = true }
            )
            .authRequiredAlert(
                isPresented: $showAuthForFavorite,
                message: "Connectez-vous pour ajouter cette ligne à vos favoris.",
                onSignIn: { showConditionalAuth = true },
                onRegister: { showConditionalAuth = true }
            )
            .authRequiredAlert(
                isPresented: $showAuthForDefaultNetwork,
                message: "Connectez-vous pour définir ce réseau par défaut.",
                onSignIn: { showConditionalAuth = true },
                onRegister: { showConditionalAuth = true }
            )
    }

    private var linesLifecycleShell: some View {
        linesToolbarShell
            .sheet(isPresented: $showConditionalSupport) {
                CreateTicketSheet(
                    initialCategory: "information",
                    initialPriority: "urgent",
                    initialSubject: conditionalSupportSubject,
                    onCreated: { _ in showConditionalSupport = false }
                )
            }
            .navigationDestination(isPresented: $showConditionalAuth) {
                AuthView()
            }
            .onChange(of: auth.currentUser?.id) { _ in
                Task {
                    await vm.syncFavoritesFromAccount()
                    await loadDefaultNetworkStatus()
                    await loadNetworkFavoriteStatus()
                }
            }
            .onAppear {
                Task { await vm.syncFavoritesFromAccount() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .favoriteNetworksDidChange)) { _ in
                Task { await vm.syncFavoritesFromAccount() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .networkDidBecomeAvailable)) { _ in
                Task {
                    await vm.load()
                    await loadConditionalAlerts()
                    await loadNetworkBannerAlerts()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .defaultNetworkDidChange)) { notification in
                guard !isDefaultNetworkLoading else { return }
                if let networkId = notification.object as? String {
                    isDefaultNetwork = SupabaseService.networkIdsMatch(networkId, network.networkId)
                } else {
                    isDefaultNetwork = false
                }
            }
    }

    private var linesToolbarShell: some View {
        linesContentRoot
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { linesToolbarContent }
            .overlay(alignment: .topTrailing) {
                if showTip {
                    changeNetworkTipCallout
                        .padding(.top, 8)
                        .padding(.trailing, 8)
                        .transition(.scale(scale: 0.85, anchor: .topTrailing).combined(with: .opacity))
                        .zIndex(10)
                        .onTapGesture { dismissTip() }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .gtfsPublishedDataDidChange)) { event in
                guard (event.object as? String) == nil || event.object as? String == network.networkId else { return }
                Task { await vm.load(force: true) }
            }
            .task(id: network.networkId) {
                await runLinesInitialLoad()
                guard isIDFM else { return }
                while !Task.isCancelled {
                    let delay = await IDFMTrafficService.shared.refreshDelay()
                    do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                    catch { break }
                    guard !Task.isCancelled else { break }
                    disruptedRouteShortNames = []
                    await loadNetworkDisruptions()
                }
            }
    }

    @ViewBuilder
    private var linesContentRoot: some View {
        if let error = vm.error, vm.routes.isEmpty, conditionalAlerts.isEmpty, networkBannerAlerts.isEmpty, !vm.isLoading {
            ErrorView(message: error) { Task { await vm.load() } }
        } else {
            networkLinesContent
        }
    }

    @ToolbarContentBuilder
    private var linesToolbarContent: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            networkLogoTitle
        }
        ToolbarItemGroup(placement: .navigationBarTrailing) {
                MinimalFavoriteStarButton(
                    isFavorite: isNetworkFavorite,
                    style: .toolbar,
                    action: {
                        if auth.isAuthenticated {
                            Task { await toggleNetworkFavorite() }
                        } else {
                            showAuthForNetworkFavorite = true
                        }
                    }
                )
                .disabled(isNetworkFavoriteToggling)
                .help(isNetworkFavorite ? "Retirer des favoris" : "Ajouter aux favoris")
                if onChangeNetwork != nil {
                    Button {
                        dismissTip()
                        onChangeNetwork?()
                        dismiss()
                    } label: {
                        Image(systemName: "arrow.2.circlepath")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.blue)
                    }
                    .help("Changer de réseau")
                }
        }
    }

    private func runLinesInitialLoad() async {
        async let favoriteStatus: Void = loadNetworkFavoriteStatus()
        async let defaultStatus: Void = loadDefaultNetworkStatus()
        async let linesLoad: Void = vm.load()
        async let mapPrefetch: Void = prefetchNetworkMapIfAvailable()
        async let conditionalLoad: Void = loadConditionalAlerts()
        async let bannerLoad: Void = loadNetworkBannerAlerts()
        async let disruptionsLoad: Void = loadNetworkDisruptions()
        _ = await (favoriteStatus, defaultStatus, linesLoad, mapPrefetch, conditionalLoad, bannerLoad, disruptionsLoad)
        if onChangeNetwork != nil && !hasSeenTip {
            Task {
                try? await Task.sleep(nanoseconds: 700_000_000)
                withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) { showTip = true }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                dismissTip()
            }
        }
    }

    private func prefetchNetworkMapIfAvailable() async {
        guard !isIDFM else { return }
        await SupabaseService.shared.prefetchNetworkMapData(networkId: network.networkId)
    }

    @ViewBuilder
    private var networkLinesContent: some View {
        VStack(spacing: 0) {
            if !networkBannerAlerts.isEmpty {
                NetworkBannerNewsFeed(
                    alerts: networkBannerAlerts,
                    attachments: networkBannerAttachments,
                    reactions: networkBannerReactions,
                    networkName: network.networkName,
                    onTap: openNetworkBannerDetail
                )
                .padding(.top, 8)
                .padding(.bottom, 4)
            }

            VStack(spacing: 0) {
                if !conditionalAlerts.isEmpty {
                    VStack(spacing: 12) {
                        ForEach(conditionalAlerts) { alert in
                            ConditionalAlertBannerCard(
                                alert: alert,
                                isExpanded: expandedAlertIds.contains(alert.id),
                                onToggle: { toggleConditionalAlert(alert.id) },
                                onContactSupport: { openConditionalSupport(for: alert) }
                            )
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 6)
                    .frame(maxWidth: .infinity)
                    .background(Color(.systemGroupedBackground))
                }

                // BusConnect-RN : tuiles « défaut » + « plan » côte à côte.
                quickActionsRow
                .padding(.horizontal, 16)
                .padding(.top, 2)
                .padding(.bottom, 16)

                if !isIDFM {
                    tabPicker
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                }

                linesSearchField
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)

                if isIDFM && (vm.selectedTransportCategory != nil || isSearchingLines) {
                    IDFMTransportFilter(categories: vm.transportCategories, selection: $vm.selectedTransportCategory, allTitle: "Explorer")
                        .padding(.bottom, 8)
                }

                if isIDFM || selectedTab == .lines {
                    linesTabContent
                } else {
                    CitywayTimetablesView(network: network, routes: vm.routes, searchText: vm.search)
                }
            }
            .padding(.top, 4)
        }
    }

    private var tabPicker: some View {
        Picker("", selection: $selectedTab) {
            ForEach(LinesViewTab.allCases) { tab in
                Text(tab.title).tag(tab)
            }
        }
        .pickerStyle(.segmented)
    }

    private var linesSearchField: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.14))
                    .frame(width: 34, height: 34)
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }

            TextField(
                "",
                text: $vm.search,
                prompt: Text("Rechercher une ligne")
                    .foregroundColor(Color(.tertiaryLabel))
            )
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(Color(.label))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)

            if !vm.search.isEmpty {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { vm.search = "" }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color(.secondaryLabel))
                        .frame(width: 28, height: 28)
                        .background(Color(.tertiarySystemFill), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Effacer la recherche")
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
                .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.35), lineWidth: 0.5)
        )
        .animation(.easeOut(duration: 0.15), value: vm.search.isEmpty)
    }

    @ViewBuilder
    private var linesTabContent: some View {
        VStack(spacing: 0) {
            AdBannerPlacement(adUnitID: Config.admobLinesBannerAdUnitID)
                .padding(.bottom, 4)

            if vm.showsInitialLoading {
                VStack {
                    Spacer(minLength: 40)
                    ProgressView("Chargement des lignes…")
                    Spacer(minLength: 40)
                }
                .frame(maxWidth: .infinity)
            } else if let error = vm.error, vm.routes.isEmpty {
                ErrorView(message: error) { Task { await vm.load() } }
            } else if vm.routes.isEmpty {
                EmptyStateView(
                    icon: "bus",
                    title: "Aucune ligne",
                    subtitle: "Aucune ligne disponible pour ce réseau."
                )
                .padding(.vertical, 8)
            } else {
                if isIDFM {
                    idfmDirectory
                } else {
                    routesGrid
                }
            }
        }
    }

    private var isSearchingLines: Bool {
        !vm.search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var idfmShowsModes: Bool { !isSearchingLines && vm.selectedTransportCategory == nil }
    private var idfmShowsBusGroups: Bool {
        !isSearchingLines && vm.selectedTransportCategory == .bus && vm.selectedBusGroupId == nil
    }
    private var directoryColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 10), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
    }

    /// Start with a directory, not two thousand rows. Route selection and
    /// favorites still use the same full route identities and existing rows.
    private var idfmDirectory: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                    Color.clear.frame(height: 0).id("idfm-directory-top")
                    linesContestBanner
                    if idfmShowsModes || idfmShowsBusGroups {
                        idfmDirectoryFavorites
                        VStack(alignment: .leading, spacing: 12) {
                            if idfmShowsModes {
                                Text("Explorer le réseau")
                                    .font(.headline)
                                    .accessibilityAddTraits(.isHeader)
                                LazyVGrid(columns: directoryColumns, spacing: 10) {
                                    ForEach(vm.transportCategories) { category in
                                        transportDirectoryCard(category)
                                    }
                                }
                            } else {
                                HStack(alignment: .firstTextBaseline) {
                                    Text("Agences de bus")
                                        .font(.headline)
                                        .accessibilityAddTraits(.isHeader)
                                    Spacer()
                                    Text("\(vm.busGroups.count) agences")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Text("De A à Z · Recherche aussi par nom d’agence")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                LazyVStack(spacing: 8) {
                                    ForEach(vm.busGroups) { group in
                                        agencyDirectoryRow(group)
                                    }
                                }
                                Button("Voir toutes les lignes de bus") { vm.selectedBusGroupId = "all" }
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                        }
                        .padding(16)
                    } else {
                        if vm.selectedTransportCategory == .bus && !isSearchingLines {
                            HStack {
                                Button {
                                    vm.selectedBusGroupId = nil
                                } label: {
                                    Label("Agences de bus", systemImage: "chevron.left")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(minHeight: 44)
                                }
                                Spacer()
                                Text(vm.busGroups.first { $0.id == vm.selectedBusGroupId }?.title ?? "Tous les bus")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 16)
                        }
                        if vm.routeSections.isEmpty {
                            EmptyStateView(icon: "magnifyingglass", title: "Aucune ligne trouvée",
                                           subtitle: "Essayez une autre recherche ou un autre mode de transport.")
                                .padding(.vertical, 20)
                        }
                        idfmDirectoryFavorites
                        ForEach(vm.routeSections.filter { !$0.id.hasPrefix("favorites") }) { section in
                            routeListSection(section)
                        }
                    }
                }
                .padding(.bottom, 20)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: vm.selectedTransportCategory) { _ in
                proxy.scrollTo("idfm-directory-top", anchor: .top)
            }
            .onChange(of: vm.selectedBusGroupId) { _ in proxy.scrollTo("idfm-directory-top", anchor: .top) }
            .onChange(of: vm.search) { _ in proxy.scrollTo("idfm-directory-top", anchor: .top) }
        }
        .background(Color(.systemBackground))
    }

    @ViewBuilder
    private var idfmDirectoryFavorites: some View {
        let favorites = vm.filteredFavoriteRoutes
        if !favorites.isEmpty {
            routeListSection(LinesRouteSection(id: "favorites", title: "Mes lignes favorites", routes: favorites))
        }
    }

    private func transportDirectoryCard(_ category: IDFMTransportCategory) -> some View {
        let count = vm.transportCounts[category] ?? 0
        let previews = vm.transportPreviews[category] ?? []
        let tint = directoryTint(for: category)
        return Button { vm.selectedTransportCategory = category } label: {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 9) {
                    Image(systemName: category.symbol)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(tint, in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(category.title)
                            .font(.subheadline.weight(.bold)).foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("\(count) ligne\(count > 1 ? "s" : "")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 5) {
                    if category == .bus {
                        Label("\(vm.busGroups.count) agences", systemImage: "building.2")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(tint)
                    } else {
                        ForEach(previews) { route in
                            Text(route.routeShortName ?? route.displayName)
                                .font(.system(size: 11, weight: .bold))
                                .lineLimit(1)
                                .foregroundStyle(route.textColor)
                                .padding(.horizontal, 5)
                                .frame(minWidth: 24, maxWidth: 42, minHeight: 22)
                                .background(route.color, in: RoundedRectangle(cornerRadius: 5))
                        }
                        if count > previews.count {
                            Text("+\(count - previews.count)")
                                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.right")
                        .font(.caption.weight(.semibold)).foregroundStyle(tint)
                }
                .frame(minHeight: 22)
            }
            .padding(13)
            .frame(maxWidth: .infinity, minHeight: 106, alignment: .leading)
            .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(tint.opacity(0.16), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(category.title), \(count) ligne\(count > 1 ? "s" : "")")
        .accessibilityHint(category == .bus ? "Explorer les agences de bus" : "Afficher les lignes")
        .accessibilityAddTraits(.isButton)
    }

    private func directoryTint(for category: IDFMTransportCategory) -> Color {
        switch category {
        case .metro: return Color(red: 0.08, green: 0.39, blue: 0.77)
        case .rer: return Color(red: 0.48, green: 0.28, blue: 0.68)
        case .transilien: return Color(red: 0.64, green: 0.32, blue: 0.08)
        case .tram: return Color(red: 0.02, green: 0.47, blue: 0.47)
        case .bus: return Color(red: 0.13, green: 0.46, blue: 0.30)
        case .other: return Color(red: 0.39, green: 0.42, blue: 0.51)
        }
    }

    private func agencyDirectoryRow(_ group: LinesCatalogueIndex.BusGroup) -> some View {
        Button { vm.selectedBusGroupId = group.id } label: {
            HStack(spacing: 10) {
                BundleLogoImage(url: network.logoURL, maxHeight: 28, horizontalPadding: 0, verticalPadding: 0)
                    .frame(width: 58, height: 36)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(group.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(group.count) ligne\(group.count > 1 ? "s" : "")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color(.separator).opacity(0.22), lineWidth: 0.5))
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(group.title), \(group.count) ligne\(group.count > 1 ? "s" : "")")
        .accessibilityHint("Afficher les lignes")
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var routesGrid: some View {
        ScrollView {
            LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                linesContestBanner
                if vm.routeSections.isEmpty {
                    EmptyStateView(
                        icon: "magnifyingglass",
                        title: "Aucune ligne trouvée",
                        subtitle: "Essayez une autre recherche ou un autre mode de transport."
                    )
                    .padding(.vertical, 20)
                }
                ForEach(vm.routeSections) { section in
                    routeListSection(section)
                }
            }
            .padding(.bottom, 20)
        }
        .background(Color(.systemBackground))
    }

    @ViewBuilder
    private var linesContestBanner: some View {
        if !isSearchingLines {
            ContestHomeBanner(compact: true)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        }
    }

    private func routeListSection(_ section: LinesRouteSection) -> some View {
        Section {
            routesGridSection(section.routes)
        } header: {
            linesSectionHeader(section.id.hasPrefix("favorites") ? "Mes lignes favorites" : section.title)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.systemBackground))
        }
    }

    private func routesGridSection(_ routes: [BusRoute]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(routes) { route in
                routeGridRow(route, isFavorite: vm.favoriteRouteIds.contains(route.routeId))
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
    }

    private func routeGridRow(_ route: BusRoute, isFavorite: Bool) -> some View {
        let shortName = (route.routeShortName ?? route.displayName).uppercased()
        let hasDisruption = disruptedRouteShortNames.contains(isIDFM ? route.routeId : shortName)
        return RouteGridRow(
            route: route,
            isLoading: vm.loadingRouteId == route.routeId,
            isFavorite: isFavorite,
            hasDisruption: hasDisruption,
            canFavorite: true,
            onTap: { Task { await vm.selectRoute(route, networkType: network.networkType) } },
            onFavoriteTap: {
                guard auth.isAuthenticated else {
                    showAuthForFavorite = true
                    return
                }
                if vm.favoriteRouteIds.contains(route.routeId) {
                    pendingLineFavoriteRemoval = route
                } else {
                    Task { await applyLineFavoriteToggle(route) }
                }
            }
        )
    }

    private func applyLineFavoriteToggle(_ route: BusRoute) async {
        if let result = await vm.toggleFavorite(route) {
            showToast(result.message, success: result.isSuccess)
            if result.isSuccess, result.didAddLineFavorite {
                isNetworkFavorite = true
            }
        }
    }

    private func linesSectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .tracking(0.4)
    }

    private func loadNetworkDisruptions() async {
        disruptedRouteShortNames = await OiseMobDisruptionService.shared
            .disruptedLineShortNames(networkId: network.networkId)
    }

    private func loadConditionalAlerts() async {
        do {
            conditionalAlerts = try await ConditionalAlertsService.loadActive(networkId: network.networkId)
            expandedAlertIds = []
        } catch {
            print("⚠️ Alertes conditionnelles:", error.localizedDescription)
            conditionalAlerts = []
        }
    }

    private func loadNetworkBannerAlerts() async {
        do {
            let loaded = try await NetworkBannerAlertsService.loadActive(networkId: network.networkId)
            let attachments = await loadNetworkBannerAttachments(for: loaded)
            let reactions = await NetworkBannerAlertsService.loadReactionSummaries(
                alertIds: loaded.map(\.id)
            )
            guard loaded != networkBannerAlerts
                    || attachments != networkBannerAttachments
                    || reactions != networkBannerReactions else { return }
            networkBannerAlerts = loaded
            networkBannerAttachments = attachments
            networkBannerReactions = reactions
            if !didAutoPresentNetworkBanner,
               let targetId = initialExpandedNetworkBannerId,
               let alert = loaded.first(where: { $0.id == targetId }) {
                selectedNetworkBannerAlert = alert
                showNetworkBannerDetail = true
                didAutoPresentNetworkBanner = true
            }
        } catch {
            print("⚠️ Bandeaux réseau:", error.localizedDescription)
            guard !networkBannerAlerts.isEmpty else { return }
            networkBannerAlerts = []
            networkBannerAttachments = [:]
            networkBannerReactions = [:]
        }
    }

    private func loadNetworkBannerAttachments(for alerts: [NetworkBannerAlert]) async -> [Int: [NetworkBannerAlertAttachment]] {
        var result: [Int: [NetworkBannerAlertAttachment]] = [:]
        await withTaskGroup(of: (Int, [NetworkBannerAlertAttachment]).self) { group in
            for alert in alerts {
                group.addTask {
                    let items = (try? await NetworkBannerAlertsService.loadAttachments(alertReseauId: alert.id)) ?? []
                    return (alert.id, items)
                }
            }
            for await (id, items) in group {
                result[id] = items
            }
        }
        return result
    }

    private func openNetworkBannerDetail(_ alert: NetworkBannerAlert) {
        selectedNetworkBannerAlert = alert
        showNetworkBannerDetail = true
    }

    private func toggleConditionalAlert(_ id: String) {
        withAnimation(.easeInOut(duration: 0.25)) {
            if expandedAlertIds.contains(id) {
                expandedAlertIds.remove(id)
            } else {
                expandedAlertIds.insert(id)
            }
        }
    }

    private func openConditionalSupport(for alert: ConditionalAlert) {
        if auth.isAuthenticated {
            conditionalSupportSubject = alert.nom
            showConditionalSupport = true
        } else {
            showConditionalAuth = true
        }
    }

    private var removeNetworkFavoriteAlertMessage: String {
        let message = "Êtes-vous sûr de vouloir retirer le réseau \(network.networkName) des favoris ?"
        let n = removeNetworkFavoriteLinesCount
        guard n > 0 else { return message }
        if n == 1 {
            return message + " Vous avez 1 ligne en favori sur ce réseau ; elle sera retirée avec le réseau."
        }
        return message + " Vous avez \(n) lignes en favori sur ce réseau ; elles seront retirées avec le réseau."
    }

    // MARK: - Change network tip

    private var changeNetworkTipCallout: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Image(systemName: "arrowtriangle.up.fill")
                .font(.system(size: 9))
                .foregroundStyle(Color(.secondarySystemBackground))
                .padding(.trailing, 14)

            HStack(spacing: 10) {
                Image(systemName: "arrow.2.circlepath")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Changer de réseau")
                        .font(.subheadline.bold())
                        .foregroundStyle(.primary)
                    Text("Appuyez ici pour revenir\nà la liste des réseaux.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(Color(.separator).opacity(0.35), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        }
    }

    private func dismissTip() {
        guard showTip else { return }
        withAnimation(.easeOut(duration: 0.2)) { showTip = false }
        hasSeenTip = true
    }

    // MARK: - Quick actions (BusConnect-RN QuickActionTile)

    /// Vert / orange défaut + cyan plan — tuiles côte à côte.
    private var defaultNetworkActionColor: Color {
        isDefaultNetwork
            ? Color(red: 1, green: 149 / 255, blue: 0)       // #FF9500
            : Color(red: 52 / 255, green: 199 / 255, blue: 89 / 255) // #34C759
    }

    private var mapActionColor: Color {
        Color(red: 0, green: 122 / 255, blue: 1) // #007AFF — accentCyan RN light
    }

    private var quickActionsRow: some View {
        HStack(spacing: 10) {
            LinesQuickActionTile(
                systemImage: isDefaultNetwork ? "star.fill" : "star",
                backgroundColor: defaultNetworkActionColor,
                title: isDefaultNetwork ? "Réseau par défaut" : "Définir par défaut",
                subtitle: isDefaultNetwork
                    ? "Utilisé à chaque ouverture"
                    : "Ouvre ce réseau au lancement",
                trailing: {
                    if isDefaultNetworkLoading {
                        ProgressView()
                            .tint(defaultNetworkActionColor.readableTextColor)
                            .scaleEffect(0.85)
                    } else if isDefaultNetwork {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(defaultNetworkActionColor.readableTextColor)
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(defaultNetworkActionColor.readableTextColor.opacity(0.82))
                    }
                },
                action: handleDefaultNetworkTap
            )
            .disabled(isDefaultNetworkLoading)
            .opacity(isDefaultNetworkLoading ? 0.72 : 1)

            if !isIDFM {
                LinesQuickActionTile(
                    systemImage: "map",
                    backgroundColor: mapActionColor,
                    title: "Plan interactif",
                    subtitle: vm.showsInitialLoading
                        ? "Chargement de la carte…"
                        : (vm.routes.isEmpty ? "Aucune ligne disponible" : "Carte et bus en direct"),
                    action: { showInteractiveMap = true }
                )
                .disabled(vm.isLoading || vm.routes.isEmpty)
                .opacity((vm.isLoading || vm.routes.isEmpty) ? 0.72 : 1)
            }
        }
    }

    private func loadDefaultNetworkStatus() async {
        guard !isDefaultNetworkLoading else { return }
        guard let userId = AuthStore.shared.currentUser?.id else {
            if isDefaultNetwork { isDefaultNetwork = false }
            return
        }
        let defaultId = try? await SupabaseService.shared.fetchDefaultNetworkId(userId: userId)
        let isDefault = SupabaseService.networkIdsMatch(defaultId, network.networkId)
        guard isDefault != isDefaultNetwork else { return }
        isDefaultNetwork = isDefault
    }

    private func handleDefaultNetworkTap() {
        guard !isDefaultNetworkLoading else { return }
        guard auth.isAuthenticated else {
            showAuthForDefaultNetwork = true
            return
        }
        if isDefaultNetwork {
            showRemoveDefaultNetworkConfirm = true
        } else {
            Task { await applyDefaultNetworkChange(setAsDefault: true) }
        }
    }

    private func applyDefaultNetworkChange(setAsDefault: Bool) async {
        guard !isDefaultNetworkLoading else { return }
        guard let userId = AuthStore.shared.currentUser?.id else { return }
        isDefaultNetworkLoading = true
        defer { isDefaultNetworkLoading = false }
        do {
            try await SupabaseService.shared.setDefaultNetworkId(
                userId: userId,
                networkId: setAsDefault ? network.networkId : nil
            )
            let defaultId = try? await SupabaseService.shared.fetchDefaultNetworkId(userId: userId)
            let verified: Bool
            if setAsDefault {
                verified = SupabaseService.networkIdsMatch(defaultId, network.networkId)
            } else {
                verified = defaultId == nil || !SupabaseService.networkIdsMatch(defaultId, network.networkId)
            }
            guard verified else {
                await loadDefaultNetworkStatus()
                showToast("Impossible de mettre à jour le réseau par défaut", success: false)
                return
            }
            isDefaultNetwork = setAsDefault
            if setAsDefault {
                NotificationCenter.default.post(name: .defaultNetworkDidChange, object: network.networkId)
                showToast("\(network.networkName) défini comme réseau par défaut", success: true)
            } else {
                NotificationCenter.default.post(name: .defaultNetworkDidChange, object: nil)
                showToast("Réseau par défaut retiré", success: true)
            }
        } catch {
            await loadDefaultNetworkStatus()
            showToast("Erreur lors de la modification", success: false)
        }
    }

    private func loadNetworkFavoriteStatus() async {
        guard let userId = AuthStore.shared.currentUser?.id else {
            if isNetworkFavorite { isNetworkFavorite = false }
            return
        }
        guard let ids = try? await SupabaseService.shared.fetchFavoriteNetworkIds(userId: userId) else { return }
        let isFavorite = ids.contains(network.networkId)
        guard isFavorite != isNetworkFavorite else { return }
        isNetworkFavorite = isFavorite
    }

    private func toggleNetworkFavorite() async {
        guard !isNetworkFavoriteToggling else { return }
        guard let userId = AuthStore.shared.currentUser?.id else { return }
        if isNetworkFavorite {
            isNetworkFavoriteToggling = true
            defer { isNetworkFavoriteToggling = false }
            let lineIds = (try? await SupabaseService.shared.fetchFavoriteLineIds(
                userId: userId,
                networkId: network.networkId
            ))
            removeNetworkFavoriteLinesCount = lineIds?.count ?? vm.favoriteRouteIds.count
            showRemoveNetworkFavoriteConfirm = true
            return
        }
        await applyNetworkFavoriteToggle(userId: userId)
    }

    private func confirmRemoveNetworkFavorite() async {
        guard isNetworkFavorite else { return }
        guard let userId = AuthStore.shared.currentUser?.id else { return }
        await applyNetworkFavoriteToggle(userId: userId)
    }

    private func applyNetworkFavoriteToggle(userId: String) async {
        guard !isNetworkFavoriteToggling else { return }
        isNetworkFavoriteToggling = true
        defer { isNetworkFavoriteToggling = false }
        do {
            if isNetworkFavorite {
                try await SupabaseService.shared.removeFavoriteNetworkAndAssociatedLines(
                    userId: userId,
                    networkId: network.networkId
                )
                isNetworkFavorite = false
                await vm.syncFavoritesFromAccount()
                showToast("Retiré des favoris", success: true)
            } else {
                try await SupabaseService.shared.addFavoriteNetwork(userId: userId, networkId: network.networkId)
                isNetworkFavorite = true
                showToast("\(network.networkName) ajouté aux favoris", success: true)
            }
            NotificationCenter.default.post(name: .favoriteNetworksDidChange, object: nil)
        } catch {
            showToast("Impossible de mettre à jour les favoris", success: false)
        }
    }


    private var networkLogoTitle: some View {
        BundleLogoImage(url: network.logoURL, maxHeight: 30, horizontalPadding: 0, verticalPadding: 0)
            .frame(maxWidth: 180)
            .overlay(alignment: .topTrailing) {
                NetworkTypeBadge(type: network.networkType, style: .card)
                    .offset(x: 4, y: -2)
            }
            .padding(.trailing, 10)
            .frame(height: 44)
    }

    private func showToast(_ message: String, success: Bool) {
        let newToast = InlineToast(message: message, isSuccess: success)
        withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
            toast = newToast
        }
        Task {
            try? await Task.sleep(nanoseconds: 1_700_000_000)
            if toast?.id == newToast.id {
                withAnimation(.easeOut(duration: 0.22)) {
                    toast = nil
                }
            }
        }
    }

    private func toastView(_ toast: InlineToast) -> some View {
        HStack(spacing: 10) {
            Image(systemName: toast.isSuccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 17))
                .foregroundStyle(toast.isSuccess ? .green : .orange)
            Text(toast.message)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.18), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
        .padding(.horizontal, 16)
    }
}

/// Attend l'apparition réelle du contrôleur sans modifier l'animation de navigation iOS.
private struct LinesScreenAppearanceObserver: UIViewControllerRepresentable {
    let onAppear: (UIViewController) -> Void
    let onDisappear: () -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.onAppear = onAppear
        controller.onDisappear = onDisappear
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onAppear = onAppear
        controller.onDisappear = onDisappear
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.onDisappear?()
    }

    final class Controller: UIViewController {
        var onAppear: ((UIViewController) -> Void)?
        var onDisappear: (() -> Void)?
        private var isVisible = false

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            isVisible = true
            // Sort du callback UIKit afin de mettre à jour l'état SwiftUI sans délai arbitraire.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isVisible else { return }
                self.onAppear?(self)
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            isVisible = false
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            onDisappear?()
        }
    }
}

private struct InlineToast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let isSuccess: Bool
}


// MARK: - Favorite star

private struct MinimalFavoriteStarButton: View {
    enum Style {
        case toolbar
        case row
    }

    let isFavorite: Bool
    var style: Style = .row
    let action: () -> Void

    private var diameter: CGFloat { style == .toolbar ? 32 : 34 }

    var body: some View {
        Button(action: action) {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .font(.system(size: style == .toolbar ? 13 : 14, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isFavorite ? Color(red: 0.98, green: 0.78, blue: 0.18) : Color(.tertiaryLabel))
                .frame(width: diameter, height: diameter)
                .background(favoriteBackground, in: Circle())
        }
        .buttonStyle(.plain)
        .contentShape(Circle())
        .animation(.spring(response: 0.28, dampingFraction: 0.72), value: isFavorite)
    }

    private var favoriteBackground: some ShapeStyle {
        if isFavorite {
            Color.yellow.opacity(0.14)
        } else if style == .row {
            Color(.tertiarySystemFill).opacity(0.55)
        } else {
            Color.clear
        }
    }
}

// MARK: - Route row (grid, pleine largeur 2 colonnes)

struct RouteGridRow: View {
    let route: BusRoute
    let isLoading: Bool
    let isFavorite: Bool
    var hasDisruption: Bool = false
    let canFavorite: Bool
    let onTap: () -> Void
    let onFavoriteTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                LinesRouteBadge(
                    label: badgeLabel,
                    backgroundColor: route.badgeColor,
                    textColor: route.badgeTextColor,
                    isLoading: isLoading,
                    mode: IDFMTransportSource.badgeMode(for: route)
                )
                .overlay(alignment: .topTrailing) {
                    if hasDisruption {
                        LineDisruptionDot()
                            .offset(x: 5, y: -5)
                    }
                }

                // Nom de la ligne
                VStack(alignment: .leading, spacing: 2) {
                    AdaptiveMarqueeText(
                        text: route.routeLongName ?? route.displayName,
                        textStyle: .subheadline,
                        fontWeight: .medium,
                        foregroundStyle: .primary,
                        lineHeight: 20
                    )
                    .layoutPriority(1)

                    if let desc = route.routeDesc, !desc.isEmpty {
                        AdaptiveMarqueeText(
                            text: desc,
                            textStyle: .caption2,
                            foregroundStyle: Color(.tertiaryLabel),
                            lineHeight: 14,
                            edgeFadeWidth: 8,
                            scrollSpeed: 26
                        )
                        .layoutPriority(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Actions droite
                HStack(spacing: 8) {
                    if canFavorite {
                        MinimalFavoriteStarButton(isFavorite: isFavorite, action: onFavoriteTap)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(.tertiaryLabel))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

    }

    private var badgeLabel: String {
        if IDFMTransportSource.matches(route.networkId) { return IDFMTransportSource.badgeLabel(for: route) }
        if let short = route.routeShortName?.trimmingCharacters(in: .whitespacesAndNewlines), !short.isEmpty {
            return short
        }
        return route.displayName
    }
}

// MARK: - Route row (legacy, kept for compatibility)

struct RouteRow: View {
    let route: BusRoute
    let isLoading: Bool
    let isFavorite: Bool
    var hasDisruption: Bool = false
    let canFavorite: Bool
    let onTap: () -> Void
    let onFavoriteTap: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            lineBadge

            VStack(alignment: .leading, spacing: 2) {
                AdaptiveMarqueeText(
                    text: route.routeLongName ?? route.displayName,
                    textStyle: .subheadline,
                    fontWeight: .medium,
                    foregroundStyle: .primary,
                    lineHeight: 20
                )
                .layoutPriority(1)

                if let desc = route.routeDesc, !desc.isEmpty {
                    AdaptiveMarqueeText(
                        text: desc,
                        textStyle: .caption2,
                        foregroundStyle: Color(.tertiaryLabel),
                        lineHeight: 14,
                        edgeFadeWidth: 8,
                        scrollSpeed: 26
                    )
                    .layoutPriority(1)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            if canFavorite {
                MinimalFavoriteStarButton(isFavorite: isFavorite, action: onFavoriteTap)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }

    private var lineBadge: some View {
        LinesRouteBadge(
            label: badgeLabel,
            backgroundColor: route.badgeColor,
            textColor: route.badgeTextColor,
            isLoading: isLoading,
            mode: IDFMTransportSource.badgeMode(for: route)
        )
        .overlay(alignment: .topTrailing) {
            if hasDisruption {
                LineDisruptionDot()
                    .offset(x: 5, y: -5)
            }
        }
    }

    private var badgeLabel: String {
        if IDFMTransportSource.matches(route.networkId) { return IDFMTransportSource.badgeLabel(for: route) }
        if let short = route.routeShortName?.trimmingCharacters(in: .whitespacesAndNewlines), !short.isEmpty {
            return short
        }
        return route.displayName
    }
}

// MARK: - Route badge

enum RouteBadgeMetrics {
    /// Aligné BusConnect-RN `RouteBadge` size `favorite` : largeur fixe 52×26.
    static let width: CGFloat = 52
    static let height: CGFloat = 26
    static let horizontalPadding: CGFloat = 1.5
    static let cornerRadius: CGFloat = 6
}

struct LinesRouteBadge: View {
    let label: String
    let backgroundColor: Color
    let textColor: Color
    var isLoading: Bool = false
    var mode: String? = nil

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: RouteBadgeMetrics.cornerRadius, style: .continuous)
    }

    var body: some View {
        ZStack {
            shape.fill(backgroundColor)

            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .tint(textColor)
            } else {
                RouteBadgeContent(
                    text: label,
                    textColor: UIColor(textColor),
                    mode: mode,
                    inset: RouteBadgeMetrics.horizontalPadding
                )
                .frame(width: RouteBadgeMetrics.width, height: RouteBadgeMetrics.height)
            }
        }
        .frame(width: RouteBadgeMetrics.width, height: RouteBadgeMetrics.height)
        .clipShape(shape)
    }
}

/// Pastille rouge "!" posée en superposition sur un badge de ligne.
/// Dessinée explicitement (cercle rouge + "!" blanc) pour rester lisible
/// quel que soit le contexte (toolbar colorée, badge blanc, dark mode…).
struct LineDisruptionDot: View {
    var size: CGFloat = 16

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.red)
                .frame(width: size, height: size)

            Text("!")
                .font(.system(size: size * 0.62, weight: .black, design: .rounded))
                .foregroundColor(.white)
        }
        .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
    }
}

// MARK: - ViewModel

struct LinesRouteSection: Identifiable {
    let id: String
    let title: String
    let routes: [BusRoute]
}

/// Prépare les libellés de recherche une fois par catalogue, puis classe en un
/// passage les lignes visibles. Les rendus SwiftUI ne reparcourent pas le catalogue.
struct LinesCatalogueIndex {
    struct BusGroup: Identifiable {
        let id: String
        let title: String
        let count: Int
    }

    private struct Entry {
        let route: BusRoute
        let category: IDFMTransportCategory?
        let busGroupId: String?
        let searchableValues: [String]
    }

    private let entries: [Entry]
    private let isIDFM: Bool
    let transportCategories: [IDFMTransportCategory]
    let transportCounts: [IDFMTransportCategory: Int]
    let transportPreviews: [IDFMTransportCategory: [BusRoute]]
    let busGroups: [BusGroup]

    init(routes: [BusRoute] = [], isIDFM: Bool = false) {
        self.isIDFM = isIDFM
        var categories = Set<IDFMTransportCategory>()
        var counts: [IDFMTransportCategory: Int] = [:]
        var previews: [IDFMTransportCategory: [BusRoute]] = [:]
        var groups: [String: (name: String?, count: Int)] = [:]
        entries = routes.map { route in
            let category = isIDFM ? IDFMTransportSource.category(for: route) : nil
            if let category {
                categories.insert(category)
                counts[category, default: 0] += 1
                if previews[category, default: []].count < 3 {
                    previews[category, default: []].append(route)
                }
            }
            let group = category == .bus ? Self.busGroup(for: route) : nil
            if let group {
                let count = (groups[group.id]?.count ?? 0) + 1
                groups[group.id] = (groups[group.id]?.name ?? group.name, count)
            }
            return Entry(
                route: route, category: category, busGroupId: group?.id,
                searchableValues: [route.routeShortName, route.routeLongName, route.routeDesc, route.displayName, category?.title,
                                   category == .bus ? route.agencyId : nil,
                                   category == .bus ? route.agencyName : nil]
                    .compactMap { $0 }.map(Self.normalized)
            )
        }
        transportCategories = IDFMTransportCategory.allCases.filter { categories.contains($0) }
        transportCounts = counts
        transportPreviews = previews
        busGroups = groups.sorted { lhs, rhs in
            // Display operator names; only the stable GTFS ID is used for
            // grouping so identically named agencies do not merge.
            if lhs.key == "unassigned" { return false }
            if rhs.key == "unassigned" { return true }
            if (lhs.value.name == nil) != (rhs.value.name == nil) { return lhs.value.name != nil }
            let comparison = (lhs.value.name ?? "").compare(rhs.value.name ?? "",
                options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
            return comparison == .orderedSame ? lhs.key < rhs.key : comparison == .orderedAscending
        }.map {
            BusGroup(id: $0.key, title: $0.value.name ?? "Agence non renseignée", count: $0.value.count)
        }
    }

    func sections(
        search: String,
        selectedCategory: IDFMTransportCategory?,
        favoriteRouteIds: Set<String> = [],
        groupingFavorites: Bool = true,
        busGroupId: String? = nil
    ) -> [LinesRouteSection] {
        let query = Self.normalized(search.trimmingCharacters(in: .whitespacesAndNewlines))
        var favorites: [String: [BusRoute]] = [:]
        var others: [String: [BusRoute]] = [:]
        for entry in entries {
            if isIDFM, let selectedCategory, entry.category != selectedCategory { continue }
            // Searching a mode always searches all its lines, even after opening
            // an agency. The group is only a browsing aid, never line identity.
            if isIDFM, selectedCategory == .bus, query.isEmpty,
               let busGroupId, busGroupId != "all", entry.busGroupId != busGroupId { continue }
            if !query.isEmpty, !entry.searchableValues.contains(where: { $0.contains(query) }) { continue }
            let key = entry.category?.id ?? "lines"
            if groupingFavorites && favoriteRouteIds.contains(entry.route.routeId) {
                favorites[key, default: []].append(entry.route)
            } else {
                others[key, default: []].append(entry.route)
            }
        }
        if !isIDFM {
            let favoriteRoutes = favorites["lines"] ?? []
            let otherTitle = groupingFavorites ? (favoriteRoutes.isEmpty ? "Lignes" : "Autres lignes") : ""
            return [
                LinesRouteSection(id: "favorites", title: "Mes lignes favorites", routes: favoriteRoutes),
                LinesRouteSection(id: "lines", title: otherTitle, routes: others["lines"] ?? [])
            ].filter { !$0.routes.isEmpty }
        }
        let favoriteSections = transportCategories.compactMap { category -> LinesRouteSection? in
            guard let routes = favorites[category.id] else { return nil }
            return LinesRouteSection(id: "favorites-\(category.id)", title: "Mes favoris · \(category.title)", routes: routes)
        }
        let otherSections = transportCategories.compactMap { category -> LinesRouteSection? in
            guard let routes = others[category.id] else { return nil }
            return LinesRouteSection(id: "lines-\(category.id)", title: category.title, routes: routes)
        }
        return favoriteSections + otherSections
    }

    private static func busGroup(for route: BusRoute) -> (id: String, name: String?) {
        guard let agencyId = route.agencyId,
              !agencyId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ("unassigned", nil)
        }
        let name = route.agencyName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ("agency:\(agencyId)", name.flatMap { $0.isEmpty ? nil : $0 })
    }

    private static func normalized(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
    }
}

/// Le même filtre de modes pour l'exploration et l'ajout d'un trajet favori.
struct IDFMTransportFilter: View {
    let categories: [IDFMTransportCategory]
    @Binding var selection: IDFMTransportCategory?
    var allTitle = "Tous"

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                modeButton(title: allTitle, symbol: "square.grid.2x2", category: nil)
                ForEach(categories, id: \.id) { category in
                    modeButton(title: category.title, symbol: category.symbol, category: category)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mode de transport")
    }

    private func modeButton(title: String, symbol: String, category: IDFMTransportCategory?) -> some View {
        let isSelected = selection == category
        return Button { selection = category } label: {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .background(isSelected ? Color.accentColor : Color(.secondarySystemGroupedBackground), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

@MainActor
final class LinesViewModel: ObservableObject {
    let networkId: String
    let networkType: String?
    /// `nil` tant que le réseau n’est pas tranché (Cityway vs GTFS).
    @Published var usesCitywayMap: Bool? = nil
    @Published var routes: [BusRoute] = [] {
        didSet {
            guard IDFMTransportSource.matches(networkId), oldValue != routes else { return }
            catalogueIndex = LinesCatalogueIndex(routes: routes, isIDFM: true)
            if let category = selectedTransportCategory, !catalogueIndex.transportCategories.contains(category) {
                selectedTransportCategory = nil
            }
            if let group = selectedBusGroupId, group != "all", !catalogueIndex.busGroups.contains(where: { $0.id == group }) {
                selectedBusGroupId = nil
            }
            rebuildRouteSections()
        }
    }
    @Published var favoriteRouteIds: Set<String> = [] {
        didSet { if oldValue != favoriteRouteIds { rebuildRouteSections() } }
    }
    @Published var search = "" {
        didSet { if oldValue != search { rebuildRouteSections() } }
    }
    @Published var selectedTransportCategory: IDFMTransportCategory? {
        didSet {
            if oldValue != selectedTransportCategory {
                selectedBusGroupId = nil
                rebuildRouteSections()
            }
        }
    }
    @Published var selectedBusGroupId: String? {
        didSet { if oldValue != selectedBusGroupId { rebuildRouteSections() } }
    }
    @Published private var idfmRouteSections: [LinesRouteSection] = []
    private var catalogueIndex = LinesCatalogueIndex()
    private var routeLoadGeneration = 0
    private var idfmFavoriteRead: (id: UUID, userId: String, revision: Int, task: Task<[String], Error>)?
    private var idfmFavoriteRevision = 0
    @Published var isLoading = true
    @Published private(set) var hasLoadedRoutes = false
    @Published var error: String? = nil

    /// Before the first successful catalogue, an empty array means pending,
    /// not an empty network. Cancellation must not turn it into an empty result.
    var showsInitialLoading: Bool {
        routes.isEmpty && (isLoading || (!hasLoadedRoutes && error == nil))
    }

    // Navigation
    @Published var loadingRouteId: String? = nil
    @Published var selectedRoute: BusRoute? = nil
    @Published var directions: [RouteDirection]? = nil
    @Published var singleDirection: RouteDirection? = nil
    @Published var goToDirections = false
    @Published var goDirectlyToTimetable = false

    var filteredFavoriteRoutes: [BusRoute] {
        if IDFMTransportSource.matches(networkId) {
            return idfmRouteSections.filter { $0.id.hasPrefix("favorites") }.flatMap(\.routes)
        }
        return routes.filter { favoriteRouteIds.contains($0.routeId) && matchesSearch($0) }
    }

    var filteredOtherRoutes: [BusRoute] {
        if IDFMTransportSource.matches(networkId) {
            return idfmRouteSections.filter { !$0.id.hasPrefix("favorites") }.flatMap(\.routes)
        }
        return routes.filter { !favoriteRouteIds.contains($0.routeId) && matchesSearch($0) }
    }

    var transportCategories: [IDFMTransportCategory] { catalogueIndex.transportCategories }
    var transportCounts: [IDFMTransportCategory: Int] { catalogueIndex.transportCounts }
    var transportPreviews: [IDFMTransportCategory: [BusRoute]] { catalogueIndex.transportPreviews }
    var busGroups: [LinesCatalogueIndex.BusGroup] { catalogueIndex.busGroups }

    var routeSections: [LinesRouteSection] {
        if IDFMTransportSource.matches(networkId) { return idfmRouteSections }
        let favorites = filteredFavoriteRoutes
        let others = filteredOtherRoutes
        return [
            LinesRouteSection(id: "favorites", title: "Mes lignes favorites", routes: favorites),
            LinesRouteSection(id: "lines", title: favorites.isEmpty ? "Lignes" : "Autres lignes", routes: others)
        ].filter { !$0.routes.isEmpty }
    }

    private func rebuildRouteSections() {
        guard IDFMTransportSource.matches(networkId) else { return }
        idfmRouteSections = catalogueIndex.sections(
            search: search, selectedCategory: selectedTransportCategory, favoriteRouteIds: favoriteRouteIds,
            busGroupId: selectedBusGroupId
        )
    }

    init(networkId: String, networkType: String? = nil) {
        self.networkId = networkId
        self.networkType = networkType
        if GTFSAppSource.isEnabled(networkId: networkId) {
            usesCitywayMap = false
        } else if IDFMTransportSource.matches(networkId) {
            usesCitywayMap = true
        } else if InstantSystemNetworkSource.source(forTumNetworkId: networkId) != nil
            || IleviaTrafficSource.matches(tumNetworkId: networkId) {
            usesCitywayMap = false
        } else if CitywaySDHLineResolver.matchesCitywayNetworkType(networkType) {
            usesCitywayMap = true
        } else {
            Task { await self.resolveCitywayRouting() }
        }
    }

    private func resolveCitywayRouting() async {
        if usesCitywayMap != nil { return }
        usesCitywayMap = await LineScheduleRoutingCache.shared.usesCitywayMap(
            networkId: networkId,
            networkType: networkType
        )
    }

    private func matchesSearch(_ route: BusRoute) -> Bool {
        guard !normalizedSearch.isEmpty else { return true }
        let q = normalizedSearch
        let candidates: [String] = [
            route.routeShortName, route.routeLongName, route.routeDesc, route.displayName
        ].compactMap { $0 }
        return candidates.contains {
            $0.folding(options: .diacriticInsensitive, locale: .current).lowercased().contains(q)
        }
    }

    private var normalizedSearch: String {
        search.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .diacriticInsensitive, locale: .current).lowercased()
    }

    func load(force: Bool = false) async {
        guard force || routes.isEmpty else { return }
        routeLoadGeneration &+= 1
        let generation = routeLoadGeneration
        isLoading = true
        error = nil
        defer {
            if generation == routeLoadGeneration { isLoading = false }
        }
        async let idfmFavorites: Void = syncIDFMFavoritesIfNeeded()
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                usesCitywayMap = false
                let fetched = try await GTFSAppDataService.shared.routes(networkId: networkId)
                try Task.checkCancellation()
                guard !Task.isCancelled, generation == routeLoadGeneration else { return }
                routes = BusRouteDisplaySort.sortedForDisplay(fetched.filter(BusRouteDisplaySort.isRouteVisible))
            } else if IDFMTransportSource.matches(networkId) {
                if let cached = await IDFMTransportService.shared.cachedRoutes(), !cached.isEmpty {
                    guard !Task.isCancelled, generation == routeLoadGeneration else { return }
                    routes = cached
                    hasLoadedRoutes = true
                    isLoading = false
                }
                let refreshed = try await IDFMTransportService.shared.routes()
                guard !Task.isCancelled, generation == routeLoadGeneration else { return }
                routes = refreshed
            } else if await BusScheduleService.shared.supportsStorage(networkId: networkId) {
                let index = try await BusScheduleService.shared.loadRoutesIndex(networkId: networkId)
                guard !Task.isCancelled, generation == routeLoadGeneration else { return }
                routes = BusRouteDisplaySort.sortedForDisplay(
                    index.routes
                        .map { BusRoute(storageEntry: $0, networkId: networkId) }
                        .filter(BusRouteDisplaySort.isRouteVisible)
                )
            } else {
                let fetched: [BusRoute] = try await SupabaseService.shared.fetch(
                    from: "routes",
                    query: ["network_id": "eq.\(networkId)"],
                    order: "route_short_name"
                )
                guard !Task.isCancelled, generation == routeLoadGeneration else { return }
                routes = BusRouteDisplaySort.sortedForDisplay(fetched.filter(BusRouteDisplaySort.isRouteVisible))
            }
            guard generation == routeLoadGeneration else { return }
            hasLoadedRoutes = true
            await resolveCitywayRouting()
            if !IDFMTransportSource.matches(networkId) { await syncFavoritesFromAccount() }
        } catch {
            guard generation == routeLoadGeneration else { return }
            if !(error is CancellationError), (error as? URLError)?.code != .cancelled,
               !IDFMTransportSource.matches(networkId) || routes.isEmpty {
                self.error = error.localizedDescription
            }
        }
        guard generation == routeLoadGeneration else { return }
        isLoading = false
        await idfmFavorites
    }

    private func syncIDFMFavoritesIfNeeded() async {
        guard IDFMTransportSource.matches(networkId) else { return }
        await syncFavoritesFromAccount()
    }

    func syncFavoritesFromAccount() async {
        guard let userId = AuthStore.shared.currentUser?.id else {
            favoriteRouteIds = []
            if IDFMTransportSource.matches(networkId) {
                idfmFavoriteRead?.task.cancel()
                idfmFavoriteRead = nil
            }
            return
        }
        if IDFMTransportSource.matches(networkId) {
            let pending: (id: UUID, userId: String, revision: Int, task: Task<[String], Error>)
            if let existing = idfmFavoriteRead, existing.userId == userId,
               existing.revision == idfmFavoriteRevision {
                pending = existing
            } else {
                let networkId = self.networkId
                pending = (UUID(), userId, idfmFavoriteRevision, Task {
                    try await SupabaseService.shared.fetchFavoriteLineIds(userId: userId, networkId: networkId)
                })
                idfmFavoriteRead = pending
            }
            defer { if idfmFavoriteRead?.id == pending.id { idfmFavoriteRead = nil } }
            if let ids = try? await pending.task.value,
               AuthStore.shared.currentUser?.id == userId,
               idfmFavoriteRevision == pending.revision {
                favoriteRouteIds = Set(ids)
            }
            return
        }
        do {
            let ids = try await SupabaseService.shared.fetchFavoriteLineIds(userId: userId, networkId: networkId)
            favoriteRouteIds = Set(ids)
        } catch {
            // On garde l'UI disponible même si le fetch favoris échoue.
        }
    }

    struct FavoriteToggleResult {
        let isSuccess: Bool
        let message: String
        /// `true` lorsque l’utilisateur vient d’ajouter une ligne en favori (le réseau est alors aussi favori).
        let didAddLineFavorite: Bool
    }

    func toggleFavorite(_ route: BusRoute) async -> FavoriteToggleResult? {
        guard let userId = AuthStore.shared.currentUser?.id else {
            return FavoriteToggleResult(
                isSuccess: false,
                message: "Connectez-vous pour gérer vos favoris",
                didAddLineFavorite: false
            )
        }
        let routeId = route.routeId
        if IDFMTransportSource.matches(networkId) { idfmFavoriteRevision &+= 1 }
        let displayName = route.routeShortName ?? route.displayName
        let wasFavorite = favoriteRouteIds.contains(routeId)

        if wasFavorite {
            favoriteRouteIds.remove(routeId)
        } else {
            favoriteRouteIds.insert(routeId)
        }

        do {
            if wasFavorite {
                try await SupabaseService.shared.removeFavoriteLine(
                    userId: userId,
                    networkId: networkId,
                    lineId: routeId
                )
                NotificationCenter.default.post(name: .favoriteNetworksDidChange, object: nil)
                return FavoriteToggleResult(
                    isSuccess: true,
                    message: "Ligne \(displayName) retirée des favoris",
                    didAddLineFavorite: false
                )
            } else {
                try await SupabaseService.shared.addFavoriteNetworkIfNeeded(userId: userId, networkId: networkId)
                try await SupabaseService.shared.addFavoriteLine(
                    userId: userId,
                    networkId: networkId,
                    lineId: routeId,
                    lineName: route.routeShortName ?? route.displayName,
                    lineColor: route.routeColor
                )
                NotificationCenter.default.post(name: .favoriteNetworksDidChange, object: nil)
                return FavoriteToggleResult(
                    isSuccess: true,
                    message: "Ligne \(displayName) ajoutée aux favoris",
                    didAddLineFavorite: true
                )
            }
        } catch {
            // Revert optimiste en cas d'échec API
            if wasFavorite {
                favoriteRouteIds.insert(routeId)
            } else {
                favoriteRouteIds.remove(routeId)
            }
            return FavoriteToggleResult(
                isSuccess: false,
                message: "Impossible de mettre à jour les favoris",
                didAddLineFavorite: false
            )
        }
    }

    func selectRoute(_ route: BusRoute, networkType: String? = nil) async {
        let publishedGTFS: Bool
        do { publishedGTFS = try await GTFSAppSource.resolve(networkId: networkId) }
        catch { self.error = error.localizedDescription; return }
        guard loadingRouteId == nil else { return }
        loadingRouteId = route.routeId
        if publishedGTFS { usesCitywayMap = false }
        if IDFMTransportSource.matches(networkId), !publishedGTFS {
            defer { loadingRouteId = nil }
            let names = await CitywayLineScheduleService.shared.directionNames(
                networkId: networkId,
                routeShortName: route.routeShortName ?? route.routeId,
                routeId: route.routeId
            )
            guard !Task.isCancelled else { return }
            Task {
                await CitywayLineScheduleService.shared.prefetch(
                    networkId: networkId,
                    routeShortName: route.routeShortName ?? route.routeId,
                    routeId: route.routeId
                )
            }
            let dirs = names.keys.sorted().compactMap { id -> RouteDirection? in
                guard let name = names[id] else { return nil }
                return RouteDirection(directionId: id - 1, terminusNames: [name])
            }
            selectedRoute = route
            if dirs.count == 1 {
                singleDirection = dirs.first
                goDirectlyToTimetable = true
            } else {
                directions = dirs.isEmpty
                    ? [RouteDirection(directionId: 0, terminusNames: ["Aller"]),
                       RouteDirection(directionId: 1, terminusNames: ["Retour"])]
                    : dirs
                goToDirections = true
            }
            return
        }
        if !publishedGTFS {
            Task {
                await CitywayLineScheduleService.shared.prefetch(
                    networkId: networkId,
                    routeShortName: route.routeShortName ?? route.routeId,
                    routeId: route.routeId
                )
            }
            Task {
                _ = await CitywayLineScheduleService.shared.directionNames(
                    networkId: networkId,
                    routeShortName: route.routeShortName ?? route.routeId,
                    routeId: route.routeId
                )
            }
        }
        do {
            let dirs: [RouteDirection]
            if publishedGTFS {
                dirs = try await GTFSAppDataService.shared.directions(networkId: networkId, routeId: route.routeId)
            } else {
                dirs = try await SupabaseService.shared.rpc(
                    "get_route_directions",
                    params: ["route_id_param": route.routeId, "network_id_param": networkId]
                )
            }
            try Task.checkCancellation()
            selectedRoute = route
            if dirs.count == 1 {
                singleDirection = dirs.first
                await Task.yield()
                goDirectlyToTimetable = true
            } else {
                directions = dirs.isEmpty
                    ? [
                        RouteDirection(directionId: 0, terminusNames: [IDFMTransportSource.matches(networkId) ? "Aller" : "Direction 0"]),
                        RouteDirection(directionId: 1, terminusNames: [IDFMTransportSource.matches(networkId) ? "Retour" : "Direction 1"])
                    ]
                    : dirs
                goToDirections = true
            }
        } catch {
            self.error = error.localizedDescription
        }
        loadingRouteId = nil
    }
}

// MARK: - Alertes conditionnelles (style React AlerteConditionnelle)

private struct ConditionalAlertBannerCard: View {
    let alert: ConditionalAlert
    let isExpanded: Bool
    let onToggle: () -> Void
    let onContactSupport: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var icon: ConditionalAlertIcon {
        ConditionalAlertFormatting.icon(for: alert.icon)
    }

    private var accent: Color { alert.alertColor }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: onToggle) {
                HStack(spacing: 12) {
                    Image(systemName: icon.systemImage)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(accent)

                    Text(alert.nom)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(accent)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 6) {
                        Text(isExpanded ? "Voir -" : "Voir +")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(accent)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(accent)
                            .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 16) {
                    Rectangle()
                        .fill(accent.opacity(0.18))
                        .frame(height: 1)

                    Text(alert.description)
                        .font(.subheadline)
                        .foregroundStyle(colorScheme == .dark ? Color(white: 0.85) : Color(white: 0.15))
                        .fixedSize(horizontal: false, vertical: true)
                        .lineSpacing(4)

                    Button(action: onContactSupport) {
                        HStack(spacing: 8) {
                            Image(systemName: "bubble.left.and.bubble.right")
                                .font(.subheadline)
                            Text("Contacter le support")
                                .font(.subheadline.weight(.semibold))
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(
                            LinearGradient(
                                colors: [accent, accent.opacity(0.87)],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .shadow(color: accent.opacity(0.35), radius: 4, y: 2)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(AlertStyleHelpers.conditionalGradient(for: accent, colorScheme: colorScheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(accent, lineWidth: 2)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: accent.opacity(0.18), radius: 8, y: 4)
        .overlay {
            AlertShimmerOverlay()
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Bandeau alerte réseau (style React AlertBanner)

// MARK: - Quick action tile (BusConnect-RN QuickActionTile)

/// Tuile colorée avec icône watermark — défaut réseau / plan interactif.
private struct LinesQuickActionTile: View {
    let systemImage: String
    let backgroundColor: Color
    let title: String
    let subtitle: String
    var trailing: AnyView? = nil
    let action: () -> Void

    private var textColor: Color { backgroundColor.readableTextColor }

    init(
        systemImage: String,
        backgroundColor: Color,
        title: String,
        subtitle: String,
        action: @escaping () -> Void
    ) {
        self.systemImage = systemImage
        self.backgroundColor = backgroundColor
        self.title = title
        self.subtitle = subtitle
        self.trailing = nil
        self.action = action
    }

    init<Trailing: View>(
        systemImage: String,
        backgroundColor: Color,
        title: String,
        subtitle: String,
        @ViewBuilder trailing: () -> Trailing,
        action: @escaping () -> Void
    ) {
        self.systemImage = systemImage
        self.backgroundColor = backgroundColor
        self.title = title
        self.subtitle = subtitle
        self.trailing = AnyView(trailing())
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                // Watermark icône (bas-droite, légèrement tournée)
                Image(systemName: systemImage)
                    .font(.system(size: 46, weight: .bold))
                    .foregroundStyle(textColor.opacity(0.16))
                    .rotationEffect(.degrees(-16))
                    .offset(x: 8, y: 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13, weight: .heavy))
                        .tracking(-0.2)
                        .foregroundStyle(textColor)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .multilineTextAlignment(.leading)
                    Text(subtitle)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(textColor.opacity(0.78))
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(.trailing, 22)

                Group {
                    if let trailing {
                        trailing
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(textColor.opacity(0.82))
                    }
                }
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 58, maxHeight: 64, alignment: .leading)
            .background(backgroundColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - News carousel bannières (BusConnect-RN NetworkBannerNewsFeed)

private struct NetworkBannerNewsFeed: View {
    let alerts: [NetworkBannerAlert]
    let attachments: [Int: [NetworkBannerAlertAttachment]]
    let reactions: [Int: NetworkBannerReactionSummary]
    let networkName: String
    let onTap: (NetworkBannerAlert) -> Void

    @State private var currentIndex: Int = 0
    private let timer = Timer.publish(every: 4, on: .main, in: .common).autoconnect()
    private let bannerHeight: CGFloat = 84

    private var currentAlert: NetworkBannerAlert? {
        guard alerts.indices.contains(currentIndex) else { return nil }
        return alerts[currentIndex]
    }

    private var currentReaction: NetworkBannerReactionSummary? {
        guard let id = currentAlert?.id else { return nil }
        return reactions[id]
    }

    var body: some View {
        VStack(spacing: 8) {
            VStack(spacing: 0) {
                // En-tête carte
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color(.label))
                    Text("Informations sur le réseau \(networkName)")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color(.label))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(.secondarySystemGroupedBackground))
                .overlay(alignment: .bottom) {
                    Divider()
                }

                TabView(selection: $currentIndex) {
                    ForEach(Array(alerts.enumerated()), id: \.element.id) { index, alert in
                        let fg = NetworkBannerContrast.text(on: alert.bannerColor)
                        let title = NetworkBannerAlertFormatting.displayTitle(alert.nom)
                            .uppercased(with: Locale(identifier: "fr_FR"))
                        let description = NetworkBannerAlertFormatting.plainMessage(alert.message)
                        let hasAttachments = !(attachments[alert.id]?.isEmpty ?? true)

                        Button { onTap(alert) } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(title)
                                        .font(.system(size: 17, weight: .heavy))
                                        .tracking(0.3)
                                        .foregroundStyle(fg)
                                        .lineLimit(1)
                                    if !description.isEmpty {
                                        Text(description)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(fg.opacity(0.9))
                                            .lineLimit(2)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                if hasAttachments {
                                    Image(systemName: "paperclip")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(fg.opacity(0.75))
                                }

                                Image(systemName: "chevron.right")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(fg.opacity(0.65))
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                            .background(alert.bannerColor)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .tag(index)
                        .accessibilityLabel(Text(title))
                        .accessibilityHint(Text("Afficher le détail de l'alerte"))
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(height: bannerHeight)

                if let alert = currentAlert {
                    NetworkBannerReactionTeaser(
                        summary: currentReaction ?? NetworkBannerReactionSummary(comments: []),
                        onTap: { onTap(alert) }
                    )
                }
            }
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 0))

            if alerts.count > 1 {
                HStack(spacing: 12) {
                    ForEach(0..<alerts.count, id: \.self) { i in
                        Button {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                                currentIndex = i
                            }
                        } label: {
                            Capsule()
                                .fill(i == currentIndex
                                      ? Color(.label).opacity(0.85)
                                      : Color(.tertiaryLabel).opacity(0.55))
                                .frame(width: i == currentIndex ? 44 : 16, height: 16)
                                .animation(.spring(response: 0.3, dampingFraction: 0.7), value: currentIndex)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Alerte \(i + 1)")
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .onReceive(timer) { _ in
            guard alerts.count > 1 else { return }
            withAnimation(.easeInOut(duration: 0.35)) {
                currentIndex = (currentIndex + 1) % alerts.count
            }
        }
        .onChange(of: alerts.count) { _ in
            if currentIndex >= alerts.count {
                currentIndex = 0
            }
        }
    }
}

/// Sous-bloc social sous une news : « Jean D. a réagi ».
private struct NetworkBannerReactionTeaser: View {
    let summary: NetworkBannerReactionSummary
    let onTap: () -> Void

    private let barHeight: CGFloat = 44
    private let avatarSize: CGFloat = 22

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                leadingIcon
                    .frame(width: 40, height: avatarSize, alignment: .leading)

                Text(summary.headline)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(.secondaryLabel))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(summary.count > 0
                   ? (summary.count == 1 ? "1 réaction" : "\(summary.count) réactions")
                   : " ")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(.tertiaryLabel))
                    .opacity(summary.count > 0 ? 1 : 0)
                    .fixedSize()

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(.tertiaryLabel))
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: barHeight, maxHeight: barHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .frame(height: barHeight)
        .background(Color(.secondarySystemGroupedBackground))
        .overlay(alignment: .top) {
            Divider()
        }
        .accessibilityLabel(summary.headline)
        .accessibilityHint("Voir les commentaires")
    }

    @ViewBuilder
    private var leadingIcon: some View {
        if summary.count > 0 {
            overlappingAvatars
        } else {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(.secondaryLabel))
                .frame(width: avatarSize, height: avatarSize)
                .background(Color(.tertiarySystemFill), in: Circle())
        }
    }

    private var overlappingAvatars: some View {
        HStack(spacing: -8) {
            ForEach(Array(summary.previewAvatarURLs.enumerated()), id: \.offset) { index, url in
                NetworkBannerCommentAvatar(
                    image: nil,
                    url: url,
                    initials: avatarInitial(at: index),
                    size: avatarSize
                )
                .overlay(Circle().stroke(Color(.secondarySystemGroupedBackground), lineWidth: 1.5))
                .zIndex(Double(3 - index))
            }
        }
    }

    private func avatarInitial(at index: Int) -> String {
        guard summary.previewNames.indices.contains(index) else { return "?" }
        return String(summary.previewNames[index].prefix(1)).uppercased()
    }
}

// MARK: - Détail alerte (style blog BusConnect-RN)

private struct NetworkBannerAlertDetailView: View {
    let networkName: String
    let siblingAlerts: [NetworkBannerAlert]
    let attachmentsById: [Int: [NetworkBannerAlertAttachment]]

    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var admin = AdminPermissionsStore.shared
    @State private var currentAlert: NetworkBannerAlert
    @State private var attachments: [NetworkBannerAlertAttachment]
    @State private var relatedAlert: NetworkBannerAlert?
    @State private var pdfSheet: PDFSheetItem?
    @State private var imageSheet: ImageSheetItem?
    @State private var comments: [NetworkBannerAlertComment] = []
    @State private var isLoadingComments = false
    @State private var isPostingComment = false
    @State private var commentDraft = ""
    @State private var commentError: String?
    @State private var showAuthForComment = false
    @State private var showAuthViewForComment = false
    @State private var commentPendingDelete: NetworkBannerAlertComment?
    @State private var isDeletingComment = false
    @FocusState private var isCommentFieldFocused: Bool

    init(
        alert: NetworkBannerAlert,
        networkName: String,
        siblingAlerts: [NetworkBannerAlert],
        attachmentsById: [Int: [NetworkBannerAlertAttachment]]
    ) {
        self.networkName = networkName
        self.siblingAlerts = siblingAlerts
        self.attachmentsById = attachmentsById
        _currentAlert = State(initialValue: alert)
        _attachments = State(initialValue: attachmentsById[alert.id] ?? [])
    }

    private var accent: Color { currentAlert.bannerColor }
    private var accentForeground: Color { NetworkBannerContrast.text(on: accent) }
    /// Navbar claire/sombre selon le contraste du bandeau (comme TimetableView).
    private var navBarScheme: ColorScheme {
        accentForeground.isDarkForContrast ? .light : .dark
    }
    private var title: String { NetworkBannerAlertFormatting.displayTitle(currentAlert.nom) }
    private var paragraphs: [String] { NetworkBannerAlertFormatting.messageParagraphs(currentAlert.message) }
    private var readingTime: String? { NetworkBannerAlertFormatting.readingTimeLabel(currentAlert.message) }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                hero

                VStack(spacing: 24) {
                    articleCard
                    commentsSection
                    if let related = relatedAlert {
                        seeAlsoSection(related)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, -18)
                .padding(.bottom, 40)
            }
        }
        .scrollContentBackground(.hidden)
        // Accent sous la navbar pour combler la bande blanche entre header et hero.
        .background {
            VStack(spacing: 0) {
                accent
                    .frame(height: 400)
                Color(.systemGroupedBackground)
            }
            .ignoresSafeArea()
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle("")
        .toolbarBackground(accent, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(navBarScheme, for: .navigationBar)
        .tint(accentForeground)
        .sheet(item: $pdfSheet) { item in
            CachedPDFViewer(remoteURL: item.url, title: item.title)
        }
        .sheet(item: $imageSheet) { item in
            RemoteImageViewer(remoteURL: item.url)
        }
        .sheet(isPresented: $showAuthViewForComment) {
            NavigationStack { AuthView() }
                .rgpdBannerOverlay()
        }
        .authRequiredAlert(
            isPresented: $showAuthForComment,
            message: "Connectez-vous pour réagir à cette information.",
            onSignIn: { showAuthViewForComment = true },
            onRegister: { showAuthViewForComment = true }
        )
        .alert("Supprimer ce commentaire ?", isPresented: Binding(
            get: { commentPendingDelete != nil },
            set: { if !$0 { commentPendingDelete = nil } }
        )) {
            Button("Supprimer", role: .destructive) {
                if let comment = commentPendingDelete {
                    Task { await deleteComment(comment) }
                }
            }
            Button("Annuler", role: .cancel) {
                commentPendingDelete = nil
            }
        } message: {
            Text("Cette action est définitive.")
        }
        .task(id: currentAlert.id) {
            relatedAlert = siblingAlerts.filter { $0.id != currentAlert.id }.randomElement()
            commentDraft = ""
            commentError = nil
            async let attachmentsLoad: Void = loadAttachmentsForCurrentAlert()
            async let commentsLoad: Void = loadComments()
            _ = await (attachmentsLoad, commentsLoad)
        }
        .onChange(of: auth.isAuthenticated) { isAuth in
            if isAuth { commentError = nil }
        }
        .task(id: auth.currentUser?.id) {
            guard let userId = auth.currentUser?.id else { return }
            await admin.load(userId: userId, modtools: auth.profile?.modtools)
        }
    }

    /// ADM minimum : accès admin (rôle ADM / permissions / modtools).
    private var canModerateComments: Bool {
        admin.hasAdminAccess
    }

    /// L'auteur peut supprimer ses commentaires ; un ADM peut supprimer n'importe lequel.
    private func canDeleteComment(_ comment: NetworkBannerAlertComment) -> Bool {
        if canModerateComments { return true }
        guard let userId = auth.currentUser?.id else { return false }
        return comment.userId == userId
    }

    private func loadAttachmentsForCurrentAlert() async {
        if let cached = attachmentsById[currentAlert.id], !cached.isEmpty {
            attachments = cached
            return
        }
        attachments = (try? await NetworkBannerAlertsService.loadAttachments(alertReseauId: currentAlert.id)) ?? []
    }

    private func loadComments() async {
        isLoadingComments = true
        defer { isLoadingComments = false }
        do {
            comments = try await NetworkBannerAlertsService.loadComments(alertReseauId: currentAlert.id)
        } catch {
            comments = []
        }
    }

    private func submitComment() async {
        guard !isPostingComment else { return }
        guard auth.isAuthenticated, let userId = auth.currentUser?.id else {
            showAuthForComment = true
            return
        }
        let trimmed = commentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let profile = auth.profile
        let firstName = profile?.firstName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedFirst = firstName.isEmpty
            ? (profile?.email.components(separatedBy: "@").first ?? "Utilisateur")
            : firstName

        isPostingComment = true
        commentError = nil
        defer { isPostingComment = false }
        do {
            try await NetworkBannerAlertsService.postComment(
                alertReseauId: currentAlert.id,
                body: trimmed,
                userId: userId,
                firstName: resolvedFirst,
                lastInitial: profile?.publicLastInitial,
                avatarUrl: profile?.avatarUrl
            )
            commentDraft = ""
            isCommentFieldFocused = false
            await loadComments()
        } catch {
            commentError = "Impossible de publier le commentaire. Réessayez."
        }
    }

    private func deleteComment(_ comment: NetworkBannerAlertComment) async {
        guard !isDeletingComment else { return }
        isDeletingComment = true
        defer {
            isDeletingComment = false
            commentPendingDelete = nil
        }
        do {
            try await NetworkBannerAlertsService.deleteComment(id: comment.id)
            comments.removeAll { $0.id == comment.id }
        } catch {
            commentError = "Impossible de supprimer le commentaire."
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .bold))
                Text("ALERTE RÉSEAU")
                    .font(.system(size: 11, weight: .heavy))
                    .tracking(0.8)
            }
            .foregroundStyle(accentForeground)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(accentForeground.opacity(0.14), in: Capsule())

            Text(title)
                .font(.system(size: 30, weight: .heavy))
                .tracking(-0.4)
                .foregroundStyle(accentForeground)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                metaItem(icon: "bus", text: networkName)
                if let date = NetworkBannerAlertFormatting.longDate(currentAlert.createdAt) {
                    metaItem(icon: "calendar", text: date)
                }
                if let readingTime {
                    metaItem(icon: "clock", text: readingTime)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 28)
        .padding(.top, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent)
    }

    private func metaItem(icon: String, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
            Text(text)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(accentForeground.opacity(0.8))
    }

    private var articleCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            if paragraphs.isEmpty {
                Text("Aucun détail supplémentaire pour cette alerte.")
                    .font(.system(size: 15))
                    .italic()
                    .foregroundStyle(Color(.secondaryLabel))
            } else {
                ForEach(Array(paragraphs.enumerated()), id: \.offset) { index, paragraph in
                    Text(paragraph)
                        .font(.system(size: 17))
                        .foregroundStyle(Color(.label))
                        .lineSpacing(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, index == 0 ? 0 : 16)
                }
            }

            if !attachments.isEmpty {
                attachmentsBlock
                    .padding(.top, 28)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
                .shadow(color: .black.opacity(0.06), radius: 12, y: 4)
        )
    }

    private var commentsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Rectangle().fill(Color(.separator)).frame(height: 0.5)
                Text("Commentaires")
                    .font(.system(size: 12, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(Color(.secondaryLabel))
                    .textCase(.uppercase)
                    .fixedSize()
                Rectangle().fill(Color(.separator)).frame(height: 0.5)
            }

            if isLoadingComments && comments.isEmpty {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
                .padding(.vertical, 12)
            } else if comments.isEmpty {
                Text("Soyez le premier à réagir à cette information.")
                    .font(.system(size: 14))
                    .foregroundStyle(Color(.secondaryLabel))
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(spacing: 12) {
                    ForEach(comments) { comment in
                        NetworkBannerCommentRow(
                            comment: comment,
                            accent: accent,
                            canDelete: canDeleteComment(comment),
                            onDelete: { commentPendingDelete = comment }
                        )
                    }
                }
            }

            commentComposer
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
                .shadow(color: .black.opacity(0.06), radius: 12, y: 4)
        )
    }

    @ViewBuilder
    private var commentComposer: some View {
        if auth.isAuthenticated {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    NetworkBannerCommentAvatar(
                        image: auth.cachedAvatar,
                        url: auth.profile?.avatarURL,
                        initials: auth.profile?.initials ?? "?",
                        size: 36
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(auth.profile?.publicDisplayName ?? "Vous")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color(.label))
                        Text("Votre réaction est publique")
                            .font(.system(size: 12))
                            .foregroundStyle(Color(.tertiaryLabel))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack(alignment: .bottom, spacing: 10) {
                    TextField(
                        "",
                        text: $commentDraft,
                        prompt: Text("Écrire un commentaire…")
                            .foregroundColor(Color(.tertiaryLabel)),
                        axis: .vertical
                    )
                    .font(.system(size: 15))
                    .lineLimit(1...4)
                    .focused($isCommentFieldFocused)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(.systemGroupedBackground))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color(.separator).opacity(0.5), lineWidth: 0.5)
                    )

                    Button {
                        Task { await submitComment() }
                    } label: {
                        Group {
                            if isPostingComment {
                                ProgressView()
                                    .tint(.white)
                            } else {
                                Image(systemName: "paperplane.fill")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                        }
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(
                            canSubmitComment ? accent : Color(.tertiaryLabel),
                            in: Circle()
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSubmitComment || isPostingComment)
                    .accessibilityLabel("Publier le commentaire")
                }

                if let commentError {
                    Text(commentError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(.top, 4)
        } else {
            Button {
                showAuthForComment = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "person.crop.circle.badge.plus")
                        .font(.system(size: 18, weight: .semibold))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Connectez-vous pour commenter")
                            .font(.system(size: 14, weight: .semibold))
                        Text("Un compte est requis pour réagir")
                            .font(.system(size: 12))
                            .opacity(0.85)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .opacity(0.7)
                }
                .foregroundStyle(accentForeground)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
    }

    private var canSubmitComment: Bool {
        !commentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var attachmentsBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Rectangle().fill(Color(.separator)).frame(height: 0.5)
                Text("Pièces jointes")
                    .font(.system(size: 12, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(Color(.secondaryLabel))
                    .textCase(.uppercase)
                    .fixedSize()
                Rectangle().fill(Color(.separator)).frame(height: 0.5)
            }

            ForEach(attachments) { attachment in
                Button {
                    openAttachment(attachment)
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(accent.opacity(0.14))
                                .frame(width: 44, height: 44)
                            Image(systemName: attachment.isPDF
                                  ? "doc.text.fill"
                                  : (attachment.isImage ? "photo.fill" : "doc.fill"))
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(accent)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(attachment.fileName)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color(.label))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text(attachment.isPDF ? "Document PDF" : (attachment.isImage ? "Image" : "Document"))
                                .font(.system(size: 12))
                                .foregroundStyle(Color(.tertiaryLabel))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color(.tertiaryLabel))
                    }
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color(.systemGroupedBackground))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(Color(.separator), lineWidth: 0.5)
                            )
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func seeAlsoSection(_ related: NetworkBannerAlert) -> some View {
        let relatedAccent = related.bannerColor
        let relatedTitle = NetworkBannerAlertFormatting.displayTitle(related.nom)
        let relatedExcerpt = NetworkBannerAlertFormatting.plainMessage(related.message)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Rectangle().fill(Color(.separator)).frame(height: 0.5)
                Text("Voir aussi")
                    .font(.system(size: 12, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(Color(.secondaryLabel))
                    .textCase(.uppercase)
                    .fixedSize()
                Rectangle().fill(Color(.separator)).frame(height: 0.5)
            }

            Button {
                withAnimation(.easeInOut(duration: 0.25)) {
                    currentAlert = related
                    attachments = attachmentsById[related.id] ?? []
                }
            } label: {
                HStack(spacing: 0) {
                    relatedAccent
                        .frame(width: 5)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(relatedTitle)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Color(.label))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        if !relatedExcerpt.isEmpty {
                            Text(relatedExcerpt)
                                .font(.system(size: 13))
                                .foregroundStyle(Color(.secondaryLabel))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    .padding(.vertical, 14)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color(.tertiaryLabel))
                        .padding(.trailing, 12)
                }
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                        .shadow(color: .black.opacity(0.04), radius: 8, y: 2)
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Voir aussi : \(relatedTitle)")
        }
    }

    private func openAttachment(_ attachment: NetworkBannerAlertAttachment) {
        guard let url = NetworkBannerAttachmentRules.resolvedURL(for: attachment.fileUrl) else { return }
        if attachment.isPDF {
            pdfSheet = PDFSheetItem(url: url)
        } else if attachment.isImage {
            imageSheet = ImageSheetItem(url: url)
        } else {
            pdfSheet = PDFSheetItem(url: url)
        }
    }
}

// MARK: - Commentaires news

private struct NetworkBannerCommentRow: View {
    let comment: NetworkBannerAlertComment
    let accent: Color
    var canDelete: Bool = false
    var onDelete: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            NetworkBannerCommentAvatar(
                image: nil,
                url: comment.avatarURL,
                initials: commentInitials,
                size: 36
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(comment.displayName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color(.label))
                        .lineLimit(1)
                    if let createdAt = comment.createdAt {
                        Text(NetworkBannerAlertFormatting.date(createdAt))
                            .font(.system(size: 12))
                            .foregroundStyle(Color(.tertiaryLabel))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if canDelete {
                        Button(role: .destructive) {
                            onDelete?()
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.red.opacity(0.85))
                                .frame(width: 28, height: 28)
                                .background(Color.red.opacity(0.1), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Supprimer le commentaire")
                    }
                }

                Text(comment.body)
                    .font(.system(size: 15))
                    .foregroundStyle(Color(.label))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.systemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(accent.opacity(0.12), lineWidth: 1)
        )
    }

    private var commentInitials: String {
        let first = comment.authorFirstName.first.map(String.init) ?? ""
        let last = (comment.authorLastInitial ?? "").first.map(String.init) ?? ""
        let value = (first + last).uppercased()
        return value.isEmpty ? "?" : value
    }
}

private struct NetworkBannerCommentAvatar: View {
    let image: UIImage?
    let url: URL?
    let initials: String
    var size: CGFloat = 36

    var body: some View {
        ZStack {
            Circle()
                .fill(Color(.tertiarySystemFill))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if let url {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let img):
                        img.resizable().scaledToFill()
                    case .failure:
                        initialsLabel
                    case .empty:
                        ProgressView().scaleEffect(0.7)
                    @unknown default:
                        initialsLabel
                    }
                }
            } else {
                initialsLabel
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    private var initialsLabel: some View {
        Text(String(initials.prefix(2)))
            .font(.system(size: size * 0.34, weight: .bold, design: .rounded))
            .foregroundStyle(Color(.secondaryLabel))
    }
}

private struct NetworkBannerMarqueeText: View {
    let text: String
    let color: Color
    let isExpanded: Bool

    private var usesMarquee: Bool {
        !isExpanded && text.count >= 25
    }

    var body: some View {
        Group {
            if isExpanded {
                Text(text)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(color)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if !usesMarquee {
                Text(text)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(color)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TimelineView(.animation(minimumInterval: 1 / 60, paused: false)) { context in
                    NetworkBannerMarqueeLoop(
                        text: text,
                        color: color,
                        time: context.date.timeIntervalSinceReferenceDate
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22, alignment: .leading)
        .clipped()
    }
}

private struct NetworkBannerMarqueeLoop: View {
    let text: String
    let color: Color
    let time: TimeInterval

    @State private var loopWidth: CGFloat = 0
    private let duration: Double = 20
    private let edgeFadeWidth: CGFloat = 24

    var body: some View {
        GeometryReader { geo in
            let shouldScroll = loopWidth > geo.size.width

            Group {
                if shouldScroll {
                    let progress = time.truncatingRemainder(dividingBy: duration) / duration
                    let offset = -CGFloat(progress) * (loopWidth / 2)

                    HStack(spacing: 0) {
                        loopContent
                        loopContent
                    }
                    .offset(x: offset)
                } else {
                    Text(text)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(color)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
            .mask {
                if shouldScroll {
                    NetworkBannerMarqueeEdgeMask(fadeWidth: edgeFadeWidth)
                } else {
                    Rectangle().fill(Color.black)
                }
            }
            .clipped()
        }
        .frame(maxWidth: .infinity, minHeight: 22, maxHeight: 22)
        .background(
            loopContent
                .fixedSize()
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: MarqueeLoopWidthKey.self, value: proxy.size.width)
                    }
                )
                .hidden()
        )
        .onPreferenceChange(MarqueeLoopWidthKey.self) { loopWidth = $0 ?? 0 }
    }

    private var loopContent: some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(color)
            Text("•")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(color.opacity(0.6))
            Text(text)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(color)
            Text("•")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(color.opacity(0.6))
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// Masque alpha : fondu gauche et droit sur le texte défilant (indépendant de la couleur du bandeau).
private struct NetworkBannerMarqueeEdgeMask: View {
    let fadeWidth: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            LinearGradient(
                colors: [.clear, .black],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: fadeWidth)
            Rectangle().fill(Color.black)
            LinearGradient(
                colors: [.black, .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: fadeWidth)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct MarqueeLoopWidthKey: PreferenceKey {
    static var defaultValue: CGFloat?
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        if let next = nextValue() { value = next }
    }
}

private enum AlertStyleHelpers {
    static func conditionalGradient(for accent: Color, colorScheme: ColorScheme) -> LinearGradient {
        let opacity: (CGFloat, CGFloat, CGFloat) = colorScheme == .dark
            ? (0.2, 0.12, 0.2)
            : (0.1, 0.05, 0.1)
        return LinearGradient(
            colors: [
                accent.opacity(opacity.0),
                accent.opacity(opacity.1),
                accent.opacity(opacity.2)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

/// Shell léger avant `TimetableView` (ligne à 1 direction) — évite freeze iOS 18 au push.
private struct TimetableLazyScreen: View {
    let route: BusRoute
    let direction: RouteDirection
    @State private var showTimetable = false

    private var headerColor: Color { route.color.darken(by: 0.16) }
    private var navBarScheme: ColorScheme {
        headerColor.readableTextColor.isDarkForContrast ? .light : .dark
    }

    var body: some View {
        Group {
            if showTimetable {
                TimetableView(
                    route: route,
                    directionId: direction.directionId,
                    directionName: direction.displayName,
                    preloadedDirections: [direction]
                )
            } else {
                ZStack {
                    Color(.systemGroupedBackground).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView().tint(headerColor)
                        Text("Ouverture des horaires…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Text(route.displayName)
                            .font(.system(size: 18, weight: .black, design: .rounded))
                            .foregroundStyle(headerColor)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 4)
                            .frame(minWidth: 72)
                            .background(.white, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
                .toolbarBackground(headerColor, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbarColorScheme(navBarScheme, for: .navigationBar)
            }
        }
        .task {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            showTimetable = true
        }
    }
}

/// Écran intermédiaire : la navigation push reste fluide, la carte lourde monte après.
private struct NetworkInteractiveMapLoader: View {
    let network: BusNetwork
    let routes: [BusRoute]
    @State private var showMap = false

    var body: some View {
        Group {
            if showMap {
                NetworkInteractiveMapView(network: network, routes: routes)
            } else {
                ZStack {
                    Color(.systemGroupedBackground).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("Ouverture du plan…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .navigationTitle("Plan interactif")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .task {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            showMap = true
        }
    }
}

private struct AlertShimmerOverlay: View {
    @State private var shimmerOffset: CGFloat = -200

    var body: some View {
        LinearGradient(
            colors: [.clear, Color.white.opacity(0.12), .clear],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(width: 120)
        .offset(x: shimmerOffset)
        .onAppear {
            withAnimation(.linear(duration: 3).repeatForever(autoreverses: false)) {
                shimmerOffset = 400
            }
        }
    }
}

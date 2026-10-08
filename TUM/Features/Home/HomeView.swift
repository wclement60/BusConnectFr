import SwiftUI

struct HomeView: View {
    /// Palette Bus Connect (alignée splash)
    private static let accentCyan = Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255)
    private static let accentPink = Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255)
    private static let brandGradient = LinearGradient(
        colors: [accentCyan, accentPink],
        startPoint: .leading,
        endPoint: .trailing
    )

    @Binding var isDarkModeEnabled: Bool
    @StateObject private var vm = HomeViewModel()
    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var connectPlus = ConnectPlusStore.shared
    @ObservedObject private var admin = AdminPermissionsStore.shared
    @ObservedObject private var notifStore = InAppNotificationStore.shared
    @ObservedObject private var router = NotificationRouter.shared
    @ObservedObject private var appUpdate = AppUpdateStore.shared
    @State private var showAuth = false
    @State private var showRegister = false
    @State private var showConnectPlusAuthPrompt = false
    @State private var showFavoriteAuthPrompt = false
    @State private var showConnectPlusPaywall = false
    @State private var showConnectPlusPromo = false
    @State private var showConnectPlusWeeklyPromo = false
    @State private var showFacebookFollowPromo = false
    @State private var showAdmin = false
    @State private var navigationPath = NavigationPath()
    /// Copie locale de la route (iOS 16 : navigationDestination(item:) indisponible).
    @State private var activeRoute: PendingRoute?
    @State private var showRouteFromNotif = false
    @State private var activeNetworkBannerNotif: PendingNetworkBanner?
    @State private var showNetworkBannerFromNotif = false
    @State private var presentedBannerNetwork: BusNetwork?
    @State private var activeWidgetStop: WidgetStopLink?
    @State private var showWidgetStop = false
    /// L'ouverture automatique ne doit jamais reprendre la main après un choix ou un retour.
    @State private var hasHandledInitialNavigation = false
    @State private var pendingDefaultNetworkBanners: [NetworkBannerAlert] = []
    @State private var pendingNetworkFavoriteRemoval: (network: BusNetwork, lineCount: Int)?
    @State private var homeSearchText = ""
    @State private var isHomeSearchActive = false
    @State private var showHomeOnboarding = false
    @State private var showWhatsNew = false
    @State private var isWhatsNewManual = false
    @State private var showInteractivePlan = false
    @State private var showItinerary = false
    @State private var showTrainSchedules = false
    @State private var showConnectPlusSupporters = false
    @State private var showNetworkRequestSupport = false
    @State private var showNetworkRequestAuthPrompt = false
    @State private var favoritesCarouselIndex = 0
    /// Stoppe l’auto-défilement dès qu’on touche le carrousel (scroll ou flèches).
    @State private var favoritesCarouselUserPaused = false
    @State private var toast: HomeInlineToast? = nil

    private var isShowingHomeSearchResults: Bool {
        isHomeSearchActive || !homeSearchTextTrimmed.isEmpty
    }

    var body: some View {
        NavigationStack(path: homeNavigationPath) {
            homeScrollContent
            .background(Color(.systemGroupedBackground))
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { homeToolbar }
            .searchable(
                text: $homeSearchText,
                isPresented: $isHomeSearchActive,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Rechercher un réseau ou une ligne"
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .overlay(alignment: .top) {
                if let toast {
                    toastView(toast)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            // Charge les réseaux une seule fois (indépendant du compte)
            .task {
                let needsLoad = vm.networksByRegion.isEmpty
                await vm.load()
                if needsLoad { redirectToDefaultIfNeeded() }
            }
            // Relancé automatiquement à chaque changement de compte (id nil = déconnecté)
            .task(id: auth.currentUser?.id) {
                if auth.isAuthenticated {
                    await vm.loadFavoriteNetworks()
                    await vm.loadDefaultNetworkId()
                    await prefetchDefaultNetworkBanners()
                    redirectToDefaultIfNeeded()
                } else {
                    vm.clearUserData()
                    pendingDefaultNetworkBanners = []
                }
            }
            .onAppear {
                guard !vm.networksByRegion.isEmpty else { return }
                redirectToDefaultIfNeeded()
            }
            .refreshable { await vm.refresh() }
            .onChange(of: auth.isAuthenticated) { _ in
                redirectToDefaultIfNeeded()
            }
            .onChange(of: isHomeSearchActive) { _, isSearching in
                if isSearching { hasHandledInitialNavigation = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: .popHomeToRoot)) { _ in
                hasHandledInitialNavigation = true
                withAnimation {
                    navigationPath = NavigationPath()
                    showAuth = false
                    showRegister = false
                    showInteractivePlan = false
                    showItinerary = false
                    showTrainSchedules = false
                    showConnectPlusPaywall = false
                    showConnectPlusSupporters = false
                }
            }
            .sheet(isPresented: $showAdmin) { AdminHomeView() }
            .navigationDestination(isPresented: $showAuth) { AuthView() }
            .navigationDestination(isPresented: $showRegister) { RegisterView() }
            .authRequiredAlert(
                isPresented: $showConnectPlusAuthPrompt,
                title: "Accédez à CONNECT+",
                message: "Connectez-vous ou créez un compte pour découvrir et vous abonner à CONNECT+.",
                icon: ConnectPlusIcon.subscription,
                accentColor: .orange,
                onSignIn: { showAuth = true },
                onRegister: { showRegister = true }
            )
            .authRequiredAlert(
                isPresented: $showFavoriteAuthPrompt,
                message: "Connectez-vous ou créez un compte pour ajouter ce réseau à vos favoris.",
                onSignIn: { showAuth = true },
                onRegister: { showRegister = true }
            )
            .authRequiredAlert(
                isPresented: $showNetworkRequestAuthPrompt,
                title: "Support",
                message: "Connectez-vous ou créez un compte pour demander l'ajout d'un réseau.",
                onSignIn: { showAuth = true },
                onRegister: { showRegister = true }
            )
            .sheet(isPresented: $showNetworkRequestSupport) {
                CreateTicketSheet(
                    initialCategory: "information",
                    initialSubject: "Demande d'ajout d'un réseau de bus"
                ) { _ in }
            }
            .navigationDestination(for: BusNetwork.self) { network in
                linesView(for: network, presentInterstitialOnOpen: true)
            }
            .alert("Retirer ce réseau ?", isPresented: Binding(
                get: { pendingNetworkFavoriteRemoval != nil },
                set: { if !$0 { pendingNetworkFavoriteRemoval = nil } }
            )) {
                Button("Retirer", role: .destructive) {
                    if let p = pendingNetworkFavoriteRemoval {
                        pendingNetworkFavoriteRemoval = nil
                        Task {
                            _ = await vm.toggleFavorite(
                                network: p.network,
                                confirmRemoveDespiteFavoriteLines: true
                            )
                            showToast("\(p.network.networkName) retiré des favoris", success: true)
                        }
                    }
                }
                Button("Annuler", role: .cancel) {
                    pendingNetworkFavoriteRemoval = nil
                }
            } message: {
                Text(networkFavoriteRemovalAlertMessage)
            }
            .modifier(HomeNotificationsModifier(
                vm: vm,
                router: router,
                showRouteFromNotif: $showRouteFromNotif,
                showNetworkBannerFromNotif: $showNetworkBannerFromNotif,
                showWidgetStop: $showWidgetStop,
                showInteractivePlan: $showInteractivePlan,
                showItinerary: $showItinerary,
                showTrainSchedules: $showTrainSchedules,
                showConnectPlusPaywall: $showConnectPlusPaywall,
                showConnectPlusSupporters: $showConnectPlusSupporters,
                showHomeOnboarding: $showHomeOnboarding,
                showWhatsNew: $showWhatsNew,
                showConnectPlusPromo: $showConnectPlusPromo,
                showConnectPlusWeeklyPromo: $showConnectPlusWeeklyPromo,
                showFacebookFollowPromo: $showFacebookFollowPromo,
                activeRoute: $activeRoute,
                activeNetworkBannerNotif: $activeNetworkBannerNotif,
                presentedBannerNetwork: $presentedBannerNetwork,
                activeWidgetStop: $activeWidgetStop,
                pendingDefaultNetworkBanners: $pendingDefaultNetworkBanners,
                presentRouteFromNotif: presentRouteFromNotificationIfNeeded,
                presentNetworkBannerFromNotif: presentNetworkBannerFromNotificationIfNeeded,
                presentWidgetStop: presentWidgetStopIfNeeded,
                redirectToDefault: redirectToDefaultIfNeeded,
                prefetchDefaultNetworkBanners: { Task { await prefetchDefaultNetworkBanners() } },
                presentConnectPlusPromo: presentConnectPlusPromoIfNeeded,
                presentConnectPlusWeeklyPromo: presentConnectPlusWeeklyPromoIfNeeded,
                presentFacebookFollowPromo: presentFacebookFollowPromoIfNeeded,
                presentWhatsNew: presentWhatsNewIfNeeded,
                isWhatsNewManual: $isWhatsNewManual,
                linesViewForBanner: { network, alertId in
                    linesView(for: network, expandedBannerAlertId: alertId)
                }
            ))
            .modifier(HomeOnboardingModifier(
                vm: vm,
                appUpdate: appUpdate,
                showHomeOnboarding: $showHomeOnboarding,
                showWhatsNew: $showWhatsNew,
                isWhatsNewManual: $isWhatsNewManual,
                showInteractivePlan: $showInteractivePlan,
                showItinerary: $showItinerary,
                showTrainSchedules: $showTrainSchedules,
                showConnectPlusPromo: $showConnectPlusPromo,
                showConnectPlusWeeklyPromo: $showConnectPlusWeeklyPromo,
                showFacebookFollowPromo: $showFacebookFollowPromo,
                presentHomeOnboarding: presentHomeOnboardingIfNeeded,
                presentWhatsNew: presentWhatsNewIfNeeded,
                presentConnectPlusPromo: presentConnectPlusPromoIfNeeded,
                presentConnectPlusWeeklyPromo: presentConnectPlusWeeklyPromoIfNeeded,
                presentFacebookFollowPromo: presentFacebookFollowPromoIfNeeded
            ))
            .trackNativeScreen(NativeAppScreen.home.path)
        }
    }

    private func presentHomeOnboardingIfNeeded(loadingFinished: Bool) {
        guard ContestRouter.shared.destination == nil else { return }
        guard loadingFinished, HomeOnboardingStore.shouldShow else { return }
        guard !appUpdate.isUpdateRequired, !appUpdate.isChecking else { return }
        guard !showHomeOnboarding, !showInteractivePlan, !showItinerary, !showTrainSchedules, router.pendingRoute == nil, router.pendingWidgetStop == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            guard ContestRouter.shared.destination == nil else { return }
            guard HomeOnboardingStore.shouldShow, !showHomeOnboarding else { return }
            guard !appUpdate.isUpdateRequired, !appUpdate.isChecking else { return }
            showHomeOnboarding = true
        }
    }

    private var isConnectPlusMember: Bool {
        connectPlus.hasConnectPlusAccess
    }

    private var connectPlusStatusLabel: some View {
        Group {
            if isConnectPlusMember {
                Label("Membre CONNECT+", systemImage: "checkmark.seal.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
            } else {
                Text("Non membre CONNECT+")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func presentWhatsNewIfNeeded(loadingFinished: Bool) {
        guard ContestRouter.shared.destination == nil else { return }
        guard loadingFinished, WhatsNewStore.shouldShow else { return }
        guard !appUpdate.isUpdateRequired, !appUpdate.isChecking else { return }
        guard !HomeOnboardingStore.shouldShow, !showHomeOnboarding else { return }
        guard !showWhatsNew, !showConnectPlusPromo, !showConnectPlusWeeklyPromo, !showFacebookFollowPromo else { return }
        guard !showInteractivePlan, !showItinerary, !showTrainSchedules else { return }
        guard router.pendingRoute == nil, router.pendingWidgetStop == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard ContestRouter.shared.destination == nil else { return }
            guard WhatsNewStore.shouldShow, !showHomeOnboarding, !showWhatsNew else { return }
            guard !appUpdate.isUpdateRequired, !appUpdate.isChecking else { return }
            isWhatsNewManual = false
            showWhatsNew = true
        }
    }

    private func presentConnectPlusPromoIfNeeded(loadingFinished: Bool) {
        guard ContestRouter.shared.destination == nil else { return }
        guard loadingFinished, ConnectPlusPromoStore.shouldShow, !isConnectPlusMember else { return }
        guard !HomeOnboardingStore.shouldShow, !showHomeOnboarding else { return }
        guard !WhatsNewStore.shouldShow, !showWhatsNew else { return }
        guard !showConnectPlusPromo, !showConnectPlusWeeklyPromo, !showFacebookFollowPromo else { return }
        guard !showInteractivePlan, !showItinerary, !showTrainSchedules else { return }
        guard router.pendingRoute == nil, router.pendingWidgetStop == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
            guard ContestRouter.shared.destination == nil else { return }
            guard ConnectPlusPromoStore.shouldShow, !isConnectPlusMember, !showHomeOnboarding, !showWhatsNew else { return }
            guard !WhatsNewStore.shouldShow else { return }
            guard !showConnectPlusPromo, !showConnectPlusWeeklyPromo, !showFacebookFollowPromo else { return }
            showConnectPlusPromo = true
        }
    }

    private func presentConnectPlusWeeklyPromoIfNeeded(loadingFinished: Bool) {
        guard ContestRouter.shared.destination == nil else { return }
        guard loadingFinished, auth.isAuthenticated, !isConnectPlusMember else { return }
        guard !ConnectPlusPromoStore.shouldShow else { return }
        guard ConnectPlusWeeklyPromoStore.shouldShow else { return }
        guard !HomeOnboardingStore.shouldShow, !showHomeOnboarding else { return }
        guard !WhatsNewStore.shouldShow, !showWhatsNew else { return }
        guard !showConnectPlusPromo, !showConnectPlusWeeklyPromo, !showFacebookFollowPromo else { return }
        guard !showInteractivePlan, !showItinerary, !showTrainSchedules else { return }
        guard router.pendingRoute == nil, router.pendingWidgetStop == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) {
            guard ContestRouter.shared.destination == nil else { return }
            guard auth.isAuthenticated, !isConnectPlusMember, !showHomeOnboarding, !showWhatsNew else { return }
            guard !WhatsNewStore.shouldShow else { return }
            guard !ConnectPlusPromoStore.shouldShow, ConnectPlusWeeklyPromoStore.shouldShow else { return }
            guard !showConnectPlusPromo, !showConnectPlusWeeklyPromo, !showFacebookFollowPromo else { return }
            showConnectPlusWeeklyPromo = true
        }
    }

    /// 1× par campagne admin, après les autres modales, avec un délai (pas dès l’ouverture).
    private func presentFacebookFollowPromoIfNeeded(loadingFinished: Bool) {
        guard ContestRouter.shared.destination == nil else { return }
        guard loadingFinished else { return }
        guard !appUpdate.isUpdateRequired, !appUpdate.isChecking else { return }
        guard !HomeOnboardingStore.shouldShow, !showHomeOnboarding else { return }
        guard !WhatsNewStore.shouldShow, !showWhatsNew else { return }
        if ConnectPlusPromoStore.shouldShow, !isConnectPlusMember { return }
        if auth.isAuthenticated, !isConnectPlusMember, ConnectPlusWeeklyPromoStore.shouldShow { return }
        guard !showConnectPlusPromo, !showConnectPlusWeeklyPromo, !showFacebookFollowPromo else { return }
        guard !showInteractivePlan, !showItinerary, !showTrainSchedules else { return }
        guard router.pendingRoute == nil, router.pendingWidgetStop == nil else { return }

        Task {
            await SpecialModalsStore.shared.refresh()
            guard ContestRouter.shared.destination == nil else { return }
            guard FacebookFollowPromoStore.shouldShow else { return }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard ContestRouter.shared.destination == nil else { return }
            guard FacebookFollowPromoStore.shouldShow else { return }
            guard !showHomeOnboarding, !showWhatsNew else { return }
            guard !WhatsNewStore.shouldShow else { return }
            if ConnectPlusPromoStore.shouldShow, !isConnectPlusMember { return }
            if auth.isAuthenticated, !isConnectPlusMember, ConnectPlusWeeklyPromoStore.shouldShow { return }
            guard !showConnectPlusPromo, !showConnectPlusWeeklyPromo, !showFacebookFollowPromo else { return }
            guard !showInteractivePlan, !showItinerary, !showTrainSchedules else { return }
            guard !appUpdate.isUpdateRequired else { return }
            showFacebookFollowPromo = true
        }
    }

    private var homeSearchTextTrimmed: String {
        homeSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var homeScrollContent: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(spacing: 28) {
                    Color.clear
                        .frame(height: 0)
                        .id("homeScrollTop")

                    if !isShowingHomeSearchResults {
                        ContestHomeBanner()
                            .padding(.horizontal, 20)

                        headerSection

                        ConnectPlusMembershipCard(
                            style: .homeBanner,
                            onRequestLogin: { showAuth = true },
                            onRequestRegister: { showRegister = true },
                            onGuestTap: { showConnectPlusAuthPrompt = true }
                        )

                        AdBannerPlacement(adUnitID: Config.admobHomeBannerAdUnitID)

                        if !vm.activeAlerts.isEmpty {
                            alertsBanner
                        }

                        if auth.isAuthenticated && !vm.favoriteNetworks.isEmpty {
                            favoritesSection
                        }
                    }

                    networksSection
                }
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: homeSearchText) { _, newValue in
                vm.scheduleGlobalLineSearch(query: newValue)
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    scrollProxy.scrollTo("homeScrollTop", anchor: .top)
                }
            }
            .onChange(of: isShowingHomeSearchResults) { _, _ in
                // Les résultats restent en tête sans déplacer la liste à chaque réponse réseau.
                scrollProxy.scrollTo("homeScrollTop", anchor: .top)
            }
        }
    }

    private var networkGroupsForHomeSearch: [(region: String, networks: [BusNetwork])] {
        let q = homeSearchTextTrimmed
        guard !q.isEmpty else {
            return isHomeSearchActive ? vm.networksByRegion : vm.displayedGroups
        }
        let ql = q.folding(options: .diacriticInsensitive, locale: .current).lowercased()
        return vm.networksByRegion.compactMap { group in
            let nets = group.networks.filter { network in
                let nn = network.networkName.folding(options: .diacriticInsensitive, locale: .current).lowercased()
                let an = network.agencyName.folding(options: .diacriticInsensitive, locale: .current).lowercased()
                return nn.contains(ql) || an.contains(ql)
            }
            return nets.isEmpty ? nil : (region: group.region, networks: nets)
        }
    }

    private var homeSearchShowsEmptyState: Bool {
        guard !homeSearchTextTrimmed.isEmpty else { return false }
        guard !vm.globalLineSearchLoading else { return false }
        let hasNetworks = networkGroupsForHomeSearch.contains { !$0.networks.isEmpty }
        let hasLines = !vm.globalLineSearchResults.isEmpty
        return !hasNetworks && !hasLines
    }

    private var networkFavoriteRemovalAlertMessage: String {
        guard let p = pendingNetworkFavoriteRemoval else {
            return ""
        }
        let n = p.lineCount
        let word = n == 1 ? "ligne" : "lignes"
        return "Êtes-vous sûr de vouloir retirer le réseau \(p.network.networkName) des favoris ? Vous avez \(n) \(word) en favori sur ce réseau ; elles seront retirées avec le réseau."
    }

    private func handleNetworkFavoriteToggle(_ network: BusNetwork) {
        guard auth.isAuthenticated else {
            showFavoriteAuthPrompt = true
            return
        }
        Task {
            let wasFavorite = vm.favoriteNetworkIds.contains(network.networkId)
            let outcome = await vm.toggleFavorite(network: network)
            switch outcome {
            case .completed:
                if wasFavorite {
                    showToast("\(network.networkName) retiré des favoris", success: true)
                } else {
                    showToast("\(network.networkName) ajouté aux favoris", success: true)
                }
            case .needsConfirmation(let net, let count):
                pendingNetworkFavoriteRemoval = (net, count)
            }
        }
    }

    private func showToast(_ message: String, success: Bool) {
        let newToast = HomeInlineToast(message: message, isSuccess: success)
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

    private func toastView(_ toast: HomeInlineToast) -> some View {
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

    private func presentRouteFromNotificationIfNeeded() {
        guard let route = router.pendingRoute, !showRouteFromNotif else { return }
        hasHandledInitialNavigation = true
        activeRoute = route
        router.pendingRoute = nil
        showRouteFromNotif = true
    }

    private func presentNetworkBannerFromNotificationIfNeeded() {
        guard let pending = router.pendingNetworkBanner, !showNetworkBannerFromNotif else { return }
        guard let network = vm.networksByRegion.flatMap(\.networks).first(where: {
            SupabaseService.networkIdsMatch($0.networkId, pending.networkId)
        }) else { return }

        activeNetworkBannerNotif = pending
        presentedBannerNetwork = network
        router.pendingNetworkBanner = nil
        hasHandledInitialNavigation = true
        showNetworkBannerFromNotif = true
    }

    private func presentWidgetStopIfNeeded() {
        guard let stop = router.pendingWidgetStop, !showWidgetStop else { return }
        hasHandledInitialNavigation = true
        activeWidgetStop = stop
        router.pendingWidgetStop = nil
        showWidgetStop = true
    }

    private var homeNavigationPath: Binding<NavigationPath> {
        Binding(
            get: { navigationPath },
            set: { path in
                // SwiftUI pilote aussi ce binding lors du geste de retour interactif.
                if !path.isEmpty { hasHandledInitialNavigation = true }
                navigationPath = path
            }
        )
    }

    private func bypassDefaultNetworkRedirect() {
        hasHandledInitialNavigation = true
    }

    private func prefetchDefaultNetworkBanners() async {
        guard let networkId = vm.defaultNetworkId else {
            pendingDefaultNetworkBanners = []
            return
        }
        pendingDefaultNetworkBanners = (try? await NetworkBannerAlertsService.loadActive(networkId: networkId)) ?? []
    }

    private func linesView(
        for network: BusNetwork,
        expandedBannerAlertId: Int? = nil,
        presentInterstitialOnOpen: Bool = false
    ) -> LinesView {
        let isDefault = SupabaseService.networkIdsMatch(network.networkId, vm.defaultNetworkId)
        return LinesView(
            network: network,
            onChangeNetwork: isDefault ? bypassDefaultNetworkRedirect : nil,
            initialIsDefaultNetwork: isDefault,
            initialNetworkBannerAlerts: isDefault ? pendingDefaultNetworkBanners : [],
            initialIsNetworkFavorite: vm.favoriteNetworkIds.contains(network.networkId),
            initialExpandedNetworkBannerId: expandedBannerAlertId,
            presentInterstitialOnOpen: presentInterstitialOnOpen
        )
    }

    private func redirectToDefaultIfNeeded() {
        guard !hasHandledInitialNavigation, navigationPath.isEmpty else { return }
        guard !showAuth, !showRegister, !isHomeSearchActive else { return }
        guard !showConnectPlusPaywall, !showConnectPlusSupporters, !showAdmin else { return }
        guard !HomeOnboardingStore.shouldShow, !showHomeOnboarding, !showWhatsNew, !showInteractivePlan, !showItinerary, !showTrainSchedules else { return }
        guard router.pendingRoute == nil, !showRouteFromNotif else { return }
        guard router.pendingNetworkBanner == nil, !showNetworkBannerFromNotif else { return }
        guard router.pendingWidgetStop == nil, !showWidgetStop else { return }
        guard let network = vm.defaultNetwork else { return }
        hasHandledInitialNavigation = true
        withAnimation {
            navigationPath.append(network)
        }
    }

    // MARK: - Navigation native

    @ToolbarContentBuilder
    private var homeToolbar: some ToolbarContent {
        if #available(iOS 26.0, *) {
            homeLogoToolbarItem
                .sharedBackgroundVisibility(.hidden)
        } else {
            homeLogoToolbarItem
        }

        ToolbarItemGroup(placement: .topBarTrailing) {
            if auth.isAuthenticated, admin.hasAdminAccess {
                Button {
                    showAdmin = true
                } label: {
                    Label("Administration", systemImage: "shield.lefthalf.filled")
                }
            }

            NotificationBellButton()
                .accessibilityLabel("Notifications")
                .accessibilityValue(notifStore.unreadCount == 0 ? "Aucune non lue" : "\(notifStore.unreadCount) non lues")

            Button {
                if connectPlus.canUseDarkMode {
                    isDarkModeEnabled.toggle()
                } else {
                    showConnectPlusPaywall = true
                }
            } label: {
                Label(
                    isDarkModeEnabled ? "Activer le mode clair" : "Activer le mode sombre",
                    systemImage: isDarkModeEnabled ? "sun.max" : "moon"
                )
            }

            interactivePlanButton
        }
    }

    private var homeLogoToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Image("busconnect-logo")
                .renderingMode(.original)
                .resizable()
                .scaledToFit()
                .frame(width: 112, height: 26, alignment: .leading)
                .accessibilityLabel("Bus Connect")
        }
    }

    private var interactivePlanButton: some View {
        Button {
            showInteractivePlan = true
        } label: {
            Label("Plan interactif", systemImage: "map")
        }
        .labelStyle(.iconOnly)
        .accessibilityHint("Explorez les lignes autour de vous")
    }

    // MARK: - Header

    @ViewBuilder
    private var headerSection: some View {
        if auth.isAuthenticated {
            if let profile = auth.profile {
                authenticatedHeader(profile: profile)
            } else {
                authenticatedFallbackHeader
            }
        } else {
            guestHeader
        }
    }

    private var authenticatedFallbackHeader: some View {
        let email = auth.currentUser?.email ?? RememberedAccountStore.account?.email ?? ""
        let name = greetingFirstName(fallbackEmail: email)

        return HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(greeting)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(name)
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .foregroundStyle(Self.brandGradient)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                connectPlusStatusLabel
            }
            Spacer(minLength: 8)
            EditableProfileAvatar(size: 72, onConnectPlusBadgeTap: { showConnectPlusSupporters = true })
        }
        .padding(.horizontal, 20)
    }

    private func authenticatedHeader(profile: UserProfile) -> some View {
        let name = greetingFirstName(fallbackEmail: profile.email)

        return HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(greeting)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)

                Text(name)
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .foregroundStyle(Self.brandGradient)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                connectPlusStatusLabel
            }

            Spacer(minLength: 8)

            EditableProfileAvatar(size: 72, onConnectPlusBadgeTap: { showConnectPlusSupporters = true })
        }
        .padding(.horizontal, 20)
    }

    private var guestHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Bienvenue sur Bus Connect")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.primary)
                Text("Connectez-vous pour retrouver vos favoris et trajets sur tous vos appareils.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button {
                    showAuth = true
                } label: {
                    Text("Se connecter")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color(.systemBackground))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.primary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    showRegister = true
                } label: {
                    Text("Créer un compte")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color(.separator).opacity(0.45), lineWidth: 0.5)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 0..<12: return "Bonjour"
        case 12..<18: return "Bon après-midi"
        default: return "Bonsoir"
        }
    }

    /// Prénom uniquement (jamais le nom de famille sur l'accueil).
    private func greetingFirstName(fallbackEmail: String) -> String {
        if let first = auth.profile?.firstName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !first.isEmpty {
            return first
        }
        if let remembered = RememberedAccountStore.account?.displayName
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !remembered.isEmpty,
           let first = remembered.split(whereSeparator: \.isWhitespace).first {
            return String(first)
        }
        return fallbackEmail.components(separatedBy: "@").first ?? "Mon compte"
    }

    // MARK: - Alerts

    private var alertsBanner: some View {
        VStack(spacing: 8) {
            ForEach(vm.activeAlerts.prefix(2)) { alert in
                HStack(spacing: 12) {
                    Image(systemName: alert.alertType.icon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(alert.alertType.color)
                        .frame(width: 20)

                    Text(alert.message)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(alert.alertType.color.opacity(0.18), lineWidth: 0.5)
                        )
                )
            }
        }
        .padding(.horizontal, 20)
    }

    // MARK: - Favorite networks

    private var favoritesSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("Favoris")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)

                if vm.favoriteNetworks.count > 1 {
                    HStack(spacing: 6) {
                        favoritesCarouselArrow(systemName: "chevron.left") {
                            pauseFavoritesCarouselAutoplay()
                            moveFavoritesCarousel(by: -1)
                        }
                        favoritesCarouselArrow(systemName: "chevron.right") {
                            pauseFavoritesCarouselAutoplay()
                            moveFavoritesCarousel(by: 1)
                        }
                    }
                }

                NavigationLink {
                    FavoritesManagementView()
                } label: {
                    HStack(spacing: 2) {
                        Text("Tout voir")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.secondary)
                        Image(systemName: "chevron.forward")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 6)
                    .padding(.leading, 4)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(Array(vm.favoriteNetworks.enumerated()), id: \.element.id) { index, network in
                            // Cible de scroll : léger padding gauche à chaque changement de card.
                            Color.clear
                                .frame(width: 16)
                                .id("fav-focus-\(index)")

                            NavigationLink(value: network) {
                                FavoriteNetworkChip(
                                    network: network,
                                    onFavoriteStarTap: { handleNetworkFavoriteToggle(network) }
                                )
                            }
                            .buttonStyle(.plain)

                            if index < vm.favoriteNetworks.count - 1 {
                                Color.clear.frame(width: 12)
                            }
                        }

                        Color.clear
                            .frame(width: 16)
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 4)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { _ in pauseFavoritesCarouselAutoplay() }
                )
                .onAppear {
                    resetFavoritesCarousel(using: proxy)
                }
                .onChange(of: favoritesCarouselIndex) { newIndex in
                    withAnimation(.easeInOut(duration: 0.35)) {
                        scrollFavoritesCarousel(to: newIndex, proxy: proxy)
                    }
                }
                .onChange(of: vm.favoriteNetworks.map(\.networkId)) { _ in
                    resetFavoritesCarousel(using: proxy)
                }
                .task(id: vm.favoriteNetworks.map(\.networkId)) {
                    guard vm.favoriteNetworks.count > 1 else { return }
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    while !Task.isCancelled {
                        if favoritesCarouselUserPaused { return }
                        moveFavoritesCarousel(by: 1)
                        try? await Task.sleep(nanoseconds: 3_500_000_000)
                    }
                }
            }
        }
    }

    private func pauseFavoritesCarouselAutoplay() {
        favoritesCarouselUserPaused = true
    }

    private func scrollFavoritesCarousel(to index: Int, proxy: ScrollViewProxy) {
        proxy.scrollTo("fav-focus-\(max(index, 0))", anchor: .leading)
    }

    private func resetFavoritesCarousel(using proxy: ScrollViewProxy) {
        favoritesCarouselIndex = 0
        favoritesCarouselUserPaused = false
        DispatchQueue.main.async {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                scrollFavoritesCarousel(to: 0, proxy: proxy)
            }
        }
    }

    private func favoritesCarouselArrow(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 32, height: 32)
                .background(Color(.secondarySystemGroupedBackground), in: Circle())
                .overlay(
                    Circle().strokeBorder(Color(.separator).opacity(0.35), lineWidth: 0.5)
                )
        }
        .buttonStyle(.plain)
    }

    private func moveFavoritesCarousel(by delta: Int) {
        let count = vm.favoriteNetworks.count
        guard count > 1 else { return }
        favoritesCarouselIndex = (favoritesCarouselIndex + delta + count) % count
    }

    // MARK: - Networks

    @ViewBuilder
    private var networksSection: some View {
        VStack(spacing: 0) {
            if vm.regions.count > 1, !isShowingHomeSearchResults {
                regionChips
                    .padding(.bottom, 20)
            }

            if vm.isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Chargement des réseaux...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 48)
            } else if let err = vm.error {
                ErrorView(message: err) { Task { await vm.refresh() } }
            } else {
                LazyVStack(alignment: .leading, spacing: 28) {
                    if !homeSearchTextTrimmed.isEmpty {
                        homeLineSearchSection
                    }

                    ForEach(networkGroupsForHomeSearch, id: \.region) { group in
                        regionGroup(group)
                    }

                    if homeSearchShowsEmptyState {
                        Text("Aucun réseau ni ligne ne correspond à « \(homeSearchTextTrimmed) ».")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 24)
                            .padding(.top, 24)
                    }

                    if !isShowingHomeSearchResults {
                        networkRequestBox
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var homeLineSearchSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if vm.globalLineSearchLoading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Recherche des lignes…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
            }

            if !vm.globalLineSearchResults.isEmpty {
                Text("Lignes")
                    .font(.title3.weight(.semibold))
                    .padding(.horizontal, 20)

                VStack(spacing: 0) {
                    ForEach(vm.globalLineSearchResults) { hit in
                        NavigationLink(value: hit.route) {
                            GlobalLineSearchRow(hit: hit)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color(.separator).opacity(0.12), lineWidth: 0.5)
                )
                .padding(.horizontal, 20)
            }
        }
    }

    private var regionChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                regionChip(label: "Toutes", isSelected: vm.selectedRegion == "Toutes") {
                    vm.selectedRegion = "Toutes"
                }
                ForEach(vm.regions, id: \.self) { region in
                    regionChip(label: region, isSelected: vm.selectedRegion == region) {
                        vm.selectedRegion = region
                    }
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private func regionChip(label: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 15, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color(.systemBackground) : .secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(
                    isSelected
                        ? Color.primary
                        : Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(
                            isSelected ? Color.primary : Color(.separator).opacity(0.4),
                            lineWidth: 0.5
                        )
                )
                .animation(.easeOut(duration: 0.18), value: isSelected)
        }
        .buttonStyle(.plain)
    }

    private func regionGroup(_ group: (region: String, networks: [BusNetwork])) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            RegionBadge(regionName: group.region)

            // Grille non-lazy : LazyVGrid recyclait les cellules → logos qui « rechargent » au scroll.
            let networks = group.networks
            let rowCount = (networks.count + 1) / 2
            VStack(spacing: 12) {
                ForEach(0..<rowCount, id: \.self) { rowIndex in
                    HStack(alignment: .top, spacing: 12) {
                        networkCardLink(networks[rowIndex * 2])
                        if rowIndex * 2 + 1 < networks.count {
                            networkCardLink(networks[rowIndex * 2 + 1])
                        } else {
                            Color.clear.frame(maxWidth: .infinity)
                        }
                    }
                }
            }
        }
        .padding(.leading, 20)
        .padding(.trailing, 14)
    }

    private func networkCardLink(_ network: BusNetwork) -> some View {
        NavigationLink(value: network) {
            NetworkCard(
                network: network,
                isFavorite: vm.favoriteNetworkIds.contains(network.networkId),
                vm: vm,
                onFavoriteTap: { handleNetworkFavoriteToggle(network) }
            )
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private var networkRequestBox: some View {
        Button {
            if auth.isAuthenticated {
                showNetworkRequestSupport = true
            } else {
                showNetworkRequestAuthPrompt = true
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "bus.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Self.accentCyan)
                    .frame(width: 40, height: 40)
                    .background(Self.accentCyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text("Votre réseau n'est pas sur Bus Connect ?")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                    Text("Demandez-nous de l'ajouter via notre support.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color(.separator).opacity(0.35), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .padding(.top, 4)
    }
}

private struct HomeInlineToast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let isSuccess: Bool
}

// MARK: - Global line search row (accueil, réseaux)

struct GlobalLineSearchRow: View {
    let hit: GlobalLineSearchHit

    var body: some View {
        HStack(spacing: 8) {
            HomeLineBadge(
                label: IDFMTransportSource.matches(hit.route.networkId)
                    ? IDFMTransportSource.badgeLabel(for: hit.route) : hit.route.displayName,
                background: hit.route.badgeColor,
                foreground: hit.route.badgeTextColor,
                mode: IDFMTransportSource.badgeMode(for: hit.route)
            )

            VStack(alignment: .leading, spacing: 2) {
                if let long = hit.route.routeLongName, !long.isEmpty {
                    AdaptiveMarqueeText(
                        text: long,
                        textStyle: .subheadline,
                        fontWeight: .bold,
                        foregroundStyle: .primary,
                        lineHeight: 20,
                        edgeFadeWidth: 8,
                        mode: .bounce
                    )
                    .layoutPriority(1)
                } else {
                    Text(hit.route.displayName)
                        .font(.subheadline.bold())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                Text(hit.network.networkName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 0)

            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

/// Ligne favorite (favoris profil) — badge LinesView + route_long_name.
struct FavoriteLineRow: View {
    let line: FavoriteLine

    private var longName: String? {
        guard let name = line.routeLongName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        return name
    }

    var body: some View {
        HStack(spacing: 8) {
            LinesRouteBadge(
                label: line.badgeLabel,
                backgroundColor: line.badgeColor,
                textColor: line.badgeTextColor,
                mode: line.badgeMode
            )

            if let longName {
                AdaptiveMarqueeText(
                    text: longName,
                    textStyle: .subheadline,
                    fontWeight: .medium,
                    foregroundStyle: .primary,
                    lineHeight: 20,
                    edgeFadeWidth: 8,
                    mode: .bounce
                )
                .layoutPriority(1)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

/// Badge ligne (recherche accueil + favoris) — rectangle arrondi 48×32.
struct HomeLineBadge: View {
    let label: String
    let background: Color
    let foreground: Color
    var mode: String? = nil

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(background)
                .frame(width: 48, height: 32)
            if mode != nil {
                RouteBadgeContent(text: label, textColor: UIColor(foreground), mode: mode)
                    .frame(width: 48, height: 32)
            } else {
                Text(label)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .foregroundStyle(foreground)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, 4)
            }
        }
        .frame(width: 48)
    }
}

// MARK: - Region badge

private struct RegionBadge: View {
    let regionName: String
    @Environment(\.colorScheme) private var colorScheme

    private var titleColor: Color {
        colorScheme == .dark ? Color(.label) : .black
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(regionName)
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .foregroundStyle(titleColor)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)

            Capsule()
                .fill(titleColor.opacity(colorScheme == .dark ? 0.22 : 0.12))
                .frame(width: 36, height: 3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Favorite chip (même card que la grille)

struct FavoriteNetworkChip: View {
    let network: BusNetwork
    let onFavoriteStarTap: () -> Void

    var body: some View {
        NetworkBrandCard(
            network: network,
            isFavorite: true,
            fixedWidth: 184,
            onFavoriteTap: onFavoriteStarTap
        )
    }
}

// MARK: - Network card (grid)

struct NetworkCard: View {
    let network: BusNetwork
    let isFavorite: Bool
    @ObservedObject var vm: HomeViewModel
    let onFavoriteTap: () -> Void
    private let darkModeOverride: Bool?

    init(
        network: BusNetwork,
        isFavorite: Bool,
        vm: HomeViewModel,
        onFavoriteTap: @escaping () -> Void,
        isDarkModeEnabled: Bool? = nil
    ) {
        self.network = network
        self.isFavorite = isFavorite
        self.vm = vm
        self.onFavoriteTap = onFavoriteTap
        self.darkModeOverride = isDarkModeEnabled
    }

    var body: some View {
        NetworkBrandCard(
            network: network,
            isFavorite: isFavorite,
            darkModeOverride: darkModeOverride,
            onFavoriteTap: onFavoriteTap
        )
    }
}

/// Card réseau partagée (grille + carousel favoris).
private struct NetworkBrandCard: View {
    let network: BusNetwork
    let isFavorite: Bool
    var fixedWidth: CGFloat? = nil
    var darkModeOverride: Bool? = nil
    let onFavoriteTap: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var brandColor: Color

    init(
        network: BusNetwork,
        isFavorite: Bool,
        fixedWidth: CGFloat? = nil,
        darkModeOverride: Bool? = nil,
        onFavoriteTap: @escaping () -> Void
    ) {
        self.network = network
        self.isFavorite = isFavorite
        self.fixedWidth = fixedWidth
        self.darkModeOverride = darkModeOverride
        self.onFavoriteTap = onFavoriteTap
        // Init sans accès à colorScheme : UserDefaults en approx ; `.task` resync juste après.
        let isDark = darkModeOverride
            ?? UserDefaults.standard.bool(forKey: "isDarkModeEnabled")
        _brandColor = State(
            initialValue: NetworkBrandColor.initialCardColor(
                networkId: network.networkId,
                networkName: network.networkName,
                isDarkMode: isDark
            )
        )
    }

    private var isDark: Bool {
        darkModeOverride ?? (colorScheme == .dark)
    }

    private var textColor: Color { brandColor.readableTextColor }
    private var subtitleColor: Color { textColor.opacity(0.78) }
    private var footerLabelColor: Color { isDark ? .white : .black }
    private var starColor: Color {
        isFavorite ? NetworkBrandColor.favoriteStar : footerLabelColor
    }

    /// Second ton dérivé de la marque — dégradé fin (légèrement plus clair).
    private var brandSecondaryColor: Color {
        brandColor.lighten(by: isDark ? 0.14 : 0.18)
    }

    private var brandCardGradient: LinearGradient {
        LinearGradient(
            colors: [brandColor, brandSecondaryColor],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                BundleLogoImage(
                    url: network.logoURL,
                    maxHeight: 42,
                    horizontalPadding: 16,
                    verticalPadding: 14,
                    forceWhiteInDarkMode: true,
                    darkModeOverride: true,
                    contentAlignment: .center
                )
                .frame(maxWidth: .infinity)
                .frame(minHeight: 72)
                .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 2) {
                    AdaptiveMarqueeText(
                        text: network.networkName,
                        textStyle: .subheadline,
                        fontWeight: .heavy,
                        foregroundStyle: textColor,
                        lineHeight: 18
                    )
                    AdaptiveMarqueeText(
                        text: network.agencyName,
                        textStyle: .caption2,
                        fontWeight: .semibold,
                        foregroundStyle: subtitleColor,
                        lineHeight: 14,
                        edgeFadeWidth: 8,
                        scrollSpeed: 26
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(brandCardGradient)

            Button(action: onFavoriteTap) {
                HStack(spacing: 6) {
                    Image(systemName: isFavorite ? "star.fill" : "star")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(starColor)
                    Text(isFavorite ? "Retirer des favoris" : "Ajouter aux favoris")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(footerLabelColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(isDark ? brandColor.opacity(0.55) : Color.white.opacity(0.92))
            }
            .buttonStyle(.plain)
        }
        .frame(width: fixedWidth)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .topTrailing) {
            NetworkTypeBadge(type: network.networkType)
                .offset(x: 4, y: -4)
        }
        .padding(.top, 6)
        .padding(.trailing, 6)
        .task(id: "\(network.networkId)|\(isDark)") {
            // Cache (mémoire/disque) ou extraction sync si logo déjà décodé.
            brandColor = NetworkBrandColor.initialCardColor(
                networkId: network.networkId,
                networkName: network.networkName,
                isDarkMode: isDark
            )
            if NetworkBrandColor.cachedCardColor(
                networkId: network.networkId,
                networkName: network.networkName,
                isDarkMode: isDark
            ) != nil {
                return
            }
            // Extraction async de la couleur primaire du logo.
            brandColor = await NetworkBrandColor.resolveCardColor(
                networkId: network.networkId,
                networkName: network.networkName,
                isDarkMode: isDark
            )
        }
    }
}

// MARK: - HomeNotificationsModifier

private struct HomeNotificationsModifier<BannerView: View>: ViewModifier {
    @ObservedObject var vm: HomeViewModel
    @ObservedObject var router: NotificationRouter
    @Binding var showRouteFromNotif: Bool
    @Binding var showNetworkBannerFromNotif: Bool
    @Binding var showWidgetStop: Bool
    @Binding var showInteractivePlan: Bool
    @Binding var showItinerary: Bool
    @Binding var showTrainSchedules: Bool
    @Binding var showConnectPlusPaywall: Bool
    @Binding var showConnectPlusSupporters: Bool
    @Binding var showHomeOnboarding: Bool
    @Binding var showWhatsNew: Bool
    @Binding var showConnectPlusPromo: Bool
    @Binding var showConnectPlusWeeklyPromo: Bool
    @Binding var showFacebookFollowPromo: Bool
    @Binding var activeRoute: PendingRoute?
    @Binding var activeNetworkBannerNotif: PendingNetworkBanner?
    @Binding var presentedBannerNetwork: BusNetwork?
    @Binding var activeWidgetStop: WidgetStopLink?
    @Binding var pendingDefaultNetworkBanners: [NetworkBannerAlert]
    let presentRouteFromNotif: () -> Void
    let presentNetworkBannerFromNotif: () -> Void
    let presentWidgetStop: () -> Void
    let redirectToDefault: () -> Void
    let prefetchDefaultNetworkBanners: () -> Void
    let presentConnectPlusPromo: (Bool) -> Void
    let presentConnectPlusWeeklyPromo: (Bool) -> Void
    let presentFacebookFollowPromo: (Bool) -> Void
    let presentWhatsNew: (Bool) -> Void
    @Binding var isWhatsNewManual: Bool
    let linesViewForBanner: (BusNetwork, Int?) -> BannerView

    func body(content: Content) -> some View {
        content
            .modifier(HomeNetworkEventsModifier(
                vm: vm,
                pendingDefaultNetworkBanners: $pendingDefaultNetworkBanners,
                presentNetworkBannerFromNotif: presentNetworkBannerFromNotif,
                prefetchDefaultNetworkBanners: prefetchDefaultNetworkBanners
            ))
            .modifier(HomeRoutingModifier(
                router: router,
                showRouteFromNotif: $showRouteFromNotif,
                showNetworkBannerFromNotif: $showNetworkBannerFromNotif,
                showWidgetStop: $showWidgetStop,
                activeRoute: $activeRoute,
                activeNetworkBannerNotif: $activeNetworkBannerNotif,
                presentedBannerNetwork: $presentedBannerNetwork,
                activeWidgetStop: $activeWidgetStop,
                presentRouteFromNotif: presentRouteFromNotif,
                presentNetworkBannerFromNotif: presentNetworkBannerFromNotif,
                presentWidgetStop: presentWidgetStop
            ))
            .modifier(HomeNavigationDestinationsModifier(
                showRouteFromNotif: $showRouteFromNotif,
                showNetworkBannerFromNotif: $showNetworkBannerFromNotif,
                showWidgetStop: $showWidgetStop,
                showInteractivePlan: $showInteractivePlan,
                showItinerary: $showItinerary,
                showTrainSchedules: $showTrainSchedules,
                showConnectPlusPaywall: $showConnectPlusPaywall,
                showConnectPlusSupporters: $showConnectPlusSupporters,
                showHomeOnboarding: $showHomeOnboarding,
                showWhatsNew: $showWhatsNew,
                isWhatsNewManual: $isWhatsNewManual,
                showConnectPlusPromo: $showConnectPlusPromo,
                showConnectPlusWeeklyPromo: $showConnectPlusWeeklyPromo,
                showFacebookFollowPromo: $showFacebookFollowPromo,
                activeRoute: $activeRoute,
                activeNetworkBannerNotif: $activeNetworkBannerNotif,
                presentedBannerNetwork: $presentedBannerNetwork,
                activeWidgetStop: $activeWidgetStop,
                redirectToDefault: redirectToDefault,
                presentConnectPlusPromo: presentConnectPlusPromo,
                presentConnectPlusWeeklyPromo: presentConnectPlusWeeklyPromo,
                presentFacebookFollowPromo: presentFacebookFollowPromo,
                presentWhatsNew: presentWhatsNew,
                vm: vm,
                linesViewForBanner: linesViewForBanner
            ))
    }
}

private struct HomeNetworkEventsModifier: ViewModifier {
    @ObservedObject var vm: HomeViewModel
    @Binding var pendingDefaultNetworkBanners: [NetworkBannerAlert]
    let presentNetworkBannerFromNotif: () -> Void
    let prefetchDefaultNetworkBanners: () -> Void

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .favoriteNetworksDidChange)) { _ in
                Task { await vm.loadFavoriteNetworks() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .gtfsPublishedDataDidChange)) { _ in
                Task {
                    guard !vm.isLoading else { return }
                    await vm.refresh()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .networkDidBecomeAvailable)) { _ in
                Task { await vm.refresh() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .defaultNetworkDidChange)) { notification in
                if notification.object == nil {
                    vm.defaultNetworkId = nil
                    pendingDefaultNetworkBanners = []
                } else if let networkId = notification.object as? String {
                    vm.defaultNetworkId = networkId
                    prefetchDefaultNetworkBanners()
                } else {
                    Task {
                        await vm.loadDefaultNetworkId()
                        prefetchDefaultNetworkBanners()
                    }
                }
            }
    }
}

private struct HomeRoutingModifier: ViewModifier {
    @ObservedObject var router: NotificationRouter
    @Binding var showRouteFromNotif: Bool
    @Binding var showNetworkBannerFromNotif: Bool
    @Binding var showWidgetStop: Bool
    @Binding var activeRoute: PendingRoute?
    @Binding var activeNetworkBannerNotif: PendingNetworkBanner?
    @Binding var presentedBannerNetwork: BusNetwork?
    @Binding var activeWidgetStop: WidgetStopLink?
    let presentRouteFromNotif: () -> Void
    let presentNetworkBannerFromNotif: () -> Void
    let presentWidgetStop: () -> Void

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .popHomeToRoot)) { _ in
                showRouteFromNotif = false
                activeRoute = nil
                router.pendingRoute = nil
                showNetworkBannerFromNotif = false
                activeNetworkBannerNotif = nil
                presentedBannerNetwork = nil
                router.pendingNetworkBanner = nil
            }
            .onChange(of: showRouteFromNotif) { isShowing in
                if !isShowing {
                    activeRoute = nil
                    router.pendingRoute = nil
                }
            }
            .onChange(of: showNetworkBannerFromNotif) { isShowing in
                if !isShowing {
                    activeNetworkBannerNotif = nil
                    presentedBannerNetwork = nil
                    router.pendingNetworkBanner = nil
                }
            }
            .onChange(of: showWidgetStop) { isShowing in
                if !isShowing { activeWidgetStop = nil }
            }
            .onChange(of: router.pendingWidgetStop?.id) { _ in
                presentWidgetStop()
            }
            .onChange(of: router.pendingRoute?.id) { _ in
                presentRouteFromNotif()
            }
            .onChange(of: router.pendingNetworkBanner?.id) { _ in
                presentNetworkBannerFromNotif()
            }
            .onChange(of: router.selectedTab) { tab in
                guard tab == 0 else { return }
                presentRouteFromNotif()
                presentNetworkBannerFromNotif()
            }
            .onAppear {
                presentRouteFromNotif()
                presentWidgetStop()
                presentNetworkBannerFromNotif()
            }
            .onDisappear {}
    }
}

private struct HomeNavigationDestinationsModifier<BannerView: View>: ViewModifier {
    @Binding var showRouteFromNotif: Bool
    @Binding var showNetworkBannerFromNotif: Bool
    @Binding var showWidgetStop: Bool
    @Binding var showInteractivePlan: Bool
    @Binding var showItinerary: Bool
    @Binding var showTrainSchedules: Bool
    @Binding var showConnectPlusPaywall: Bool
    @Binding var showConnectPlusSupporters: Bool
    @Binding var showHomeOnboarding: Bool
    @Binding var showWhatsNew: Bool
    @Binding var isWhatsNewManual: Bool
    @Binding var showConnectPlusPromo: Bool
    @Binding var showConnectPlusWeeklyPromo: Bool
    @Binding var showFacebookFollowPromo: Bool
    @Binding var activeRoute: PendingRoute?
    @Binding var activeNetworkBannerNotif: PendingNetworkBanner?
    @Binding var presentedBannerNetwork: BusNetwork?
    @Binding var activeWidgetStop: WidgetStopLink?
    let redirectToDefault: () -> Void
    let presentConnectPlusPromo: (Bool) -> Void
    let presentConnectPlusWeeklyPromo: (Bool) -> Void
    let presentFacebookFollowPromo: (Bool) -> Void
    let presentWhatsNew: (Bool) -> Void
    @ObservedObject var vm: HomeViewModel
    let linesViewForBanner: (BusNetwork, Int?) -> BannerView

    func body(content: Content) -> some View {
        content
            .navigationDestination(for: BusRoute.self) { route in
                DirectRouteFlowView(
                    route: route,
                    networkType: vm.networksByRegion.flatMap(\.networks).first {
                        SupabaseService.networkIdsMatch($0.networkId, route.networkId)
                    }?.networkType
                        ?? vm.favoriteNetworks.first {
                            SupabaseService.networkIdsMatch($0.networkId, route.networkId)
                        }?.networkType
                )
            }
            .navigationDestination(isPresented: $showRouteFromNotif) {
                if let r = activeRoute {
                    RouteFromNotificationView(routeId: r.routeId, networkId: r.networkId, tripId: r.tripId)
                }
            }
            .navigationDestination(isPresented: $showNetworkBannerFromNotif) {
                if let network = presentedBannerNetwork {
                    linesViewForBanner(network, activeNetworkBannerNotif?.alertId)
                }
            }
            .navigationDestination(isPresented: $showWidgetStop) {
                if let s = activeWidgetStop {
                    StopScheduleView(
                        stopId: s.stopId,
                        stopName: s.stopName,
                        city: s.city,
                        networkId: s.networkId
                    )
                }
            }
            .navigationDestination(isPresented: $showInteractivePlan) { InteractivePlanView() }
            .navigationDestination(isPresented: $showItinerary) { ItineraryView() }
            .navigationDestination(isPresented: $showTrainSchedules) { TrainItineraryView() }
            .navigationDestination(isPresented: $showConnectPlusPaywall) { ConnectPlusView() }
            .navigationDestination(isPresented: $showConnectPlusSupporters) { ConnectPlusSupportersView() }
            .fullScreenCover(isPresented: $showHomeOnboarding, onDismiss: {
                redirectToDefault()
                presentWhatsNew(!vm.isLoading)
                presentConnectPlusPromo(!vm.isLoading)
                presentConnectPlusWeeklyPromo(!vm.isLoading)
                presentFacebookFollowPromo(!vm.isLoading)
            }) {
                HomeOnboardingView { showHomeOnboarding = false }
            }
            .overlay {
                if showWhatsNew {
                    WhatsNewOverlay(
                        isPresented: $showWhatsNew,
                        isManualPresentation: isWhatsNewManual
                    )
                } else if showConnectPlusPromo {
                    ConnectPlusPromoOverlay(isPresented: $showConnectPlusPromo) {
                        showConnectPlusPaywall = true
                    }
                } else if showConnectPlusWeeklyPromo {
                    ConnectPlusWeeklyPromoOverlay(isPresented: $showConnectPlusWeeklyPromo) {
                        showConnectPlusPaywall = true
                    }
                } else if showFacebookFollowPromo {
                    FacebookFollowPromoOverlay(isPresented: $showFacebookFollowPromo)
                }
            }
    }
}

// MARK: - HomeOnboardingModifier

private struct HomeOnboardingModifier: ViewModifier {
    @ObservedObject var vm: HomeViewModel
    @ObservedObject var appUpdate: AppUpdateStore
    @Binding var showHomeOnboarding: Bool
    @Binding var showWhatsNew: Bool
    @Binding var isWhatsNewManual: Bool
    @Binding var showInteractivePlan: Bool
    @Binding var showItinerary: Bool
    @Binding var showTrainSchedules: Bool
    @Binding var showConnectPlusPromo: Bool
    @Binding var showConnectPlusWeeklyPromo: Bool
    @Binding var showFacebookFollowPromo: Bool
    let presentHomeOnboarding: (Bool) -> Void
    let presentWhatsNew: (Bool) -> Void
    let presentConnectPlusPromo: (Bool) -> Void
    let presentConnectPlusWeeklyPromo: (Bool) -> Void
    let presentFacebookFollowPromo: (Bool) -> Void

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .showHomeOnboarding)) { _ in
                guard !appUpdate.isUpdateRequired else { return }
                showHomeOnboarding = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .showWhatsNew)) { _ in
                guard !appUpdate.isUpdateRequired else { return }
                isWhatsNewManual = true
                showWhatsNew = true
            }
            .onChange(of: appUpdate.blockingUpdate) { update in
                guard update != nil else { return }
                showHomeOnboarding = false
                showWhatsNew = false
                showFacebookFollowPromo = false
            }
            .onChange(of: appUpdate.isChecking) { checking in
                guard !checking else { return }
                presentHomeOnboarding(!vm.isLoading)
                presentWhatsNew(!vm.isLoading)
                presentFacebookFollowPromo(!vm.isLoading)
            }
            .onReceive(NotificationCenter.default.publisher(for: .showInteractivePlan)) { _ in
                showInteractivePlan = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .showItinerary)) { _ in
                showItinerary = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .showTrainSchedules)) { _ in
                showTrainSchedules = true
            }
            .onChange(of: vm.isLoading) { loading in
                let finished = !loading
                presentHomeOnboarding(finished)
                presentWhatsNew(finished)
                presentConnectPlusPromo(finished)
                presentConnectPlusWeeklyPromo(finished)
                presentFacebookFollowPromo(finished)
            }
            .onAppear {
                let finished = !vm.isLoading
                presentHomeOnboarding(finished)
                presentWhatsNew(finished)
                presentConnectPlusPromo(finished)
                presentConnectPlusWeeklyPromo(finished)
                presentFacebookFollowPromo(finished)
            }
            .onChange(of: showWhatsNew) { showing in
                guard !showing else { return }
                presentConnectPlusPromo(!vm.isLoading)
                presentConnectPlusWeeklyPromo(!vm.isLoading)
                presentFacebookFollowPromo(!vm.isLoading)
            }
            .onChange(of: showConnectPlusPromo) { showing in
                guard !showing else { return }
                presentConnectPlusWeeklyPromo(!vm.isLoading)
                presentFacebookFollowPromo(!vm.isLoading)
            }
            .onChange(of: showConnectPlusWeeklyPromo) { showing in
                guard !showing else { return }
                presentFacebookFollowPromo(!vm.isLoading)
            }
    }
}

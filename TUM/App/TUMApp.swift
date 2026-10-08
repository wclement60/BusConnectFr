import SwiftUI
import Combine

@main
struct TUMApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Cache logos distants : ancienne clé base64 tronquée → collision (tous = evolity).
        let flag = "remoteLogoDiskCache.sha256.v1"
        if !UserDefaults.standard.bool(forKey: flag) {
            LogoFileLoader.clearRemoteDiskCache()
            UserDefaults.standard.set(true, forKey: flag)
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .onChange(of: scenePhase) { phase in
            Task { @MainActor in
                switch phase {
                case .active:
                    AppReviewStore.shared.sceneDidBecomeActive()
                    await DeviceTokenService.shared.uploadCurrentToken()
                case .inactive, .background:
                    AppReviewStore.shared.sceneDidBecomeInactive()
                @unknown default:
                    break
                }
            }
        }
    }
}

struct RootView: View {
    @ObservedObject private var contests = ContestStore.shared
    @ObservedObject private var contestRouter = ContestRouter.shared
    @ObservedObject private var notifications = NotificationRouter.shared
    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var connectPlus = ConnectPlusStore.shared
    @ObservedObject private var appUpdate = AppUpdateStore.shared
    @ObservedObject private var appOpenAds = AppOpenAdManager.shared
    @ObservedObject private var network = NetworkMonitor.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var isDarkModeEnabled = UserDefaults.standard.bool(forKey: "isDarkModeEnabled")
    @State private var showSplash = true
    @State private var showUpdateOverlay = false
    @State private var presentedContest: ContestRouter.Destination?
    @State private var presentedContestID: UUID?
    @State private var isAwaitingContestDismissal = false

    private var effectiveDarkModeEnabled: Bool {
        connectPlus.canUseDarkMode && isDarkModeEnabled
    }

    /// Connect+ / profil pas encore chargés au cold start : ne pas écraser la préférence locale.
    private var isConnectPlusStatusReady: Bool {
        guard auth.isAuthenticated else { return true }
        return auth.profile != nil || connectPlus.hasCompletedInitialRefresh
    }

    var body: some View {
        mainContent
            .sheet(item: $presentedContest, onDismiss: {
                let closedID = presentedContestID
                presentedContestID = nil
                isAwaitingContestDismissal = false
                guard !showSplash, !showUpdateOverlay else { return }
                if let closedID { contestRouter.dismiss(ifMatching: closedID) }
            }) { destination in
                NavigationStack {
                    ContestsView(contestID: destination.contestID, referralCode: destination.referralCode)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Fermer") { contestRouter.dismiss(ifMatching: destination.id) }
                            }
                        }
                }
                .id(destination.id)
                .rgpdBannerOverlay()
                .preferredColorScheme(effectiveDarkModeEnabled ? .dark : .light)
            }
            .task(id: contestPresentationRequest) { await presentPendingContest() }
            .onAppear {
                contests.start()
                contests.handleScenePhase(scenePhase)
            }
            .onDisappear { contests.stop() }
            .onReceive(auth.$currentUser.map { $0?.id }.combineLatest(auth.$isAuthenticated)
                .map { userID, authenticated in ContestAccountContext(isAuthenticated: authenticated, userID: userID) }
                .removeDuplicates()) { context in
                contests.handleAccountChange(context)
            }
            .onChange(of: scenePhase) { _, phase in contests.handleScenePhase(phase) }
            .task {
                await appUpdate.checkIfNeeded()
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    _ = try? await GTFSNetworkRegistry.shared.refresh(force: true)
                    do { try await Task.sleep(nanoseconds: 300_000_000_000) }
                    catch { return }
                }
            }
            .onChange(of: appUpdate.blockingUpdate) { update in
                if update == nil {
                    showUpdateOverlay = false
                } else {
                    scheduleUpdateOverlayIfNeeded()
                }
            }
            .onChange(of: showSplash) { splash in
                guard !splash else { return }
                scheduleUpdateOverlayIfNeeded()
            }
            .onChange(of: scenePhase) { phase in
                guard phase == .active else { return }
                Task { await appUpdate.checkIfNeeded() }
                NetworkMonitor.shared.handleAppBecameActive()
                if auth.isAuthenticated, let userId = auth.currentUser?.id {
                    Task {
                        await auth.reloadProfileIfNeeded()
                        await NotificationPreferencesStore.shared.syncFromServer(userId: userId)
                        // Resync CONNECT+ App Store → compte (renouvellements ratés hors app).
                        await connectPlus.refreshStatus()
                    }
                }
                guard !showSplash else { return }
                AppOpenAdManager.shared.tryPresentIfEligible()
            }
    }

    private var contestPresentationRequest: String {
        "\(contestRouter.destination?.id.uuidString ?? "")-\(showSplash)-\(showUpdateOverlay)-\(scenePhase)"
    }

    @MainActor
    private func presentPendingContest() async {
        guard let destination = contestRouter.destination else {
            if presentedContest != nil { isAwaitingContestDismissal = true }
            presentedContest = nil
            return
        }
        guard !showSplash, !showUpdateOverlay else {
            if presentedContest != nil { isAwaitingContestDismissal = true }
            presentedContest = nil
            return
        }
        guard scenePhase == .active else { return }
        if let presentedContest {
            guard presentedContest.id != destination.id else { return }
            // Keep the old ID until onDismiss has completed; a new link must
            // never be consumed by the previous sheet's dismissal callback.
            isAwaitingContestDismissal = true
            self.presentedContest = nil
        }
        // SwiftUI cannot present a second sheet over an unrelated sheet/cover.
        // Keep the invitation pending until the user closes that screen.
        while !Task.isCancelled {
            let window = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .filter { $0.activationState == .foregroundActive }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)
            if !isAwaitingContestDismissal,
               let controller = window?.rootViewController,
               controller.presentedViewController == nil,
               !controller.isBeingDismissed, !controller.isBeingPresented {
                guard contestRouter.destination?.id == destination.id else { return }
                presentedContestID = destination.id
                presentedContest = destination
                return
            }
            do { try await Task.sleep(nanoseconds: 200_000_000) }
            catch { return }
        }
    }

    private var mainContent: some View {
        ZStack(alignment: .top) {
            MainTabView(isDarkModeEnabled: $isDarkModeEnabled)
                .environment(\.appTopBannersPlaybackEnabled,
                             !showSplash && !showUpdateOverlay && scenePhase == .active &&
                             !appOpenAds.isShowingAd && presentedContest == nil)
                .disabled(showUpdateOverlay)
                .rgpdBannerOverlay()
                .preferredColorScheme(effectiveDarkModeEnabled ? .dark : .light)
                .onAppear { reconcileDarkModePreference() }
                .onChange(of: auth.isAuthenticated) { _ in reconcileDarkModePreference() }
                .onChange(of: auth.profile?.isConnectPlus) { _ in reconcileDarkModePreference() }
                .onChange(of: connectPlus.isActive) { _ in reconcileDarkModePreference() }
                .onChange(of: connectPlus.hasCompletedInitialRefresh) { _ in reconcileDarkModePreference() }
                .onChange(of: isDarkModeEnabled) { enabled in
                    guard enabled == false || connectPlus.canUseDarkMode else {
                        enforceDarkModeAccess()
                        return
                    }
                    UserDefaults.standard.set(enabled, forKey: "isDarkModeEnabled")
                    auth.saveDarkMode(enabled: enabled)
                }
                // Quand Supabase renvoie la préférence (login ou reprise de session),
                // on l'applique uniquement si elle diffère de l'état local.
                .onReceive(auth.$serverDarkMode) { _ in
                    reconcileDarkModePreference()
                }
                .onReceive(notifications.$pendingNavigation) { nav in
                    guard let nav else { return }
                    notifications.handle(nav)
                }
                .sheet(item: $notifications.pendingPushDetail) { detail in
                    PushNotificationDetailSheet(detail: detail)
                }
                .onOpenURL { url in
                    handleDeepLink(url)
                }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    if let url = activity.webpageURL { handleDeepLink(url) }
                }
                // Dès que currentUser est disponible : sync inbox + re-sync token APNs
                // (scenePhase.active peut arriver avant que currentUser soit chargé)
                .onReceive(auth.$currentUser) { user in
                    guard let user else {
                        NativeAppTrackingStore.shared.handleUserDidSignOut()
                        return
                    }
                    NativeAppTrackingStore.shared.handleUserDidSignIn(userId: user.id)
                    Task {
                        await AppDelegate.syncInbox()
                        await DeviceTokenService.shared.uploadCurrentToken()
                    }
                }
                .onAppear {
                    NativeAppTrackingStore.shared.handleScenePhase(scenePhase)
                    NativeAppTrackingStore.shared.start()
                    NativeAppTrackingStore.shared.setCurrentTab(notifications.selectedTab)
                    GoogleAnalyticsService.shared.activateIfNeeded()
                }
                .onDisappear {
                    NativeAppTrackingStore.shared.stop()
                }
                .onChange(of: scenePhase) { phase in
                    NativeAppTrackingStore.shared.handleScenePhase(phase)
                }
                .onChange(of: notifications.selectedTab) { tab in
                    NativeAppTrackingStore.shared.setCurrentTab(tab)
                }

            if showSplash {
                SplashView(onFinished: {
                    showSplash = false
                    AppReviewStore.shared.recordLaunch()
                    AppReviewStore.shared.sceneDidBecomeActive()
                    AppOpenAdManager.shared.tryPresentIfEligible()
                })
                .zIndex(20)
            }

            if showUpdateOverlay, let update = appUpdate.blockingUpdate {
                AppUpdateRequiredOverlay(update: update) {
                    openURL(update.appStoreURL)
                }
                .zIndex(10000)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(.easeInOut(duration: 0.3), value: network.banner)
        .animation(.easeOut(duration: 0.28), value: showUpdateOverlay)
    }

    private func scheduleUpdateOverlayIfNeeded() {
        guard appUpdate.blockingUpdate != nil, !showSplash else { return }
        showUpdateOverlay = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
            guard appUpdate.blockingUpdate != nil, !showSplash else { return }
            showUpdateOverlay = true
        }
    }

    private func reconcileDarkModePreference() {
        guard isConnectPlusStatusReady else { return }

        if let serverValue = auth.serverDarkMode {
            let effective = serverValue && connectPlus.canUseDarkMode
            if effective != isDarkModeEnabled {
                isDarkModeEnabled = effective
                UserDefaults.standard.set(effective, forKey: "isDarkModeEnabled")
            }
        }

        enforceDarkModeAccess()
    }

    private func enforceDarkModeAccess() {
        guard !connectPlus.canUseDarkMode, isDarkModeEnabled else { return }
        isDarkModeEnabled = false
        UserDefaults.standard.set(false, forKey: "isDarkModeEnabled")
        auth.saveDarkMode(enabled: false)
    }

    private func handleDeepLink(_ url: URL) {
        if contestRouter.open(url) { return }
        guard url.scheme == "busconnect", url.host == "stop" else { return }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let params = Dictionary(
            (components?.queryItems ?? []).compactMap { item -> (String, String)? in
                guard let value = item.value else { return nil }
                return (item.name, value)
            },
            uniquingKeysWith: { first, _ in first }
        )
        guard let stopId = params["stopId"],
              let networkId = params["networkId"],
              let stopName = params["stopName"] else { return }
        let city = params["city"]
        notifications.selectedTab = 0
        notifications.pendingWidgetStop = WidgetStopLink(
            stopId: stopId,
            stopName: stopName,
            city: city?.isEmpty == true ? nil : city,
            networkId: networkId
        )
    }
}

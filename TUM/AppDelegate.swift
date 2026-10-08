import UIKit
import UserNotifications
import OneSignalFramework
import GoogleMobileAds
import FirebaseCore

class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private var adsSDKStarted = false

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // Delegate UN avant OneSignal (swizzling désactivé via Info.plist).
        setupLocalNotifications()
        setupOneSignal(launchOptions: launchOptions)
        GoogleAnalyticsService.configureFirebaseIfNeeded()
        Task { @MainActor in
            GoogleAnalyticsService.shared.activateIfNeeded()
        }
        if Config.adsEnabled {
            registerAdConsentObserver()
            Task { @MainActor in
                await AdConsentManager.shared.gatherConsentIfNeeded()
                setupAdMob()
            }
        }
        setupRemoteNotifications()
        // Si l'app a été ouverte en tapant une notification (depuis état tué),
        // la notification est dans launchOptions — on l'ajoute immédiatement à l'inbox
        // avant même que les vues se chargent (UserDefaults persisté).
        if let userInfo = launchOptions?[.remoteNotification] as? [AnyHashable: Any] {
            addNotificationToInbox(from: userInfo)
            DispatchQueue.main.async {
                NotificationRouter.shared.queuePushDetailFromLaunch(userInfo: userInfo)
            }
        }
        return true
    }

    /// Ajoute un payload APNs à l'inbox (synchrone via UserDefaults direct, sans passer par @MainActor).
    private func addNotificationToInbox(from userInfo: [AnyHashable: Any]) {
        // Même si l’inbox contient déjà ce texte, le tap au lancement confirme
        // que la notification a été reçue et ne doit pas être rejouée.
        MissedPushCatchUp.markSurfacedFromPushUserInfo(userInfo)
        let aps     = userInfo["aps"] as? [String: Any]
        let alert   = aps?["alert"] as? [String: Any]
        let title   = alert?["title"] as? String ?? ""
        let body    = alert?["body"] as? String ?? ""
        guard !title.isEmpty || !body.isEmpty else { return }

        let type         = userInfo["type"] as? String
        let networkId    = userInfo["network_id"] as? String
        let routeId      = userInfo["route_id"] as? String
        let tripId       = userInfo["trip_id"] as? String
        let ticketId     = (userInfo["ticket_id"] as? String).flatMap { Int($0) }
        let ticketNumber = userInfo["ticket_number"] as? String
        let bannerAlertId: Int? = {
            if let value = userInfo["alert_id"] as? String { return Int(value) }
            if let value = userInfo["alert_id"] as? Int { return value }
            return nil
        }()

        // Charge, ajoute, sauvegarde directement dans UserDefaults sans attendre @MainActor
        let key = "in_app_notifications_v1"
        var notifications = (UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([InAppNotification].self, from: $0) }) ?? []

        let alreadyExists = notifications.contains { $0.title == title && $0.body == body }
        guard !alreadyExists else { return }

        let notif = InAppNotification(title: title, body: body, type: type,
                                      networkId: networkId, routeId: routeId,
                                      tripId: tripId,
                                      ticketId: ticketId, ticketNumber: ticketNumber,
                                      bannerAlertId: bannerAlertId)
        notifications.insert(notif, at: 0)
        if let data = try? JSONEncoder().encode(Array(notifications.prefix(50))) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    // MARK: - AdMob

    private func registerAdConsentObserver() {
        NotificationCenter.default.addObserver(
            forName: .adConsentDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard AdConsentManager.shared.canShowAds else {
                    AppOpenAdManager.shared.clearPreloadedAds()
                    InterstitialAdManager.shared.clearPreloadedAds()
                    return
                }
                AppOpenAdManager.shared.clearPreloadedAds()
                InterstitialAdManager.shared.clearPreloadedAds()
                self?.setupAdMob()
            }
        }
    }

    private func setupAdMob() {
        guard AdConsentManager.shared.canShowAds else { return }

        if adsSDKStarted {
            AppOpenAdManager.shared.loadAd()
            InterstitialAdManager.shared.loadAd()
            return
        }

        adsSDKStarted = true
        let nonPersonalized = AdConsentManager.shared.usesNonPersonalizedAds
        MobileAds.shared.requestConfiguration.publisherPrivacyPersonalizationState =
            nonPersonalized ? .disabled : .enabled
        MobileAds.shared.start { _ in
            Task { @MainActor in
                AppOpenAdManager.shared.loadAd()
                InterstitialAdManager.shared.loadAd()
                AppOpenAdManager.shared.tryPresentIfEligible()
            }
        }
    }

    // MARK: - OneSignal (marketing / autres ; swizzling off → forward manuel)

    private func setupOneSignal(launchOptions: [UIApplication.LaunchOptionsKey: Any]?) {
        OneSignal.initialize(Config.oneSignalAppID, withLaunchOptions: launchOptions)
        OneSignal.Notifications.addClickListener(NotificationRouter.shared)
    }

    // MARK: - Notifications locales (annulations en foreground/background)

    private func setupLocalNotifications() {
        // Delegate pour afficher les push APNs en foreground et gérer les taps
        UNUserNotificationCenter.current().delegate = NotificationRouter.shared
        AdminTripLiveGpsStore.registerNotificationCategory()
        // Note : TripCancellationNotifier (notifications locales) n'est plus démarré
        // car les push APNs via l'Edge Function Supabase couvrent tous les cas
        // (app fermée, background et foreground via willPresent).
    }

    // MARK: - APNs (notifications push quand app fermée)

    private func setupRemoteNotifications() {
        // Ne pas afficher le prompt système au lancement : l’onboarding s’en charge.
        // Si l’utilisateur a déjà accepté (ou un statut équivalent), on ré-enregistre le token.
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                DispatchQueue.main.async {
                    UIApplication.shared.registerForRemoteNotifications()
                }
            default:
                break
            }
        }
        // Upload systématique au lancement si déjà connecté (token peut changer entre versions)
        Task { @MainActor in
            await DeviceTokenService.shared.uploadCurrentToken()
        }
    }

    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        // Swizzling OneSignal désactivé → forward manuel pour les push OneSignal éventuels.
        OneSignal.Notifications.didRegisterForRemoteNotifications(deviceToken: deviceToken)
        Task { @MainActor in
            DeviceTokenService.shared.didRegisterToken(deviceToken)
        }
    }

    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        OneSignal.Notifications.didFailToRegisterForRemoteNotifications(error: error as NSError)
        DeviceTokenService.shared.didFailToRegister(error: error)
    }

    /// Réveil background (aps content-available) : sync inbox même sans ouvrir l’app.
    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        if Self.isOneSignalPayload(userInfo) {
            OneSignal.Notifications.didReceiveRemoteNotification(
                userInfo: userInfo,
                completionHandler: completionHandler
            )
            return
        }
        MissedPushCatchUp.markSurfacedFromPushUserInfo(userInfo)
        Task {
            let before = await MainActor.run { InAppNotificationStore.shared.notifications.count }
            await AppDelegate.syncInbox()
            let after = await MainActor.run { InAppNotificationStore.shared.notifications.count }
            completionHandler(after > before ? .newData : .noData)
        }
    }

    private static func isOneSignalPayload(_ userInfo: [AnyHashable: Any]) -> Bool {
        userInfo["os_data"] != nil
            || userInfo["custom"] != nil
            || userInfo["onesignal_data"] != nil
    }

    // Quand l'app revient au premier plan : synchronise l'inbox et re-valide le token APNs.
    func applicationDidBecomeActive(_ application: UIApplication) {
        Task { await AppDelegate.syncInbox() }
        Task { @MainActor in
            GoogleAnalyticsService.shared.handleAppDidBecomeActive()
            await DeviceTokenService.shared.uploadCurrentToken()
        }
        // Ne pas clear les notifs système ici : sinon l'utilisateur a l'impression
        // de ne jamais recevoir de push (elles partent seulement dans la cloche).
    }

    /// Récupère les notifications non lues depuis Supabase et les ajoute à l'inbox local.
    /// Appelé aussi depuis TUMApp quand l'utilisateur vient de s'authentifier.
    static func syncInbox() async {
        guard let userId = await AuthStore.shared.currentUser?.id else { return }
        do {
            let rows = try await SupabaseService.shared.fetchUnreadNotifications(userId: userId)
            guard !rows.isEmpty else { return }
            await MainActor.run {
                let store = InAppNotificationStore.shared
                for row in rows.reversed() {
                    // Déduplication par supabaseId (fiable) ou titre+corps (fallback)
                    store.add(
                        supabaseId: row.id,
                        title: row.title,
                        body: row.body,
                        type: row.type,
                        networkId: row.networkId,
                        routeId: row.routeId,
                        tripId: row.tripId,
                        ticketId: row.ticketId.flatMap { Int($0) },
                        ticketNumber: row.ticketNumber,
                        bannerAlertId: row.bannerAlertId
                    )
                }
            }
            // Téléphone était éteint / push perdu → rejoue une bannière OS pour les non-lues.
            MissedPushCatchUp.scheduleAfterSync(rows: rows)
        } catch {
            print("⚠️ syncInbox error: \(error)")
        }
    }
}

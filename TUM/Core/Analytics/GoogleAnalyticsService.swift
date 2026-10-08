import Foundation
import FirebaseAnalytics
import FirebaseCore

/// Google Analytics 4 (Firebase) — même propriété que bus-connect web.
@MainActor
final class GoogleAnalyticsService {
    static let shared = GoogleAnalyticsService()

    private var isActivated = false
    private var isCollectionEnabled = false

    private init() {
        NotificationCenter.default.addObserver(
            forName: .rgpdConsentDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.activateIfNeeded()
                self?.applyConsentFromStore()
            }
        }
    }

    /// À appeler de façon synchrone dans `AppDelegate` (avant tout event).
    static func configureFirebaseIfNeeded() {
        guard hasValidFirebaseConfig else {
            print("⚠️ GA: GoogleService-Info.plist introuvable ou invalide dans le bundle.")
            return
        }
        guard FirebaseApp.app() == nil else { return }
        FirebaseApp.configure()
        #if DEBUG
        print("📊 GA: Firebase configuré (\(Config.ga4MeasurementID))")
        #endif
    }

    /// Active le service analytics (consentement + premier envoi).
    func activateIfNeeded() {
        guard FirebaseApp.app() != nil else { return }
        let firstActivation = !isActivated
        isActivated = true
        applyConsentFromStore()
        if firstActivation, isCollectionEnabled {
            NativeAppTrackingStore.shared.refreshAnalyticsScreen()
        }
    }

    func applyConsentFromStore() {
        guard isActivated, FirebaseApp.app() != nil else { return }

        let accepted = RgpdConsentStore.shared.isAccepted
        let wasEnabled = isCollectionEnabled
        isCollectionEnabled = accepted
        Analytics.setAnalyticsCollectionEnabled(accepted)

        guard accepted else {
            Analytics.setUserID(nil)
            #if DEBUG
            print("📊 GA: collecte OFF — acceptez le bandeau RGPD pour envoyer des stats")
            #endif
            return
        }

        #if DEBUG
        if !wasEnabled {
            print("📊 GA: collecte ON")
        }
        #endif

        Analytics.setUserProperty("ios", forName: "platform")
        syncUserId(AuthStore.shared.currentUser?.id)

        if !wasEnabled {
            NativeAppTrackingStore.shared.refreshAnalyticsScreen()
        }
    }

    func handleAppDidBecomeActive() {
        activateIfNeeded()
        if isCollectionEnabled {
            NativeAppTrackingStore.shared.refreshAnalyticsScreen()
        }
    }

    func syncUserId(_ userId: String?) {
        guard isActivated, isCollectionEnabled else { return }
        Analytics.setUserID(userId)
    }

    func logScreenView(_ path: String) {
        guard !path.isEmpty else { return }

        guard FirebaseApp.app() != nil else {
            #if DEBUG
            print("📊 GA skip \(path): Firebase non configuré")
            #endif
            return
        }

        activateIfNeeded()

        guard isCollectionEnabled else {
            #if DEBUG
            print("📊 GA skip \(path): RGPD non accepté")
            #endif
            return
        }

        Analytics.logEvent(AnalyticsEventScreenView, parameters: [
            AnalyticsParameterScreenName: path,
            AnalyticsParameterScreenClass: "native",
        ])
        #if DEBUG
        print("📊 GA screen_view → \(path)")
        #endif
    }

    func logEvent(_ name: String, parameters: [String: Any]? = nil) {
        guard isActivated, isCollectionEnabled else { return }
        Analytics.logEvent(name, parameters: parameters)
        #if DEBUG
        print("📊 GA event → \(name)")
        #endif
    }

    private static var hasValidFirebaseConfig: Bool {
        guard let path = Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist"),
              let dict = NSDictionary(contentsOfFile: path) as? [String: Any],
              let appId = dict["GOOGLE_APP_ID"] as? String,
              appId.hasPrefix("1:"),
              !appId.localizedCaseInsensitiveContains("REPLACE") else {
            return false
        }
        return true
    }
}

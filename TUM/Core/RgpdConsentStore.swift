import Foundation
import Combine

extension Notification.Name {
    static let rgpdConsentDidChange = Notification.Name("rgpdConsentDidChange")
    static let rgpdShowBannerRequested = Notification.Name("rgpdShowBannerRequested")
}

@MainActor
final class RgpdConsentStore: ObservableObject {
    static let shared = RgpdConsentStore()

    private enum Keys {
        static let accepted = "rgpd_banner_accepted"
        static let refused = "rgpd_banner_refused"
        static let acceptedDate = "rgpd_banner_accepted_date"
        static let showBanner = "show_rgpd_banner"
    }

    @Published private(set) var isBannerVisible = false
    @Published private(set) var showConfirmation = false
    @Published private(set) var isAccepted = false
    @Published private(set) var isRefused = false

    private init() {
        reloadConsentState()
        refreshBannerVisibility()

        NotificationCenter.default.addObserver(
            forName: .rgpdShowBannerRequested,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshBannerVisibility(forceShow: true)
            }
        }
    }

    func reloadConsentState() {
        let accepted = UserDefaults.standard.bool(forKey: Keys.accepted)
        let refused = UserDefaults.standard.bool(forKey: Keys.refused)
        isAccepted = accepted && !refused
        isRefused = refused
    }

    var acceptanceDate: Date? {
        guard let raw = UserDefaults.standard.string(forKey: Keys.acceptedDate) else { return nil }
        return ISO8601DateFormatter().date(from: raw)
    }

    func refreshBannerVisibility(forceShow: Bool = false) {
        reloadConsentState()

        let pendingShow = UserDefaults.standard.bool(forKey: Keys.showBanner)
        if pendingShow {
            UserDefaults.standard.removeObject(forKey: Keys.showBanner)
        }

        // Pendant l’onboarding, le consentement est demandé en étape dédiée (pas la bannière).
        if !forceShow && HomeOnboardingStore.shouldShow {
            isBannerVisible = false
            return
        }

        if forceShow || pendingShow {
            isBannerVisible = true
            return
        }

        isBannerVisible = !isAccepted && !isRefused
    }

    func requestShowBanner() {
        UserDefaults.standard.set(true, forKey: Keys.showBanner)
        isBannerVisible = true
        NotificationCenter.default.post(name: .rgpdShowBannerRequested, object: nil)
    }

    func accept() {
        UserDefaults.standard.set(true, forKey: Keys.accepted)
        UserDefaults.standard.set(ISO8601DateFormatter().string(from: Date()), forKey: Keys.acceptedDate)
        UserDefaults.standard.removeObject(forKey: Keys.refused)
        UserDefaults.standard.removeObject(forKey: Keys.showBanner)
        reloadConsentState()
        showConfirmation = true

        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            showConfirmation = false
            isBannerVisible = false
            NotificationCenter.default.post(name: .rgpdConsentDidChange, object: nil)
        }

        NotificationCenter.default.post(name: .rgpdConsentDidChange, object: nil)
    }

    func refuse() {
        UserDefaults.standard.set(true, forKey: Keys.refused)
        UserDefaults.standard.removeObject(forKey: Keys.accepted)
        UserDefaults.standard.removeObject(forKey: Keys.acceptedDate)
        UserDefaults.standard.removeObject(forKey: Keys.showBanner)
        reloadConsentState()
        isBannerVisible = false
        NotificationCenter.default.post(name: .rgpdConsentDidChange, object: nil)
    }

    func revokeConsent() {
        UserDefaults.standard.removeObject(forKey: Keys.accepted)
        UserDefaults.standard.removeObject(forKey: Keys.acceptedDate)
        UserDefaults.standard.removeObject(forKey: Keys.refused)
        UserDefaults.standard.removeObject(forKey: Keys.showBanner)
        reloadConsentState()
        showConfirmation = false
        isBannerVisible = true
        NotificationCenter.default.post(name: .rgpdConsentDidChange, object: nil)
    }

    func dismissBanner() {
        isBannerVisible = false
    }
}

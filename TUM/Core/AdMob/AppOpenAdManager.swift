import GoogleMobileAds
import UIKit
import Combine

/// Annonce plein écran au lancement / retour au premier plan (masquée pour CONNECT+).
@MainActor
final class AppOpenAdManager: NSObject, ObservableObject {
    static let shared = AppOpenAdManager()

    private var appOpenAd: AppOpenAd?
    private var loadTime: Date?
    private var isLoading = false
    @Published private var isShowing = false
    private var pendingPresentation = false

    private let adUnitID = Config.admobAppOpenAdUnitID
    private let adLifetime: TimeInterval = 4 * 3_600

    private override init() {
        super.init()
    }

    var isShowingAd: Bool { isShowing }

    var adsAllowed: Bool {
        AdConsentManager.shared.canShowAds
    }

    func clearPreloadedAds() {
        appOpenAd = nil
        loadTime = nil
        isLoading = false
        pendingPresentation = false
    }

    func loadAd() {
        guard adsAllowed, !isLoading, appOpenAd == nil else { return }

        isLoading = true
        AppOpenAd.load(with: adUnitID, request: AdMobRequestFactory.makeRequest()) { [weak self] ad, error in
            Task { @MainActor in
                guard let self else { return }
                self.isLoading = false
                if let error {
                    print("⚠️ AppOpenAd load:", error.localizedDescription)
                    if self.pendingPresentation {
                        self.pendingPresentation = false
                    }
                    return
                }
                self.appOpenAd = ad
                self.appOpenAd?.fullScreenContentDelegate = self
                self.loadTime = Date()
                if self.pendingPresentation {
                    self.pendingPresentation = false
                    self.presentLoadedAd()
                }
            }
        }
    }

    func tryPresentIfEligible() {
        guard adsAllowed, !isShowing else { return }

        // Laisse le splash / la hiérarchie SwiftUI se stabiliser avant d'afficher.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            Task { @MainActor in
                self?.presentLoadedAd()
            }
        }
    }

    private func presentLoadedAd() {
        guard adsAllowed, !isShowing else { return }

        guard let ad = appOpenAd, isAdFresh else {
            pendingPresentation = true
            loadAd()
            return
        }

        guard let root = rootViewController else { return }

        do {
            try ad.canPresent(from: root)
        } catch {
            print("⚠️ AppOpenAd canPresent:", error.localizedDescription)
            appOpenAd = nil
            loadTime = nil
            pendingPresentation = true
            loadAd()
            return
        }

        isShowing = true
        ad.present(from: root)
    }

    private var isAdFresh: Bool {
        guard let loadTime else { return false }
        return Date().timeIntervalSince(loadTime) < adLifetime
    }

    private var rootViewController: UIViewController? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?
            .rootViewController
    }
}

extension AppOpenAdManager: FullScreenContentDelegate {
    func adDidDismissFullScreenContent(_ ad: FullScreenPresentingAd) {
        appOpenAd = nil
        loadTime = nil
        isShowing = false
        loadAd()
    }

    func ad(_ ad: FullScreenPresentingAd, didFailToPresentFullScreenContentWithError error: Error) {
        print("⚠️ AppOpenAd present:", error.localizedDescription)
        appOpenAd = nil
        loadTime = nil
        isShowing = false
        loadAd()
    }
}

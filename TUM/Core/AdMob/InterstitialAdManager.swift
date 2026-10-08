import GoogleMobileAds
import UIKit

/// Interstitiel plein écran (ex. ouverture liste lignes), masqué pour CONNECT+.
@MainActor
final class InterstitialAdManager: NSObject {
    static let shared = InterstitialAdManager()

    private var interstitialAd: InterstitialAd?
    private var loadTime: Date?
    private var isLoading = false
    private var isShowing = false
    private var pendingPresentationID: UUID?
    private weak var presentationSource: UIViewController?

    private let adUnitID = Config.admobInterstitialAdUnitID
    private let adLifetime: TimeInterval = 4 * 3_600

    private override init() {
        super.init()
    }

    var adsAllowed: Bool {
        AdConsentManager.shared.canShowAds
    }

    func clearPreloadedAds() {
        interstitialAd = nil
        loadTime = nil
        isLoading = false
        pendingPresentationID = nil
        presentationSource = nil
    }

    func loadAd() {
        guard adsAllowed, !isLoading, interstitialAd == nil else { return }

        isLoading = true
        InterstitialAd.load(with: adUnitID, request: AdMobRequestFactory.makeRequest()) { [weak self] ad, error in
            Task { @MainActor in
                guard let self else { return }
                self.isLoading = false
                if let error {
                    print("⚠️ InterstitialAd load:", error.localizedDescription)
                    self.pendingPresentationID = nil
                    self.presentationSource = nil
                    return
                }
                self.interstitialAd = ad
                self.interstitialAd?.fullScreenContentDelegate = self
                self.loadTime = Date()
                if self.pendingPresentationID != nil {
                    self.presentLoadedAd()
                }
            }
        }
    }

    func tryPresentIfEligible(id: UUID, from source: UIViewController) {
        guard adsAllowed, !isShowing, !AppOpenAdManager.shared.isShowingAd else { return }
        pendingPresentationID = id
        presentationSource = source
        presentLoadedAd()
    }

    func cancelPendingPresentation(id: UUID) {
        guard pendingPresentationID == id else { return }
        pendingPresentationID = nil
        presentationSource = nil
    }

    private func presentLoadedAd() {
        guard adsAllowed, !isShowing, !AppOpenAdManager.shared.isShowingAd else { return }
        guard let requestID = pendingPresentationID else { return }
        // Une réponse publicitaire tardive ne doit pas interrompre la page suivante.
        guard let source = presentationSource,
              let window = source.viewIfLoaded?.window,
              window.windowScene?.activationState == .foregroundActive,
              source.transitionCoordinator == nil,
              let root = window.rootViewController,
              root.presentedViewController == nil else {
            cancelPendingPresentation(id: requestID)
            return
        }

        guard let ad = interstitialAd, isAdFresh else {
            interstitialAd = nil
            loadTime = nil
            loadAd()
            return
        }

        do {
            try ad.canPresent(from: root)
        } catch {
            print("⚠️ InterstitialAd canPresent:", error.localizedDescription)
            interstitialAd = nil
            loadTime = nil
            loadAd()
            return
        }

        isShowing = true
        cancelPendingPresentation(id: requestID)
        ad.present(from: root)
    }

    private var isAdFresh: Bool {
        guard let loadTime else { return false }
        return Date().timeIntervalSince(loadTime) < adLifetime
    }

}

extension InterstitialAdManager: FullScreenContentDelegate {
    func adDidDismissFullScreenContent(_ ad: FullScreenPresentingAd) {
        interstitialAd = nil
        loadTime = nil
        isShowing = false
        loadAd()
    }

    func ad(_ ad: FullScreenPresentingAd, didFailToPresentFullScreenContentWithError error: Error) {
        print("⚠️ InterstitialAd present:", error.localizedDescription)
        interstitialAd = nil
        loadTime = nil
        isShowing = false
        loadAd()
    }
}

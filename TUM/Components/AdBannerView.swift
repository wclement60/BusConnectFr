import GoogleMobileAds
import SwiftUI

/// Bannière AdMob (masquée uniquement pour les abonnés CONNECT+).
struct AdBannerView: View {
    let adUnitID: String

    var body: some View {
        AdBannerRepresentable(adUnitID: adUnitID)
            .frame(height: 50)
    }
}

private struct AdBannerRepresentable: UIViewRepresentable {
    let adUnitID: String

    func makeCoordinator() -> Coordinator {
        Coordinator(adUnitID: adUnitID)
    }

    func makeUIView(context: Context) -> BannerView {
        let banner = BannerView(adSize: AdSizeBanner)
        banner.adUnitID = adUnitID
        context.coordinator.bannerView = banner
        return banner
    }

    func updateUIView(_ uiView: BannerView, context: Context) {
        context.coordinator.loadIfNeeded(from: uiView)
    }

    final class Coordinator {
        let adUnitID: String
        weak var bannerView: BannerView?
        private var didLoad = false

        init(adUnitID: String) {
            self.adUnitID = adUnitID
        }

        func loadIfNeeded(from banner: BannerView) {
            guard !didLoad else { return }
            guard let root = Self.rootViewController else { return }
            banner.rootViewController = root
            banner.load(AdMobRequestFactory.makeRequest())
            didLoad = true
        }

        private static var rootViewController: UIViewController? {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first(where: \.isKeyWindow)?
                .rootViewController
        }
    }
}

/// Affiche une bannière pub sauf pour les abonnés CONNECT+.
struct AdBannerPlacement: View {
    @ObservedObject private var adConsent = AdConsentManager.shared
    @ObservedObject private var connectPlus = ConnectPlusStore.shared
    let adUnitID: String

    private var shouldShowAds: Bool {
        adConsent.canShowAds && !connectPlus.hasConnectPlusAccess
    }

    var body: some View {
        if shouldShowAds {
            AdBannerView(adUnitID: adUnitID)
                .id(adConsent.usesNonPersonalizedAds)
                .padding(.horizontal, 20)
        }
    }
}

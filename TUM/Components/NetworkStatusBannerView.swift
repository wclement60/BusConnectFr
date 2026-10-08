import SwiftUI

enum NetworkStatusBannerMetrics {
    static let contentHeight: CGFloat = 44
}

struct NetworkStatusBannerView: View {
    let banner: NetworkMonitor.Banner

    var body: some View {
        switch banner {
        case .hidden:
            EmptyView()
        case .offline:
            statusBanner(
                icon: "wifi.slash",
                message: "Connexion internet perdue",
                tint: .red
            )
        case .restored:
            statusBanner(
                icon: "wifi",
                message: "Connexion retrouvée",
                tint: .green
            )
        }
    }

    private func statusBanner(icon: String, message: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)

            Text(message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(height: NetworkStatusBannerMetrics.contentHeight)
        .frame(maxWidth: .infinity)
        .background(tint.opacity(0.12))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(tint.opacity(0.35))
                .frame(height: 1)
        }
    }
}

/// Bannière flottante au-dessus de toute l'interface (logo, navigation, etc.).
struct NetworkStatusBannerFloating: View {
    @ObservedObject private var network = NetworkMonitor.shared

    var body: some View {
        if network.banner != .hidden {
            VStack(spacing: 0) {
                NetworkStatusBannerView(banner: network.banner)
            }
            .background {
                Color(.systemBackground)
                    .ignoresSafeArea(edges: .top)
                    .shadow(color: .black.opacity(0.1), radius: 6, y: 3)
            }
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

private struct NetworkStatusBannerInset: ViewModifier {
    @ObservedObject private var network = NetworkMonitor.shared

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                if network.banner != .hidden {
                    Color.clear
                        .frame(height: NetworkStatusBannerMetrics.contentHeight)
                        .accessibilityHidden(true)
                }
            }
            .animation(.easeInOut(duration: 0.3), value: network.banner)
    }
}

extension View {
    /// Réserve l'espace sous la bannière réseau (à combiner avec `NetworkStatusBannerFloating` dans un ZStack).
    func networkStatusBannerInset() -> some View {
        modifier(NetworkStatusBannerInset())
    }
}

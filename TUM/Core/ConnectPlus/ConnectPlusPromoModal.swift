import SwiftUI

// MARK: - Persistence (une seule fois)

enum ConnectPlusPromoStore {
    private static let seenKey = "hasSeenConnectPlusPromo"

    static var shouldShow: Bool {
        !UserDefaults.standard.bool(forKey: seenKey)
    }

    static func markSeen() {
        UserDefaults.standard.set(true, forKey: seenKey)
    }

    #if DEBUG
    static func resetForTesting() {
        UserDefaults.standard.removeObject(forKey: seenKey)
    }
    #endif
}

// MARK: - Promo overlay

/// Modal promotionnelle CONNECT+ (palette Bus Connect : cyan + rose, comme l’accueil), affichée une fois.
struct ConnectPlusPromoOverlay: View {
    @Binding var isPresented: Bool
    var onDiscover: () -> Void

    @ObservedObject private var store = ConnectPlusStore.shared
    @State private var isMounted = false
    @State private var showPrivacyPolicy = false
    @State private var showTermsOfUse = false

    /// Aligné sur `HomeView` (logo, pastilles région, boutons).
    private static let accentCyan = Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255)
    private static let accentPink = Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255)
    private static let brandGradient = LinearGradient(
        colors: [accentCyan, accentPink],
        startPoint: .leading,
        endPoint: .trailing
    )

    private var priceLabel: String {
        store.subscriptionPriceLabel
    }

    private let perks: [(icon: String, title: String)] = [
        ("eye.slash.fill", "Naviguez sans publicité"),
        ("headphones", "Support prioritaire"),
        ("bus.fill", "Alerte bus en approche"),
        ("moon.fill", "Mode sombre"),
        ("checkmark.seal.fill", "Badge profil exclusif"),
    ]

    var body: some View {
        ZStack {
            Color.black.opacity(isMounted ? 0.55 : 0)
                .ignoresSafeArea()
                .onTapGesture { dismiss() }

            promoCard
                .scaleEffect(isMounted ? 1 : 0.94)
                .opacity(isMounted ? 1 : 0)
                .padding(.horizontal, 20)
        }
        .zIndex(50)
        .animation(.easeOut(duration: 0.28), value: isMounted)
        .onAppear {
            isMounted = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                withAnimation { isMounted = true }
            }
        }
        .sheet(isPresented: $showPrivacyPolicy) {
            NavigationStack { PrivacyPolicyView() }
        }
        .sheet(isPresented: $showTermsOfUse) {
            NavigationStack { TermsOfUseView() }
        }
    }

    private var promoCard: some View {
        VStack(spacing: 0) {
            heroSection
            perksSection
            actionsSection
        }
        .frame(maxWidth: 400)
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Self.accentCyan.opacity(0.45),
                            Self.accentPink.opacity(0.35),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    lineWidth: 1.5
                )
        )
        .shadow(color: Self.accentCyan.opacity(0.2), radius: 32, y: 14)
        .shadow(color: .black.opacity(0.28), radius: 20, y: 10)
    }

    private var heroSection: some View {
        ZStack(alignment: .topTrailing) {
            ZStack {
                Circle()
                    .fill(Self.accentCyan.opacity(0.28))
                    .frame(width: 180, height: 180)
                    .blur(radius: 24)
                    .offset(x: -50, y: -30)

                Circle()
                    .fill(Self.accentPink.opacity(0.22))
                    .frame(width: 120, height: 120)
                    .blur(radius: 18)
                    .offset(x: 60, y: 20)
            }

            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(Self.brandGradient)
                        .frame(width: 72, height: 72)
                    Image(systemName: ConnectPlusIcon.subscription)
                        .font(.system(size: 34))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                }

                Text("Passez à CONNECT+")
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)

                Text("Naviguez sans pub et profitez de nombreux avantages pour simplifier vos trajets.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.9))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 24)
            .padding(.top, 28)
            .padding(.bottom, 20)

            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(8)
                    .background(.white.opacity(0.18), in: Circle())
            }
            .buttonStyle(.plain)
            .padding(16)
        }
        .frame(maxWidth: .infinity)
        .background(Self.brandGradient)
    }

    private var perksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(perks, id: \.title) { perk in
                HStack(spacing: 12) {
                    Image(systemName: perk.icon)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Self.brandGradient)
                        .frame(width: 28, alignment: .center)
                    Text(perk.title)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private var actionsSection: some View {
        VStack(spacing: 10) {
            Button {
                ConnectPlusPromoStore.markSeen()
                isPresented = false
                onDiscover()
            } label: {
                Text("Découvrir CONNECT+")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(Self.brandGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)

            Text("\(priceLabel) / mois · résiliable à tout moment")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 4) {
                Button("Confidentialité") { showPrivacyPolicy = true }
                    .font(.caption2)
                Text("·")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Button("EULA") { showTermsOfUse = true }
                    .font(.caption2)
            }

            Button { dismiss() } label: {
                Text("Plus tard")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 22)
        .padding(.top, 16)
        .padding(.bottom, 22)
        .background(Color(.systemBackground))
    }

    private var cardBackground: some View {
        Color(.systemBackground)
    }

    private func dismiss() {
        ConnectPlusPromoStore.markSeen()
        withAnimation { isMounted = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
            isPresented = false
        }
    }
}

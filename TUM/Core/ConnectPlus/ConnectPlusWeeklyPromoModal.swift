import SwiftUI

// MARK: - Persistence (environ 1× par semaine)

enum ConnectPlusWeeklyPromoStore {
    private static let lastShownKey = "connectPlusWeeklyPromoLastShownAt"
    private static let weekInterval: TimeInterval = 60 * 60 * 24 * 7

    static var shouldShow: Bool {
        guard let last = UserDefaults.standard.object(forKey: lastShownKey) as? TimeInterval else {
            return true
        }
        return Date().timeIntervalSince1970 - last >= weekInterval
    }

    static func markShown() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastShownKey)
    }

    #if DEBUG
    static func resetForTesting() {
        UserDefaults.standard.removeObject(forKey: lastShownKey)
    }
    #endif
}

// MARK: - Weekly promo overlay

/// Modal promotionnelle récurrente CONNECT+ (comptes connectés non abonnés), ~1× par semaine.
/// Distincte de `ConnectPlusPromoOverlay` (affichée une seule fois à la découverte).
struct ConnectPlusWeeklyPromoOverlay: View {
    @Binding var isPresented: Bool
    var onSubscribe: () -> Void

    @ObservedObject private var store = ConnectPlusStore.shared
    @State private var isMounted = false
    @State private var showPrivacyPolicy = false
    @State private var showTermsOfUse = false

    private static let accentOrange = Color.orange
    private static let accentAmber = Color(red: 251 / 255, green: 146 / 255, blue: 60 / 255)
    private static let brandGradient = LinearGradient(
        colors: [accentOrange, accentAmber],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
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
        .zIndex(51)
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
            serverSupportSection
            perksSection
            actionsSection
        }
        .frame(maxWidth: 400)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Self.accentOrange.opacity(0.35), lineWidth: 1.5)
        )
        .shadow(color: Self.accentOrange.opacity(0.18), radius: 32, y: 14)
        .shadow(color: .black.opacity(0.28), radius: 20, y: 10)
    }

    private var heroSection: some View {
        ZStack(alignment: .topTrailing) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.12))
                    .frame(width: 160, height: 160)
                    .blur(radius: 20)
                    .offset(x: -40, y: -20)

                Circle()
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 100, height: 100)
                    .blur(radius: 16)
                    .offset(x: 50, y: 30)
            }

            VStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(.white.opacity(0.22))
                        .frame(width: 72, height: 72)
                    Image(systemName: ConnectPlusIcon.subscription)
                        .font(.system(size: 34))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
                }

                Text("Rejoignez CONNECT+")
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)

                Text("Soutenez BusConnect et profitez d'une expérience premium au quotidien.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.92))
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

    private var serverSupportSection: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "server.rack")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Self.accentOrange)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 4) {
                Text("Aidez-nous à héberger nos serveurs")
                    .font(.subheadline.bold())
                    .foregroundStyle(.primary)
                Text("Votre abonnement finance l'infrastructure pour des horaires plus rapides et fiables chaque jour.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Self.accentOrange.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Self.accentOrange.opacity(0.22), lineWidth: 1)
        )
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 4)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private var perksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Vos avantages")
                .font(.caption.bold())
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            ForEach(perks, id: \.title) { perk in
                HStack(spacing: 12) {
                    Image(systemName: perk.icon)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Self.accentOrange)
                        .frame(width: 28, alignment: .center)
                    Text(perk.title)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private var actionsSection: some View {
        VStack(spacing: 10) {
            Button {
                ConnectPlusWeeklyPromoStore.markShown()
                isPresented = false
                onSubscribe()
            } label: {
                Text("Rejoignez CONNECT+")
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
                Text("Pas maintenant")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 22)
        .padding(.top, 14)
        .padding(.bottom, 22)
        .background(Color(.systemBackground))
    }

    private func dismiss() {
        ConnectPlusWeeklyPromoStore.markShown()
        withAnimation { isMounted = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
            isPresented = false
        }
    }
}

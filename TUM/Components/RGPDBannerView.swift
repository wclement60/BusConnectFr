import SwiftUI

struct RGPDBannerView: View {
    @ObservedObject private var rgpd = RgpdConsentStore.shared
    @State private var showPreferences = false
    @State private var isFadingOut = false

    var body: some View {
        VStack(spacing: 0) {
            Divider()

            VStack(alignment: .leading, spacing: 14) {
                if rgpd.showConfirmation {
                    confirmationContent
                } else {
                    bannerHeader
                    bannerActions
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 12)
        }
        .background(Color(.systemBackground))
        .shadow(color: .black.opacity(0.12), radius: 10, y: -2)
        .opacity(isFadingOut ? 0 : 1)
        .animation(.easeOut(duration: 0.5), value: isFadingOut)
        .onChange(of: rgpd.showConfirmation) { showing in
            if !showing {
                isFadingOut = true
            }
        }
        .sheet(isPresented: $showPreferences) {
            NavigationStack {
                RgpdPreferencesView()
            }
        }
    }

    private var bannerHeader: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.shield.fill")
                .font(.title3)
                .foregroundStyle(.blue)

            VStack(alignment: .leading, spacing: 6) {
                Text(headerTitle)
                    .font(.subheadline.weight(.semibold))

                Text(headerMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            Button {
                rgpd.dismissBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .padding(8)
            }
            .buttonStyle(.plain)
        }
    }

    private var headerTitle: String {
        if rgpd.isAccepted {
            return "Vos préférences de confidentialité"
        }
        if rgpd.isRefused {
            return "Vous avez refusé les cookies"
        }
        return "Protection de vos données personnelles"
    }

    private var headerMessage: AttributedString {
        if rgpd.isAccepted {
            var text = AttributedString("Vous avez accepté notre politique de confidentialité. Vous pouvez modifier vos préférences à tout moment.")
            return text
        }

        if rgpd.isRefused {
            var text = AttributedString("Pour utiliser certaines fonctionnalités (connexion, inscription, etc.), vous devez accepter notre politique de confidentialité. Consultez notre politique pour en savoir plus.")
            if let range = text.range(of: "politique de confidentialité") {
                text[range].foregroundColor = .blue
                text[range].underlineStyle = .single
            }
            return text
        }

        var text = AttributedString("Vos données sont protégées et sécurisées. En continuant, vous acceptez notre politique de confidentialité pour utiliser Bus Connect (compte, notifications, statistiques).")
        if let range = text.range(of: "politique de confidentialité") {
            text[range].foregroundColor = .blue
            text[range].underlineStyle = .single
        }
        return text
    }

    @ViewBuilder
    private var bannerActions: some View {
        if rgpd.isAccepted {
            Button("Modifier mes préférences") {
                showPreferences = true
            }
            .font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
        } else {
            Button {
                rgpd.accept()
            } label: {
                Label(
                    rgpd.isRefused ? "J'accepte maintenant" : "J'accepte - C'est sécurisé",
                    systemImage: "lock.fill"
                )
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)

            if !rgpd.isRefused {
                HStack(spacing: 10) {
                    Button("Personnaliser") {
                        showPreferences = true
                    }
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))

                    Button("Je refuse") {
                        rgpd.refuse()
                    }
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.red, in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(.white)
                }
            }
        }
    }

    private var confirmationContent: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title2)
                .foregroundStyle(.green)

            VStack(alignment: .leading, spacing: 4) {
                Text("Consentement enregistré avec succès !")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)
                Text("Vos préférences ont été sauvegardées. Merci de votre confiance.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RgpdBannerOverlay: ViewModifier {
    @ObservedObject private var rgpd = RgpdConsentStore.shared

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if rgpd.isBannerVisible && !HomeOnboardingStore.shouldShow {
                    RGPDBannerView()
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.25), value: rgpd.isBannerVisible)
    }
}

extension View {
    func rgpdBannerOverlay() -> some View {
        modifier(RgpdBannerOverlay())
    }
}

struct RgpdRequiredAlert: View {
    var onShowBanner: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(Color.orange)
                .frame(width: 4)

            VStack(alignment: .leading, spacing: 8) {
                Text("Acceptez notre politique de confidentialité pour continuer")
                    .font(.caption)
                    .foregroundStyle(Color(red: 0.57, green: 0.25, blue: 0.05))

                Button(action: onShowBanner) {
                    Text("Voir et accepter")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(Color(red: 0.45, green: 0.18, blue: 0.02))
                }
                .buttonStyle(.plain)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.08))
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

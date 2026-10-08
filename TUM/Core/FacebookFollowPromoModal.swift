import SwiftUI

// MARK: - Promo overlay

/// Modal « Suivez-nous sur Facebook » — affichée 1× par campagne déclenchée en admin.
struct FacebookFollowPromoOverlay: View {
    @Binding var isPresented: Bool

    @State private var isMounted = false

    private static let facebookBlue = BusConnectSocialLinks.facebookColor
    private static let accentCyan = Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255)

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
        .zIndex(52)
        .animation(.easeOut(duration: 0.28), value: isMounted)
        .onAppear {
            isMounted = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                withAnimation { isMounted = true }
            }
        }
    }

    private var promoCard: some View {
        VStack(spacing: 0) {
            heroSection
            bodySection
            actionsSection
        }
        .frame(maxWidth: 400)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Self.facebookBlue.opacity(0.35), lineWidth: 1.5)
        )
        .shadow(color: Self.facebookBlue.opacity(0.22), radius: 28, y: 12)
        .shadow(color: .black.opacity(0.25), radius: 18, y: 10)
    }

    private var heroSection: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(Self.facebookBlue)
                        .frame(width: 72, height: 72)
                        .shadow(color: Self.facebookBlue.opacity(0.35), radius: 12, y: 4)

                    Image("icon-facebook-white")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 34, height: 34)
                }

                Text("Suivez-nous sur Facebook")
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)

                Text("Soyez au courant des actualités de vos réseaux.")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.92))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 24)
            .padding(.top, 28)
            .padding(.bottom, 22)
            .frame(maxWidth: .infinity)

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
        .background(
            LinearGradient(
                colors: [Self.facebookBlue, Self.facebookBlue.opacity(0.85), Self.accentCyan.opacity(0.9)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }

    private var bodySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            perkRow(icon: "bell.badge.fill", text: "Infos et nouveautés Bus Connect")
            perkRow(icon: "exclamationmark.triangle.fill", text: "Actualités et alertes de vos réseaux")
            perkRow(icon: "person.2.fill", text: "Échanges avec la communauté")
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private func perkRow(icon: String, text: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Self.facebookBlue)
                .frame(width: 28, alignment: .center)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.primary)
        }
    }

    private var actionsSection: some View {
        VStack(spacing: 12) {
            Button {
                FacebookFollowPromoStore.markSeen()
                isPresented = false
                BusConnectSocialLinks.openFacebook()
            } label: {
                HStack(spacing: 10) {
                    Image("icon-facebook-white")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 18, height: 18)
                    Text("Suivre sur Facebook")
                        .font(.headline)
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(Self.facebookBlue, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)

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

    private func dismiss() {
        FacebookFollowPromoStore.markSeen()
        withAnimation { isMounted = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
            isPresented = false
        }
    }
}

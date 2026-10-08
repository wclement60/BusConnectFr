import SwiftUI

struct AuthRequiredAlertOverlay: View {
    let title: String
    let message: String
    let icon: String
    let accentColor: Color
    @Binding var isPresented: Bool
    var onSignIn: () -> Void
    var onRegister: () -> Void

    private static let signInGradient = LinearGradient(
        colors: [
            Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255),
            Color(red: 236 / 255, green: 72 / 255, blue: 153 / 255),
        ],
        startPoint: .leading,
        endPoint: .trailing
    )

    var body: some View {
        ZStack {
            Color.black.opacity(0.42)
                .ignoresSafeArea()
                .onTapGesture { dismiss() }

            card
                .padding(.horizontal, 28)
                .transition(.scale(scale: 0.92).combined(with: .opacity))
        }
        .onAppear {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
    }

    private var card: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .background(Color(.tertiarySystemFill), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Fermer")
            }
            .padding(.bottom, 4)

            ZStack {
                Circle()
                    .fill(accentColor.opacity(0.14))
                    .frame(width: 72, height: 72)
                Image(systemName: icon)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(accentColor)
            }
            .padding(.bottom, 18)

            Text(title)
                .font(.title3.bold())
                .multilineTextAlignment(.center)
                .foregroundStyle(.primary)

            Text(message)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
                .padding(.bottom, 22)

            Button(action: signIn) {
                Text("Se connecter")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(Self.signInGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)

            Button(action: register) {
                Text("Créer un compte")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(accentColor)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(accentColor.opacity(0.28), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .padding(.top, 10)

            Button("Plus tard", action: dismiss)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.top, 14)
        }
        .padding(.horizontal, 22)
        .padding(.top, 16)
        .padding(.bottom, 20)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.18), radius: 28, y: 14)
    }

    private func dismiss() {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
            isPresented = false
        }
    }

    private func signIn() {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            onSignIn()
        }
    }

    private func register() {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            onRegister()
        }
    }
}

private struct AuthRequiredAlertOverlayModifier: ViewModifier {
    @Binding var isPresented: Bool
    let title: String
    let message: String
    let icon: String
    let accentColor: Color
    let onSignIn: () -> Void
    let onRegister: () -> Void

    func body(content: Content) -> some View {
        content
            .overlay {
                if isPresented {
                    AuthRequiredAlertOverlay(
                        title: title,
                        message: message,
                        icon: icon,
                        accentColor: accentColor,
                        isPresented: $isPresented,
                        onSignIn: onSignIn,
                        onRegister: onRegister
                    )
                    .zIndex(300)
                }
            }
            .animation(.spring(response: 0.34, dampingFraction: 0.86), value: isPresented)
    }
}

extension View {
    func authRequiredAlert(
        isPresented: Binding<Bool>,
        title: String = "Connexion requise",
        message: String,
        icon: String = "person.crop.circle.badge.exclamationmark",
        accentColor: Color = Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255),
        onSignIn: @escaping () -> Void,
        onRegister: @escaping () -> Void
    ) -> some View {
        modifier(
            AuthRequiredAlertOverlayModifier(
                isPresented: isPresented,
                title: title,
                message: message,
                icon: icon,
                accentColor: accentColor,
                onSignIn: onSignIn,
                onRegister: onRegister
            )
        )
    }
}

import SwiftUI

/// Modale de confirmation personnalisée (destructive ou neutre).
struct ConfirmAlertOverlay: View {
    let title: String
    let message: String
    let icon: String
    let iconColor: Color
    let confirmLabel: String
    let confirmIsDestructive: Bool
    @Binding var isPresented: Bool
    var onConfirm: () -> Void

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
                .accessibilityLabel("Annuler")
            }
            .padding(.bottom, 4)

            ZStack {
                Circle()
                    .fill(iconColor.opacity(0.14))
                    .frame(width: 72, height: 72)
                Image(systemName: icon)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(iconColor)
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
                .padding(.bottom, 24)

            Button(action: confirm) {
                Text(confirmLabel)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(
                        confirmIsDestructive ? Color.red : iconColor,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
            }
            .buttonStyle(.plain)

            Button("Annuler", action: dismiss)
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

    private func confirm() {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            onConfirm()
        }
    }
}

private struct ConfirmAlertOverlayModifier: ViewModifier {
    @Binding var isPresented: Bool
    let title: String
    let message: String
    let icon: String
    let iconColor: Color
    let confirmLabel: String
    let confirmIsDestructive: Bool
    let onConfirm: () -> Void

    func body(content: Content) -> some View {
        content
            .overlay {
                if isPresented {
                    ConfirmAlertOverlay(
                        title: title,
                        message: message,
                        icon: icon,
                        iconColor: iconColor,
                        confirmLabel: confirmLabel,
                        confirmIsDestructive: confirmIsDestructive,
                        isPresented: $isPresented,
                        onConfirm: onConfirm
                    )
                    .zIndex(300)
                }
            }
            .animation(.spring(response: 0.34, dampingFraction: 0.86), value: isPresented)
    }
}

extension View {
    func confirmAlert(
        isPresented: Binding<Bool>,
        title: String,
        message: String,
        icon: String,
        iconColor: Color = .red,
        confirmLabel: String,
        confirmIsDestructive: Bool = true,
        onConfirm: @escaping () -> Void
    ) -> some View {
        modifier(
            ConfirmAlertOverlayModifier(
                isPresented: isPresented,
                title: title,
                message: message,
                icon: icon,
                iconColor: iconColor,
                confirmLabel: confirmLabel,
                confirmIsDestructive: confirmIsDestructive,
                onConfirm: onConfirm
            )
        )
    }
}

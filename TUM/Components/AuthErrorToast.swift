import SwiftUI
import UIKit

struct AuthErrorToast: View {
    let message: String
    var onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.octagon.fill")
                .font(.title3)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .white.opacity(0.35))

            VStack(alignment: .leading, spacing: 4) {
                Text("Erreur")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.85))
                    .textCase(.uppercase)
                Text(message)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.75))
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.92, green: 0.22, blue: 0.28),
                            Color(red: 0.78, green: 0.12, blue: 0.22),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .shadow(color: .black.opacity(0.28), radius: 18, y: 10)
        }
        .padding(.horizontal, 16)
    }
}

private struct AuthErrorToastModifier: ViewModifier {
    @Binding var message: String?
    @State private var dismissTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let message, !message.isEmpty {
                    AuthErrorToast(message: message) {
                        clearMessage()
                    }
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(200)
                }
            }
            .animation(.spring(response: 0.38, dampingFraction: 0.78), value: message)
            .onChange(of: message) { newValue in
                dismissTask?.cancel()
                guard let newValue, !newValue.isEmpty else { return }
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                dismissTask = Task {
                    try? await Task.sleep(nanoseconds: 8_000_000_000)
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        if message == newValue {
                            clearMessage()
                        }
                    }
                }
            }
            .onDisappear {
                dismissTask?.cancel()
            }
    }

    private func clearMessage() {
        dismissTask?.cancel()
        message = nil
    }
}

extension View {
    func authErrorToast(message: Binding<String?>) -> some View {
        modifier(AuthErrorToastModifier(message: message))
    }
}

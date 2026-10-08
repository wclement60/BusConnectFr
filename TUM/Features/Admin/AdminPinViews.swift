import Foundation
import SwiftUI
import UIKit

// MARK: - Service PIN (pinService.js — table user_pins + bcrypt)

enum AdminPinService {
    private static let verifiedUserIdKey = "admin_pin_verified_user_id"

    static func isVerifiedInSession(userId: String) -> Bool {
        UserDefaults.standard.string(forKey: verifiedUserIdKey) == userId
    }

    static func markVerified(userId: String) {
        UserDefaults.standard.set(userId, forKey: verifiedUserIdKey)
    }

    static func clearVerification() {
        UserDefaults.standard.removeObject(forKey: verifiedUserIdKey)
    }

    static func hasPin(userId: String) async -> Bool {
        struct Row: Decodable { let id: String }
        let rows: [Row] = (try? await SupabaseService.shared.fetch(
            from: "user_pins",
            query: ["user_id": "eq.\(userId)"],
            select: "id",
            limit: 1
        )) ?? []
        return !rows.isEmpty
    }

    static func verifyPin(userId: String, pin: String) async -> PinResult {
        guard pin.count == 4, pin.allSatisfy(\.isNumber) else {
            return .failure("Le PIN doit contenir exactement 4 chiffres")
        }
        do {
            let pinHash = try await fetchPinHash(userId: userId)
            guard let pinHash, pinHash.count == 60 else {
                return .failure("Aucun PIN configuré")
            }
            let isValid = try BCryptKit.verify(password: pin, hash: pinHash)
            if isValid {
                markVerified(userId: userId)
                return .success
            }
            return .failure("Code PIN incorrect")
        } catch {
            print("❌ verifyPin:", error)
            return .failure("Erreur de vérification du PIN")
        }
    }

    static func setPin(userId: String, pin: String) async -> PinResult {
        guard pin.count == 4, pin.allSatisfy(\.isNumber) else {
            return .failure("Le PIN doit contenir exactement 4 chiffres")
        }
        do {
            let hashedPin = try BCryptKit.hash(password: pin, cost: 10)
            let exists = await hasPin(userId: userId)
            if exists {
                try await SupabaseService.shared.updateUserPinHash(userId: userId, pinHash: hashedPin)
            } else {
                struct Body: Encodable {
                    let user_id: String
                    let pin_hash: String
                }
                try await SupabaseService.shared.insert(
                    into: "user_pins",
                    values: Body(user_id: userId, pin_hash: hashedPin)
                )
            }
            markVerified(userId: userId)
            return .success
        } catch {
            print("❌ setPin:", error)
            return .failure(error.localizedDescription)
        }
    }

    private static func fetchPinHash(userId: String) async throws -> String? {
        struct Row: Decodable { let pinHash: String }
        let rows: [Row] = try await SupabaseService.shared.fetch(
            from: "user_pins",
            query: ["user_id": "eq.\(userId)"],
            select: "pin_hash",
            limit: 1
        )
        return rows.first?.pinHash
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    enum PinResult {
        case success
        case failure(String)
        var isSuccess: Bool {
            if case .success = self { return true }
            return false
        }
        var errorMessage: String? {
            if case .failure(let msg) = self { return msg }
            return nil
        }
    }
}

// MARK: - Vues PIN (style code iOS)

enum AdminPinSetupOutcome {
    case success
    case failure(String)
}

// MARK: - Composants partagés

private enum AdminPinHaptics {
    private static let impact = UIImpactFeedbackGenerator(style: .light)
    private static let notify = UINotificationFeedbackGenerator()

    static func keyTap() {
        impact.prepare()
        impact.impactOccurred(intensity: 0.65)
    }

    static func error() {
        notify.notificationOccurred(.error)
    }
}

private struct IOSPinDot: View {
    let isFilled: Bool
    let isError: Bool

    var body: some View {
        Circle()
            .strokeBorder(dotStroke, lineWidth: 1.5)
            .background(
                Circle()
                    .fill(dotFill)
                    .scaleEffect(isFilled ? 1 : 0.001)
                    .opacity(isFilled ? 1 : 0)
            )
            .frame(width: 14, height: 14)
            .animation(.spring(response: 0.32, dampingFraction: 0.68), value: isFilled)
            .animation(.easeOut(duration: 0.18), value: isError)
    }

    private var dotStroke: Color {
        isError ? .red : Color.primary.opacity(0.35)
    }

    private var dotFill: Color {
        isError ? .red : .primary
    }
}

private struct IOSPinDotRow: View {
    let filledCount: Int
    var isError: Bool
    var shake: Bool

    var body: some View {
        HStack(spacing: 22) {
            ForEach(0..<4, id: \.self) { index in
                IOSPinDot(isFilled: index < filledCount, isError: isError)
            }
        }
        .offset(x: shake ? -10 : 0)
        .animation(
            shake ? .spring(response: 0.08, dampingFraction: 0.25).repeatCount(4, autoreverses: true) : .default,
            value: shake
        )
    }
}

private struct IOSPinKeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                Circle()
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.12 : 0))
            }
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.55), value: configuration.isPressed)
    }
}

private struct IOSPinKeypad: View {
    let isEnabled: Bool
    let onDigit: (String) -> Void
    let onDelete: () -> Void

    private let rows: [[String?]] = [
        ["1", "2", "3"],
        ["4", "5", "6"],
        ["7", "8", "9"],
        [nil, "0", nil]
    ]

    var body: some View {
        VStack(spacing: 18) {
            ForEach(0..<rows.count, id: \.self) { rowIndex in
                HStack(spacing: 26) {
                    ForEach(0..<3, id: \.self) { colIndex in
                        keypadCell(row: rowIndex, column: colIndex)
                    }
                }
            }
        }
        .padding(.horizontal, 28)
        .opacity(isEnabled ? 1 : 0.45)
        .allowsHitTesting(isEnabled)
    }

    @ViewBuilder
    private func keypadCell(row: Int, column: Int) -> some View {
        let key = rows[row][column]
        if row == 3 && column == 2 {
            Button(action: onDelete) {
                Image(systemName: "delete.backward")
                    .font(.title2.weight(.regular))
                    .foregroundStyle(.primary)
                    .frame(width: 80, height: 80)
                    .contentShape(Circle())
            }
            .buttonStyle(IOSPinKeyStyle())
        } else if let key {
            Button {
                onDigit(key)
            } label: {
                Text(key)
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(.primary)
                    .frame(width: 80, height: 80)
                    .contentShape(Circle())
            }
            .buttonStyle(IOSPinKeyStyle())
        } else {
            Color.clear.frame(width: 80, height: 80)
        }
    }
}

private struct IOSAdminPinShell<Footer: View>: View {
    let title: String
    let subtitle: String
    let filledCount: Int
    var isError: Bool
    var shake: Bool
    var isBusy: Bool
    var errorMessage: String?
    var showsBiometric: Bool = false
    var isBiometricBusy: Bool = false
    let onCancel: () -> Void
    let onDigit: (String) -> Void
    let onDelete: () -> Void
    var onBiometric: (() -> Void)? = nil
    @ViewBuilder var footer: () -> Footer

    var body: some View {
        ZStack {
            Color(.systemBackground)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar

                Spacer(minLength: 24)

                VStack(spacing: 18) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(.secondary)
                        .symbolRenderingMode(.hierarchical)

                    VStack(spacing: 8) {
                        Text(title)
                            .font(.title3.weight(.semibold))
                            .multilineTextAlignment(.center)
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                }
                .padding(.bottom, 36)

                ZStack {
                    if isBusy {
                        ProgressView()
                            .controlSize(.regular)
                            .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                    IOSPinDotRow(filledCount: filledCount, isError: isError, shake: shake)
                        .opacity(isBusy ? 0 : 1)
                }
                .frame(height: 24)
                .animation(.easeInOut(duration: 0.2), value: isBusy)

                Text(errorMessage ?? " ")
                    .font(.subheadline)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                    .padding(.top, 14)
                    .frame(minHeight: 22)
                    .opacity(errorMessage == nil ? 0 : 1)
                    .animation(.easeOut(duration: 0.2), value: errorMessage)

                Spacer(minLength: 20)

                IOSPinKeypad(
                    isEnabled: !isBusy,
                    onDigit: onDigit,
                    onDelete: onDelete
                )
                .padding(.bottom, 12)

                if showsBiometric, let onBiometric {
                    Button(action: onBiometric) {
                        Image(systemName: BiometricAuthService.biometrySymbol)
                            .font(.system(size: 28))
                            .foregroundStyle(.primary)
                            .frame(width: 64, height: 64)
                            .contentShape(Circle())
                    }
                    .buttonStyle(IOSPinKeyStyle())
                    .disabled(isBusy || isBiometricBusy)
                    .opacity(isBusy || isBiometricBusy ? 0.45 : 1)
                    .padding(.bottom, 4)
                    .accessibilityLabel(BiometricAuthService.biometryLabel)
                }

                footer()
                    .padding(.bottom, 8)
            }
        }
    }

    private var topBar: some View {
        HStack {
            Button("Annuler", action: onCancel)
                .font(.body)
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }
}

// MARK: - Saisie PIN

struct AdminPinInputView: View {
    let title: String
    let subtitle: String
    var showsBiometric: Bool = false
    let onComplete: (String) async -> Bool
    let onCancel: () -> Void
    var onBiometric: (() async -> Bool)? = nil

    @State private var pin = ""
    @State private var errorMessage: String?
    @State private var isError = false
    @State private var shake = false
    @State private var isVerifying = false
    @State private var isBiometricUnlocking = false

    var body: some View {
        IOSAdminPinShell(
            title: title,
            subtitle: subtitle,
            filledCount: pin.count,
            isError: isError,
            shake: shake,
            isBusy: isVerifying,
            errorMessage: errorMessage,
            showsBiometric: showsBiometric,
            isBiometricBusy: isBiometricUnlocking,
            onCancel: onCancel,
            onDigit: appendDigit,
            onDelete: deleteDigit,
            onBiometric: { Task { await performBiometricUnlock() } }
        ) {
            EmptyView()
        }
    }

    private func performBiometricUnlock() async {
        guard showsBiometric, let onBiometric, !isVerifying else { return }
        isBiometricUnlocking = true
        errorMessage = nil
        isError = false

        let ok = await onBiometric()
        isBiometricUnlocking = false

        if !ok {
            // L'utilisateur peut saisir le PIN manuellement.
        }
    }

    private func appendDigit(_ digit: String) {
        guard pin.count < 4, !isVerifying else { return }
        AdminPinHaptics.keyTap()
        errorMessage = nil
        isError = false
        pin.append(digit)

        guard pin.count == 4 else { return }

        isVerifying = true
        let entered = pin
        Task {
            let ok = await onComplete(entered)
            await MainActor.run {
                isVerifying = false
                if ok {
                    pin = ""
                } else {
                    showPinError("Code PIN incorrect")
                }
            }
        }
    }

    private func deleteDigit() {
        guard !pin.isEmpty, !isVerifying else { return }
        AdminPinHaptics.keyTap()
        pin.removeLast()
        errorMessage = nil
        isError = false
    }

    private func showPinError(_ message: String) {
        errorMessage = message
        isError = true
        shake = true
        AdminPinHaptics.error()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
            pin = ""
            shake = false
            isError = false
            errorMessage = nil
        }
    }
}

// MARK: - Création PIN

struct AdminPinSetupView: View {
    let onComplete: (String) async -> AdminPinSetupOutcome
    let onCancel: () -> Void

    @State private var step = 1
    @State private var firstPin = ""
    @State private var pin = ""
    @State private var errorMessage: String?
    @State private var isError = false
    @State private var shake = false
    @State private var isSaving = false
    @State private var contentStep = 1

    private var title: String {
        step == 1 ? "Créer un code" : "Confirmer le code"
    }

    private var subtitle: String {
        step == 1
            ? "Choisissez un code à 4 chiffres"
            : "Saisissez à nouveau votre code"
    }

    var body: some View {
        IOSAdminPinShell(
            title: title,
            subtitle: subtitle,
            filledCount: pin.count,
            isError: isError,
            shake: shake,
            isBusy: isSaving,
            errorMessage: errorMessage,
            onCancel: onCancel,
            onDigit: appendDigit,
            onDelete: deleteDigit
        ) {
            setupFooter
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.82), value: contentStep)
    }

    @ViewBuilder
    private var setupFooter: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                setupStepPill(1, label: "Nouveau")
                setupStepPill(2, label: "Confirmer")
            }

            if step == 2 {
                Button("Retour") {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        step = 1
                        contentStep = 1
                        pin = ""
                        errorMessage = nil
                        isError = false
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .padding(.horizontal, 24)
        .frame(minHeight: 52)
    }

    private func setupStepPill(_ number: Int, label: String) -> some View {
        let active = step >= number
        return HStack(spacing: 5) {
            Circle()
                .fill(active ? Color.primary : Color(.systemGray4))
                .frame(width: 6, height: 6)
            Text(label)
                .font(.caption)
                .foregroundStyle(active ? .primary : .tertiary)
        }
    }

    private func appendDigit(_ digit: String) {
        guard pin.count < 4, !isSaving else { return }
        AdminPinHaptics.keyTap()
        errorMessage = nil
        isError = false
        pin.append(digit)

        guard pin.count == 4 else { return }

        let entered = pin
        if step == 1 {
            firstPin = entered
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                    step = 2
                    contentStep = 2
                    pin = ""
                }
            }
        } else if entered == firstPin {
            isSaving = true
            Task {
                let outcome = await onComplete(entered)
                await MainActor.run {
                    isSaving = false
                    switch outcome {
                    case .success:
                        break
                    case .failure(let msg):
                        showSetupError(msg)
                    }
                }
            }
        } else {
            showSetupError("Les codes PIN ne correspondent pas")
        }
    }

    private func deleteDigit() {
        guard !pin.isEmpty, !isSaving else { return }
        AdminPinHaptics.keyTap()
        pin.removeLast()
        errorMessage = nil
        isError = false
    }

    private func showSetupError(_ message: String) {
        errorMessage = message
        isError = true
        shake = true
        AdminPinHaptics.error()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
            pin = ""
            shake = false
            isError = false
            if message.contains("correspondent") {
                errorMessage = nil
            }
        }
    }
}

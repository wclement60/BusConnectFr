import Foundation
import Combine
import SwiftUI

struct AppUpdateRequirement: Equatable {
    let requiredVersion: String
    let installedVersion: String
    let message: String
    let appStoreURL: URL
}

/// Bloque l'app si la version installée est inférieure à la mini Supabase (`app_update_policy`).
/// Même source de vérité que l'app RN / admin Bus Connect FR.
@MainActor
final class AppUpdateStore: ObservableObject {
    static let shared = AppUpdateStore()

    @Published private(set) var blockingUpdate: AppUpdateRequirement?
    @Published private(set) var isChecking = false

    private let defaultMessage =
        "Une nouvelle version de Bus Connect est disponible sur l'App Store. Mettez à jour pour continuer à utiliser l'application."

    private init() {}

    var isUpdateRequired: Bool { blockingUpdate != nil }

    func checkIfNeeded() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }

        let installed = AppVersion.marketingVersion
        guard let policy = await fetchPolicy() else {
            blockingUpdate = nil
            return
        }

        let required = policy.minIosVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !required.isEmpty else {
            blockingUpdate = nil
            return
        }

        guard AppVersion.compare(installed, required) == .orderedAscending else {
            blockingUpdate = nil
            return
        }

        let message = policy.message?.trimmingCharacters(in: .whitespacesAndNewlines)
        blockingUpdate = AppUpdateRequirement(
            requiredVersion: required,
            installedVersion: installed,
            message: (message?.isEmpty == false) ? message! : defaultMessage,
            appStoreURL: AppVersion.appStoreURL
        )
    }

    // MARK: - Supabase policy

    private struct AppUpdatePolicyRow: Decodable {
        let minIosVersion: String
        let minAndroidVersion: String?
        let message: String?
    }

    /// Fail-open : erreur / table absente → pas de blocage.
    private func fetchPolicy() async -> AppUpdatePolicyRow? {
        do {
            let rows: [AppUpdatePolicyRow] = try await SupabaseService.shared.fetch(
                from: "app_update_policy",
                query: ["id": "eq.default"],
                select: "min_ios_version,min_android_version,message",
                limit: 1
            )
            return rows.first
        } catch {
            return nil
        }
    }
}

// MARK: - Blocking overlay (flat — aligné WhatsNewOverlay)

struct AppUpdateRequiredOverlay: View {
    let update: AppUpdateRequirement
    var onUpdate: () -> Void

    @State private var isMounted = false

    private let accent = Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255)

    var body: some View {
        ZStack {
            Color.black.opacity(isMounted ? 0.4 : 0)
                .ignoresSafeArea()

            card
                .opacity(isMounted ? 1 : 0)
                .offset(y: isMounted ? 0 : 12)
                .padding(.horizontal, 24)
        }
        .accessibilityAddTraits(.isModal)
        .animation(.easeOut(duration: 0.2), value: isMounted)
        .onAppear {
            isMounted = false
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                withAnimation { isMounted = true }
            }
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            versionSection
            Divider()
            messageSection
            Divider()
            actionsSection
        }
        .frame(maxWidth: 360)
        .background(Color(.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(.separator).opacity(0.45), lineWidth: 0.5)
        )
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(accent.opacity(0.12))
                    .frame(width: 44, height: 44)
                Image(systemName: "arrow.down.app.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(accent)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text("Mise à jour requise")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("Version obligatoire")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.top, 18)
        .padding(.bottom, 14)
    }

    private var versionSection: some View {
        HStack(spacing: 10) {
            versionChip(label: "Installée", value: "v\(update.installedVersion)", emphasized: false)
            Image(systemName: "arrow.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.tertiary)
            versionChip(label: "Requise", value: "v\(update.requiredVersion)", emphasized: true)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private func versionChip(label: String, value: String, emphasized: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .foregroundStyle(emphasized ? .primary : .secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            Color(.tertiarySystemFill),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }

    private var messageSection: some View {
        Text(update.message)
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
    }

    private var actionsSection: some View {
        Button(action: onUpdate) {
            Text("Mettre à jour")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color(.systemBackground))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Color.primary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(16)
    }
}

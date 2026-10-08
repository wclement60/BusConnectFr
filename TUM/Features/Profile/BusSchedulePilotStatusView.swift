import SwiftUI

/// Statut du pilote bus Storage (STAR) — visible dans Profil pour verifier le deploiement.
struct BusSchedulePilotStatusView: View {
    @State private var manifest: BusNetworkManifest?
    @State private var manifestError: String?
    @State private var lastFetch = BusScheduleDiagnostics.lastFetch()
    @State private var isRefreshing = false

    private let pilotNetworkId = Config.busStoragePilotNetworks.first ?? "STAR"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Pilote horaires bus (\(pilotNetworkId))")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if isRefreshing { ProgressView().scaleEffect(0.8) }
            }

            if let manifest {
                Label("Bucket Storage OK", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
                Text("Version : \(manifest.generatedAt)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("\(manifest.stopCount ?? 0) arrêts · \(manifest.tripCount ?? 0) courses")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let manifestError {
                Label(manifestError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Text("Lance scripts/bus/build.js puis upload.js")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if let last = lastFetch {
                Divider().opacity(0.35)
                Text("Dernier horaire chargé")
                    .font(.caption.weight(.semibold))
                Text("\(last.screen) → \(last.source.uppercased())")
                    .font(.caption.monospaced())
                Text(last.at)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text("Ouvre un arrêt STAR pour enregistrer la source.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            lastFetch = BusScheduleDiagnostics.lastFetch()
        }
    }

    private func refresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        lastFetch = BusScheduleDiagnostics.lastFetch()
        do {
            manifest = try await BusScheduleService.shared.loadManifest(networkId: pilotNetworkId)
            manifestError = nil
        } catch {
            manifest = nil
            manifestError = "Manifest introuvable (HTTP ou bucket vide)"
        }
    }
}

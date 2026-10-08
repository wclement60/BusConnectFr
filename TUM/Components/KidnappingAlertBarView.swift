import SwiftUI

enum KidnappingAlertBarMetrics {
    static let collapsedHeight: CGFloat = 48
}

@MainActor
final class KidnappingAlertRouter: ObservableObject {
    static let shared = KidnappingAlertRouter()

    @Published var pendingAlert: KidnappingAlert?

    func openDetails(alert: KidnappingAlert) {
        pendingAlert = alert
    }

    func clearPendingAlert() {
        pendingAlert = nil
    }
}

@MainActor
final class KidnappingAlertsStore: ObservableObject {
    static let shared = KidnappingAlertsStore()

    @Published private(set) var alerts: [KidnappingAlert] = []
    @Published private(set) var isLoading = true
    @Published var currentAlertIndex = 0
    @Published var isExpanded = false

    private var refreshTask: Task<Void, Never>?
    private var rotationTask: Task<Void, Never>?

    var hasActiveAlerts: Bool { !alerts.isEmpty }

    var currentAlert: KidnappingAlert? {
        guard !alerts.isEmpty else { return nil }
        let index = min(max(currentAlertIndex, 0), alerts.count - 1)
        return alerts[index]
    }

    func start() {
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: 120 * 1_000_000_000)
            }
        }
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
        rotationTask?.cancel()
        rotationTask = nil
    }

    func refresh() async {
        do {
            let loaded = try await KidnappingAlertsService.loadActive()
            alerts = loaded
            if currentAlertIndex >= loaded.count {
                currentAlertIndex = 0
            }
            if loaded.isEmpty {
                isExpanded = false
            }
            if loaded.count <= 1 {
                rotationTask?.cancel()
                rotationTask = nil
            } else if rotationTask == nil {
                startRotation()
            }
        } catch {
            print("⚠️ Alertes enlèvement:", error.localizedDescription)
            alerts = []
            isExpanded = false
        }
        isLoading = false
    }

    func toggleExpanded() {
        withAnimation(.easeInOut(duration: 0.22)) {
            isExpanded.toggle()
        }
    }

    func showDetails(for alert: KidnappingAlert) {
        isExpanded = false
        KidnappingAlertRouter.shared.openDetails(alert: alert)
    }

    private func startRotation() {
        rotationTask?.cancel()
        rotationTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15 * 1_000_000_000)
                guard let self, self.alerts.count > 1 else { continue }
                await MainActor.run {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        self.currentAlertIndex = (self.currentAlertIndex + 1) % self.alerts.count
                        self.isExpanded = false
                    }
                }
            }
        }
    }
}

struct KidnappingAlertBarView: View {
    @ObservedObject var store: KidnappingAlertsStore

    var body: some View {
        if let alert = store.currentAlert {
            VStack(spacing: 0) {
                Button(action: store.toggleExpanded) {
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)

                        if store.isExpanded {
                            Spacer(minLength: 0)
                        } else {
                            Text("Une alerte enlèvement est en cours")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .multilineTextAlignment(.center)
                        }

                        HStack(spacing: 8) {
                            if store.alerts.count > 1 {
                                Text("\(store.currentAlertIndex + 1)/\(store.alerts.count)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.95))
                            }

                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.white)
                                .rotationEffect(.degrees(store.isExpanded ? 90 : 0))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if store.isExpanded {
                    expandedContent(for: alert)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }
            }
            .frame(maxWidth: .infinity)
            .background(Color.red)
        }
    }

    @ViewBuilder
    private func expandedContent(for alert: KidnappingAlert) -> some View {
        VStack(spacing: 10) {
            Text(alert.details?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                 ? (alert.details ?? alert.message)
                 : alert.message)
                .font(.subheadline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                store.showDetails(for: alert)
            } label: {
                Text("Voir détails")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.red)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Bannières globales intégrées au flux (réseau + enlèvement + mouvement social), au-dessus du contenu de chaque onglet.
struct AppTopBannersInline: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var network = NetworkMonitor.shared
    @ObservedObject private var kidnapping = KidnappingAlertsStore.shared
    @ObservedObject private var mouvementSocial = MouvementSocialEventsStore.shared

    var body: some View {
        VStack(spacing: 0) {
            if network.banner != .hidden {
                NetworkStatusBannerView(banner: network.banner)
                    .background(Color(.systemBackground))
            }
            if kidnapping.hasActiveAlerts {
                KidnappingAlertBarView(store: kidnapping)
            }
            if mouvementSocial.hasActiveEvents {
                MouvementSocialBarView(events: mouvementSocial.activeEvents)
            }
        }
        .background {
            topBannerBackground
                .ignoresSafeArea(edges: .top)
        }
        .task {
            kidnapping.start()
            mouvementSocial.start()
            await kidnapping.refresh()
            await mouvementSocial.refresh()
        }
    }

    @ViewBuilder
    private var topBannerBackground: some View {
        if network.banner != .hidden {
            (network.banner == .offline ? Color.red : Color.green)
                .opacity(0.12)
                .background(Color(.systemBackground))
        } else if kidnapping.hasActiveAlerts {
            Color.red
        } else if let event = mouvementSocial.activeEvents.first {
            MouvementSocialNavbarColors.gradient(for: event, colorScheme: colorScheme)
        }
    }
}

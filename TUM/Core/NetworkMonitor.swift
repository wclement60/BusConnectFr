import Foundation
import Network
import Combine

extension Notification.Name {
    /// Publié quand la connexion internet revient (rafraîchissement des écrans).
    static let networkDidBecomeAvailable = Notification.Name("com.tum.networkDidBecomeAvailable")
}

/// État réseau lisible depuis n'importe quel contexte (ex. actor SupabaseService).
enum NetworkConnectionState {
    private static let lock = NSLock()
    private static var _isConnected = true

    static var isConnected: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isConnected
    }

    static func setConnected(_ value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        _isConnected = value
    }
}

/// Surveille la connectivité réseau et déclenche un rafraîchissement à la reconnexion.
@MainActor
final class NetworkMonitor: ObservableObject {
    static let shared = NetworkMonitor()

    enum Banner: Equatable {
        case hidden
        case offline
        case restored
    }

    @Published private(set) var banner: Banner = .hidden

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.tum.networkmonitor")
    private var wasConnected = true
    /// true uniquement après une coupure réelle (connecté → hors ligne).
    private var hadConnectionLoss = false
    private var pendingDataRefresh = false
    private var hideRestoredTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?

    private init() {
        let initial = monitor.currentPath.status == .satisfied
        wasConnected = initial
        NetworkConnectionState.setConnected(initial)
        if !initial {
            banner = .offline
            pendingDataRefresh = true
        }

        monitor.pathUpdateHandler = { path in
            let connected = path.status == .satisfied
            Task { @MainActor in
                NetworkMonitor.shared.handlePathUpdate(connected: connected)
            }
        }
        monitor.start(queue: queue)
    }

    private func handlePathUpdate(connected: Bool) {
        NetworkConnectionState.setConnected(connected)

        if connected {
            let wasOfflineBefore = !wasConnected || banner == .offline

            if hadConnectionLoss {
                hadConnectionLoss = false
                scheduleReconnectRefresh(showRestoredBanner: true)
            } else if wasOfflineBefore {
                scheduleReconnectRefresh(showRestoredBanner: false)
            } else if banner == .offline {
                banner = .hidden
            }
        } else {
            if wasConnected {
                hadConnectionLoss = true
            }
            pendingDataRefresh = true
            hideRestoredTask?.cancel()
            refreshTask?.cancel()
            banner = .offline
        }

        wasConnected = connected
    }

    /// Appelé quand l'app revient au premier plan (reconnexion pendant l'arrière-plan).
    func handleAppBecameActive() {
        guard NetworkConnectionState.isConnected, pendingDataRefresh else { return }
        pendingDataRefresh = false

        if hadConnectionLoss {
            hadConnectionLoss = false
            banner = .restored
            scheduleHideRestoredBanner()
        } else if banner == .offline {
            banner = .hidden
        }

        Task { await performReconnectRefresh() }
    }

    private func scheduleReconnectRefresh(showRestoredBanner: Bool) {
        pendingDataRefresh = false

        if showRestoredBanner {
            banner = .restored
            scheduleHideRestoredBanner()
        } else if banner == .offline {
            banner = .hidden
        }

        refreshTask?.cancel()
        refreshTask = Task {
            // Petit debounce si le réseau flappe (Wi‑Fi ↔ 4G).
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            await performReconnectRefresh()
        }
    }

    private func scheduleHideRestoredBanner() {
        hideRestoredTask?.cancel()
        hideRestoredTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, NetworkConnectionState.isConnected else { return }
            banner = .hidden
        }
    }

    private func performReconnectRefresh() async {
        await SupabaseService.shared.invalidateNetworkCachesAfterReconnect()
        await SupabaseService.shared.refreshSessionAfterReconnect()

        let auth = AuthStore.shared
        if auth.isAuthenticated, let userId = auth.currentUser?.id {
            await auth.loadProfile(userId: userId)
            await NotificationPreferencesStore.shared.syncFromServer(userId: userId)
            await FavoritesStore.shared.syncFromServer()
            await AdminPermissionsStore.shared.load(
                userId: userId,
                modtools: auth.profile?.modtools
            )
        }
        await ConnectPlusStore.shared.refreshStatus()
        await DeviceTokenService.shared.uploadCurrentToken()
        await AppDelegate.syncInbox()

        NotificationCenter.default.post(name: .networkDidBecomeAvailable, object: nil)
    }
}

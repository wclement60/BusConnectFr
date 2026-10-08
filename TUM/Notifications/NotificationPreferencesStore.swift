import Foundation
import Combine

/// Préférences de notifications par type (opt-out, activées par défaut).
@MainActor
final class NotificationPreferencesStore: ObservableObject {
    static let shared = NotificationPreferencesStore()

    @Published private(set) var tripCancelled = true
    @Published private(set) var tripDelay = true
    @Published private(set) var busApproaching = false
    @Published private(set) var networkAlerts = true

    private var activeUserId: String?
    private var hasCustomizedPrefs = false
    private var hasUnsyncedLocalChanges = false
    private var preferencesGeneration: UInt = 0
    private var persistGeneration: UInt = 0
    private var persistTask: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?

    private init() {
        if let userId = UserDefaults.standard.string(forKey: "auth_user_id") {
            loadFromLocalCache(userId: userId)
        }
    }

    /// Réconcilie avec Supabase (source de vérité). Ne pousse jamais le cache local vers le serveur.
    func syncFromServer(userId: String) async {
        let previous = syncTask
        let task = Task {
            if let previous { await previous.value }
            await performSyncFromServer(userId: userId)
        }
        syncTask = task
        await task.value
    }

    private func performSyncFromServer(userId: String) async {
        activeUserId = userId
        await SupabaseService.shared.refreshSessionAfterReconnect()
        await flushPendingChanges(userId: userId)
        let generationAtFlush = preferencesGeneration
        guard preferencesGeneration == generationAtFlush else { return }

        do {
            guard let serverPrefs = try await SupabaseService.shared.fetchNotificationPreferencesIfExists(userId: userId) else {
                print("⚠️ NotificationPreferencesStore: aucune ligne user_preferences pour \(userId) (RLS ou compte)")
                return
            }
            guard preferencesGeneration == generationAtFlush else { return }

            apply(serverPrefs)
            hasUnsyncedLocalChanges = false
            saveToLocalCache(userId: userId, customized: true)
            enforceConnectPlusAccess()
        } catch {
            print("⚠️ NotificationPreferencesStore: sync serveur échouée:", error.localizedDescription)
        }
    }

    var canUseBusApproachingNotifications: Bool {
        ConnectPlusStore.shared.hasConnectPlusAccess
    }

    func enforceConnectPlusAccess() {
        guard !canUseBusApproachingNotifications, busApproaching else { return }
        busApproaching = false
        guard let userId = activeUserId ?? AuthStore.shared.currentUser?.id else { return }
        saveToLocalCache(userId: userId, customized: hasCustomizedPrefs)
        schedulePersist(userId: userId)
    }

    func setTripCancelled(_ enabled: Bool) {
        guard tripCancelled != enabled else { return }
        updateLocally { $0.tripCancelled = enabled }
    }

    func setTripDelay(_ enabled: Bool) {
        guard tripDelay != enabled else { return }
        updateLocally { $0.tripDelay = enabled }
    }

    func setBusApproaching(_ enabled: Bool) {
        if enabled && !canUseBusApproachingNotifications { return }
        guard busApproaching != enabled else { return }
        updateLocally { $0.busApproaching = enabled }
    }

    func setNetworkAlerts(_ enabled: Bool) {
        guard networkAlerts != enabled else { return }
        updateLocally { $0.networkAlerts = enabled }
    }

    func clearLocal(for userId: String? = nil) {
        persistTask?.cancel()
        persistTask = nil
        hasUnsyncedLocalChanges = false
        preferencesGeneration = 0
        persistGeneration = 0
        hasCustomizedPrefs = false
        tripCancelled = true
        tripDelay = true
        busApproaching = false
        networkAlerts = true
        activeUserId = nil

        let ids = [userId, UserDefaults.standard.string(forKey: "auth_user_id")].compactMap { $0 }
        for id in Set(ids) {
            UserDefaults.standard.removeObject(forKey: Self.cacheKey(for: id))
        }
    }

    // MARK: - Private

    private static func cacheKey(for userId: String) -> String {
        "notification_preferences_v1_\(userId)"
    }

    private struct CachedPrefs: Codable {
        let tripCancelled: Bool
        let tripDelay: Bool
        let busApproaching: Bool
        let networkAlerts: Bool
        let isCustomized: Bool?

        init(
            tripCancelled: Bool,
            tripDelay: Bool,
            busApproaching: Bool,
            networkAlerts: Bool,
            isCustomized: Bool
        ) {
            self.tripCancelled = tripCancelled
            self.tripDelay = tripDelay
            self.busApproaching = busApproaching
            self.networkAlerts = networkAlerts
            self.isCustomized = isCustomized
        }
    }

    private struct MutablePrefs {
        var tripCancelled: Bool
        var tripDelay: Bool
        var busApproaching: Bool
        var networkAlerts: Bool
    }

    private var currentPreferences: NotificationPreferences {
        NotificationPreferences(
            tripCancelled: tripCancelled,
            tripDelay: tripDelay,
            busApproaching: busApproaching,
            networkAlerts: networkAlerts
        )
    }

    private func updateLocally(_ mutate: (inout MutablePrefs) -> Void) {
        var prefs = MutablePrefs(
            tripCancelled: tripCancelled,
            tripDelay: tripDelay,
            busApproaching: busApproaching,
            networkAlerts: networkAlerts
        )
        mutate(&prefs)
        tripCancelled = prefs.tripCancelled
        tripDelay = prefs.tripDelay
        busApproaching = prefs.busApproaching
        networkAlerts = prefs.networkAlerts
        hasCustomizedPrefs = true
        hasUnsyncedLocalChanges = true
        preferencesGeneration &+= 1

        guard let userId = AuthStore.shared.currentUser?.id ?? activeUserId else { return }
        activeUserId = userId
        saveToLocalCache(userId: userId, customized: true)
        schedulePersist(userId: userId)
    }

    private func apply(_ prefs: NotificationPreferences) {
        tripCancelled = prefs.tripCancelled
        tripDelay = prefs.tripDelay
        busApproaching = prefs.busApproaching
        networkAlerts = prefs.networkAlerts
    }

    @discardableResult
    private func loadFromLocalCache(userId: String) -> Bool {
        activeUserId = userId
        let key = Self.cacheKey(for: userId)
        let data = UserDefaults.standard.data(forKey: key)
            ?? UserDefaults.standard.data(forKey: "notification_preferences_v1")

        guard
            let data,
            let cached = try? JSONDecoder().decode(CachedPrefs.self, from: data)
        else {
            hasCustomizedPrefs = false
            return false
        }

        tripCancelled = cached.tripCancelled
        tripDelay = cached.tripDelay
        busApproaching = cached.busApproaching
        networkAlerts = cached.networkAlerts
        hasCustomizedPrefs = cached.isCustomized ?? inferredCustomized(from: cached)

        if UserDefaults.standard.data(forKey: key) == nil {
            saveToLocalCache(userId: userId, customized: hasCustomizedPrefs)
            UserDefaults.standard.removeObject(forKey: "notification_preferences_v1")
        }

        return true
    }

    private func inferredCustomized(from cached: CachedPrefs) -> Bool {
        !cached.tripCancelled
            || !cached.tripDelay
            || cached.busApproaching
            || !cached.networkAlerts
    }

    private func saveToLocalCache(userId: String, customized: Bool) {
        activeUserId = userId
        hasCustomizedPrefs = customized
        let cached = CachedPrefs(
            tripCancelled: tripCancelled,
            tripDelay: tripDelay,
            busApproaching: busApproaching,
            networkAlerts: networkAlerts,
            isCustomized: customized
        )
        if let data = try? JSONEncoder().encode(cached) {
            UserDefaults.standard.set(data, forKey: Self.cacheKey(for: userId))
        }
    }

    private func schedulePersist(userId: String) {
        persistGeneration &+= 1
        let generation = persistGeneration
        persistTask = Task {
            defer { if persistGeneration == generation { persistTask = nil } }
            await persistToServer(userId: userId, generation: generation)
        }
    }

    private func flushPendingChanges(userId: String) async {
        for _ in 0..<4 {
            if let task = persistTask {
                await task.value
            } else if hasUnsyncedLocalChanges {
                await persistToServer(userId: userId, generation: persistGeneration)
            } else {
                break
            }
        }
    }

    private func persistToServer(userId: String, generation: UInt) async {
        let prefs = currentPreferences
        do {
            try await SupabaseService.shared.setNotificationPreferences(userId: userId, preferences: prefs)
            guard persistGeneration == generation else { return }
            hasUnsyncedLocalChanges = false
        } catch {
            print("⚠️ NotificationPreferencesStore: sauvegarde échouée:", error.localizedDescription)
        }
    }
}

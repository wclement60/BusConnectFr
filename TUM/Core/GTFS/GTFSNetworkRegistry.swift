import Foundation

extension Notification.Name {
    /// Posted on the main actor after a registry/publication change is applied.
    /// object is the network ID, or nil when the catalogue changed.
    static let gtfsPublishedDataDidChange = Notification.Name("gtfsPublishedDataDidChange")
}

/// The durable set is monotonic: disabling a migrated network must never revive
/// its obsolete SQL timetable. The app and widget share this routing decision.
final class GTFSNetworkSelection: @unchecked Sendable {
    static let shared = GTFSNetworkSelection()
    private let lock = NSLock()
    private let defaults: UserDefaults
    private let key: String
    private var managed: Set<String>

    private init() {
        defaults = UserDefaults(suiteName: "group.com.bustum.app") ?? .standard
        key = "gtfs.managedNetworks.v1." + (Config.gtfsServiceURL ?? "disabled")
        managed = Set(defaults.stringArray(forKey: key) ?? [])
        // STAR was activated before the registry endpoint was introduced.
        if Config.gtfsServiceURL != nil { managed.insert("STAR") }
    }

    func contains(_ networkId: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return managed.contains(networkId)
    }

    var networkIds: Set<String> {
        lock.lock(); defer { lock.unlock() }
        return managed
    }

    func merge(_ ids: [String]) {
        lock.lock(); defer { lock.unlock() }
        managed.formUnion(ids)
        defaults.set(managed.sorted(), forKey: key)
    }
}

actor GTFSNetworkRegistry {
    static let shared = GTFSNetworkRegistry()
    private var value: GTFSPublishedNetworks?
    private var checkedAt: Date?
    private var pending: Task<GTFSPublishedNetworks, Error>?
    private var client: GTFSPrototypeClient?

    init(client: GTFSPrototypeClient? = nil) { self.client = client }

    func refresh(force: Bool = false) async throws -> GTFSPublishedNetworks {
        guard let address = Config.gtfsServiceURL, let url = URL(string: address) else {
            throw GTFSAppDataError.disabled
        }
        if !force, let value, let checkedAt, Date().timeIntervalSince(checkedAt) < 60 { return value }
        if let pending { return try await pending.value }
        let transport: GTFSPrototypeClient
        if let client { transport = client }
        else { transport = try GTFSPrototypeClient(baseURL: url); client = transport }
        let task = Task {
            let latest = try await transport.networks()
            await self.install(latest)
            return latest
        }
        pending = task
        do {
            let latest = try await task.value
            pending = nil
            return latest
        } catch {
            pending = nil
            throw error
        }
    }

    private func install(_ latest: GTFSPublishedNetworks) async {
        let changed = value?.networks.map { "\($0.networkId):\($0.version)" } != latest.networks.map { "\($0.networkId):\($0.version)" }
        GTFSNetworkSelection.shared.merge(latest.managedNetworkIds)
        if changed { await GTFSAppDataService.shared.applyPublishedNetworks(latest.networks) }
        value = latest
        checkedAt = Date()
        if changed {
            await MainActor.run { NotificationCenter.default.post(name: .gtfsPublishedDataDidChange, object: nil) }
        }
    }

    func resolve(networkId: String) async throws -> Bool {
        guard Config.gtfsServiceURL != nil else { return false }
        // Previously migrated networks remain routed to the API during outages.
        if GTFSNetworkSelection.shared.contains(networkId) { return true }
        _ = try await refresh()
        return GTFSNetworkSelection.shared.contains(networkId)
    }
}

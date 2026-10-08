import Foundation

/// Trace la source des horaires (Storage exclusif vs Postgres) pour verifier le pilote bus.
enum BusScheduleDiagnostics {
    enum Source: String {
        case storage = "storage"
        case postgres = "postgres"
        /// Legacy — plus de repli Postgres pour les reseaux pilotes.
        case fallback = "fallback"
    }

    private static let key = "bus_schedule_last_fetch"

    struct LastFetch: Codable {
        let networkId: String
        let source: String
        let screen: String
        let at: String
    }

    static func record(networkId: String, source: Source, screen: String) {
        let entry = LastFetch(
            networkId: networkId,
            source: source.rawValue,
            screen: screen,
            at: ISO8601DateFormatter().string(from: Date())
        )
        if let data = try? JSONEncoder().encode(entry) {
            UserDefaults(suiteName: AppGroupConstants.suiteName)?.set(data, forKey: key)
        }
        #if DEBUG
        print("🚌 [BusSchedule] \(screen) \(networkId) → \(source.rawValue)")
        #endif
    }

    static func lastFetch() -> LastFetch? {
        guard let data = UserDefaults(suiteName: AppGroupConstants.suiteName)?.data(forKey: key) else {
            return nil
        }
        return try? JSONDecoder().decode(LastFetch.self, from: data)
    }

    static func clear() {
        UserDefaults(suiteName: AppGroupConstants.suiteName)?.removeObject(forKey: key)
    }
}

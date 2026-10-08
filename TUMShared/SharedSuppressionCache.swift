import Foundation

/// Cache App Group des suppressions d'arrêts — l'app écrit, le widget lit (même données que la timeline).
enum SharedSuppressionCache {
    private struct Entry: Codable {
        let reason: String
        let description: String?
    }

    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: AppGroupConstants.suiteName)
    }

    private static func cacheKey(networkId: String, date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        let day = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        return "manual_stop_suppressions_v1|\(networkId)|\(day)"
    }

    static func save(networkId: String, date: Date, lookup: [String: ManualStopSuppressionInfo]) {
        guard let defaults else { return }
        let payload = lookup.mapValues { Entry(reason: $0.reason, description: $0.description) }
        guard let data = try? JSONEncoder().encode(payload) else { return }
        defaults.set(data, forKey: cacheKey(networkId: networkId, date: date))
        defaults.set(Date().timeIntervalSince1970, forKey: cacheKey(networkId: networkId, date: date) + "|ts")
    }

    static func load(networkId: String, date: Date) -> [String: ManualStopSuppressionInfo]? {
        guard let defaults,
              let data = defaults.data(forKey: cacheKey(networkId: networkId, date: date)),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data),
              !decoded.isEmpty else { return nil }
        return decoded.mapValues { ManualStopSuppressionInfo(reason: $0.reason, description: $0.description) }
    }
}

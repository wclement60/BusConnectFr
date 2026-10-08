import Foundation

enum SharedFavoritesStorage {
    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: AppGroupConstants.suiteName)
    }

    static func load() -> [FavoriteStop] {
        guard let data = defaults?.data(forKey: AppGroupConstants.favoritesKey),
              let decoded = try? JSONDecoder().decode([FavoriteStop].self, from: data)
        else { return [] }
        return decoded
    }

    static func save(_ stops: [FavoriteStop]) {
        guard let data = try? JSONEncoder().encode(stops) else { return }
        defaults?.set(data, forKey: AppGroupConstants.favoritesKey)
    }

    /// Copie les favoris existants vers l'App Group (première ouverture après mise à jour).
    static func migrateFromStandardIfNeeded() {
        guard load().isEmpty,
              let data = UserDefaults.standard.data(forKey: AppGroupConstants.favoritesKey),
              let decoded = try? JSONDecoder().decode([FavoriteStop].self, from: data)
        else { return }
        save(decoded)
    }
}

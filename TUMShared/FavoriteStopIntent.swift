import AppIntents

// MARK: - Labels helpers

enum FavoriteStopWidgetLabels {
    /// Label affiché dans le picker : "[Nom réseau] Nom arrêt · Ville"
    static func pickerLabel(for favorite: FavoriteStop, networkName: String) -> String {
        var label = "[\(networkName)] \(favorite.stopName)"
        if let city = favorite.city, !city.isEmpty {
            label += " · \(city)"
        }
        return label
    }

    static func resolveFavorite(from label: String, favorites: [FavoriteStop], networkNames: [String: String]) -> FavoriteStop? {
        favorites.first {
            pickerLabel(for: $0, networkName: networkNames[$0.networkId] ?? $0.networkId.uppercased()) == label
        }
    }
}

// MARK: - Options provider

@available(iOS 17.0, *)
struct FavoriteStopOptionsProvider: DynamicOptionsProvider {

    /// Ligne minimale pour récupérer le nom du réseau
    private struct NetworkRow: Decodable {
        let networkId: String
        let networkName: String
    }

    func results() async throws -> [String] {
        let favorites = SharedFavoritesStorage.load().map { $0.normalized() }
        guard !favorites.isEmpty else { return [] }

        let networkNames = await fetchNetworkNames(for: favorites)
        let sorted = favorites.sorted {
            let na = networkNames[$0.networkId] ?? $0.networkId
            let nb = networkNames[$1.networkId] ?? $1.networkId
            if na != nb { return na.localizedCompare(nb) == .orderedAscending }
            return $0.stopName.localizedCompare($1.stopName) == .orderedAscending
        }
        return sorted.map {
            FavoriteStopWidgetLabels.pickerLabel(
                for: $0,
                networkName: networkNames[$0.networkId] ?? $0.networkId.uppercased()
            )
        }
    }

    func defaultResult() async -> String? {
        let favorites = SharedFavoritesStorage.load().map { $0.normalized() }
        guard !favorites.isEmpty else { return nil }
        let networkNames = await fetchNetworkNames(for: favorites)
        let first = favorites.sorted {
            let na = networkNames[$0.networkId] ?? $0.networkId
            let nb = networkNames[$1.networkId] ?? $1.networkId
            return na.localizedCompare(nb) == .orderedAscending
        }.first!
        return FavoriteStopWidgetLabels.pickerLabel(
            for: first,
            networkName: networkNames[first.networkId] ?? first.networkId.uppercased()
        )
    }

    // MARK: - Helpers

    private func fetchNetworkNames(for favorites: [FavoriteStop]) async -> [String: String] {
        // Use cached networkName if already stored in the favorite
        var result: [String: String] = [:]
        for fav in favorites {
            if let name = fav.networkName, !name.isEmpty {
                result[fav.networkId] = name
            }
        }
        let missing = Set(favorites.map(\.networkId)).subtracting(result.keys)
        guard !missing.isEmpty else { return result }

        // Fetch from Supabase for missing ones
        let rows: [NetworkRow] = (try? await SupabaseService.shared.fetch(
            from: "networks",
            query: [:],
            select: "network_id,network_name"
        )) ?? []
        for row in rows where missing.contains(row.networkId) {
            result[row.networkId] = row.networkName
        }
        return result
    }
}

// MARK: - Widget config intent

@available(iOS 17.0, *)
struct FavoriteStopWidgetConfig: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Arrêt favori"
    static var description = IntentDescription("Choisissez un arrêt parmi vos favoris.")

    @Parameter(title: "Arrêt", optionsProvider: FavoriteStopOptionsProvider())
    var stopLabel: String?

    init() { stopLabel = nil }
    init(stopLabel: String?) { self.stopLabel = stopLabel }
}

// MARK: - Resolver

@available(iOS 17.0, *)
enum FavoriteStopWidgetResolver {
    static func resolve(from configuration: FavoriteStopWidgetConfig) -> FavoriteStop? {
        guard let stopLabel = configuration.stopLabel, !stopLabel.isEmpty else { return nil }
        let favorites = SharedFavoritesStorage.load().map { $0.normalized() }
        // Match by suffix (stopName · city) to avoid needing networkNames at render time
        return favorites.first {
            let suffix = stopLabel
                .components(separatedBy: "] ")
                .dropFirst()
                .joined(separator: "] ")
            let label = $0.stopName + ($0.city.map { " · \($0)" } ?? "")
            return suffix == label
        } ?? favorites.first {
            // Fallback: full label match with networkId as name
            FavoriteStopWidgetLabels.pickerLabel(
                for: $0,
                networkName: $0.networkId.uppercased()
            ) == stopLabel
        }
    }
}

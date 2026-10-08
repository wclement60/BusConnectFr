import Foundation
import Combine
import WidgetKit

@MainActor
final class FavoritesStore: ObservableObject {
    static let shared = FavoritesStore()
    private init() {
        SharedFavoritesStorage.migrateFromStandardIfNeeded()
        load()
    }

    @Published var stops: [FavoriteStop] = []

    // MARK: - Add / Remove

    func add(_ stop: BusStop) {
        guard !isFavorite(stopId: stop.stopId, networkId: stop.networkId) else { return }
        let fav = FavoriteStop(
            id: FavoriteStop.stableId(networkId: stop.networkId, stopId: stop.stopId),
            stopId: stop.stopId,
            networkId: stop.networkId,
            stopName: stop.stopName,
            addedAt: Date()
        )
        stops.append(fav)
        save()
        syncAddToServer(stopId: stop.stopId, networkId: stop.networkId,
                        stopName: stop.stopName,
                        stopLat: stop.stopLat, stopLon: stop.stopLon)
    }

    func addManual(stopId: String, networkId: String, stopName: String,
                   stopLat: Double? = nil, stopLon: Double? = nil) {
        guard !isFavorite(stopId: stopId, networkId: networkId) else { return }
        let fav = FavoriteStop(
            id: FavoriteStop.stableId(networkId: networkId, stopId: stopId),
            stopId: stopId,
            networkId: networkId,
            stopName: stopName,
            addedAt: Date()
        )
        stops.append(fav)
        save()
        syncAddToServer(stopId: stopId, networkId: networkId,
                        stopName: stopName, stopLat: stopLat, stopLon: stopLon)
    }

    func remove(stopId: String, networkId: String) {
        stops.removeAll { $0.stopId == stopId && $0.networkId == networkId }
        save()
        syncRemoveFromServer(stopId: stopId, networkId: networkId)
    }

    func isFavorite(stopId: String, networkId: String) -> Bool {
        stops.contains { $0.stopId == stopId && $0.networkId == networkId }
    }

    // MARK: - Server sync

    /// Remplace les favoris locaux par les données Supabase (appelé par FavoritesManagementViewModel)
    func replaceFromServer(_ rows: [SupabaseService.FavoriteStopRow],
                           metaMap: [String: SupabaseService.FavoriteStopMeta] = [:],
                           networkNameMap: [String: String] = [:]) {
        let previousIDFM = Dictionary(stops.filter { IDFMTransportSource.matches($0.networkId) }
            .map { ("\($0.networkId)-\($0.stopId)", $0) }, uniquingKeysWith: { first, _ in first })
        stops = rows.map { row in
            let key = "\(row.networkId)-\(row.stopId)"
            let meta = metaMap[key]
            let previous = previousIDFM[key]
            let resolvedName = meta?.stopName ?? previous?.stopName ?? row.stopName
            let resolvedCity = meta?.city ?? previous?.city
            return FavoriteStop(
                id: FavoriteStop.stableId(networkId: row.networkId, stopId: row.stopId),
                stopId: row.stopId,
                networkId: row.networkId,
                stopName: TimetableStopCity.displayStopName(resolvedName, city: resolvedCity),
                city: resolvedCity,
                networkName: networkNameMap[row.networkId]
                    ?? (IDFMTransportSource.matches(row.networkId) ? IDFMTransportSource.network.networkName : nil),
                addedAt: Date()
            )
        }
        save()
    }

    /// Apply optional API labels only to the current favorites. An in-flight
    /// metadata response cannot restore a stop the user has since removed.
    func enrichMetadata(_ metaMap: [String: SupabaseService.FavoriteStopMeta],
                        networkNameMap: [String: String] = [:]) {
        let enriched = stops.map { stop in
            let meta = metaMap["\(stop.networkId)-\(stop.stopId)"]
            let city = meta?.city ?? stop.city
            return FavoriteStop(
                id: stop.id, stopId: stop.stopId, networkId: stop.networkId,
                stopName: TimetableStopCity.displayStopName(meta?.stopName ?? stop.stopName, city: city),
                city: city,
                networkName: networkNameMap[stop.networkId] ?? stop.networkName
                    ?? (IDFMTransportSource.matches(stop.networkId) ? IDFMTransportSource.network.networkName : nil),
                addedAt: stop.addedAt
            )
        }
        guard enriched != stops else { return }
        stops = enriched
        save()
    }

    /// Appelé après connexion pour récupérer les favoris du serveur (source de vérité)
    func syncFromServer() async {
        guard let userId = AuthStore.shared.currentUser?.id else { return }
        guard let rows = try? await SupabaseService.shared.fetchFavoriteStops(userId: userId) else { return }
        guard AuthStore.shared.currentUser?.id == userId, !Task.isCancelled else { return }
        let hasIDFM = rows.contains { IDFMTransportSource.matches($0.networkId) }
        if hasIDFM { replaceFromServer(rows) }
        async let metaMapTask = SupabaseService.shared.fetchCitiesForFavoriteStops(rows)
        async let networkMapTask = fetchNetworkNames(for: Set(rows.map(\.networkId)))
        let (metaMap, networkNameMap) = await (metaMapTask, networkMapTask)
        guard AuthStore.shared.currentUser?.id == userId, !Task.isCancelled else { return }
        if hasIDFM {
            enrichMetadata(metaMap, networkNameMap: networkNameMap)
        } else {
            replaceFromServer(rows, metaMap: metaMap, networkNameMap: networkNameMap)
        }
    }

    private func fetchNetworkNames(for ids: Set<String>) async -> [String: String] {
        struct NetworkRow: Decodable { let networkId: String; let networkName: String }
        let rows: [NetworkRow] = (try? await SupabaseService.shared.fetch(
            from: "networks", query: [:], select: "network_id,network_name"
        )) ?? []
        var names = Dictionary(uniqueKeysWithValues: rows.map { ($0.networkId, $0.networkName) })
        for id in ids where IDFMTransportSource.matches(id) {
            let serverName = rows.first { IDFMTransportSource.matches($0.networkId) }?.networkName
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let existingName = stops.first { IDFMTransportSource.matches($0.networkId) && $0.networkName?.isEmpty == false }?.networkName
            let metadata = BusNetwork(
                networkId: id,
                networkName: serverName.flatMap { $0.isEmpty ? nil : $0 } ?? existingName ?? "",
                networkDescription: nil,
                region: nil
            )
            names[id] = IDFMTransportSource.configuredNetwork(from: metadata).networkName
        }
        return names
    }

    /// Vide les favoris locaux (appelé à la déconnexion)
    func clearLocal() {
        stops = []
        SharedFavoritesStorage.save([])
        UserDefaults.standard.removeObject(forKey: AppGroupConstants.favoritesKey)
    }

    // MARK: - Persistence

    func save() {
        stops = stops.map { $0.normalized() }
        SharedFavoritesStorage.save(stops)
        WidgetCenter.shared.reloadTimelines(ofKind: "FavoriteStopWidgetV2")
    }

    private func load() {
        let raw = SharedFavoritesStorage.load()
        let normalized = raw.map { $0.normalized() }
        stops = normalized
        if raw.contains(where: { $0.id != $0.stableId }) {
            SharedFavoritesStorage.save(normalized)
            WidgetCenter.shared.reloadTimelines(ofKind: "FavoriteStopWidgetV2")
        }
    }

    // MARK: - Background Supabase calls

    private func syncAddToServer(stopId: String, networkId: String,
                                  stopName: String, stopLat: Double?, stopLon: Double?) {
        guard let userId = AuthStore.shared.currentUser?.id else { return }
        Task {
            try? await SupabaseService.shared.addFavoriteStop(
                userId: userId,
                stopId: stopId,
                networkId: networkId,
                stopName: stopName,
                stopLat: stopLat,
                stopLon: stopLon
            )
        }
    }

    private func syncRemoveFromServer(stopId: String, networkId: String) {
        guard let userId = AuthStore.shared.currentUser?.id else { return }
        Task {
            try? await SupabaseService.shared.removeFavoriteStop(
                userId: userId,
                stopId: stopId,
                networkId: networkId
            )
        }
    }
}

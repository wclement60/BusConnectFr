import SwiftUI

/// Même écran carte + timeline pour tous les réseaux.
/// Réseau CITYWAY → horaires + véhicules live Cityway (SDH Server R).
/// Sinon GTFS / GTFS-RT / SIRI / position approx.
struct LineScheduleDestination: View {
    let route: BusRoute
    let directionId: Int
    let directionName: String
    let preloadedDirections: [RouteDirection]
    var networkType: String? = nil
    var initialFavoriteTrip: FavoriteTrip? = nil
    var initialDate: Date? = nil

    var body: some View {
        LineScheduleMapView(
            route: route,
            directionId: directionId,
            directionName: directionName,
            preloadedDirections: preloadedDirections,
            networkType: networkType,
            initialFavoriteTrip: initialFavoriteTrip,
            initialDate: initialDate
        )
    }
}

actor LineScheduleRoutingCache {
    static let shared = LineScheduleRoutingCache()

    func usesCitywayMap(networkId: String, networkType: String?) async -> Bool {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) { return false }
        } catch {
            // The schedule loader reports registry failures; never route an unknown source to Cityway.
            return false
        }
        if IDFMTransportSource.matches(networkId) { return true }
        if InstantSystemNetworkSource.source(forTumNetworkId: networkId) != nil {
            return false
        }
        if IleviaTrafficSource.matches(tumNetworkId: networkId) {
            return false
        }
        if CitywaySDHLineResolver.matchesCitywayNetworkType(networkType) {
            return true
        }
        return await CitywaySDHLineResolver.isServerRNetwork(
            networkId: networkId,
            networkType: networkType
        )
    }
}

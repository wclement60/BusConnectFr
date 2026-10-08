import SwiftUI

/// Vue de chargement direct pour les notifications de course supprimée.
/// Fetch le BusRoute + la direction du trip concerné, puis ouvre TimetableView
/// directement sur la bonne direction/course, sans passer par réseau → ligne → direction.
struct RouteFromNotificationView: View {
    let routeId: String
    let networkId: String
    let tripId: String?

    @State private var route: BusRoute? = nil
    @State private var directions: [RouteDirection] = []
    @State private var targetDirectionId: Int? = nil
    @State private var isLoading = true
    @State private var error: String? = nil

    var body: some View {
        Group {
            if isLoading {
                VStack(spacing: 16) {
                    ProgressView()
                    Text("Chargement de la ligne…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.orange)
                    Text("Erreur")
                        .font(.headline)
                    Text(error)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                    Button("Réessayer") { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let route {
                let dirId = targetDirectionId ?? directions.first?.directionId ?? 0
                let dirName = directions.first(where: { $0.directionId == dirId })?.displayName
                    ?? directions.first?.displayName
                    ?? "Direction"
                TimetableView(
                    route: route,
                    directionId: dirId,
                    directionName: dirName,
                    initialTripId: tripId,
                    preloadedDirections: directions.isEmpty ? nil : directions
                )
            }
        }
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        error = nil
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                let service = GTFSAppDataService.shared
                guard let selected = try await service.routes(networkId: networkId).first(where: { $0.routeId == routeId }) else { throw GTFSAppDataError.tripNotFound }
                let dirs = try await service.directions(networkId: networkId, routeId: routeId)
                if let tripId {
                    guard let trip = try await service.lookupTrip(networkId: networkId, tripId: tripId), trip.routeId == routeId else { throw GTFSAppDataError.tripNotFound }
                    targetDirectionId = trip.directionId
                }
                route = selected
                directions = dirs
                isLoading = false
                return
            }
            // 1. Fetch la ligne et les directions en parallèle
            async let routeFetch: [BusRoute] = SupabaseService.shared.fetch(
                from: "routes",
                query: ["network_id": "eq.\(networkId)", "route_id": "eq.\(routeId)"],
                select: "route_id,network_id,route_short_name,route_long_name,route_desc,route_type,route_color,route_text_color,etat,display_order,route_sort_order",
                limit: 1
            )

            async let dirsFetch: [RouteDirection] = (try? await SupabaseService.shared.rpc(
                "get_route_directions",
                params: ["route_id_param": routeId, "network_id_param": networkId]
            )) ?? []

            // 2. Si on a un tripId, récupérer aussi sa direction_id
            var tripDirId: Int? = nil
            if let tripId {
                struct TripRow: Decodable { let directionId: Int? }
                let trips: [TripRow] = (try? await SupabaseService.shared.fetch(
                    from: "trips",
                    query: ["network_id": "eq.\(networkId)", "trip_id": "eq.\(tripId)"],
                    select: "direction_id",
                    limit: 1
                )) ?? []
                tripDirId = trips.first?.directionId
            }

            let fetchedRoutes = try await routeFetch
            guard let r = fetchedRoutes.first else {
                error = "Ligne introuvable."
                isLoading = false
                return
            }

            let dirs = await dirsFetch
            route = r
            directions = dirs.isEmpty
                ? [RouteDirection(directionId: 0, terminusNames: ["Direction 0"]),
                   RouteDirection(directionId: 1, terminusNames: ["Direction 1"])]
                : dirs
            targetDirectionId = tripDirId

        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }
}

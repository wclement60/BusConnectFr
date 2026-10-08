import Foundation
import CoreLocation

@main enum GTFSDeploymentSmoke {
    static func main() async throws {
        let registry = try await GTFSNetworkRegistry.shared.refresh(force: true)
        guard registry.networks.contains(where: { $0.networkId == "STAR" }) else { fatalError("STAR missing from registry") }
        let service = GTFSAppDataService.shared
        let manifest = try await service.manifest(networkId: "STAR")
        let routes = try await service.routes(networkId: "STAR")
        let route = routes.first(where: { $0.routeShortName == "C1" }) ?? routes[0]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: manifest.timezone) ?? TimeZone(secondsFromGMT: 0)!
        let sourceDate = DateFormatter()
        sourceDate.calendar = calendar
        sourceDate.locale = Locale(identifier: "en_US_POSIX")
        sourceDate.timeZone = calendar.timeZone
        sourceDate.dateFormat = "yyyyMMdd"
        let firstServiceDay = manifest.serviceStart.flatMap { sourceDate.date(from: $0) } ?? Date()
        let date = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: firstServiceDay)!
        sourceDate.dateFormat = "yyyy-MM-dd"
        let serviceDate = sourceDate.string(from: date)
        let trips = try await service.trips(networkId: "STAR", routeId: route.routeId, directionId: nil, date: date)
        guard let trip = trips.first else { fatalError("No active trip") }
        let stops = try await service.tripStopTimes(networkId: "STAR", tripId: trip.tripId)
        guard let first = stops.first?.stopId, let last = stops.last?.stopId, stops.count > 1 else { fatalError("No trip stops") }
        let active = try await service.tripRunsOnDate(networkId: "STAR", tripId: trip.tripId, date: date)
        precondition(active)
        let departures = try await service.departures(networkId: "STAR", stopIds: [first], serviceDate: serviceDate)
        precondition(departures.contains { $0.tripId == trip.tripId })
        let map = try await service.networkMapData(networkId: "STAR")
        precondition(map.routes.count == routes.count && !map.routeShapes.isEmpty && !map.stops.isEmpty)
        let mapping = try await service.stopRouteMapping(networkId: "STAR")
        precondition(mapping[first]?.contains(route.routeId) == true)
        let client = try GTFSPrototypeClient(baseURL: URL(string: Config.gtfsServiceURL!)!)
        let itinerary = try await client.itineraries(networkId: "STAR", originStopIds: [first], destinationStopIds: [last], serviceDate: serviceDate, from: trips.first?.firstDepartureTime ?? "08:00:00", maxTransfers: 0, limit: 2, version: manifest.version)
        precondition(!itinerary.items.isEmpty)
        print("Published GTFS smoke PASS: registry, manifest, routes, calendar, trip stops, stop departures, network map, stop mapping, direct itinerary. Version \(manifest.version). No user writes or notifications.")
    }
}

import Foundation
import CoreLocation

// EXTRACTED_DEPOT

private struct Stop {
    var latitude: Double
    var longitude: Double
}
private struct Cell {
    var date: Date
    var delayMinutes: Int?
}
private struct Row {
    var id: Int
    var stop: Stop
    var cell: Cell
}
private struct Vehicle {
    var id: String
    var tripId: String?
    var coordinate: CLLocationCoordinate2D?
}
private struct Trip { var id: Int }

private enum CitywayDepotCatalog {
    static let shared = CitywayDepotCatalogFixture()
}
private final class CitywayDepotCatalogFixture {
    var records: [CitywayDepotDestination.Record]?
    func location(for raw: String?, networkId: String) -> CitywayDepotDestination.Location? {
        CitywayDepotDestination.location(for: raw, networkId: networkId, catalog: records)
    }
}
private struct DepotRouteFixture { var networkId = "TOHM" }

private final class TimelineFixture {
    var route = DepotRouteFixture()
    var selectedDepotDestination: String? = "DEPOT CREIL RD"
    var selectedDepotVehicle: Vehicle?
    var timelineStops: [Row] = []
    var currentTrip: Trip? = nil
    var journeyByVehicleId: [String: Int] = [:]
    var depotLegFloor: (key: String, progress: Double)?
    var realtimeDelay: Int?
    func stopTimeDelay(for row: Row) -> Int? { realtimeDelay }
    func receivePosition() { updateDepotLegProgress() }

    // EXTRACTED_PROGRESS
}

private enum LineScheduleTimelineRail { static let centerX: CGFloat = 106 }
private struct RailVM {
    var selectedDepotLegProgress: Double?
    func displayedBusTimelineProgress() -> Double? { nil }
}
private struct BusRail { var progress: Double? }
private struct RailFixture {
    var vm = RailVM(selectedDepotLegProgress: 0.5)
    var busRail = BusRail(progress: 0.8)
    var stops = [0, 1]
    var railDotCenters: [Int: CGPoint] = [
        0: CGPoint(x: 106, y: 28), 1: CGPoint(x: 106, y: 84),
        2: CGPoint(x: 106, y: 324),
    ]
    var point: CGPoint? { busPoint }
    // EXTRACTED_BUS_POINT
}

@main
private struct DepotTests {
    static func main() {
        var checks = 0
        func require(_ condition: Bool, _ message: String) {
            precondition(condition, message)
            checks += 1
        }
        let depot = CitywayDepotDestination.location(for: " Vers DÉPÔT CREIL RD ")!
        require(depot.city == "Creil", "Recognise accented names and the Vers prefix")
        require(depot.coordinate.latitude == 49.272421 && depot.coordinate.longitude == 2.495467,
                "Use the coordinates supplied for Creil RD")
        require(CitywayDepotDestination.location(for: "DEPOT CREIL AUTRE") == nil,
                "Do not assign RD coordinates to another depot")
        require(CitywayDepotDestination.location(for: "DEPOT SENLIS") == nil, "Unknown depot")
        require(CitywayDepotDestination.location(for: "Gare de Creil") == nil, "Passenger destination")

        // Synthetic north-south journey, so the expected fractions are known.
        let origin = CLLocationCoordinate2D(latitude: 49.302421, longitude: 2.495467)
        func coordinate(_ fraction: Double) -> CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: origin.latitude + (depot.coordinate.latitude - origin.latitude) * fraction,
                                   longitude: origin.longitude)
        }
        func progress(_ coordinate: CLLocationCoordinate2D) -> Double? {
            CitywayDepotLegProgress.fraction(from: origin, to: depot.coordinate, vehicle: coordinate)
        }
        require(progress(origin) == 0, "At the terminus")
        require(abs(progress(coordinate(0.5))! - 0.5) < 0.002, "Halfway to the depot")
        require(progress(coordinate(0.8))! > progress(coordinate(0.3))!, "GPS advances the icon")
        require(progress(depot.coordinate) == 1, "At the depot")
        require(progress(coordinate(-0.2)) == 0, "Clamp before the origin")
        require(progress(coordinate(1.2))! < 1, "Do not declare arrival beyond the depot")
        require(progress(CLLocationCoordinate2D(latitude: .nan, longitude: 2.49)) == nil, "Invalid GPS")
        require(CitywayDepotLegProgress.fraction(from: origin, to: origin, vehicle: origin) == nil,
                "No division by zero")

        let vm = TimelineFixture()
        let departure = Date().addingTimeInterval(-600)
        vm.timelineStops = [Row(id: 1, stop: Stop(latitude: origin.latitude, longitude: origin.longitude),
                               cell: Cell(date: departure, delayMinutes: nil))]
        vm.selectedDepotVehicle = Vehicle(id: "bus", tripId: "journey", coordinate: coordinate(0.3))
        require(abs(vm.selectedDepotLegProgress! - 0.3) < 0.002,
                "GPS works without a matching GTFS trip")
        vm.receivePosition()
        vm.selectedDepotVehicle?.coordinate = coordinate(0.6)
        vm.receivePosition()
        require(abs(vm.selectedDepotLegProgress! - 0.6) < 0.002, "Continue toward the depot")
        vm.selectedDepotVehicle?.coordinate = coordinate(0.59)
        vm.receivePosition()
        require(vm.selectedDepotLegProgress! >= 0.599, "Ignore small backwards GPS jitter")
        let creil = CitywayDepotDestination.Record(id: "creil", name: "DEPOT CREIL RD", networkId: nil,
            city: "Creil", latitude: depot.coordinate.latitude, longitude: depot.coordinate.longitude, isActive: true)
        CitywayDepotCatalog.shared.records = [creil,
            CitywayDepotDestination.Record(id: "other", name: "DEPOT AUTRE", networkId: nil,
                city: "Autre", latitude: 49.5, longitude: 2.5, isActive: true)]
        vm.receivePosition()
        require(vm.selectedDepotLegProgress! >= 0.599, "An unrelated admin edit preserves GPS progress")
        let moved = CLLocationCoordinate2D(latitude: depot.coordinate.latitude - 0.02, longitude: depot.coordinate.longitude)
        CitywayDepotCatalog.shared.records = [CitywayDepotDestination.Record(id: "creil", name: creil.name,
            networkId: nil, city: creil.city, latitude: moved.latitude, longitude: moved.longitude, isActive: true)]
        vm.receivePosition()
        let movedProgress = CitywayDepotLegProgress.fraction(from: origin, to: moved, vehicle: coordinate(0.59))!
        require(abs(vm.selectedDepotLegProgress! - movedProgress) < 0.001, "Changed depot coordinates reset the old GPS floor")
        CitywayDepotCatalog.shared.records = []
        vm.receivePosition()
        require(vm.depotLegFloor == nil && vm.selectedDepotLocation == nil, "Remote deletion clears the depot leg")
        CitywayDepotCatalog.shared.records = nil
        vm.receivePosition()
        vm.selectedDepotVehicle?.tripId = "next-journey"
        require(abs(vm.selectedDepotLegProgress! - 0.59) < 0.002, "New journey clears the old floor")
        vm.selectedDepotVehicle?.id = "other-bus"
        vm.selectedDepotVehicle?.coordinate = coordinate(0.2)
        require(abs(vm.selectedDepotLegProgress! - 0.2) < 0.002, "Different bus has independent progress")
        vm.timelineStops[0].cell.date = Date().addingTimeInterval(600)
        require(vm.selectedDepotLegProgress == nil, "Depot announced before the passenger terminus")
        vm.timelineStops[0].cell.date = departure
        vm.realtimeDelay = 20
        require(vm.selectedDepotLegProgress == nil, "Respect delayed arrival at the terminus")
        vm.realtimeDelay = nil
        vm.selectedDepotDestination = "DEPOT SENLIS"
        require(vm.selectedDepotLegProgress == nil, "No fabricated progress for an unknown depot")
        vm.selectedDepotDestination = "DEPOT CREIL RD"
        vm.selectedDepotVehicle?.coordinate = nil
        require(vm.selectedDepotLegProgress == nil, "Missing GPS")
        vm.selectedDepotVehicle = nil
        vm.receivePosition()
        require(vm.depotLegFloor == nil, "Clear progress when the vehicle disappears")

        var rail = RailFixture()
        require(rail.point?.y == 204, "Halfway along the extended depot segment, beyond the last passenger stop")
        rail.vm.selectedDepotLegProgress = 0
        require(rail.point?.y == 84, "Start at the last passenger stop")
        rail.vm.selectedDepotLegProgress = 1
        require(rail.point?.y == 324, "Reach the depot dot")
        rail.vm.selectedDepotLegProgress = nil
        require(abs(rail.point!.y - 72.8) < 0.001, "Normal passenger rail is unchanged")
        rail.vm.selectedDepotLegProgress = 0.5
        rail.busRail.progress = nil
        require(rail.point?.y == 204, "Depot icon does not require a GTFS passenger rail position")
        print("Cityway depot regression tests passed: \(checks) checks")
    }
}

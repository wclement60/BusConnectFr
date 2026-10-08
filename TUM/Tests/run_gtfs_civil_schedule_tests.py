#!/usr/bin/env python3
"""Execute actual published line loading/hydration with recurring overnight trips."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]

def block(source, marker):
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    depth = 0
    for end in range(source.index('{', start), len(source)):
        depth += (source[end] == '{') - (source[end] == '}')
        if depth == 0:
            return source[start:end + 1].replace('private ', '')
    raise AssertionError(marker)

models = (root / 'Core/Models/Models.swift').read_text()
core = (root / 'Core/GTFS/GTFSAppDataService.swift').read_text()
line = (root / 'Core/Cityway/GtfsLineScheduleService.swift').read_text()
cityway = (root / 'Core/Cityway/CitywayLineScheduleService.swift').read_text()
support = 'import Foundation\nimport CoreLocation\n'
support += '\n'.join(block(models, m) for m in ['struct AvailableTrip:', 'struct StopTimeEntry:', 'struct StopInfo:', 'struct RouteDirection:'])
support += '\nenum GTFSAppSource {\nstatic func resolve(networkId: String) async throws -> Bool { true }\n'
support += '\n'.join(block(core, m) for m in ['static func serviceDateString(', 'static func dateFromGTFS(', 'static func secondsFromGTFS(']) + '\n}\n'
support += block(core, 'enum GTFSCivilServiceDay {') + '\n'
support += '\n'.join(block(cityway, m) for m in ['struct CitywayScheduleStop:', 'struct CitywayScheduleTrip:',
    'struct CitywayScheduleCell:', 'struct CitywayTripRealtimeHour:', 'struct CitywayLineSchedule:',
    'struct CitywayLineGeometry {', 'struct CitywayLineScheduleBundle {'])
support += '''
extension CitywayLineScheduleBundle {
    func fillingStaticLayout(stops: [CitywayScheduleStop], polylines: [[CLLocationCoordinate2D]], directionNames: [Int:String]) -> Self { self }
}
enum CitywayLineScheduleService {
    static func clock(from date: Date) -> String { "clock" }
}
actor GTFSAppDataService {
    static let shared = GTFSAppDataService()
    struct Manifest { let timezone = "Europe/Paris" }
    func manifest(networkId: String) async throws -> Manifest { Manifest() }
    func civilTrips(networkId: String, routeId: String, directionId: Int?, date: Date) async throws -> [AvailableTrip] {
        let row = AvailableTrip(tripId: "IDFM:recurring", networkId: networkId, routeId: routeId, directionId: 0,
            firstDepartureTime: "23:45:00", lastArrivalTime: "25:00:00", tripHeadsign: "Destination")
        let prior = Calendar.current.date(byAdding: .day, value: -1, to: date)!
        return GTFSCivilServiceDay.trips([row], serviceDate: prior, selectedDate: date, dayOffset: -1, timeZone: "Europe/Paris")
            + GTFSCivilServiceDay.trips([row], serviceDate: date, selectedDate: date, dayOffset: 0, timeZone: "Europe/Paris")
    }
    func tripStopTimes(networkId: String, tripId: String) async throws -> [StopTimeEntry] {
        let visits: [(String, Int)] = [("23:45:00", 0), ("24:00:00", 1), ("25:00:00", 5)]
        return visits.map { raw, sequence in
            StopTimeEntry(stopId: "IDFM:\\(sequence)", arrivalTime: raw, departureTime: raw, stopSequence: sequence,
                stops: StopInfo(stopId: "IDFM:\\(sequence)", stopName: "Stop", city: nil, stopDesc: nil, stopLat: 48.8, stopLon: 2.3))
        }
    }
    func routeStops(networkId: String, routeId: String) async throws -> [StopTimeEntry] {
        try await tripStopTimes(networkId: networkId, tripId: "IDFM:recurring")
    }
    func routeShapes(networkId: String, routeId: String) async throws -> [[CLLocationCoordinate2D]] { [] }
}
actor GtfsLineScheduleService {
    func loadStopTimes(networkId: String, tripId: String) async -> [StopTimeEntry] { [] }
'''
support += '\n'.join(block(line, m) for m in ['struct Loaded:', 'private enum PrototypeScheduleError:',
    'private func loadPrototype(', 'func tripSchedule(', 'private static func registerIdentity(',
    'private static func validateStopIdentities(', 'private func stop(from row:',
    'private static func citywayDirection(', 'static func stableId(', 'static func date(fromGtfsTime'])
support += '\n}\n'
support += '''
@main enum Tests {
    static func main() async throws {
        let day = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 8, hour: 12))!
        let loader = GtfsLineScheduleService()
        let loaded = try await loader.loadPrototype(networkId: "IDFM", routeId: "IDFM:C01420", routeShortName: "N12", date: day, gtfsDirections: [])
        let trips = loaded.bundle.schedules[1]!.trips
        precondition(trips.count == 2 && trips[0].id != trips[1].id, "Two operating days cannot collide in displayed trip identity")
        precondition(loaded.tripIdByInt.values.allSatisfy { $0 == "IDFM:recurring" }, "Source trip ID is preserved separately")
        precondition(loaded.intByTripId["IDFM:recurring"] == nil, "Raw-ID-only selection refuses an ambiguous recurring course")
        precondition(loaded.intByServiceIdentity.count == 2 && loaded.serviceDateByInt.count == 2)
        for trip in trips {
            let serviceDate = loaded.serviceDateByInt[trip.id]!
            let key = GTFSAppSource.serviceDateString(on: serviceDate) + "|IDFM:recurring"
            precondition(loaded.intByServiceIdentity[key] == trip.id)
            let schedule = try await loader.tripSchedule(networkId: "IDFM", tripId: "IDFM:recurring", direction: 1, directionName: "Destination", date: serviceDate)!
            precondition(schedule.stops.map(\\.gtfsSequence) == [0, 1, 5], "Original zero-based and noncontiguous GTFS visits remain available to realtime and saved trips")
            precondition(Set(schedule.stops.map(\\.scheduleCellKey)).count == 3, "Zero and one cannot overwrite the same timeline cell")
            let first = schedule.cells[schedule.stops[0].scheduleCellKey]![trip.id]!
            precondition(first.date == trip.firstDate, "Hydration uses the same dated identity and operating day as the selected course")
            let last = schedule.cells[schedule.stops[2].scheduleCellKey]![trip.id]!
            precondition(last.date.timeIntervalSince(first.date) == 75 * 60, "Raw clocks above 24 preserve overnight duration")
        }
        precondition(trips[1].firstDate.timeIntervalSince(trips[0].firstDate) == 86400)
        print("GTFS civil line schedule: dated recurring identities and hydration PASS")
    }
}
'''

with tempfile.TemporaryDirectory(prefix='gtfs-civil-schedule-') as directory:
    temp = Path(directory)
    source = temp / 'Regression.swift'
    source.write_text(support)
    binary = temp / 'tests'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', '-module-cache-path', str(temp / 'modules'),
                    str(source), '-o', str(binary)], check=True, timeout=90)
    for zone in ['Europe/Paris', 'America/Los_Angeles']:
        subprocess.run([str(binary)], env={**os.environ, 'TZ': zone}, check=True, timeout=30)

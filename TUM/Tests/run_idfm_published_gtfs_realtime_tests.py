#!/usr/bin/env python3
"""Compile the production VPS/IDFM join, transport cache and snapshot contracts."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]


def block(source, marker):
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    depth = 0
    for index in range(source.index('{', start), len(source)):
        depth += (source[index] == '{') - (source[index] == '}')
        if depth == 0:
            return source[start:index + 1]
    raise AssertionError(marker)


prim = (root / 'Core/IDFM/IDFMPrimService.swift').read_text()
models = (root / 'Core/Models/Models.swift').read_text()
service = (root / 'Core/Supabase/SupabaseService.swift').read_text()
gtfs = (root / 'Core/GTFS/GTFSAppDataService.swift').read_text()
main = (root / 'Features/MainTabView.swift').read_text()
timeline = (root / 'Features/Timetable/TimetableView.swift').read_text()
route_map = (root / 'Features/Timetable/RouteMapView.swift').read_text()
creation = (root / 'Core/Favorites/FavoriteTripCreationService.swift').read_text()
support = 'import Foundation\n' + '\n'.join(
    block(prim, name) for name in ['enum IDFMPrimError:', 'enum IDFMPrimIdentity {',
        'enum IDFMPrimDisplay {', 'enum IDFMRealtimeSource:', 'struct IDFMPrimCall:', 'struct IDFMPrimSnapshot:'])
support += '\n' + '\n'.join(block(models, name) for name in ['struct StopTimeEntry:', 'struct StopInfo:'])
support += '\n' + '\n'.join(block(service, name) for name in ['enum FavoriteTripRealtimeIdentity {', 'struct TripRealtimeSnapshot {'])
support += '\nenum GTFSAppSource {\n' + '\n'.join(block(gtfs, name) for name in [
    'static func serviceDateString(', 'static func dateFromGTFS(', 'static func secondsFromGTFS(']) + '\n}\n'
support += '\n' + '\n'.join(block(main, name).removeprefix('private ') for name in [
    'enum FavoriteTripTrackingPolicy {', 'private struct FavoriteTripTrackingInfo {',
    'struct FavoriteTripPrediction {', 'private struct FavoriteTripDetail {'])
support += '\n' + block(creation, 'enum PublishedGTFSFavoriteStopResolver {')
support += '\nenum PublishedFavoriteHarness {\n' + '\n'.join(block(main, name).replace('private static', 'static', 1)
    for name in ['private static func fetchPublishedGTFSDetail(', 'private static func savedGTFSDetail(']) + '\n}\n'
support += '''
struct TimelineSnapshotHarness {
    var currentTripId: String?
    var tripSourceSnapshot: (tripId: String, day: String, value: TripRealtimeSnapshot)?
    var selectedDate: Date
    var now: Date
    var selectedOperatingDate: Date? = nil
    var currentServiceDate: Date { selectedOperatingDate ?? selectedDate }
    var usesPublishedIDFMRealtime = true
    var currentTripCancelled = false
    var isCurrentTripManuallyDelayed = false
    var currentTripDelay = 0
    var isToday = true
    func stopIndex(of stop: StopTimeEntry) -> Int? { nil }
    func isStopSkipped(_ stop: StopTimeEntry, at index: Int) -> Bool { false }
    func isStopPassed(_ stop: StopTimeEntry) -> Bool { false }
    func announcedDelayFloor(_ delay: Int, for stop: StopTimeEntry) -> Int { 999 }
    func invalidateTimelineTickCaches() {}
    var realtimeTripDelays: [String:Int] = [:]
    var realtimeStopDelaysByStopId: [String:Int] = [:]
    var realtimeStopDelaysBySequence: [Int:Int] = [:]
    var realtimeSkippedStopIds: Set<String> = []
    var realtimeSkippedStopSequences: Set<Int> = []
'''+ '\n'.join(block(timeline, marker).removeprefix('private ').replace('func applyPublished', 'mutating func applyPublished') for marker in [
    'private var currentPublishedIDFMRealtimeSnapshot:', 'private func publishedIDFMDelay(',
    'private func applyPublishedIDFMRealtime(', 'private var currentUnscopedRealtimeTripDelay:',
    'var currentTripRealtimeSnapshot:', 'func stopOnlyDelayMinutes(_ stop:', 'func realtimeDelay(for stop:']) + '\n}\n'
refresh = block(timeline, 'private func refreshRealtimeStatus()')
assert refresh.index('applyPublishedIDFMRealtime(snapshot,') < refresh.index('TripRealtimeDelaySanitizer.sanitize(')
assert 'await autoAdvanceIfTripFinished()\n            return\n        }' in refresh
support += '\nenum RouteMapSnapshotHarness {\n' + block(route_map, 'static func sanitizedRealtime(') + '\n}\n'
support += '''
enum SupabaseService {
    static func tripIdsMatch(_ lhs: String, _ rhs: String) -> Bool { lhs == rhs }
}
enum IDFMPrimService {
    typealias Loader = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
}
enum IDFMTransportSource {
    static func matches(_ id: String) -> Bool { id == "IDFM" }
}
struct BusRoute { let networkId: String; let routeId: String }
struct FavoriteTrip {
    let networkId: String; let tripId: String; let routeId: String?
    let departureStopId: String; let arrivalStopId: String
    var scheduledDepartureTime: String? = nil; var scheduledArrivalTime: String? = nil
    var departureStopName = "Saved departure"; var arrivalStopName = "Saved arrival"
    var tripHeadsign: String? = nil
}
struct GTFSPrototypeTrip { let tripId: String; let routeId: String; var tripHeadsign: String? = nil; var tripDisplayHeadsign: String? = nil; var displayHeadsign: String? { tripDisplayHeadsign ?? tripHeadsign } }
struct GTFSPrototypeManifest { let version: String; let timezone: String }
enum GTFSAppDataError: Error { case unavailableVersion }
actor GTFSAppDataService {
    static let shared = GTFSAppDataService()
    var trip: GTFSPrototypeTrip?
    var stops: [StopTimeEntry] = []
    var runs = true
    private(set) var calls: [String] = []
    func configure(trip: GTFSPrototypeTrip?, stops: [StopTimeEntry], runs: Bool = true) {
        self.trip = trip; self.stops = stops; self.runs = runs; calls = []
    }
    func manifest(networkId: String) async throws -> GTFSPrototypeManifest {
        calls.append("manifest"); return GTFSPrototypeManifest(version: "v1", timezone: "Europe/Paris")
    }
    func lookupTrip(networkId: String, tripId: String) async throws -> GTFSPrototypeTrip? {
        calls.append("trip:" + tripId); return trip?.tripId == tripId ? trip : nil
    }
    func tripRunsOnDate(networkId: String, tripId: String, date: Date) async throws -> Bool {
        calls.append("service:" + tripId); return runs
    }
    func tripStopTimes(networkId: String, tripId: String) async throws -> [StopTimeEntry] {
        calls.append("stops:" + tripId); return trip?.tripId == tripId ? stops : []
    }
}
enum TripRealtimeDelaySanitizer {
    static var vehicleCalls = 0
    static func sanitize(delayByStopSequence: inout [Int:Int], delayByStopId: inout [String:Int],
      vehicleStops: [VehicleStopRow], tripDelayMinutes: Int?, skippedStopSequences: Set<Int>, skippedStopIds: Set<String>) -> Int? {
        vehicleCalls += 1; return tripDelayMinutes
    }
    static func sanitize(delayByStopSequence: inout [Int:Int], delayByStopId: inout [String:Int],
      scheduledStopTimes: [StopTimeEntry], tripDelayMinutes: Int?, skippedStopSequences: Set<Int>, skippedStopIds: Set<String>) -> Int? {
        preconditionFailure("IDFM forecasts must never use interpolating/sanitizing legacy delays")
    }
}
struct VehicleStopRow {}
'''

with tempfile.TemporaryDirectory(prefix='idfm-published-realtime-') as directory:
    temp = Path(directory)
    external = temp / 'External.swift'
    external.write_text(support)
    binary = temp / 'tests'
    sources = ['Core/IDFM/IDFMGTFSService.swift', 'Core/IDFM/IDFMPublishedGTFSRealtime.swift',
               'Tests/IDFMPublishedGTFSRealtimeTests.swift']
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'), str(external),
                    *[str(root / source) for source in sources], '-o', str(binary)], check=True, timeout=90)
    for zone in ['Europe/Paris', 'America/Los_Angeles']:
        subprocess.run([str(binary)], env={**os.environ, 'TZ': zone}, check=True, timeout=30)

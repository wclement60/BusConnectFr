#!/usr/bin/env python3
"""Compile the production IDFM/VPS position adapter and shape/progress engines."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]

def block(source, marker):
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    depth = 0
    for i in range(source.index('{', start), len(source)):
        depth += (source[i] == '{') - (source[i] == '}')
        if depth == 0:
            return source[start:i + 1]
    raise AssertionError(marker)

prim = (root / 'Core/IDFM/IDFMPrimService.swift').read_text()
models = (root / 'Core/Models/Models.swift').read_text()
gtfs = (root / 'Core/GTFS/GTFSAppDataService.swift').read_text()
support = 'import Foundation\nimport CoreLocation\n' + '\n'.join(block(prim, m) for m in [
    'enum IDFMPrimIdentity {', 'enum IDFMRealtimeSource:', 'struct IDFMPrimCall:', 'struct IDFMPrimSnapshot:'])
support += '\n' + '\n'.join(block(models, m) for m in ['struct StopTimeEntry:', 'struct StopInfo:'])
support += '\nenum GTFSAppSource {\n' + '\n'.join(block(gtfs, m) for m in [
    'static func serviceDateString(', 'static func dateFromGTFS(', 'static func secondsFromGTFS(']) + '\n}\n'
support += '\n' + block((root / 'Core/IDFM/IDFMPublishedGTFSRealtime.swift').read_text(), 'enum IDFMPublishedGTFSIdentity {')
support += '\n' + block((root / 'Core/Cityway/IDFMTransportSource.swift').read_text(), 'enum IDFMStopHours')
support += '''
enum GTFSAppDataError: Error { case inconsistentData, excessiveData }
actor IDFMGTFSService {
    static let shared = IDFMGTFSService()
    func lineSnapshot(routeId: String) async throws -> IDFMPrimSnapshot { fatalError("Inject test RT transport") }
}
actor GTFSAppDataService {
    static let shared = GTFSAppDataService()
    struct Available { let tripId: String }
    func manifest(networkId: String) async throws -> IDFMPublishedGTFSPositions.Manifest { fatalError("Inject test VPS transport") }
    func lookupTrip(networkId: String, tripId: String) async throws -> IDFMPublishedGTFSPositions.Trip? { fatalError("Inject test VPS transport") }
    func tripStopTimes(networkId: String, tripId: String) async throws -> [StopTimeEntry] { fatalError("Inject test VPS transport") }
    func trips(networkId: String, routeId: String, directionId: Int?, date: Date) async throws -> [Available] { fatalError("Inject test VPS transport") }
}
struct ActiveVehiclePosition {
    let vehicleId: String?; let vehicleLabel: String?; let networkId: String?; let routeId: String?; let tripId: String?
    let directionId: Int?; let stopId: String?; let stopSequence: Int?; let currentStatus: String?
    let latitude: Double?; let longitude: Double?; let lat: Double?; let lon: Double?
    let bearing: Double?; let speed: Double?; let timestamp: String?; var isApproximate = false
    var gtfsServiceDay: String? = nil
}
'''

with tempfile.TemporaryDirectory(prefix='idfm-published-positions-') as directory:
    temp = Path(directory)
    external = temp / 'External.swift'
    external.write_text(support)
    binary = temp / 'tests'
    sources = ['Core/IDFM/IDFMVehicleProgress.swift', 'Core/IDFM/IDFMTimelineVehicleProgress.swift',
               'Core/IDFM/IDFMEstimatedVehicleJourney.swift', 'Features/Timetable/TripShapeMatcher.swift',
               'Core/IDFM/IDFMPublishedGTFSPositions.swift', 'Tests/IDFMPublishedGTFSPositionsTests.swift']
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'), str(external),
                    *[str(root / source) for source in sources], '-o', str(binary)], check=True, timeout=90)
    for zone in ['Europe/Paris', 'America/Los_Angeles']:
        subprocess.run([str(binary)], env={**os.environ, 'TZ': zone}, check=True, timeout=30)

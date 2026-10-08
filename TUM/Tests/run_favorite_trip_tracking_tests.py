#!/usr/bin/env python3
"""Compile actual tracking policy and realtime parsers; no network or database writes."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
main = (root / 'Features/MainTabView.swift').read_text()
service = (root / 'Core/Supabase/SupabaseService.swift').read_text()

def block(source, marker):
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    opening = source.index('{', start)
    depth = 0
    for i in range(opening, len(source)):
        depth += (source[i] == '{') - (source[i] == '}')
        if depth == 0:
            return source[start:i + 1]
    raise AssertionError(marker)

types = [
    'private enum SIRIStopMonitoringParser', 'private enum SIRIEstimatedTimetableParser',
    'private struct TempSIRIEstimatedCall', 'private struct TempSIRIStopVisit',
    'private enum GTFSRTProtobufParser', 'private struct FeedMessage', 'private struct FeedEntity',
    'private struct TripUpdateMessage', 'private struct StopTimeUpdateMessage',
    'private struct VehiclePositionMessage', 'private struct TripDescriptor',
    'private struct PositionDescriptor', 'private struct VehicleDescriptor', 'private struct ProtobufReader',
    'enum SupabaseDateParser', 'enum FavoriteTripRealtimeIdentity',
]
production = block(main, 'enum FavoriteTripTrackingPolicy') + '\n' + '\n'.join(block(service, name) for name in types)
json_methods = '\n'.join(block(service, marker).replace('private static func', 'static func', 1) for marker in [
    'private static func parseTripUpdatesFromJSONPayload(', 'private static func parseStopTimeUpdatesJSON(',
    'private static func intValue(', 'private static func isStopTimeScheduleSkipped(',
    'private static func isTripDescriptorCanceled(',
])
gtfs = (root / 'Core/GTFS/GTFSAppDataService.swift').read_text()
production += '\nenum GTFSAppSource {\n' + '\n'.join(block(gtfs, marker) for marker in [
    'static func dateFromGTFS(', 'static func secondsFromGTFS(',
]) + '\n}'
fixture = (root / 'Tests/FavoriteTripTrackingRegressionTests.swift').read_text().replace('// JSON_METHODS', json_methods)
source = fixture.replace('// PRODUCTION', production)
with tempfile.TemporaryDirectory(prefix='tum-favorite-tracking-') as directory:
    temporary = Path(directory)
    swift = temporary / 'tests.swift'
    swift.write_text(source)
    executable = temporary / 'tests'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temporary / 'module-cache'), str(swift), '-o', str(executable)], check=True, timeout=90)
    subprocess.run([str(executable)], check=True, timeout=30)

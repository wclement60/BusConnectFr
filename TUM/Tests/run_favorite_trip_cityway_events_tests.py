#!/usr/bin/env python3
"""Exercise real SDH event delivery, immediate publication and out-of-order merges offline."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
main = (root / 'Features/MainTabView.swift').read_text()
sdh = (root / 'Core/Cityway/CitywaySDHVehicleService.swift').read_text()
realtime = (root / 'Core/Favorites/FavoriteTripRealtimeService.swift').read_text()

def block(source, marker):
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    opening = source.index('{', start)
    depth = 0
    for end in range(opening, len(source)):
        depth += (source[end] == '{') - (source[end] == '}')
        if depth == 0:
            return source[start:end + 1]
    raise AssertionError(marker)

types = '\n\n'.join(block(main, marker).removeprefix('private ') for marker in [
    'enum FavoriteTripTrackingPolicy', 'private struct FavoriteTripTrackingInfo',
    'struct FavoriteTripPrediction', 'private struct FavoriteTripDetail',
]) + '\n' + '\n'.join(block(sdh, marker) for marker in [
    'struct CitywaySDHVehiclePayload', 'struct CitywaySDHStopTime', 'enum CitywaySDHVehicleEvent',
]) + '\n' + '\n'.join(block(realtime, marker) for marker in [
    'struct FavoriteTripCitywayRealtimeCall', 'struct FavoriteTripCitywayRealtimeBatch',
])
gtfs = (root / 'Core/GTFS/GTFSAppDataService.swift').read_text()
types += '\nenum GTFSAppSource {\n' + '\n'.join(block(gtfs, marker) for marker in [
    'static func dateFromGTFS(', 'static func secondsFromGTFS(',
]) + '\n}'
methods = '\n'.join(block(main, marker).replace('private nonisolated static', 'static', 1) for marker in [
    'private nonisolated static func applyCitywayPredictions(',
    'private nonisolated static func applyCityway(',
    'private nonisolated static func citywayCall(',
])
methods += '\n' + block(main, 'private func receiveCityway(').replace('private func', 'func', 1)
methods += '\n' + block(main, 'func stopTracking()')
fixture = (root / 'Tests/FavoriteTripCitywayEventsRegressionTests.swift').read_text()
source = fixture.replace('// PRODUCTION_TYPES', types).replace('// PRODUCTION_METHODS', methods)
source = source.replace('// PRODUCTION_NAME_NORMALIZER', block(sdh, 'static func normalizeStopName('))
with tempfile.TemporaryDirectory(prefix='tum-favorite-cityway-events-') as directory:
    temp = Path(directory)
    swift = temp / 'FavoriteCitywayEvents.swift'
    binary = temp / 'favorite-cityway-events'
    swift.write_text(source)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'), str(swift), '-o', str(binary)],
                   check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=20)

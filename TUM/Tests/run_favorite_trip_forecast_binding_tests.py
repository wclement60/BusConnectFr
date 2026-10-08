#!/usr/bin/env python3
"""Exercise the actual Mes trajets forecast merge methods and presentation model offline."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
main = (root / 'Features/MainTabView.swift').read_text()
sdh = (root / 'Core/Cityway/CitywaySDHVehicleService.swift').read_text()
realtime = (root / 'Core/Favorites/FavoriteTripRealtimeService.swift').read_text()
creation = (root / 'Core/Favorites/FavoriteTripCreationService.swift').read_text()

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
    'struct CitywaySDHVehiclePayload', 'struct CitywaySDHStopTime',
]) + '\n' + '\n'.join(block(realtime, marker) for marker in [
    'struct FavoriteTripCitywayRealtimeCall', 'struct FavoriteTripCitywayRealtimeBatch',
    'enum FavoriteTripRealtimeError',
]) + '\n' + block(creation, 'enum FavoriteTripCreationClock')
gtfs = (root / 'Core/GTFS/GTFSAppDataService.swift').read_text()
types += '\nenum GTFSAppSource {\n' + '\n'.join(block(gtfs, marker) for marker in [
    'static func dateFromGTFS(', 'static func secondsFromGTFS(',
]) + '\n}'
methods = '\n'.join(block(main, marker).replace('private nonisolated static', 'static', 1) for marker in [
    'private nonisolated static func applyCitywayPredictions(',
    'private nonisolated static func applyCityway(',
    'private nonisolated static func citywayCall(',
])
parser = '\n'.join(block(realtime, marker) for marker in [
    'static func parse(data:', 'private static func integer(', 'private static func flag(',
])
fixture = (root / 'Tests/FavoriteTripForecastBindingRegressionTests.swift').read_text()
source = fixture.replace('// PRODUCTION_TYPES', types).replace('// PRODUCTION_METHODS', methods).replace('// PRODUCTION_PARSER', parser)
source = source.replace('// PRODUCTION_NAME_NORMALIZER', block(sdh, 'static func normalizeStopName('))
with tempfile.TemporaryDirectory(prefix='tum-favorite-forecast-binding-') as directory:
    temp = Path(directory)
    swift = temp / 'FavoriteForecastBinding.swift'
    binary = temp / 'favorite-forecast-binding'
    swift.write_text(source)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'), str(swift), '-o', str(binary)],
                   check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=20)

#!/usr/bin/env python3
"""Exercise production MyTrips calendar/detail identities with deterministic sources."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]


def block(source: str, marker: str) -> str:
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    opening = source.index('{', start)
    depth = 0
    for index in range(opening, len(source)):
        depth += (source[index] == '{') - (source[index] == '}')
        if depth == 0:
            return source[start:index + 1]
    raise AssertionError(marker)


main = (root / 'Features/MainTabView.swift').read_text()
models = (root / 'Core/Models/Models.swift').read_text()
creation = (root / 'Core/Favorites/FavoriteTripCreationService.swift').read_text()
realtime = (root / 'Core/Favorites/FavoriteTripRealtimeService.swift').read_text()
fixture = (root / 'Tests/FavoriteTripCitywayIdentityRegressionTests.swift').read_text()
fixture += '\n' + block((root / 'Core/Cityway/IDFMTransportSource.swift').read_text(), 'enum IDFMStopHours')
extractions = {
    '// EXTRACTED_MODELS': '\n\n'.join(block(models, marker) for marker in [
        'struct FavoriteTripAlertPreferences:', 'struct FavoriteTrip:',
        'struct StopTimeEntry:', 'struct StopInfo:',
    ]),
    '// EXTRACTED_CREATION_MODELS': '\n\n'.join(block(creation, marker) for marker in [
        'struct FavoriteTripCreationDirection', 'struct FavoriteTripCreationDeparture',
        'struct FavoriteTripPublishedCitywayTrip', 'struct FavoriteTripCitywaySavedSegment',
        'struct FavoriteTripPublishedCitywaySegment', 'enum FavoriteTripCreationError', 'enum FavoriteTripCreationClock',
        'enum PublishedGTFSFavoriteStopResolver',
    ]),
    '// EXTRACTED_CREATION_METHODS': '\n\n'.join(block(creation, marker) for marker in [
        'static func resolvePublishedCitywaySegment(', 'static func citywayDepartures(', 'private static func integer(',
    ]),
    '// EXTRACTED_FORECAST_TYPES': '\n\n'.join(block(main, marker).removeprefix('private ') for marker in [
        'enum FavoriteTripTrackingPolicy', 'private struct FavoriteTripTrackingInfo',
        'struct FavoriteTripPrediction', 'private struct FavoriteTripDetail', 'private struct FavoriteTripCardMetadata',
        'private struct FavoriteTripSuppressedStop',
    ]) + '\n' + '\n'.join(block(realtime, marker) for marker in [
        'struct FavoriteTripCitywayRealtimeCall', 'struct FavoriteTripCitywayRealtimeBatch', 'enum FavoriteTripRealtimeError',
    ]),
    '// EXTRACTED_FORECAST_PARSER': '\n\n'.join(block(realtime, marker) for marker in [
        'static func parse(data:', 'private static func integer(', 'private static func flag(',
    ]),
    '// EXTRACTED_FORECAST_APPLY': block(main, 'private nonisolated static func applyCitywayPredictions(').replace('private nonisolated static', 'static', 1),
    '// EXTRACTED_METHODS': '\n\n'.join(block(main, marker).replace('private ', '', 1)
        for marker in [
            'private static func tripRunsOnDate(', 'private static func citywayLineRunsOnDate(',
            'private static func idfmPublishedSegment(',
            'private static func publishedCitywaySegment(',
            'private static func fetchDetail(', 'private static func resolvedGtfsStopId(',
            'private static func fetchPublishedGTFSDetail(', 'private static func savedGTFSDetail(',
            'private static func citywayDepartureSequence(',
            'private static func matchStopTime(', 'private static func stopTimeInfo(',
            'private static func gtfsDateString(', 'private static func parseGtfsDate(',
            'private enum StopTimeField', 'private struct StopTimeInfo',
        ]),
}
gtfs_source = (root / 'Core/GTFS/GTFSAppDataService.swift').read_text()
fixture = fixture.replace('// EXTRACTED_GTFS_TIME', block(gtfs_source, 'static func secondsFromGTFS('))
for marker, value in extractions.items():
    assert fixture.count(marker) == 1, marker
    fixture = fixture.replace(marker, value)

with tempfile.TemporaryDirectory(prefix='tum-favorite-cityway-identity-') as directory:
    temp = Path(directory)
    source = temp / 'FavoriteCitywayIdentityTests.swift'
    binary = temp / 'favorite-cityway-identity-tests'
    source.write_text(fixture)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'),
                    str(source), '-o', str(binary)], check=True, timeout=60)
    subprocess.run([str(binary), str(root / 'Tests/Fixtures/cityway-tohm-a2-2026-09-25-direction1.json')], check=True, timeout=30)

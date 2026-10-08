#!/usr/bin/env python3
"""Exercise production favorite calendars and REST persistence without network traffic."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
models = (root / 'Core/Models/Models.swift').read_text()
service = (root / 'Core/Supabase/SupabaseService.swift').read_text()
fixture = (root / 'Tests/FavoriteTripPreferencesRegressionTests.swift').read_text()


def block(source: str, marker: str) -> str:
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    opening = source.index('{', start)
    depth = 0
    for index in range(opening, len(source)):
        if source[index] == '{':
            depth += 1
        elif source[index] == '}':
            depth -= 1
            if depth == 0:
                return source[start:index + 1]
    raise AssertionError(marker)


extracted_models = '\n\n'.join(block(models, marker) for marker in [
    'struct FavoriteTripAlertPreferences: Codable, Hashable',
    'struct FavoriteTrip: Identifiable, Decodable, Hashable',
])
extracted_service = '\n\n'.join(block(service, marker) for marker in [
    'private struct FavoriteTripRow: Decodable',
    'func fetchFavoriteTrips(userId:',
    'func fetchFavoriteTripForTrip(userId:',
    'private func fetchFavoriteTripRows(',
    'func addFavoriteTrip(',
    'func updateFavoriteTripAlertPreferences(',
    'private func patchFavoriteTrip<T:',
    'private static func favoriteTripIdentityQuery(',
    'private static func missingFavoriteTripColumn(',
    'private func favoriteTripSelect(',
    'func removeFavoriteTrip(',
    'func fetch<T: Decodable>(',
    'func insert<T: Encodable>(',
    'func delete(from table:',
    'private func validate(_ response:',
    'private static func extractRawAuthErrorMessage(from',
    'private static func userFacingAuthErrorMessage(_ raw:',
])
extracted_errors = '\n\n'.join(block(service, marker) for marker in [
    'enum FavoriteTripSaveError: LocalizedError', 'enum SupabaseError: LocalizedError',
])
extracted_decoder = '\n\n'.join(block(service, marker) for marker in [
    'enum SupabaseDateParser', 'extension JSONDecoder {',
])
for marker, value in [('// EXTRACTED_MODELS', extracted_models),
                      ('// EXTRACTED_SERVICE', extracted_service),
                      ('// EXTRACTED_ERRORS', extracted_errors),
                      ('// EXTRACTED_DECODER', extracted_decoder)]:
    assert fixture.count(marker) == 1
    fixture = fixture.replace(marker, value)

with tempfile.TemporaryDirectory(prefix='tum-favorite-preferences-') as directory:
    temp = Path(directory)
    source = temp / 'FavoriteTripPreferencesTests.swift'
    binary = temp / 'favorite-preferences-tests'
    source.write_text(fixture)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'),
                    str(source), '-o', str(binary)], check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=30)

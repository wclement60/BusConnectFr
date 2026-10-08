#!/usr/bin/env python3
"""Compile the production reconciliation policy and exercise lookups without IO."""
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
        if source[index] == '{':
            depth += 1
        elif source[index] == '}':
            depth -= 1
            if depth == 0:
                return source[start:index + 1]
    raise AssertionError(marker)


models = (root / 'Core/Models/Models.swift').read_text()
creation = (root / 'Core/Favorites/FavoriteTripCreationService.swift').read_text()
fixture = (root / 'Tests/FavoriteTripCreationPersistenceRegressionTests.swift').read_text()
replacements = {
    '// EXTRACTED_MODELS': '\n\n'.join(block(models, marker) for marker in [
        'struct FavoriteTripAlertPreferences: Codable, Hashable',
        'struct FavoriteTrip: Identifiable, Decodable, Hashable',
    ]),
    '// EXTRACTED_DETAILS': block(creation, 'struct FavoriteTripCreationDetails'),
    '// PRODUCTION_PERSISTENCE': (root / 'Core/Favorites/FavoriteTripCreationPersistence.swift').read_text(),
}
for marker, value in replacements.items():
    assert fixture.count(marker) == 1, marker
    fixture = fixture.replace(marker, value)

with tempfile.TemporaryDirectory(prefix='tum-favorite-creation-persistence-') as directory:
    temp = Path(directory)
    source = temp / 'FavoriteTripCreationPersistenceTests.swift'
    binary = temp / 'favorite-creation-persistence-tests'
    source.write_text(fixture)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'),
                    str(source), '-o', str(binary)], check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=30)

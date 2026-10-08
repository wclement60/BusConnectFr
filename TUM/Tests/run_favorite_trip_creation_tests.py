#!/usr/bin/env python3
"""Compile the dedicated production schedule service with offline transport stubs."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = root / 'Core/Favorites/FavoriteTripCreationService.swift'
fixture = root / 'Tests/FavoriteTripCreationRegressionTests.swift'
def block(source, marker):
    start = source.index(marker)
    opening = source.index('{', start)
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == '{') - (source[end] == '}')
        end += 1
    return source[start:end]
gtfs_source = (root / 'Core/GTFS/GTFSAppDataService.swift').read_text()
fixture_text = fixture.read_text().replace('// EXTRACTED_GTFS_TIME_HELPERS', '\n'.join(
    block(gtfs_source, marker) for marker in ['static func dateFromGTFS(', 'static func secondsFromGTFS(']))
models = (root / 'Core/Models/Models.swift').read_text()
fixture_text = fixture_text.replace('// EXTRACTED_DISPLAY_HEADSIGN', block(models, 'var displayHeadsign: String?'))
provider = (root / 'Core/Cityway/IDFMTransportSource.swift').read_text()
start = provider.index('enum IDFMStopHours')
opening = provider.index('{', start)
depth, end = 1, opening + 1
while depth:
    depth += (provider[end] == '{') - (provider[end] == '}')
    end += 1
with tempfile.TemporaryDirectory(prefix='tum-favorite-creation-') as directory:
    temp = Path(directory)
    binary = temp / 'favorite-creation'
    normalizer = temp / 'IDFMStopHours.swift'
    test_source = temp / fixture.name
    test_source.write_text(fixture_text)
    normalizer.write_text('import Foundation\n' + provider[start:end])
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'), str(source), str(test_source), str(normalizer), '-o', str(binary)],
                   check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=20)

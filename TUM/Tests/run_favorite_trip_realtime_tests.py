#!/usr/bin/env python3
"""Compile the production Cityway forecast service against offline HTTP responses."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
stubs = (root / 'Tests/FavoriteTripCreationRegressionTests.swift').read_text().split('@main struct FavoriteTripCreationTests')[0]
def block(source, marker):
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    opening = source.index('{', start)
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == '{') - (source[end] == '}')
        end += 1
    return source[start:end]

gtfs = (root / 'Core/GTFS/GTFSAppDataService.swift').read_text()
assert stubs.count('// EXTRACTED_GTFS_TIME_HELPERS') == 1
stubs = stubs.replace('// EXTRACTED_GTFS_TIME_HELPERS', '\n'.join(
    block(gtfs, marker) for marker in ['static func dateFromGTFS(', 'static func secondsFromGTFS(']))
fixture = (root / 'Tests/FavoriteTripRealtimeRegressionTests.swift').read_text()
provider = (root / 'Core/Cityway/IDFMTransportSource.swift').read_text()
start = provider.index('enum IDFMStopHours')
opening = provider.index('{', start)
depth, end = 1, opening + 1
while depth:
    depth += (provider[end] == '{') - (provider[end] == '}')
    end += 1
with tempfile.TemporaryDirectory(prefix='tum-favorite-realtime-') as directory:
    temp = Path(directory)
    swift = temp / 'FavoriteRealtimeTests.swift'
    binary = temp / 'favorite-realtime'
    swift.write_text(stubs + '\n' + fixture + '\n' + provider[start:end])
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'),
                    str(root / 'Core/Favorites/FavoriteTripCreationService.swift'),
                    str(root / 'Core/Favorites/FavoriteTripRealtimeService.swift'), str(swift), '-o', str(binary)],
                   check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=20)

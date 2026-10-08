#!/usr/bin/env python3
"""Exercise the production favorite-card clock and delay formatting without UI or IO."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
main = (root / 'Features/MainTabView.swift').read_text()


def block(source: str, marker: str) -> str:
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    opening = source.index('{', start)
    depth = 0
    for end in range(opening, len(source)):
        depth += (source[end] == '{') - (source[end] == '}')
        if depth == 0:
            return source[start:end + 1]
    raise AssertionError(marker)


display = block(main, 'private enum FavoriteTripDisplay')
methods = '\n\n'.join(block(display, marker) for marker in [
    'static func clock(_ date: Date)',
    'static func displayedDelayMinutes(',
    'static func clock(_ value: String?',
])
fixture = (root / 'Tests/FavoriteTripTimeDisplayRegressionTests.swift').read_text()
fixture = fixture.replace('// EXTRACTED_TIME_DISPLAY',
                          'enum FavoriteTripDisplay {\n' + methods + '\n}\n' +
                          block(main, 'enum FavoriteTripTrackingPolicy'))
with tempfile.TemporaryDirectory(prefix='tum-favorite-time-display-') as directory:
    temp = Path(directory)
    source = temp / 'TimeDisplayTests.swift'
    binary = temp / 'time-display-tests'
    source.write_text(fixture)
    subprocess.run([
        'xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
        '-module-cache-path', str(temp / 'module-cache'), str(source), '-o', str(binary),
    ], check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=30)

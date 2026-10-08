#!/usr/bin/env python3
"""Compile production favorite schedule serialization and exercise overnight/DST dates."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / 'Features/Lines/LineScheduleMapView.swift').read_text()
marker = '    static func favoriteScheduleTime(for date:'
assert source.count(marker) == 1
start = source.index(marker)
opening = source.index('{', start)
depth = 0
for end in range(opening, len(source)):
    if source[end] == '{':
        depth += 1
    elif source[end] == '}':
        depth -= 1
        if depth == 0:
            break
method = source[start:end + 1]
fixture = (root / 'Tests/FavoriteTripScheduleTimeRegressionTests.swift').read_text()
fixture = fixture.replace('// EXTRACTED_SCHEDULE_TIME', method)
with tempfile.TemporaryDirectory(prefix='tum-favorite-schedule-time-') as directory:
    temp = Path(directory)
    swift = temp / 'FavoriteScheduleTime.swift'
    binary = temp / 'favorite-schedule-time'
    swift.write_text(fixture)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'), str(swift), '-o', str(binary)],
                   check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=30)

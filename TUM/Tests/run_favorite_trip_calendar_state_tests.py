#!/usr/bin/env python3
"""Exercise the actual favorite loading state machine against an in-memory transport."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
main = (root / 'Features/MainTabView.swift').read_text()
marker = '    func load(for date: Date, force: Bool = false) async {'
assert main.count(marker) == 1
start = main.index(marker)
opening = main.index('{', start)
depth = 0
for end in range(opening, len(main)):
    depth += (main[end] == '{') - (main[end] == '}')
    if depth == 0:
        break
fixture = (root / 'Tests/FavoriteTripCalendarStateRegressionTests.swift').read_text()
assert fixture.count('// EXTRACTED_LOAD') == 1
fixture = fixture.replace('// EXTRACTED_LOAD', main[start:end + 1])
with tempfile.TemporaryDirectory(prefix='tum-favorite-calendar-state-') as directory:
    temp = Path(directory)
    source = temp / 'CalendarStateTests.swift'
    binary = temp / 'calendar-state-tests'
    source.write_text(fixture)
    subprocess.run([
        'xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
        '-module-cache-path', str(temp / 'module-cache'), str(source), '-o', str(binary),
    ], check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=30)

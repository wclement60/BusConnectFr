#!/usr/bin/env python3
"""Exercise production stop selection and source stop models without SwiftUI or IO."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]


def block(source: str, marker: str) -> str:
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    opening = source.index('{', start)
    depth = 0
    for end in range(opening, len(source)):
        if source[end] == '{':
            depth += 1
        elif source[end] == '}':
            depth -= 1
            if depth == 0:
                return source[start:end + 1]
    raise AssertionError(marker)


modal = (root / 'Features/Timetable/FavoriteTripModal.swift').read_text()
models = (root / 'Core/Models/Models.swift').read_text()
fixture = (root / 'Tests/FavoriteTripStopSelectionRegressionTests.swift').read_text()
fixture = fixture.replace('// EXTRACTED_STOP_SELECTION', block(modal, 'enum FavoriteTripStopSelection'))
fixture = fixture.replace('// EXTRACTED_STOP_MODELS', '\n\n'.join(
    block(models, marker) for marker in ['struct StopTimeEntry:', 'struct StopInfo:']
))
with tempfile.TemporaryDirectory(prefix='tum-favorite-stop-selection-') as directory:
    temp = Path(directory)
    swift = temp / 'FavoriteTripStopSelectionTests.swift'
    binary = temp / 'favorite-stop-selection-tests'
    swift.write_text(fixture)
    subprocess.run([
        'xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
        '-module-cache-path', str(temp / 'module-cache'), str(swift), '-o', str(binary),
    ], check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=30)

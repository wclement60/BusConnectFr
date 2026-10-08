#!/usr/bin/env python3
"""Compile real favorite prediction models and check timestamp/position separation."""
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


models = '\n\n'.join(block(main, marker) for marker in [
    'enum FavoriteTripTrackingPolicy', 'struct FavoriteTripPrediction',
    'struct FavoriteTripTrackingInfo', 'struct FavoriteTripDetail',
])
fixture = (root / 'Tests/FavoriteTripPredictionRegressionTests.swift').read_text()
fixture = fixture.replace('// EXTRACTED_PREDICTION_MODELS', models)
with tempfile.TemporaryDirectory(prefix='tum-favorite-prediction-') as directory:
    temp = Path(directory)
    source = temp / 'PredictionTests.swift'
    binary = temp / 'prediction-tests'
    source.write_text(fixture)
    subprocess.run([
        'xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
        '-module-cache-path', str(temp / 'module-cache'), str(source), '-o', str(binary),
    ], check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=30)

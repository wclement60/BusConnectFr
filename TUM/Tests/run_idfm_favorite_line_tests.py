#!/usr/bin/env python3
"""Exercise the profile favorite-line loader with offline provider dependencies."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
profile = (root / 'Features/Profile/ProfileView.swift').read_text()
profile = profile[profile.index('private struct FavoriteLineDirectionsView:'):]
marker = 'private func load() async {'
start = profile.index(marker)
opening = profile.index('{', start)
depth = 0
for end in range(opening, len(profile)):
    depth += (profile[end] == '{') - (profile[end] == '}')
    if depth == 0:
        break
method = profile[start:end + 1].replace('private func load', 'func load', 1)
fixture = (root / 'Tests/IDFMFavoriteLineRegressionTests.swift').read_text()
source = fixture.replace('// EXTRACTED_LOAD', method)
with tempfile.TemporaryDirectory(prefix='tum-idfm-favorite-line-') as directory:
    temp = Path(directory)
    swift = temp / 'FavoriteLine.swift'
    binary = temp / 'favorite-line-tests'
    swift.write_text(source)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'), str(swift), '-o', str(binary)],
                   check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=20)

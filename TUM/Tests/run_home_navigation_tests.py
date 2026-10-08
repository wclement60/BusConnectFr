#!/usr/bin/env python3
"""Exercise Home's production routing methods with real SwiftUI navigation values."""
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
                return source[start:end + 1].removeprefix('private ')
    raise AssertionError(marker)


source = (root / 'Features/Home/HomeView.swift').read_text()
fixture = (root / 'Tests/HomeNavigationRegressionTests.swift').read_text()
methods = '\n\n'.join(block(source, marker) for marker in [
    'private var homeNavigationPath: Binding<NavigationPath>',
    'private func redirectToDefaultIfNeeded()',
    'private func presentRouteFromNotificationIfNeeded()',
    'private func presentWidgetStopIfNeeded()',
    'private func presentNetworkBannerFromNotificationIfNeeded()',
])
fixture = fixture.replace('// EXTRACTED_HOME_NAVIGATION', methods)
with tempfile.TemporaryDirectory(prefix='tum-home-navigation-') as directory:
    temp = Path(directory)
    swift = temp / 'HomeNavigationRegressionTests.swift'
    binary = temp / 'home-navigation-tests'
    swift.write_text(fixture)
    subprocess.run([
        'xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
        '-module-cache-path', str(temp / 'module-cache'), str(swift), '-o', str(binary),
    ], check=True, timeout=90)
    subprocess.run([str(binary)], check=True, timeout=30)

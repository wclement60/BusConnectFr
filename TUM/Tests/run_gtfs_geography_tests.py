#!/usr/bin/env python3
"""Exercise production geographic filtering/cache with the actual HTTP client."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]

def block(text, marker):
    assert text.count(marker) == 1, marker
    start = text.index(marker)
    depth = 0
    for end in range(text.index('{', start), len(text)):
        depth += (text[end] == '{') - (text[end] == '}')
        if depth == 0:
            return text[start:end + 1].replace('private ', '')
    raise AssertionError(marker)

source = (root / 'Core/Supabase/SupabaseService.swift').read_text()
fixture = (root / 'Tests/GTFSGeographyTests.swift').read_text()
fixture = fixture.replace('// PRODUCTION_HELPERS', '\n'.join(block(source, marker) for marker in [
    'struct NetworkMapSummaryDTO:', 'private actor PublishedGTFSNetworkBounds', 'private enum PublishedGTFSGeography'
]).replace('static let shared = PublishedGTFSNetworkBounds()',
           'static let shared = PublishedGTFSNetworkBounds(client: testClient)'))
fixture = fixture.replace('// PRODUCTION_METHODS', '\n'.join(block(source, marker) for marker in [
    'struct NetworkMapSummaryRow:', 'private func publishedBusStops(', 'func fetchNetworkMapSummaries('
]))
with tempfile.TemporaryDirectory(prefix='gtfs-geography-') as directory:
    path = Path(directory)
    swift, binary = path / 'Geography.swift', path / 'tests'
    swift.write_text(fixture)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(path / 'modules'),
                    str(root / 'Core/GTFS/GTFSPrototypeClient.swift'), str(swift), '-o', str(binary)],
                   check=True, timeout=90)
    for timezone in ['Europe/Paris', 'America/Los_Angeles']:
        subprocess.run([str(binary)], env={**os.environ, 'TZ': timezone}, check=True, timeout=45)

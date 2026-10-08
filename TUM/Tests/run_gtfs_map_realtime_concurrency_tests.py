#!/usr/bin/env python3
"""Compile the actual shared map realtime function with continuation-gated IO."""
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
        if depth == 0: return text[start:end + 1]
    raise AssertionError(marker)

source = (root / 'Features/Map/InteractivePlanView.swift').read_text()
helpers = (root / 'Core/GTFS/GTFSAppDataService.swift').read_text()
fixture = (root / 'Tests/GTFSMapRealtimeConcurrencyTests.swift').read_text()
fixture = fixture.replace('// PRODUCTION_MAP', block(source, 'enum PublishedGTFSMapRealtime'))
realtime = (root / 'Core/Supabase/SupabaseService.swift').read_text()
fixture = fixture.replace('// PRODUCTION_FRESHNESS',
    block(block(realtime, 'struct TripRealtimeSnapshot {'), 'func isFresh('))
fixture = fixture.replace('// PRODUCTION_TIME', '\n'.join(block(helpers, marker) for marker in [
    'static func serviceDateString(', 'static func dateFromGTFS(', 'static func secondsFromGTFS(']))
with tempfile.TemporaryDirectory(prefix='gtfs-map-concurrency-') as directory:
    path = Path(directory)
    swift, binary = path / 'Map.swift', path / 'tests'
    swift.write_text(fixture)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(path / 'modules'), str(swift), '-o', str(binary)], check=True, timeout=90)
    for timezone in ['Europe/Paris', 'America/Los_Angeles']:
        subprocess.run([str(binary)], env={**os.environ, 'TZ': timezone}, check=True, timeout=30)

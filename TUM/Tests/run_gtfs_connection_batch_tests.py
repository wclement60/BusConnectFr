#!/usr/bin/env python3
"""Exercise the real timeline batch loader with controlled actor responses."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / 'Features/Lines/LineScheduleMapView.swift').read_text()
marker = 'private func loadGtfsConnections(for stops:'
assert source.count(marker) == 1
start = source.index(marker)
depth = 0
for end in range(source.index('{', start), len(source)):
    depth += (source[end] == '{') - (source[end] == '}')
    if depth == 0:
        method = source[start:end + 1].replace('private func', 'func', 1)
        break
else:
    raise AssertionError('No method end')
fixture = (root / 'Tests/GTFSConnectionBatchRegressionTests.swift').read_text().replace('// PRODUCTION', method)
with tempfile.TemporaryDirectory(prefix='gtfs-connection-batch-') as directory:
    temporary = Path(directory)
    swift = temporary / 'tests.swift'
    binary = temporary / 'tests'
    swift.write_text(fixture)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library', '-module-cache-path',
                    str(temporary / 'cache'), str(swift), '-o', str(binary)], check=True, timeout=90)
    subprocess.run([str(binary)], check=True, timeout=30)

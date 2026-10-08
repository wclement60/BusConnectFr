#!/usr/bin/env python3
"""Run the published widget schedule pipeline offline in two device timezones."""
from pathlib import Path
import os
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
widget = Path(sys.argv[1]) if len(sys.argv) > 1 else root.parent / 'TUMShared/WidgetScheduleFetcher.swift'
source = widget.read_text()
adapter = (root / 'Core/GTFS/GTFSAppDataService.swift').read_text()
client = (root / 'Core/GTFS/GTFSPrototypeClient.swift').read_text()
models = (root / 'Core/Models/Models.swift').read_text()

def block(text, marker):
    assert text.count(marker) == 1, marker
    start = text.index(marker)
    opening = text.index('{', start)
    depth = 0
    for end in range(opening, len(text)):
        depth += (text[end] == '{') - (text[end] == '}')
        if depth == 0:
            return text[start:end + 1].replace('private ', '')
    raise AssertionError(marker)

fixture = (root / 'Tests/GTFSWidgetScheduleRegressionTests.swift').read_text()
parts = {
    '// GTFS_TIME': '\n'.join(block(adapter, marker) for marker in [
        'static func dateFromGTFS(', 'static func serviceDateString(', 'static func secondsFromGTFS(']),
    '// PRODUCTION_MODELS': '\n'.join([
        block(source, 'enum WidgetTimeDisplay:'), block(source, 'struct WidgetDeparture:'),
        block(client, 'struct GTFSPrototypeDeparture:'), block(client, 'struct GTFSPrototypeStop:'),
        block(client, 'private extension KeyedDecodingContainer'),
        block(models, 'struct CancelledTrip:'), block(models, 'struct DelayedTrip:'),
        block(models, 'struct StopTimeEntry:'), block(models, 'struct StopInfo:'),
    ]),
    '// PRODUCTION_PIPELINE': '\n'.join(block(source, marker) for marker in [
        'private enum RTState', 'private struct RawDeparture',
        'private static func publishedStopIds(', 'private struct PublishedSuppression:',
        'private struct PublishedFlags', 'private actor PublishedFlagsCache',
        'private static func publishedFlags(', 'private static func applyPublishedFlags(',
        'private static func fetchPublishedRawDepartures(', 'private static func publishedRealtimeDate(',
        'private static func applyPublishedRealtime(', 'private static func dedupeRawDepartures(',
        'private static func departureIdentity(', 'private static func departureServiceKey(',
        'private static func tripCacheKey(', 'private static func toWidgetDeparture(',
        'private static func clock(', 'private static func formatClock(',
    ]),
}
for marker, value in parts.items():
    fixture = fixture.replace(marker, value)
with tempfile.TemporaryDirectory(prefix='gtfs-widget-tests-') as directory:
    temp = Path(directory)
    swift = temp / 'Widget.swift'
    binary = temp / 'tests'
    swift.write_text(fixture)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'modules'), str(swift), '-o', str(binary)], check=True, timeout=90)
    for timezone in ['Europe/Paris', 'America/Los_Angeles']:
        subprocess.run([str(binary)], env={**os.environ, 'TZ': timezone}, check=True, timeout=30)

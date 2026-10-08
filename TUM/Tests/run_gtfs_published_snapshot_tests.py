#!/usr/bin/env python3
"""Compile the actual realtime snapshot builder: published raw IDs and GTFS clocks."""
from pathlib import Path
import os, subprocess, tempfile
root = Path(__file__).resolve().parents[1]
service = (root/'Core/Supabase/SupabaseService.swift').read_text()
app = (root/'Core/GTFS/GTFSAppDataService.swift').read_text()
def block(source, marker):
    assert source.count(marker) == 1, marker
    a=source.index(marker); depth=0
    for i in range(source.index('{',a),len(source)):
        depth += (source[i]=='{') - (source[i]=='}')
        if depth==0:return source[a:i+1].replace('private ','')
    raise AssertionError(marker)
fixture=(root/'Tests/GTFSPublishedSnapshotRegressionTests.swift').read_text()
for marker,value in {
    '// REAL_MODELS':'\n'.join(block(service,m) for m in ['private struct TripUpdateMessage','private struct StopTimeUpdateMessage','private struct TripDescriptor','enum FavoriteTripRealtimeIdentity']),
    '// GTFS_CLOCK':'\n'.join(block(app,m) for m in ['static func dateFromGTFS(', 'static func secondsFromGTFS(']),
    '// SNAPSHOT_BUILDER':'\n'.join(block(service,m) for m in ['private static func buildRealtimeSnapshot(', 'private static func predictedTimesAreRepeatedPlaceholder(', 'private static func delaySecondsFromPredicted(']),
}.items():fixture=fixture.replace(marker,value)
with tempfile.TemporaryDirectory(prefix='gtfs-published-snapshot-') as directory:
    tmp=Path(directory); swift=tmp/'tests.swift'; binary=tmp/'tests'; swift.write_text(fixture)
    subprocess.run(['xcrun','swiftc','-swift-version','5','-parse-as-library','-module-cache-path',str(tmp/'cache'),str(swift),'-o',str(binary)],check=True,timeout=90)
    for zone in ['Europe/Paris','America/Los_Angeles']:
        subprocess.run([str(binary)],env={**os.environ,'TZ':zone},check=True,timeout=30)

#!/usr/bin/env python3
"""Run actual vehicle source gate and JSON/SIRI parsers without remote I/O."""
from pathlib import Path
import subprocess, tempfile
root=Path(__file__).resolve().parents[1]
service=(root/'Core/Supabase/SupabaseService.swift').read_text()
models=(root/'Core/Models/Models.swift').read_text()
def block(source,marker):
    assert source.count(marker)==1,marker
    a=source.index(marker);depth=0
    for i in range(source.index('{',a),len(source)):
        depth+=(source[i]=='{')-(source[i]=='}')
        if depth==0:return source[a:i+1].replace('private ','')
    raise AssertionError(marker)
s=(root/'Tests/GTFSVehicleIdentityRegressionTests.swift').read_text()
vehicle=block(models,'struct ActiveVehiclePosition:')
props=vehicle[vehicle.index('    let vehicleId:'):vehicle.index('    /// `true`')]
for marker,value in {
    '// MODEL': 'struct ActiveVehiclePosition {\n'+props+block(models,'static func dateFromRealtimeTimestamp(')+'\n}',
    '// PARSERS': '\n'.join(block(service,m) for m in ['private enum SIRIVehicleParser','private struct TempSIRIVehicle','enum FavoriteTripRealtimeIdentity']),
    '// LEGACY': '\n'.join(block(service,m) for m in ['static func normalizedTripId(', 'static func containsEmbeddedClockTime(']),
    '// VEHICLE_METHODS': '\n'.join(block(service,m) for m in ['static func fetchVehiclePositions(', 'private static func parseGtfsRtJson(', 'private static func gtfsRtEntityObjects(', 'private static func jsonDouble(', 'private static func jsonInt(', 'private static func parseGtfsRtStringId(', 'private static func parseGtfsRtCurrentStatus(', 'private static func mapCurrentStatusCode(', 'private static func shortId(']),
}.items():s=s.replace(marker,value)
a=service.index('private static let siriObjectTypes:');b=service.index(']',a)+1
s=s.replace('// SIRI_TYPES',service[a:b].replace('private ',''))
with tempfile.TemporaryDirectory(prefix='gtfs-vehicle-identity-') as directory:
    tmp=Path(directory);source=tmp/'tests.swift';binary=tmp/'tests';source.write_text(s)
    subprocess.run(['xcrun','swiftc','-swift-version','5','-parse-as-library','-module-cache-path',str(tmp/'modules'),str(source),'-o',str(binary)],check=True,timeout=90)
    subprocess.run([str(binary)],check=True,timeout=30)

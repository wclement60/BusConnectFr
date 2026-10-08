#!/usr/bin/env python3
"""Compile the real IDFM traffic parser/provider and shared visibility helpers."""
from pathlib import Path
import os, subprocess, tempfile

def block(source, marker):
    assert source.count(marker)==1, marker
    start=source.index(marker); depth=0
    for end in range(source.index('{',start),len(source)):
        depth+=(source[end]=='{')-(source[end]=='}')
        if depth==0:return source[start:end+1]
    raise AssertionError(marker)

root=Path(__file__).resolve().parent.parent
city=(root/'Core/Cityway/CitywayService.swift').read_text()
support='''import Foundation
struct BusRoute: Sendable { let routeId: String; let networkId: String; let routeShortName: String?; let routeLongName: String?; let routeType: Int; let routeColor: String?; var displayName: String { routeShortName ?? routeLongName ?? routeId } }
struct CitywayLine { let number: String?; let code: String? }
enum IDFMTransportSource { static func badgeMode(for route: BusRoute) -> String? { route.routeType == 1 ? "metro" : "bus" } }
enum GTFSAppSource { static func resolve(networkId: String) async throws -> Bool { false } }
actor GTFSAppDataService { static let shared = GTFSAppDataService(); func routes(networkId: String) async throws -> [BusRoute] { [] } }
'''
for name in ['OiseMobDisruption','OiseMobActivePeriod','OiseMobAffectedStop','OiseMobAffectedDirection','OiseMobLine','OiseMobAttachment','OiseMobCodeLabel']:
    support+='\n'+block(city,'struct '+name+':')
support+='\n'+block(city,'enum OiseMobDisruptionStatus {')
support+='\n'+block(city,'enum OiseMobDisruptionFormatting {')
with tempfile.TemporaryDirectory(prefix='idfm-traffic-') as directory:
    temp=Path(directory); source=temp/'Models.swift'; source.write_text(support); binary=temp/'TrafficTests'
    subprocess.run(['swiftc','-swift-version','5','-parse-as-library','-O','-module-cache-path',str(temp/'cache'),str(source),str(root/'Core/IDFM/IDFMTrafficService.swift'),str(root/'Tests/IDFMTrafficRegressionTests.swift'),'-o',str(binary)],check=True,timeout=120)
    for tz in ['Europe/Paris','America/Los_Angeles']:
        subprocess.run([str(binary),str(root/'Tests/Fixtures/idfm-traffic-n12.json'),str(root/'Tests/Fixtures/idfm-traffic-shared-stops-n12.json')],check=True,timeout=30,env={**os.environ,'TZ':tz})

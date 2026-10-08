#!/usr/bin/env python3
"""Exercise actual hydration tasks with controlled responses; no timer/network dependency."""
from pathlib import Path
import subprocess, tempfile, sys
root=Path(__file__).resolve().parents[1]
production=(root/'Features/Lines/LineScheduleMapView.swift').read_text()
def block(marker):
    assert production.count(marker)==1,marker
    a=production.index(marker); depth=0
    for i in range(production.index('{',a),len(production)):
        depth+=(production[i]=='{')-(production[i]=='}')
        if depth==0:return production[a:i+1].replace('private ','')
    raise AssertionError(marker)
# The actual SwiftUI empty-timeline branch must reflect task state, not the
# existence of trip metadata (which can survive an aborted/empty request).
empty_branch=production.split('} else if vm.timelineStops.isEmpty, vm.selectedDepotDestination == nil {',1)[1]
spinner_condition=empty_branch.strip().splitlines()[0]
assert spinner_condition == 'if vm.isLoading || vm.tripHydrationState.isLoading {', spinner_condition
assert 'Button("Réessayer") { Task { await vm.retryCurrentTripSchedule() } }' in empty_branch
print('PASS UI spinner tracks active tasks and unavailable trip offers retry', flush=True)
fixture=(root/'Tests/LineScheduleHydrationRegressionTests.swift').read_text()
fixture=fixture.replace('// STATE',block('enum LineScheduleTripHydrationState:'))
fixture=fixture.replace('// PRODUCTION','\n'.join(block(marker) for marker in [
    'private var usesGtfsSource =', 'private var usesCitywayVehicles =',
    'private func invalidateTripHydration()', 'func resumeTripScheduleIfNeeded()',
    'func retryCurrentTripSchedule()', 'private func hydrateCurrentTripStopTimes()',
]))
with tempfile.TemporaryDirectory(prefix='line-hydration-tests-') as directory:
    tmp=Path(directory); swift=tmp/'tests.swift'; binary=tmp/'tests'; swift.write_text(fixture)
    subprocess.run(['xcrun','swiftc','-swift-version','5','-parse-as-library','-module-cache-path',str(tmp/'cache'),str(swift),'-o',str(binary)],check=True,timeout=90)
    subprocess.run([str(binary)],check=True,timeout=30)
    if '--verify-old-source-race' in sys.argv:
        original=fixture
        for name in ['usesGtfsSource','usesCitywayVehicles']:
            original=original.replace(block('private var '+name+' ='),
                'var '+name+' = false { didSet { sourceVersion &+= 1 } }')
        # Reach the user-visible regression (discarded response), rather than
        # stopping at the preceding observer bookkeeping assertion.
        original=original.replace('check(same.sourceVersion==version,"Late false-to-false vehicle assignment does not invalidate source")',
            '_ = version')
        old_source=tmp/'old.swift'; old_binary=tmp/'old-tests';old_source.write_text(original)
        subprocess.run(['xcrun','swiftc','-swift-version','5','-parse-as-library','-module-cache-path',str(tmp/'cache'),str(old_source),'-o',str(old_binary)],check=True,timeout=90)
        old=subprocess.run([str(old_binary)],capture_output=True,text=True,timeout=30)
        expected='Slow detail survives late redundant source assignment'
        assert old.returncode != 0 and expected in old.stderr, 'Old observer did not reproduce discarded schedule: '+old.stderr[:1000]
        print('PASS mutation: old didSet fails the slow-detail display assertion',flush=True)
    if '--verify-old-connection-order' in sys.argv:
        sequential = fixture.replace(block('func refreshServices(for schedule: CitywayLineSchedule)'), """func refreshServices(for schedule: CitywayLineSchedule) async {
            guard isCurrent() else { return }
            await loadGtfsConnections(for: schedule.stops, isCurrent: isCurrent)
            guard isCurrent() else { return }
            prefetchNeighborGtfsTrips()
            if !usesCitywayVehicles, !prefersCitywayDelays { await refreshGtfsTripRealtime() }
        }""")
        old_source=tmp/'sequential.swift'; old_binary=tmp/'sequential-tests'; old_source.write_text(sequential)
        subprocess.run(['xcrun','swiftc','-swift-version','5','-parse-as-library','-module-cache-path',str(tmp/'cache'),str(old_source),'-o',str(old_binary)],check=True,timeout=90)
        old=subprocess.run([str(old_binary)],capture_output=True,text=True,timeout=30)
        assert old.returncode != 0 and 'Realtime did not start while connections remained pending' in old.stderr, old.stderr[:1000]
        print('PASS mutation: sequential connections block the realtime-order assertion',flush=True)

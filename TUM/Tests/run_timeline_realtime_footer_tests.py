#!/usr/bin/env python3
"""Exercise production timeline service-day binding and footer evidence offline."""
from pathlib import Path
import os, subprocess, tempfile
root=Path(__file__).resolve().parents[1]
line=(root/'Features/Lines/LineScheduleMapView.swift').read_text()
table=(root/'Features/Timetable/TimetableView.swift').read_text()
models=(root/'Core/Models/Models.swift').read_text()
snapshot=(root/'Core/Supabase/SupabaseService.swift').read_text()
def block(source,marker):
 assert source.count(marker)==1,(marker,source.count(marker))
 a=source.index(marker);depth=0
 for b in range(source.index('{',a),len(source)):
  depth+=(source[b]=='{')-(source[b]=='}')
  if depth==0:return source[a:b+1].replace('private ','').replace('@Published ','')
 raise AssertionError(marker)
snap=block(snapshot,'struct TripRealtimeSnapshot {')
fields='\n'.join(x for x in snap.splitlines() if x.startswith(('    var ','    let ')) and '{' not in x)
parts={
 '// MODELS':block(models,'struct AvailableTrip:')+'\nstruct TripRealtimeSnapshot {\n'+fields+'\n'+block(snap,'func isFresh(')+'\n}',
 '// HELPERS':block(line,'enum LineSchedulePublishedForecast {')+'\n'+block(line,'enum TimelineFleetIdentifier {'),
 '// TABLE_METHODS':'\n'.join(block(table,m) for m in [
  'var currentTripId:', 'var currentServiceDate:', 'private var currentScheduleIdentity:',
  '@Published var currentTripIndex: Int = 0 {', '@Published var trips: [AvailableTrip] = [] {',
  'private var currentPublishedIDFMRealtimeSnapshot:', 'var hasFreshPublishedIDFMForecast:',
  'var currentTripCancelled:', 'var cancellationReason:', 'func isStopSkipped(',
  'private func vehicleServiceDayMatches(', 'private func preferredOccurrenceIndex(',
  'private func tripDelayMinutes(for trip:', 'private func departureMinutes(', 'private func arrivalMinutes(',
  'private func runningTripIndices(', 'private func nextUpcomingTripIndex(', 'private func closestTripIndex(',
  'private static func gtfsMinutes(',
 ]),
 '// LINE_METHODS':'\n'.join(block(line,m) for m in [
  '@Published var selectedTripId: Int? {', 'var currentServiceDate:', 'var hasFreshPublishedIDFMForecast:',
  'private func gtfsHydrationCacheKey(', 'private func vehicleMatchesTrip(', 'private func timetableTripId(forVehicle',
  'private func gtfsStopDelay(', 'private func isGtfsStopSkipped(',
 ]),
}
fixture=(root/'Tests/TimelineRealtimeFooterRegressionTests.swift').read_text()
for k,v in parts.items():fixture=fixture.replace(k,v)
footer=block(line,'private var tripStatusCaption:')
assert 'let vehicle = vm.currentTripVehicle, !vehicle.isApproximatePosition' in footer
assert 'Label("En ligne",' in footer and 'Text("Horaires théoriques")' in footer
assert footer.index('vm.hasFreshPublishedIDFMForecast') < footer.rindex('Text("Horaires théoriques")')
assert 'row.stop.gtfsSequence ??' in block(line,'var favoriteStopTimes:')
assert 'row.stop.gtfsSequence ??' in block(line,'func isStopManuallySkipped(')
with tempfile.TemporaryDirectory(prefix='timeline-realtime-footer-') as directory:
 tmp=Path(directory);swift=tmp/'tests.swift';exe=tmp/'tests';swift.write_text(fixture)
 subprocess.run(['xcrun','swiftc','-swift-version','5','-parse-as-library','-module-cache-path',str(tmp/'cache'),str(swift),'-o',str(exe)],check=True,timeout=90)
 for zone in ['Europe/Paris','America/Los_Angeles']:
  subprocess.run([str(exe)],env={**os.environ,'TZ':zone},check=True,timeout=30)

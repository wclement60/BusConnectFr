#!/usr/bin/env python3
"""Exercise production source selection/cache and popup date/overlay logic offline."""
from pathlib import Path
import subprocess, tempfile, os
root=Path(__file__).resolve().parents[1]
def block(text, marker):
 assert text.count(marker)==1,marker
 start=text.index(marker); depth=0
 for i in range(text.index('{',start),len(text)):
  depth+=(text[i]=='{')-(text[i]=='}')
  if depth==0:return text[start:i+1].replace('private ','')
 raise AssertionError(marker)
view=(root/'Features/Timetable/TimetableView.swift').read_text()
adapter=(root/'Core/GTFS/GTFSAppDataService.swift').read_text()
client=(root/'Core/GTFS/GTFSPrototypeClient.swift').read_text()
models=(root/'Core/Models/Models.swift').read_text()
mapview=(root/'Features/Map/InteractivePlanView.swift').read_text()
lineview=(root/'Features/Lines/LineScheduleMapView.swift').read_text()
routeview=(root/'Features/Timetable/RouteMapView.swift').read_text()
admin=(root/'Features/Admin/AdminStopSuppressionCore.swift').read_text()
realtime=(root/'Core/Supabase/SupabaseService.swift').read_text()
s=(root/'Tests/GTFSScreenSourceRegressionTests.swift').read_text()
for marker,value in {
 '// TIME_HELPERS':'\n'.join(block(adapter,m) for m in ['static func serviceDateString(', 'static func dateFromGTFS(', 'static func secondsFromGTFS(']),
 '// MODELS':'\n'.join([block(client,'struct GTFSPrototypeDeparture:'),block(client,'private extension KeyedDecodingContainer'),block(models,'struct CancelledTrip:'),block(models,'struct DelayedTrip:'),block(admin,'struct ManualStopSuppression:')]),
 '// CACHE_METHODS':'\n'.join(block(view,m) for m in ['private static func cacheKey(', 'static func cachedDirections(', 'static func cacheDirections(', 'static func loadRouteDirections(']),
 '// POPUP_METHOD':block(view,'private func loadPublishedNextDepartures('),
 '// MAP_METHODS':'\n'.join(block(mapview,m) for m in ['private struct StopScheduleTripRow:', 'private static func fetchPublishedStopScheduleRows(', 'private static func publishedMapRealtimeDate(', 'private static func applyPublishedMapRealtime(', 'private static func nextPublishedDepartureInfo(']),
 '// MAP_PANEL':block(mapview,'enum PublishedGTFSMapRealtime')+'\n'+block(routeview,'enum PublishedGTFSMapSuppression'),
 '// LINE_REFRESH':'\n'.join(block(lineview,m) for m in ['private func refreshGtfsTripRealtime(', 'private func clearRealtimeDelays(']),
 '// LINE_SOURCE_POLICY':block(lineview,'enum LineScheduleSourcePolicy'),
 '// SNAPSHOT_FRESHNESS':block(block(realtime,'struct TripRealtimeSnapshot'),'func isFresh('),
 '// SANITIZER':block(routeview,'static func sanitizedRealtime('),
 '// MARKER_PREDICATE':block(routeview,'func isStopSuppressed(_ stop: MapStopItem)'),
}.items():s=s.replace(marker,value)
with tempfile.TemporaryDirectory(prefix='gtfs-screen-source-') as directory:
 tmp=Path(directory);source=tmp/'Screens.swift';binary=tmp/'tests';source.write_text(s)
 subprocess.run(['xcrun','swiftc','-swift-version','5','-parse-as-library','-module-cache-path',str(tmp/'modules'),str(source),'-o',str(binary)],check=True,timeout=90)
 for zone in ['Europe/Paris','America/Los_Angeles']:
  subprocess.run([str(binary)],env={**os.environ,'TZ':zone},check=True,timeout=30)

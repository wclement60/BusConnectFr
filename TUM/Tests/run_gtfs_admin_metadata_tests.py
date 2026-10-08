#!/usr/bin/env python3
"""Compile the actual metadata routing and monitoring matching with isolated transports."""
from pathlib import Path
import os
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
def block(source, marker):
    start = source.index(marker)
    depth = 0
    for index in range(source.index('{', start), len(source)):
        if source[index] == '{': depth += 1
        elif source[index] == '}':
            depth -= 1
            if not depth: return source[start:index+1].replace('private ', '')
    raise AssertionError(marker)

extracted = []
for file, enum in [('AdminUserReportsView.swift', 'Reports'), ('AdminDashboardView.swift', 'Dashboard')]:
    text = (ROOT / 'Features/Admin' / file).read_text()
    methods = [block(text, 'private struct ' + name) for name in ['RouteInfo', 'StopInfo', 'TripInfo']]
    methods += [block(text, 'private static func ' + name) for name in ['fetchRoutesMap', 'fetchStopsMap', 'fetchTripsMap']]
    extracted.append('enum ' + enum + '{' + '\n'.join(methods) + '}')
monitor = (ROOT / 'Features/Admin/AdminVehicleMonitoringCore.swift').read_text()
extracted.extend(block(monitor, name) for name in ['struct AdminTripMonitoringStopDetail:', 'struct AdminDailyMonitoringTrip:', 'struct AdminDailyMonitoringStats:', 'struct AdminDailyMonitoringBundle:'])
extracted.append('enum Monitoring {' + '\n'.join(block(monitor, x) for x in [
    'private struct PublishedObservation:', 'private static func publishedServiceDate(',
    'private static func matchPublishedObservations(', 'private static func loadPublishedDailyMonitoring(', 'private static func averageDelayMinutes(']) + '}')
core = (ROOT / 'Core/GTFS/GTFSAppDataService.swift').read_text()
source_helper = '\n'.join(block(core, 'static func ' + name) for name in ['dateFromGTFS(', 'secondsFromGTFS('])
fixture = r'''
import Foundation
struct BusRoute { let routeId:String; let routeShortName:String?; let routeColor:String?; let routeTextColor:String? }
struct Stop { let stopId:String; let stopName:String? }
struct Trip { let tripId:String; let tripHeadsign:String? }
struct StopInfo { let stopName:String? }
struct StopTimeEntry { let stopId:String?; let arrivalTime:String?; let departureTime:String?; let stopSequence:Int?; let stops:StopInfo? }
enum Failure: Error { case offline }
enum GTFSAppDataError: Error { case unavailableVersion }
struct AvailableTrip { let tripId:String; let routeId:String?; let firstDepartureTime:String?; let lastArrivalTime:String?; let tripHeadsign:String? }
struct TripRealtimeSnapshot { let tripDelayMinutes:Int?; let delayByStopId:[String:Int] }
struct ActiveVehiclePosition { let tripId:String? }
enum VehicleRealtimeService {
 static func fetchVehiclePositions(networkId:String, strictIdentifiers:Bool) async -> [ActiveVehiclePosition] { [] }
 static func fetchAllTripSnapshots(networkId:String, serviceDate:Date, strictIdentifiers:Bool) async -> [String:TripRealtimeSnapshot] { [:] }
}
extension Array {
 func chunked(into size:Int) -> [[Element]] { stride(from:0,to:count,by:size).map { Array(self[$0..<Swift.min($0 + size,count)]) } }
}
enum GTFSAppSource {
 static var offline = false
 static func resolve(networkId:String) async throws -> Bool {
  if offline { throw Failure.offline }; return networkId == "NEW"
 }
 // SOURCE_TIME_HELPER
}
actor GTFSAppDataService {
 static let shared = GTFSAppDataService()
 var fail = false
 var requestedTrips:[String] = []
 struct Manifest { let version = "v1"; let timezone = "Europe/Paris" }
 var dailyTrips:[AvailableTrip] = []
 func manifest(networkId:String) throws -> Manifest { Manifest() }
 func configureDaily(_ value:[AvailableTrip]) { fail=false; dailyTrips=value }
 func trips(networkId:String, routeId:String, directionId:Int?, date:Date) throws -> [AvailableTrip] { dailyTrips }

 func configure(fail:Bool) { self.fail = fail; requestedTrips=[] }
 func routes(networkId:String) throws -> [BusRoute] { if fail { throw Failure.offline }; return [.init(routeId:"001|/..",routeShortName:"API",routeColor:"123456",routeTextColor:"FFFFFF")] }
 func stops(networkId:String) throws -> [Stop] { if fail { throw Failure.offline }; return [.init(stopId:"01|/..",stopName:"API stop")] }
 func lookupTrip(networkId:String,tripId:String) throws -> Trip? { if fail { throw Failure.offline }; requestedTrips.append(tripId); return tripId == " 0|/.. " ? .init(tripId:tripId,tripHeadsign:"API terminus") : nil }
}
actor SupabaseService {
 static let shared = SupabaseService()
 var calls:[String] = []
 func reset() { calls=[] }
 func fetch<T:Decodable>(from table:String, query:[String:String],select:String) throws -> [T] {
  calls.append("\(table):\(query["network_id"] ?? "")")
  guard query["network_id"] == "eq.OLD" else { fatalError("GTFS API request fell back to SQL") }
  let fields:[String:Any] = table == "routes" ? ["routeId":"001|/..","networkId":"OLD","routeShortName":"Legacy","routeColor":"000000","routeTextColor":"FFFFFF"] : table == "stops" ? ["stopId":"01|/..","networkId":"OLD","stopName":"Legacy stop","city":"Legacy city"] : ["tripId":" 0|/.. ","networkId":"OLD","tripHeadsign":"Legacy terminus","tripShortName":"legacy"]
  return try JSONDecoder().decode([T].self,from:JSONSerialization.data(withJSONObject:[fields]))
 }
}
// EXTRACTED
@main struct Tests {
 static var checks = 0
 static func check(_ valid:Bool,_ message:String) { checks += 1; if !valid { fatalError(message) } }
 static func selected(_ raw:String)->Date { let f=DateFormatter();f.locale=Locale(identifier:"en_US_POSIX");f.dateFormat="yyyy-MM-dd HH:mm";return f.date(from:raw)! }
 static func instant(_ raw:String)->Date { ISO8601DateFormatter().date(from:raw)! }
 static func main() async throws {
  let nets:Set<String>=["NEW","OLD"]
  let routes=await Reports.fetchRoutesMap(keys:["001|/..|NEW","001|/..|OLD"],networkIds:nets)
  check(routes["001|/..|NEW"]?.shortName == "API", "raw route ID")
  check(routes["001|/..|OLD"]?.shortName == "Legacy", "network isolation")
  let stops=await Reports.fetchStopsMap(keys:["01|/..|NEW","01|/..|OLD"],networkIds:nets)
  check(stops["01|/..|NEW"]?.name == "API stop" && stops["01|/..|NEW"]?.city == nil,"no stale stop city")
  let trips=await Reports.fetchTripsMap(keys:[" 0|/.. |NEW"," 0|/.. |OLD"],networkIds:nets)
  check(trips[" 0|/.. |NEW"]?.headsign == "API terminus","raw trip ID including spaces")
  check(await GTFSAppDataService.shared.requestedTrips == [" 0|/.. "],"no ID splitting or trimming")
  let dr=await Dashboard.fetchRoutesMap(keys:["001|/..|NEW"],networkIds:nets)
  let ds=await Dashboard.fetchStopsMap(keys:["01|/..|NEW"],networkIds:nets)
  let dt=await Dashboard.fetchTripsMap(keys:[" 0|/.. |NEW"],networkIds:nets)
  check(dr["001|/..|NEW"]?.shortName == "API" && ds["01|/..|NEW"]?.name == "API stop" && dt[" 0|/.. |NEW"]?.headsign == "API terminus","dashboard catalogue routing")
  await SupabaseService.shared.reset(); GTFSAppSource.offline=true
  check(await Reports.fetchRoutesMap(keys:["001|/..|NEW"],networkIds:nets).isEmpty,"registry failure")
  check(await Dashboard.fetchTripsMap(keys:[" 0|/.. |NEW"],networkIds:nets).isEmpty,"registry failure dashboard")
  check(await SupabaseService.shared.calls.isEmpty,"no SQL on registry outage")
  GTFSAppSource.offline=false; await GTFSAppDataService.shared.configure(fail:true)
  check(await Reports.fetchStopsMap(keys:["01|/..|NEW"],networkIds:nets).isEmpty,"API failure")
  check(await Dashboard.fetchRoutesMap(keys:["001|/..|NEW"],networkIds:nets).isEmpty,"API failure dashboard")
  check(await SupabaseService.shared.calls.isEmpty,"no SQL on API outage")
  let day=selected("2026-10-04 12:00")
  let entries=[StopTimeEntry(stopId:"001|",arrivalTime:nil,departureTime:"25:00:00",stopSequence:0,stops:.init(stopName:"Loop")),StopTimeEntry(stopId:"001|",arrivalTime:nil,departureTime:"25:30:00",stopSequence:1,stops:.init(stopName:"Loop")),StopTimeEntry(stopId:"unique",arrivalTime:nil,departureTime:"25:50:00",stopSequence:2,stops:nil)]
  let observed:[Monitoring.PublishedObservation]=[
   .init(tripId:" raw ",stopId:"001|",stopSequence:0,timestamp:instant("2026-10-04T23:02:00Z"),currentStatus:"STOPPED_AT"),
   .init(tripId:" raw ",stopId:"001|",stopSequence:1,timestamp:instant("2026-10-04T23:35:00Z"),currentStatus:"1"),
   .init(tripId:" raw ",stopId:"001|",stopSequence:nil,timestamp:instant("2026-10-04T23:10:00Z"),currentStatus:nil),
   .init(tripId:" raw ",stopId:"unique",stopSequence:2,timestamp:instant("2026-10-04T23:59:00Z"),currentStatus:"IN_TRANSIT_TO"),
   .init(tripId:" raw ",stopId:"unique",stopSequence:nil,timestamp:instant("2026-10-04T23:51:00Z"),currentStatus:nil),
   .init(tripId:"raw",stopId:"001|",stopSequence:0,timestamp:instant("2026-10-04T23:03:00Z"),currentStatus:nil),
   .init(tripId:" raw ",stopId:"001|",stopSequence:0,timestamp:instant("2026-10-05T23:03:00Z"),currentStatus:nil)]
  let result=Monitoring.matchPublishedObservations(stops:entries,observations:observed,tripId:" raw ",date:day,timezone:"Europe/Paris")
  check(result.map(\.delayMinutes) == [2,5,1],"service date, visit sequence zero, no next-day collision")
  check(result[0].scheduledTime == "25:00:00", "GTFS 25h unchanged")
  check(result[0].actualTime == "01:02:00", "feed timezone")
  let malformed=[StopTimeEntry(stopId:nil,arrivalTime:nil,departureTime:"25:00:00",stopSequence:0,stops:nil),StopTimeEntry(stopId:"stop",arrivalTime:nil,departureTime:"25:00:00",stopSequence:nil,stops:nil)]
  check(Monitoring.matchPublishedObservations(stops:malformed,observations:observed,tripId:" raw ",date:day,timezone:"Europe/Paris").isEmpty,"missing stop identity/sequence remains unbound")
  await GTFSAppDataService.shared.configureDaily([.init(tripId:"no-route",routeId:nil,firstDepartureTime:"25:00:00",lastArrivalTime:"25:30:00",tripHeadsign:nil),.init(tripId:"with-route",routeId:"001|/..",firstDepartureTime:"26:00:00",lastArrivalTime:"26:30:00",tripHeadsign:nil)])
  let daily=try await Monitoring.loadPublishedDailyMonitoring(networkId:"NEW",date:day,now:instant("2026-10-04T22:00:00Z"))
  check(daily.stats.totalTrips == 2 && daily.upcomingTrips.count == 2,"daily monitoring includes optional-route trips without type erasure")
  check(daily.upcomingTrips[0].routeId == nil && daily.upcomingTrips[1].routeShortName == "API","route metadata only matches an actual raw route ID")
  let inferred=Monitoring.publishedServiceDate(firstDeparture:"25:00:00",observedStart:instant("2026-10-04T23:02:00Z"),timezone:"Europe/Paris")
  check(inferred.map { Calendar.current.isDate($0,inSameDayAs:day) } == true,"map service day inference >24")
  let dst=selected("2026-10-25 12:00")
  let dstTime=GTFSAppSource.dateFromGTFS("01:30:00",on:dst,timeZone:"Europe/Paris")!
  check(dstTime == instant("2026-10-25T00:30:00Z"),"GTFS elapsed-time DST origin")
  check(Monitoring.publishedServiceDate(firstDeparture:"01:30:00",observedStart:dstTime,timezone:"Europe/Paris").map {Calendar.current.isDate($0,inSameDayAs:dst)} == true,"DST service day")
  print("GTFS admin metadata/monitoring: \(checks) checks PASS")
 }
}
'''.replace('// SOURCE_TIME_HELPER',source_helper).replace('// EXTRACTED','\n'.join(extracted))
with tempfile.TemporaryDirectory(prefix='gtfs-admin-metadata-') as tmp:
    path=Path(tmp);(path/'tests.swift').write_text(fixture)
    subprocess.run(['xcrun','swiftc','-swift-version','5','-parse-as-library','-module-cache-path',str(path/'cache'),str(path/'tests.swift'),'-o',str(path/'tests')],check=True,timeout=90)
    for tz in ['Europe/Paris','America/Los_Angeles']:
        subprocess.run([str(path/'tests')],check=True,timeout=30,env={**os.environ,'TZ':tz})

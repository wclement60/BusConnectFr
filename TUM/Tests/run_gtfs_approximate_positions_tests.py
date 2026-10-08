"""Regression: published GTFS approximate positions keep the service clock and stop occurrences."""
from pathlib import Path
import os, subprocess, tempfile
root=Path(__file__).resolve().parents[1]
def block(source, marker):
 start=source.index(marker); depth=0
 for i in range(source.index('{',start),len(source)):
  if source[i]=='{': depth+=1
  elif source[i]=='}':
   depth-=1
   if depth==0: return source[start:i+1].replace('private ', '')
 raise AssertionError(marker)
source=(root/'Core/Supabase/SupabaseService.swift').read_text()
service=(root/'Core/GTFS/GTFSAppDataService.swift').read_text()
fixture=r'''
import Foundation
struct StopInfo { let stopName:String?; let stopDesc:String? = nil; let city:String? = nil; let stopLat:Double? = 48; let stopLon:Double? = -1 }
struct StopTimeEntry { let stopId:String?; let arrivalTime:String? = nil; let departureTime:String?; let stopSequence:Int?; let stops:StopInfo? = nil }
struct VehicleStopRow { let sequence:Int; let stopId:String?; let stopName:String; let stopDesc:String?; let city:String?; let lat:Double?; let lon:Double?; let scheduledTime:String }
struct ManualStopSuppression { let stopId:String; let stopSequence:Int? }
struct TripRealtimeSnapshot {
 let tripDelayMinutes:Int?; let delayByStopSequence:[Int:Int]; let delayByStopId:[String:Int]
 let skippedByStopSequence:[Int:Bool]; let skippedByStopId:[String:Bool]
}
enum GTFSAppSource { // HELPERS
}
enum Engine { // TIMELINE
}
@main struct Tests {
 static var checks=0
 static func check(_ condition:Bool,_ message:String) { checks+=1; precondition(condition,message) }
 static func selected(_ day:String)->Date { let f=DateFormatter(); f.dateFormat="yyyy-MM-dd HH:mm"; return f.date(from:day+" 12:00")! }
 static func instant(_ value:String)->Double { ISO8601DateFormatter().date(from:value)!.timeIntervalSince1970 }
 static func main() {
  let stops=[StopTimeEntry(stopId:"OP:001",departureTime:"25:00:00",stopSequence:0),StopTimeEntry(stopId:"middle",departureTime:"25:10:00",stopSequence:1),StopTimeEntry(stopId:"OP:001",departureTime:"25:20:00",stopSequence:7)]
  let day=selected("2026-10-05")
  func run(_ delay:Int? = nil,_ skips:[ManualStopSuppression] = [],_ rt:TripRealtimeSnapshot? = nil,_ start:String? = nil,_ end:String? = nil)->[(stop:VehicleStopRow,t:TimeInterval)] {
   Engine.publishedApproximateTimeline(stops:stops,date:day,timezone:"Europe/Paris",manualDelay:delay,suppressions:skips,realtime:rt,departureStopId:start,terminusStopId:end)
  }
  let base=run(); check(base.count==3,"all stops"); check(base[0].stop.stopId=="OP:001","raw ID");check(base[0].stop.sequence==0,"sequence zero")
  check(base[0].t==instant("2026-10-05T23:00:00Z"),"25h Paris service date")
  let loop=run(nil,[.init(stopId:"OP:001",stopSequence:7)]);check(loop.map{ $0.stop.sequence }==[0,1],"suppress only repeated occurrence")
  check(run(nil,[.init(stopId:"001",stopSequence:0)]).count==3,"no suffix match")
  check(run(nil,[.init(stopId:"OP:001",stopSequence:nil)]).map{ $0.stop.sequence }==[1],"whole-stop suppression")
  let rt=TripRealtimeSnapshot(tripDelayMinutes:2,delayByStopSequence:[0:3],delayByStopId:["OP:001":99],skippedByStopSequence:[:],skippedByStopId:["OP:001":true])
  let live=run(nil,[],rt);check(live.count==3,"ambiguous RT ID cannot suppress a loop");check(live[0].t==base[0].t+180,"precise RT delay");check(live[2].t==base[2].t+120,"loop does not use ID-only delay")
  check(run(10,[],rt)[0].t==base[0].t+600,"manual delay wins")
  check(run(nil,[],nil,"middle",nil).map{ $0.stop.sequence }==[1,7],"exceptional departure trims prefix")
  check(run(nil,[],nil,nil,"middle").map{ $0.stop.sequence }==[0,1],"exceptional terminus trims suffix")
  check(run(nil,[],nil,nil,"OP:001").isEmpty,"ambiguous exceptional endpoint is not guessed")
  let midnight=[StopTimeEntry(stopId:"0",departureTime:"00:00:00",stopSequence:0)]
  let dst=Engine.publishedApproximateTimeline(stops:midnight,date:selected("2026-10-25"),timezone:"Europe/Paris",manualDelay:nil,suppressions:[],realtime:nil,departureStopId:nil,terminusStopId:nil)
  check(dst[0].t==instant("2026-10-24T23:00:00Z"),"GTFS noon minus12h on DST")
  let tokyo=Engine.publishedApproximateTimeline(stops:midnight,date:day,timezone:"Asia/Tokyo",manualDelay:nil,suppressions:[],realtime:nil,departureStopId:nil,terminusStopId:nil)
  check(tokyo[0].t==instant("2026-10-04T15:00:00Z"),"network timezone independent of device")
  print("Published approximate timeline: \(checks) checks PASS")
 }
}
'''
fixture=fixture.replace('// HELPERS','\n'.join(block(service,'static func '+n) for n in ['dateFromGTFS(', 'secondsFromGTFS(']))
fixture=fixture.replace('// TIMELINE',block(source,'private static func publishedApproximateTimeline('))
with tempfile.TemporaryDirectory(prefix='gtfs-approx-tests-') as d:
 p=Path(d);(p/'Tests.swift').write_text(fixture)
 subprocess.run(['swiftc','-module-cache-path',str(p/'cache'),'-parse-as-library',str(p/'Tests.swift'),'-o',str(p/'tests')],check=True)
 for tz in ['Europe/Paris','America/Los_Angeles']:
  subprocess.run([str(p/'tests')],env={**os.environ,'TZ':tz},check=True)

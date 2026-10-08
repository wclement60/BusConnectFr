from pathlib import Path
import os,subprocess,tempfile
root=Path(__file__).resolve().parents[1]
source=(root/'Features/Timetable/ExceptionalTripAdjustments.swift').read_text().split('// MARK: - Traitement')[0]
fixture=r'''
extension DateFormatter { static var shortDate: DateFormatter { let f=DateFormatter(); f.dateFormat="yyyy-MM-dd"; return f } }
enum GTFSAppSource {
 static func resolve(networkId: String) async throws -> Bool { networkId == "NEW" }
 static func serviceDateString(on date: Date) -> String { DateFormatter.shortDate.string(from: date) }
}
struct FixtureStop { let stopId:String; let stopName:String? }
actor GTFSAppDataService {
 static let shared=GTFSAppDataService()
 func stops(networkId:String) -> [FixtureStop] { [.init(stopId:"0",stopName:"Départ"),.init(stopId:"agency:00",stopName:"Terminus")] }
}
actor SupabaseService {
 static let shared=SupabaseService()
 var calls:[[String:String]]=[]
 var rpcCalls=0
 var unavailable=false
 func reset(unavailable:Bool=false) { calls=[];rpcCalls=0;self.unavailable=unavailable }
 func fetchPublicTransitDisruptions<T:Decodable>(from table:String,query:[String:String],select:String,limit:Int) throws -> [T] {
  calls.append(query)
  if unavailable { throw URLError(.notConnectedToInternet) }
  guard query["trip_id"] == "eq.agency:01" else { return [] }
  let json = table == "exceptional_terminus" ? #"[{"exceptional_terminus_stop_id":"agency:00","original_terminus_stop_id":"0","reason":"Travaux"}]"# : #"[{"exceptional_departure_stop_id":"0","original_departure_stop_id":"agency:00","reason":"Travaux"}]"#
  let d=JSONDecoder();d.keyDecodingStrategy = .convertFromSnakeCase
  return try d.decode([T].self,from:Data(json.utf8))
 }
 func rpc<T:Decodable>(_ name:String,params:[String:String]) -> [T] { rpcCalls += 1;return [] }
}
@main enum Tests {
 static func main() async {
  let date=DateFormatter.shortDate.date(from:"2026-10-05")!
  let api=SupabaseService.shared
  let terminus=await ExceptionalTripsService.fetchTerminus(networkId:"NEW",tripId:"agency:01",date:date)
  precondition(terminus?.exceptionalTerminusStopId == "agency:00" && terminus?.exceptionalTerminusName == "Terminus")
  let departure=await ExceptionalTripsService.fetchDeparture(networkId:"NEW",tripId:"agency:01",date:date)
  precondition(departure?.exceptionalDepartureStopId == "0" && departure?.reason == "Travaux")
  let wrong=await ExceptionalTripsService.fetchTerminus(networkId:"NEW",tripId:"01",date:date)
  precondition(wrong == nil)
  let calls=await api.calls;let rpc=await api.rpcCalls
  precondition(calls.allSatisfy{$0["network_id"] == "eq.NEW" && $0["effective_date"] == "eq.2026-10-05"} && rpc == 0)
  await api.reset(unavailable:true)
  _=await ExceptionalTripsService.fetchDeparture(networkId:"NEW",tripId:"agency:01",date:date)
  let fallback=await api.rpcCalls;precondition(fallback == 0)
  print("Exceptional trip overlays: exact network/trip/stop, sequence-zero ID, civil day, name enrichment, no legacy RPC or suffix remap PASS")
 }
}
'''
with tempfile.TemporaryDirectory(prefix='gtfs-exceptional-') as directory:
 tmp=Path(directory);swift=tmp/'Test.swift';swift.write_text(source+fixture)
 subprocess.run(['swiftc','-swift-version','5','-parse-as-library','-module-cache-path',str(tmp/'module-cache'),str(swift),'-o',str(tmp/'test')],check=True,timeout=120)
 for zone in ('Europe/Paris','America/Los_Angeles'):
  subprocess.run([str(tmp/'test')],check=True,env={**os.environ,'TZ':zone},timeout=30)

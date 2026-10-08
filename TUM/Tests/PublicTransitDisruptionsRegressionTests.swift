import Foundation
enum Config { static let supabaseAnonKey="fixture-public-anon-key" }
enum SupabaseError: Error { case httpError(Int) }
extension JSONDecoder { static var supabase:JSONDecoder { let d=JSONDecoder();d.keyDecodingStrategy = .convertFromSnakeCase;return d } }
final class Capture: URLProtocol {
 static var requests:[URLRequest]=[]
 static var status=200
 static var payload=Data("[{\"trip_id\":\"N12:72022\"}]".utf8)
 override class func canInit(with request:URLRequest)->Bool { request.url?.host == "public-transit-fixture.invalid" }
 override class func canonicalRequest(for request:URLRequest)->URLRequest { request }
 override func startLoading() {
  Self.requests.append(request)
  let response=HTTPURLResponse(url:request.url!,statusCode:Self.status,httpVersion:"HTTP/1.1",headerFields:["Content-Type":"application/json"])!
  client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
  client?.urlProtocol(self,didLoad:Self.payload)
  client?.urlProtocolDidFinishLoading(self)
 }
 override func stopLoading() {}
}
final class Service {
 let baseURL="https://public-transit-fixture.invalid/rest/v1"
 var accessToken="fixture-invalid-private-session"
 var refreshToken="fixture-preserved-refresh"
 var sessionRevision=17
 var authenticatedRequests=0
 func performRequest(_ request:URLRequest) async throws ->(Data,URLResponse) {
  authenticatedRequests+=1;throw SupabaseError.httpError(401)
 }
 func validate(_ response:URLResponse,data:Data?) throws {
  guard let status=(response as? HTTPURLResponse)?.statusCode,(200..<300).contains(status) else { throw SupabaseError.httpError((response as? HTTPURLResponse)?.statusCode ?? 0) }
 }
 // METHOD
}
struct Row:Decodable { let tripId:String }
@main struct Tests {
 static func main() async throws {
  precondition(URLProtocol.registerClass(Capture.self))
  defer { URLProtocol.unregisterClass(Capture.self) }
  let service=Service();var checks=0
  func check(_ value:Bool,_ message:String) { precondition(value,message);checks+=1 }
  let original=(service.accessToken,service.refreshToken,service.sessionRevision)
  for table in ["cancelled_trips","delayed_trips","manual_stop_suppressions","exceptional_terminus","exceptional_departures"] {
   let rows:[Row]=try await service.fetchPublicTransitDisruptions(from:table,query:["network_id":"eq.IDFM","trip_id":"eq.IDFM:trip+&=x"],select:"trip_id",order:"id.asc",limit:1000,offset:1000)
   let request=Capture.requests.last!
   check(rows.count==1 && rows[0].tripId=="N12:72022","Public \(table) is readable despite expired private session")
   check(request.httpMethod=="GET" && request.httpBody==nil,"Only GET is issued")
   check(request.value(forHTTPHeaderField:"Authorization")=="Bearer \(Config.supabaseAnonKey)" && request.value(forHTTPHeaderField:"apikey")==Config.supabaseAnonKey,"Public read never sends private JWT")
   let query=Dictionary(uniqueKeysWithValues:URLComponents(url:request.url!,resolvingAgainstBaseURL:false)!.queryItems!.map{($0.name,$0.value!)})
   check(query["network_id"]=="eq.IDFM" && query["trip_id"]=="eq.IDFM:trip+&=x" && query["offset"]=="1000","Scope, special trip ID and pagination survive request building")
  }
  let count=Capture.requests.count
  for table in ["profiles","favorite_trips","users","cancelled_trips/../profiles"] {
   do { let _:[Row]=try await service.fetchPublicTransitDisruptions(from:table,query:["network_id":"eq.IDFM"],select:"trip_id");preconditionFailure("Private table accepted") }
   catch SupabaseError.httpError(let status) { check(status==400,"Private paths rejected before transport") }
  }
  for query in [[:],["network_id":"in.(IDFM,STAR)"],["network_id":"eq."],["network_id":"eq.IDFM","select":"profiles(*)"]] {
   do { let _:[Row]=try await service.fetchPublicTransitDisruptions(from:"cancelled_trips",query:query,select:"trip_id");preconditionFailure("Unscoped/overriding query accepted") }
   catch SupabaseError.httpError(let status) { check(status==400,"Explicit network scope and protected query parameters enforced") }
  }
  do { let _:[Row]=try await service.fetchPublicTransitDisruptions(from:"cancelled_trips",query:["network_id":"eq.IDFM"],select:"profiles(*)");preconditionFailure("Relation select accepted") }
  catch SupabaseError.httpError(let status) { check(status==400,"Select cannot join another table") }
  check(Capture.requests.count==count,"All rejected calls are stopped before HTTP")
  for status in [401,403,500] {
   Capture.status=status
   do { let _:[Row]=try await service.fetchPublicTransitDisruptions(from:"cancelled_trips",query:["network_id":"eq.IDFM"],select:"trip_id");preconditionFailure("Failed read became successful empty result") }
   catch SupabaseError.httpError(let received) { check(received==status,"HTTP \(status) propagates and cannot restore canceled service") }
  }
  Capture.status=200;Capture.payload=Data("not-json".utf8)
  do { let _:[Row]=try await service.fetchPublicTransitDisruptions(from:"cancelled_trips",query:["network_id":"eq.IDFM"],select:"trip_id");preconditionFailure("Invalid response became successful empty result") }
  catch is DecodingError { check(true,"Invalid response propagates") }
  check(service.accessToken==original.0 && service.refreshToken==original.1 && service.sessionRevision==original.2,"Passenger reads never mutate account session")
  check(service.authenticatedRequests==0,"No auth refresh or authenticated fallback occurs")
  print("PASS \(checks) public transit transport checks")
 }
}

import Foundation
struct Route { let networkId="IDFM" }
struct ActiveVehiclePosition { let tripId:String?; let gtfsServiceDay:String?; var id:String { tripId ?? "none" } }
enum AdminTripLiveGpsStore { static let vehicleIdPrefix="admin-gps-" }
enum GTFSAppSource {
 static func isEnabled(networkId:String)->Bool { true }
 static func serviceDateString(on date:Date)->String {
  let f=DateFormatter();f.dateFormat="yyyy-MM-dd";return f.string(from:date)
 }
}
enum IDFMPublishedGTFSRealtime { static let sourceName="IDFM GTFS-RT" }
enum LineScheduleSourcePolicy { static func isPublishedIDFM(networkId:String)->Bool { true } }
enum SupabaseService { static func tripIdsMatch(_ a:String,_ b:String)->Bool { a == b } }
extension Collection { subscript(safe index:Index)->Element? { indices.contains(index) ? self[index] : nil } }
// MODELS
// HELPERS
struct StopTimeEntry { var stopId: String?; var stopSequence: Int? }
struct ExceptionalFlags { var isSkippedByExceptional = false }
struct DisruptionStops { func isStopSkipped(_ stop: StopTimeEntry) -> Bool { true } }
final class Table {
 var selectedDate=moment("2026-10-08 00:30")
 var now=Date()
 var isToday=true
 var usesPublishedIDFMRealtime=true
 var tripSourceSnapshot:(tripId:String,day:String,value:TripRealtimeSnapshot)?
 var realtimeStatusGeneration=0
 var cancelledTrips:[String:String]=[:]
 var delayedTrips:[String:Int]=[:]
 var manualStopSuppressionLookup:[String:Int]=[:]
 var exceptionalTerminus:String?
 var exceptionalDeparture:String?
 var stopExceptionalFlags:[Int]=[]
 var manuallySkippedSequences: Set<Int> = []
 var realtimeSkippedStopSequences: Set<Int> = []
 var realtimeSkippedStopIds: Set<String> = []
 var disruptionSkippedStops = DisruptionStops()
 func isStopManuallySkipped(_ stop: StopTimeEntry) -> Bool { stop.stopSequence.map(manuallySkippedSequences.contains) == true }
 func exceptionalFlags(at index: Int) -> ExceptionalFlags { ExceptionalFlags() }
 func delayMinutes(for tripId:String)->Int? { delayedTrips[tripId] }
 // TABLE_METHODS
}
struct Stop { var id=1; var code:String?="stop"; var order=1; var gtfsSequence:Int?=0 }
struct Row { var stop=Stop() }
typealias LineScheduleTimelineStop = Row
struct Trip { let id:Int }
struct Schedule { var trips:[Trip] }
struct Bundle { var schedules:[Int:Schedule] }
final class Line {
 let route=Route()
 var selectedDate=moment("2026-10-08 00:30")
 var isToday=true
 var gtfsServiceDateByInt=[1:moment("2026-10-07 00:00"),2:moment("2026-10-08 00:00")]
 var gtfsTripIdByInt=[1:"same",2:"same"]
 var intByGtfsTripId:[String:Int]=[:]
 var intByGtfsServiceIdentity=["2026-10-07|same":1,"2026-10-08|same":2]
 var trips=[Trip(id:1),Trip(id:2)]
 var currentTrip:Trip? { selectedTripId.map(Trip.init) }
 var bundle:Bundle?
 var publishedIDFMForecast:TripRealtimeSnapshot?
 var publishedIDFMForecastContext:(tripId:String,day:String)?
 var manualStatusGeneration=0
 var cancelledTrips:[String:String]=[:]
 var delayedTrips:[String:Int]=[:]
 var manualStopSuppressionLookup:[String:Int]=[:]
 var manualSuppressionTripIds:[String]=[]
 var usesCitywayVehicles=false
 var prefersCitywayDelays=false
 var hashedTripIdByJourneyId:[Int:Int]=[:]
 var journeyByVehicleId:[String:Int]=[:]
 var realtimeTripCanceled=false
 var realtimeSkippedStopSequences:Set<Int>=[]
 var realtimeSkippedStopIds:Set<String>=[]
 var realtimeStopDelaysBySequence:[Int:Int]=[:]
 var realtimeStopDelaysByStopId:[String:Int]=[:]
 func vehicleJourneyId(for vehicle:ActiveVehiclePosition)->Int? { nil }
 // LINE_METHODS
}
func moment(_ raw:String)->Date {
 let f=DateFormatter();f.dateFormat="yyyy-MM-dd HH:mm";return f.date(from:raw)!
}
@main struct Tests {
 static func main() {
  var n=0
  func check(_ b:Bool,_ m:String) { precondition(b,m);n+=1 }
  let now=Date()
  let forecast=TripRealtimeSnapshot(tripDelayMinutes:nil,delayByStopId:[:],delayByStopSequence:[0:0],observedAt:now.addingTimeInterval(-20),sourceName:IDFMPublishedGTFSRealtime.sourceName,expiresAt:now.addingTimeInterval(60))
  check(LineSchedulePublishedForecast.isFresh(forecast,at:now),"An observed zero delay is live evidence")
  check(!LineSchedulePublishedForecast.isFresh(forecast,at:now.addingTimeInterval(60)),"Expiry instantly removes online evidence")
  var altered=forecast;altered.observedAt=now.addingTimeInterval(1)
  check(!LineSchedulePublishedForecast.isFresh(altered,at:now),"Future timestamp rejected")
  altered=forecast;altered.expiresAt=nil
  check(!LineSchedulePublishedForecast.isFresh(altered,at:now),"Unbounded IDFM snapshot rejected")
  altered=forecast;altered.sourceName="manual"
  check(!LineSchedulePublishedForecast.isFresh(altered,at:now),"Manual changes do not turn the realtime footer online")
  for id in ["approx_IDFM:trip", " approx_IDFM:trip ","trip-raw","coord-1-2","admin-gps-1",""] {
   check(TimelineFleetIdentifier.usable(id)==nil,"Synthetic fleet ID hidden: \(id)")
  }
  check(TimelineFleetIdentifier.usable(" 930 ")=="930","Real GPS fleet number preserved")
  func trip(_ day:String,_ offset:Int)->AvailableTrip {
   var t=AvailableTrip(tripId:"same",networkId:"IDFM",routeId:"N12",directionId:0,firstDepartureTime:"23:45:00",lastArrivalTime:"25:00:00",tripHeadsign:"Terminus")
   t.gtfsServiceDate=moment(day+" 00:00");t.gtfsCivilDayOffset=offset;return t
  }
  let table=Table();table.trips=[trip("2026-10-07",-1),trip("2026-10-08",0)];table.now=now
  check(table.preferredOccurrenceIndex(tripId:"same",at:moment("2026-10-08 00:30"))==0,"00:30 selects the running previous-day occurrence")
  check(table.preferredOccurrenceIndex(tripId:"same",at:moment("2026-10-08 23:50"))==1,"23:50 selects today's occurrence of the same raw ID")
  check(table.departureMinutes(for:table.trips[0]) == -15 && table.arrivalMinutes(for:table.trips[0]) == 60,"Departure and arrival retain previous-day offset")
  table.tripSourceSnapshot=("same","2026-10-07",forecast)
  check(table.hasFreshPublishedIDFMForecast,"Selected previous-day course has exact fresh realtime")
  table.cancelledTrips=["same":"cancelled yesterday"];table.delayedTrips=["same":8];table.manualStopSuppressionLookup=["stop":1]
  table.currentTripIndex=1
  check(table.cancelledTrips.isEmpty && table.delayedTrips.isEmpty && table.manualStopSuppressionLookup.isEmpty,"Same raw ID on another day cannot inherit manual state")
  check(!table.hasFreshPublishedIDFMForecast,"Selecting another occurrence clears realtime immediately")
  table.tripSourceSnapshot=("same","2026-10-07",forecast)
  check(!table.hasFreshPublishedIDFMForecast,"Late prior-day prediction cannot make selected current-day course online")
  table.tripSourceSnapshot=("other","2026-10-08",forecast)
  check(!table.hasFreshPublishedIDFMForecast,"Other trip's prediction cannot make selected trip online")
  let prior=ActiveVehiclePosition(tripId:"same",gtfsServiceDay:"2026-10-07")
  let undated=ActiveVehiclePosition(tripId:"same",gtfsServiceDay:nil)
  check(table.vehicleServiceDayMatches(prior,trip:table.trips[0]) && !table.vehicleServiceDayMatches(prior,trip:table.trips[1]),"Vehicle proven service day cannot bind tomorrow's course")
  check(!table.vehicleServiceDayMatches(undated,trip:table.trips[0]),"Undated vehicle cannot choose an ambiguous raw ID")
  table.cancelledTrips=["same":"old day"];table.delayedTrips=["same":7];table.manualStopSuppressionLookup=["stop":1]
  table.trips=[trip("2026-10-08",-1),trip("2026-10-09",0)]
  check(table.currentTripIndex==1 && table.cancelledTrips.isEmpty && table.delayedTrips.isEmpty && table.manualStopSuppressionLookup.isEmpty,"Reloading another service day with unchanged selected index clears dated status")
  let line=Line();line.selectedTripId=1;line.publishedIDFMForecast=forecast;line.publishedIDFMForecastContext=("same","2026-10-07")
  check(line.hasFreshPublishedIDFMForecast,"Map footer accepts fresh selected service-day prediction")
  check(line.vehicleMatchesTrip(prior,tripId:1) && !line.vehicleMatchesTrip(prior,tripId:2),"Map vehicle binding includes exact service day")
  check(!line.vehicleMatchesTrip(undated,tripId:1),"Map rejects ambiguous undated vehicle")
  check(line.timetableTripId(forVehicle:prior)==1,"Selecting a marker picks its actual day-qualified course")
  check(line.gtfsHydrationCacheKey(tripId:1,rawTripId:"same",direction:1) != line.gtfsHydrationCacheKey(tripId:2,rawTripId:"same",direction:1),"Hydration caches cannot cross service days")
  line.cancelledTrips=["same":"yesterday"];line.delayedTrips=["same":8];line.manualStopSuppressionLookup=["stop":1];line.selectedTripId=2
  check(line.cancelledTrips.isEmpty && line.delayedTrips.isEmpty && line.manualStopSuppressionLookup.isEmpty,"Map clears manual changes when service day changes")
  check(!line.hasFreshPublishedIDFMForecast,"Map clears previous occurrence realtime on selection")
  line.publishedIDFMForecast=forecast;line.publishedIDFMForecastContext=("same","2026-10-07")
  check(!line.hasFreshPublishedIDFMForecast,"Map refuses late prior-day callback evidence")
  line.realtimeStopDelaysBySequence=[0:3,1:9];line.realtimeSkippedStopSequences=[0]
  altered=forecast;altered.skippedByStopSequence=[0:true]
  line.publishedIDFMForecast=altered;line.publishedIDFMForecastContext=("same","2026-10-08")
  check(line.gtfsStopDelay(for:Row())==3,"First visit sequence zero receives its own prediction, not sequence one's")
  check(line.isGtfsStopSkipped(Row()),"First visit sequence zero retains provider suppression")
  var second=Row();second.stop.order=2;second.stop.gtfsSequence=1
  check(line.gtfsStopDelay(for:second)==9 && !line.isGtfsStopSkipped(second),"Second visit prediction and suppression stay distinct")
  line.publishedIDFMForecastContext=("same","2026-10-07")
  check(!line.isGtfsStopSkipped(Row()),"Wrong-day suppression is rejected despite stale raw skipped arrays")
  line.publishedIDFMForecastContext=("same","2026-10-08");altered.expiresAt=now.addingTimeInterval(-1);line.publishedIDFMForecast=altered
  check(!line.isGtfsStopSkipped(Row()),"Expired provider suppression cannot cross out a stop")
  altered=forecast;altered.skippedByStopId=["top":true];line.publishedIDFMForecast=altered
  check(!line.isGtfsStopSkipped(Row()),"A stop ID suffix must never suppress another IDFM stop")
  altered.skippedByStopId=["stop":true];altered.skippedByStopSequence=[0:false];line.publishedIDFMForecast=altered
  check(!line.isGtfsStopSkipped(Row()),"Explicit occurrence served overrides broader skipped stop evidence")
  altered.skippedByStopSequence=[:];line.publishedIDFMForecast=altered
  check(line.isGtfsStopSkipped(Row()),"Exact stop ID fallback is accepted when the adapter proves its unique occurrence")
  line.publishedIDFMForecast=nil;line.realtimeTripCanceled=true
  check(!line.isGtfsStopSkipped(Row()),"Absence of realtime does not reuse a former cancellation")
  table.trips=[trip("2026-10-08",0)];table.currentTripIndex=0
  let entry=StopTimeEntry(stopId:"stop",stopSequence:0)
  altered=forecast;altered.skippedByStopSequence=[0:true];table.tripSourceSnapshot=("same","2026-10-08",altered)
  check(table.isStopSkipped(entry,at:0),"Favorite timeline displays a proven explicit skipped visit")
  check(!table.isStopSkipped(StopTimeEntry(stopId:"stop",stopSequence:1),at:1),"Repeated next visit remains served")
  table.tripSourceSnapshot=nil
  check(!table.isStopSkipped(entry,at:0),"A line traffic alert alone cannot suppress IDFM stop visits")
  table.manuallySkippedSequences=[0]
  check(table.isStopSkipped(entry,at:0),"Manual stop suppression remains authoritative even without provider data")
  table.manuallySkippedSequences=[]
  altered=forecast;altered.tripCanceled=true;table.tripSourceSnapshot=("same","2026-10-08",altered)
  check(table.currentTripCancelled && table.cancellationReason=="Suppression signalée par le réseau","Explicit fresh trip cancellation is displayed in favorite timeline")
  table.cancelledTrips=["same":"Décision opérateur"]
  check(table.cancellationReason=="Décision opérateur","Manual reason has priority over provider cancellation")
  table.cancelledTrips=[:];altered.expiresAt=now.addingTimeInterval(-1);table.tripSourceSnapshot=("same","2026-10-08",altered)
  check(!table.currentTripCancelled && !table.isStopSkipped(entry,at:0),"Expired cancellation is not retained")
  altered=forecast;altered.tripCanceled=true;table.tripSourceSnapshot=("same","2026-10-07",altered)
  check(!table.currentTripCancelled,"Prior service-day cancellation cannot cancel current occurrence")
  print("PASS \(n) timeline realtime footer/day checks (\(TimeZone.current.identifier))")
 }
}

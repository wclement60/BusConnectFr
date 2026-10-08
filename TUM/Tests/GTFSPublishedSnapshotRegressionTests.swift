import Foundation
// REAL_MODELS
struct StopTimeEntry {
    let stopId: String?
    let stopSequence: Int?
    let departureTime: String?
    let arrivalTime: String? = nil
    func departureDate(referenceDate:Date) -> Date? { fatalError("Published builder used device civil midnight") }
}
struct TripRealtimeSnapshot {
    let tripDelayMinutes: Int?
    let delayByStopId: [String:Int]
    let delayByStopSequence: [Int:Int]
    var skippedByStopId: [String:Bool] = [:]
    var skippedByStopSequence: [Int:Bool] = [:]
    var tripCanceled = false
    var observedAt: Date? = nil
    func sanitized(with stops:[StopTimeEntry]) -> TripRealtimeSnapshot { fatalError("Published builder used legacy fuzzy sanitizer") }
}
enum SupabaseService {
    static func tripIdsMatch(_ lhs:String,_ rhs:String) -> Bool { fatalError("Published builder used legacy fuzzy identity") }
}
enum GTFSAppSource {
    // GTFS_CLOCK
}
enum Engine {
    static func shortId(_ raw:String?) -> String? { fatalError("Published builder normalized a raw ID") }
    static func interpolateMissingStopDelays(delayBySequence:inout [Int:Int],delayByStopId:inout [String:Int],scheduledStopTimes:[StopTimeEntry]) { fatalError("Published builder invented a stop delay") }
    // SNAPSHOT_BUILDER
}
@main struct Tests {
    static var checks=0
    static func check(_ value:Bool,_ message:String) { precondition(value,message); checks += 1 }
    static func selected(_ day:String) -> Date {
        let f=DateFormatter(); f.locale=Locale(identifier:"en_US_POSIX"); f.dateFormat="yyyy-MM-dd HH:mm"
        return f.date(from:day+" 12:00")!
    }
    static func epoch(_ raw:String) -> Int { Int(ISO8601DateFormatter().date(from:raw)!.timeIntervalSince1970) }
    static func event(_ id:String, _ stops:[StopTimeUpdateMessage], canceled:Bool=false) -> TripUpdateMessage {
        TripUpdateMessage(trip:TripDescriptor(tripID:id,routeID:"R",directionID:0,canceled:canceled),stopTimeUpdates:stops,timestamp:epoch("2026-10-05T12:00:00Z"))
    }
    static func update(_ id:String, sequence:Int?, delay:Int?=nil, predicted:Int?=nil, skipped:Bool=false) -> StopTimeUpdateMessage {
        StopTimeUpdateMessage(stopSequence:sequence,stopID:id,delay:delay,predictedTime:predicted,skipped:skipped)
    }
    static func main() {
        let date=selected("2026-10-05")
        let stops=[StopTimeEntry(stopId:"0",stopSequence:0,departureTime:"14:00:00"), StopTimeEntry(stopId:"OP:StopPoint:0:LOC",stopSequence:5,departureTime:"14:20:00")]
        func build(_ events:[TripUpdateMessage], trip:String="7", schedule:[StopTimeEntry]=stops) -> TripRealtimeSnapshot? {
            Engine.buildRealtimeSnapshot(from:events,routeId:"R",tripId:trip,scheduledStopTimes:schedule,referenceDate:date,strictIdentifiers:true,serviceTimeZone:"Europe/Paris")
        }
        let separateTrips=[event("7",[update("0",sequence:0,delay:120)]),event("OP:Trip:7:LOC",[update("0",sequence:0,delay:600)],canceled:true)]
        let plain=build(separateTrips)
        check(plain?.tripCanceled == false && plain?.delayByStopSequence[0] == 2,"Raw trip 7 never absorbs prefixed trip cancellation or delay")
        let prefixed=build(separateTrips,trip:"OP:Trip:7:LOC")
        check(prefixed?.tripCanceled == true && prefixed?.delayByStopSequence[0] == 10,"Prefixed trip retains its own cancellation")
        check(build([separateTrips[1]]) == nil,"Missing raw trip cannot match a SIRI alias")
        let separateStops=build([event("7",[update("0",sequence:nil,delay:120),update("OP:StopPoint:0:LOC",sequence:nil,delay:420)])])
        check(separateStops?.delayByStopSequence == [0:2,5:7],"Distinct plain and prefixed stops resolve independently without a source sequence")
        let skip=build([event("7",[update("OP:StopPoint:0:LOC",sequence:nil,skipped:true)])])
        check(skip?.skippedByStopSequence[5] == true && skip?.skippedByStopSequence[0] != true,"Prefixed stop skip cannot suppress plain stop sequence0")
        check(build([event("7",[update("OP:StopPoint:0:LOC",sequence:0,delay:600)])],schedule:[stops[0]]) == nil,"Unknown raw stop cannot attach through alias and coincident sequence")
        check(FavoriteTripRealtimeIdentity.raw(" 7 ") == " 7 ","Raw identity helper preserves meaningful spaces")
        let spacedStops=[StopTimeEntry(stopId:" 0 ",stopSequence:0,departureTime:"14:00:00")]
        let spaced=build([event(" 7 ",[update(" 0 ",sequence:0,delay:180)]),event("7",[update("0",sequence:0,delay:600)])],trip:" 7 ",schedule:spacedStops)
        check(spaced?.delayByStopId[" 0 "] == 3 && spaced?.delayByStopId["0"] == nil,"Spaced trip and stop IDs remain exact end to end")
        check(build([event(" 7 ",[update(" 0 ",sequence:0,delay:180)])]) == nil,"Trimming cannot attach a different trip")
        let loop=[StopTimeEntry(stopId:"0",stopSequence:0,departureTime:"14:00:00"),StopTimeEntry(stopId:"0",stopSequence:7,departureTime:"14:20:00")]
        check(build([event("7",[update("0",sequence:nil,delay:180)])],schedule:loop) == nil,"Ambiguous repeated stop requires occurrence")
        let loopSkip=build([event("7",[update("0",sequence:0,skipped:true)])],schedule:loop)
        check(loopSkip?.skippedByStopSequence[0] == true && loopSkip?.skippedByStopSequence[7] != true,"Repeated stop sequence0 does not become sequence7")
        let clocks:[(String,String,String,String,Int)] = [
            ("2026-03-29","Europe/Paris","01:00:00","2026-03-28T23:07:00Z",7),
            ("2026-10-25","Europe/Paris","01:00:00","2026-10-25T00:13:00Z",13),
            ("2026-10-05","Asia/Tokyo","25:00:00","2026-10-05T16:09:00Z",9)
        ]
        for (day,zone,clock,predicted,minutes) in clocks {
            let schedule=[StopTimeEntry(stopId:"0",stopSequence:0,departureTime:clock)]
            let snapshot=Engine.buildRealtimeSnapshot(from:[event("7",[update("0",sequence:0,predicted:epoch(predicted))])],routeId:"R",tripId:"7",scheduledStopTimes:schedule,referenceDate:selected(day),strictIdentifiers:true,serviceTimeZone:zone)
            check(snapshot?.delayByStopSequence[0] == minutes && snapshot?.tripDelayMinutes == minutes,"Time-only RT uses GTFS origin on \(day) in \(zone), independent of phone timezone")
        }
        print("PASS \(checks) published snapshot checks (\(TimeZone.current.identifier))")
    }
}

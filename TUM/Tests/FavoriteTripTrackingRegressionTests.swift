import Foundation

private enum SupabaseService {
    static func normalizedTripId(_ raw: String?) -> String? { raw }
}

// PRODUCTION

private enum SourceParser {
    static func shortId(_ raw: String?) -> String? { SupabaseService.normalizedTripId(raw) }
    // JSON_METHODS
}

@main struct FavoriteTripTrackingRegressionTests {
    static func stamp(_ raw: String) -> Date { ISO8601DateFormatter().date(from: raw)! }
    static func expect(_ value: Bool, _ message: String) { precondition(value, message) }
    static func varint(_ value: Int) -> [UInt8] {
        var value = UInt64(value), output: [UInt8] = []
        repeat {
            var byte = UInt8(value & 0x7f)
            value >>= 7
            if value != 0 { byte |= 0x80 }
            output.append(byte)
        } while value != 0
        return output
    }
    static func message(_ tag: Int, _ bytes: [UInt8]) -> [UInt8] { varint(tag << 3 | 2) + varint(bytes.count) + bytes }
    static func integer(_ tag: Int, _ value: Int) -> [UInt8] { varint(tag << 3) + varint(value) }

    static func main() {
        let day = stamp("2026-09-25T10:00:00Z")
        expect(FavoriteTripTrackingPolicy.scheduledDate("25:10:00", serviceDate: day) == stamp("2026-09-25T23:10:00Z"), "GTFS >24h belongs to next civil day")
        expect(FavoriteTripTrackingPolicy.scheduledDate("08:00", serviceDate: day) == stamp("2026-09-25T06:00:00Z"), "Schedule uses network time zone")
        expect(FavoriteTripTrackingPolicy.clockMinutes("08:72") == nil, "Invalid clock rejected")
        expect(!FavoriteTripTrackingPolicy.isNearTrip(departure: nil, arrival: nil, serviceDate: day, now: day), "Missing clock does not start unbounded polling")
        expect(!FavoriteTripTrackingPolicy.isNearTrip(departure: "15:00", arrival: "16:00", serviceDate: day, now: stamp("2026-09-25T11:59:59Z")), "No polling more than an hour before")
        expect(FavoriteTripTrackingPolicy.isNearTrip(departure: "15:00", arrival: "16:00", serviceDate: day, now: stamp("2026-09-25T12:00:00Z")), "Polling starts an hour before")
        expect(!FavoriteTripTrackingPolicy.isNearTrip(departure: "15:00", arrival: "16:00", serviceDate: day, now: stamp("2026-09-25T14:30:01Z")), "Polling stops after arrival grace")
        expect(FavoriteTripTrackingPolicy.isNearTrip(departure: "23:50", arrival: "00:30", serviceDate: day, now: stamp("2026-09-25T22:20:00Z")), "Overnight trips remain in window")
        expect(!FavoriteTripTrackingPolicy.isFresh(nil, now: day), "Missing timestamps never imply live")
        expect(!FavoriteTripTrackingPolicy.isFresh(day.addingTimeInterval(-120), now: day), "Stale data not presented live")
        expect(!FavoriteTripTrackingPolicy.isFresh(day.addingTimeInterval(30), now: day), "Future timestamps not presented live")
        expect(FavoriteTripTrackingPolicy.isFresh(day.addingTimeInterval(-119), now: day), "Recent measurements accepted")
        expect(!FavoriteTripTrackingPolicy.isFresh(day.addingTimeInterval(-26), now: day, maxAge: 25), "Admin GPS uses shorter freshness")
        let p = FavoriteTripTrackingPolicy.progress(sequences: [3, 9, 24, 100], currentSequence: 9, departureSequence: 100, status: "IN_TRANSIT_TO")
        expect(p?.remaining == 3 && p?.passed == false, "Remaining stops use actual count, not raw sequence subtraction")
        expect(FavoriteTripTrackingPolicy.progress(sequences: [1, 3, 7], currentSequence: 7, departureSequence: 7, status: "IN_TRANSIT_TO")?.remaining == 1, "Upcoming boarding stop counts as the next stop")
        expect(FavoriteTripTrackingPolicy.progress(sequences: [1, 3, 7], currentSequence: 7, departureSequence: 7, status: "STOPPED_AT")?.remaining == 0, "Vehicle stopped at boarding has no remaining stops")
        expect(FavoriteTripTrackingPolicy.progress(sequences: [1, 3, 7], currentSequence: 2, departureSequence: 7, status: "IN_TRANSIT_TO") == nil, "Unknown sequence never produces invented stops")
        expect(FavoriteTripTrackingPolicy.progress(sequences: [1, 3, 7], currentSequence: 3, departureSequence: 7, status: "UNKNOWN") == nil, "Unknown progress semantics remain unknown")
        expect(FavoriteTripTrackingPolicy.progress(sequences: [1, 3, 7], currentSequence: 7, departureSequence: 3, status: "STOPPED_AT")?.passed == true, "Passed departure detected from source")

        // The calendar picker owns the civil service date, even when the phone is abroad.
        let previousZone = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "America/Los_Angeles")!
        let autumn = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 25))!
        expect(FavoriteTripTrackingPolicy.scheduledDate("00:00:30", serviceDate: autumn, gtfsTimeZone: "Europe/Paris") == stamp("2026-10-24T23:00:30Z"), "Published DST origin uses noon minus 12 elapsed hours and preserves seconds")
        expect(FavoriteTripTrackingPolicy.scheduledDate("25:10:00", serviceDate: autumn, gtfsTimeZone: "Europe/Paris") == stamp("2026-10-26T00:10:00Z"), "Published >24h keeps the same DST operating-day origin")
        let spring = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 29))!
        expect(FavoriteTripTrackingPolicy.scheduledDate("00:00:00", serviceDate: spring, gtfsTimeZone: "Europe/Paris") == stamp("2026-03-28T22:00:00Z"), "Spring GTFS origin differs from civil midnight")
        expect(FavoriteTripTrackingPolicy.scheduledDate("08:00:00", serviceDate: autumn, gtfsTimeZone: "Asia/Tokyo") == stamp("2026-10-24T23:00:00Z"), "Feed time zone and selected civil date survive a phone in another time zone")
        expect(FavoriteTripTrackingPolicy.scheduledDate("08:00", serviceDate: autumn, gtfsTimeZone: "Unknown/Zone") == nil, "Invalid published zone never falls back to Paris")
        expect(FavoriteTripTrackingPolicy.arrivalDate(departure: "23:50", arrival: "00:30", serviceDate: autumn, gtfsTimeZone: "Europe/Paris") == nil, "Malformed published interval cannot invent a next-day arrival")
        expect(!FavoriteTripTrackingPolicy.isNearTrip(departure: "00:00", arrival: "00:30", serviceDate: autumn, now: stamp("2026-10-24T21:30:00Z"), gtfsTimeZone: "Europe/Paris"), "Polling window uses the same DST origin as display and sorting")
        expect(FavoriteTripTrackingPolicy.isNearTrip(departure: "00:00", arrival: "00:30", serviceDate: autumn, now: stamp("2026-10-24T23:00:00Z"), gtfsTimeZone: "Europe/Paris"), "Published trip is active at its feed instant")
        NSTimeZone.default = previousZone

        let old = "2026-09-25T07:00:00Z", recent = "2026-09-25T10:00:00Z"
        let xml = """
        <Siri><EstimatedJourneyVersionFrame><RecordedAtTime>\(old)</RecordedAtTime>
        <EstimatedVehicleJourney><LineRef>L</LineRef><DatedVehicleJourneyRef>oldTrip</DatedVehicleJourneyRef><EstimatedCalls><EstimatedCall><StopPointRef>A</StopPointRef><DepartureStatus>onTime</DepartureStatus></EstimatedCall></EstimatedCalls></EstimatedVehicleJourney>
        <EstimatedVehicleJourney><RecordedAtTime>\(recent)</RecordedAtTime><LineRef>L</LineRef><DatedVehicleJourneyRef>recentTrip</DatedVehicleJourneyRef><EstimatedCalls><EstimatedCall><StopPointRef>B</StopPointRef><DepartureStatus>onTime</DepartureStatus></EstimatedCall></EstimatedCalls></EstimatedVehicleJourney>
        </EstimatedJourneyVersionFrame><EstimatedJourneyVersionFrame><EstimatedVehicleJourney><LineRef>L</LineRef><DatedVehicleJourneyRef>unknownTrip</DatedVehicleJourneyRef></EstimatedVehicleJourney></EstimatedJourneyVersionFrame></Siri>
        """
        let et = SIRIEstimatedTimetableParser.parse(xml: xml)
        expect(et.count == 3, "ET journeys parsed")
        expect(et[0].timestamp == Int(stamp(old).timeIntervalSince1970), "ET uses the journey frame measurement")
        expect(et[1].timestamp == Int(stamp(recent).timeIntervalSince1970), "ET journey timestamp overrides its frame")
        expect(et[2].timestamp == nil, "ET does not leak timestamp across frames")
        let sm = SIRIStopMonitoringParser.parse(xml: "<Siri><MonitoredStopVisit><RecordedAtTime>\(old)</RecordedAtTime><DatedVehicleJourneyRef>T</DatedVehicleJourneyRef><StopPointRef>A</StopPointRef><DepartureStatus>onTime</DepartureStatus></MonitoredStopVisit></Siri>")
        expect(sm.first?.timestamp == Int(stamp(old).timeIntervalSince1970), "SIRI SM preserves visit recorded time")
        let feedTimestamp = 1_790_328_400, tripTimestamp = 1_790_328_000
        let descriptor = message(1, Array("T".utf8))
        let tripWithoutStamp = message(1, descriptor)
        let tripWithStamp = message(1, descriptor) + integer(4, tripTimestamp)
        let header = message(1, integer(3, feedTimestamp))
        let feed = Data(header + message(2, message(3, tripWithoutStamp)) + message(2, message(3, tripWithStamp)))
        let parsed = GTFSRTProtobufParser.parseTripUpdates(data: feed)
        expect(parsed.count == 2, "GTFS-RT protobuf trips parsed")
        expect(parsed[0].timestamp == feedTimestamp, "GTFS-RT uses published header as fallback")
        expect(parsed[1].timestamp == tripTimestamp, "GTFS-RT never refreshes older trip timestamp from header")
        expect(!FavoriteTripRealtimeIdentity.matches("a:7", "b:7"), "Arbitrary namespaces remain distinct")
        expect(!FavoriteTripRealtimeIdentity.matches("a:7", "7"), "Arbitrary suffix is never an alias")
        expect(FavoriteTripRealtimeIdentity.matches("O:Trip:7:LOC", "7"), "Documented SIRI local reference may match canonical id")
        expect(!FavoriteTripRealtimeIdentity.matches("O:Trip:7:LOC", "P:Trip:7:LOC"), "Different operators are never interchangeable")
        expect(!FavoriteTripRealtimeIdentity.matches("clock:08:00:LOC", "00"), "Clock identifiers stay intact")
        expect(FavoriteTripRealtimeIdentity.uniqueKey(for: "7", among: ["O:Trip:7:LOC", "P:Trip:7:LOC"]) == nil, "Ambiguous aliases cannot bind a timetable or snapshot")
        expect(FavoriteTripRealtimeIdentity.uniqueKey(for: "a:7", among: ["a:7", "b:7"]) == "a:7", "Exact raw identifier wins")
        expect(FavoriteTripRealtimeIdentity.uniqueKey(for: "7", among: ["a:7", "b:7"]) == nil, "Distinct raw ids never collapse into a shared suffix")
        let collisionXML = "<Siri><EstimatedVehicleJourney><DatedVehicleJourneyRef>a:7</DatedVehicleJourneyRef><EstimatedCall><StopPointRef>a:1</StopPointRef><DepartureStatus>onTime</DepartureStatus></EstimatedCall></EstimatedVehicleJourney><EstimatedVehicleJourney><DatedVehicleJourneyRef>b:7</DatedVehicleJourneyRef></EstimatedVehicleJourney></Siri>"
        let exactET = SIRIEstimatedTimetableParser.parse(xml: collisionXML, preserveIdentifiers: true)
        expect(exactET.compactMap { $0.trip?.tripID } == ["a:7", "b:7"], "Strict SIRI ET preserves both raw identities")
        expect(exactET.first?.stopTimeUpdates.first?.stopID == "a:1", "Strict SIRI preserves stop namespace")
        let exactSM = SIRIStopMonitoringParser.parse(xml: "<Siri><MonitoredStopVisit><DatedVehicleJourneyRef>a:7</DatedVehicleJourneyRef><StopPointRef>a:1</StopPointRef></MonitoredStopVisit></Siri>", preserveIdentifiers: true)
        expect(exactSM.first?.trip?.tripID == "a:7", "Strict SIRI SM preserves raw journey identity")
        let jsonFeed: [String: Any] = ["header": ["timestamp": feedTimestamp], "entity": [
            ["tripUpdate": ["trip": ["tripId": "a:7", "routeId": "a:route"], "stopTimeUpdate": [["stopId": "a:1", "departure": [:]]]]],
            ["tripUpdate": ["trip": ["tripId": "b:7", "routeId": "b:route"], "stopTimeUpdate": [["stopId": "b:1", "departure": ["delay": 0]]]]]
        ]]
        let exactJSON = SourceParser.parseTripUpdatesFromJSONPayload(jsonFeed, preserveIdentifiers: true)
        expect(exactJSON.compactMap { $0.trip?.tripID } == ["a:7", "b:7"], "Strict JSON GTFS preserves collisions")
        expect(exactJSON.first?.stopTimeUpdates.first?.stopID == "a:1", "Strict JSON preserves stop identity")
        expect(exactJSON.first?.stopTimeUpdates.first?.delay == nil, "Strict JSON does not invent delay zero without source data")
        expect(exactJSON.last?.stopTimeUpdates.first?.delay == 0, "Explicit zero remains a real measurement")
        print("Favorite-trip tracking: 50 regression assertions passed")
    }
}

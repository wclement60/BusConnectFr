import Foundation

// EXTRACTED_TIME_DISPLAY

@main struct FavoriteTripTimeDisplayRegressionTests {
    static func main() {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            checks += 1
            precondition(condition(), message)
        }
        func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
        let planned = date("2026-09-25T16:10:00+02:00")

        for seconds in [0.0, 29.0, 30.0, 59.0, 59.999] {
            let expected = date("2026-09-25T16:15:00+02:00").addingTimeInterval(seconds)
            check(FavoriteTripDisplay.clock(expected) == "16:15", "Seconds do not round the operator's displayed arrival time")
            check(FavoriteTripDisplay.displayedDelayMinutes(expected: expected, scheduled: planned) == 5,
                  "The screenshot's 16:15 versus 16:10 always displays +5, including at 16:15:30")
        }
        let nextMinute = date("2026-09-25T16:16:00+02:00")
        check(FavoriteTripDisplay.clock(nextMinute) == "16:16" &&
              FavoriteTripDisplay.displayedDelayMinutes(expected: nextMinute, scheduled: planned) == 6,
              "The displayed delay changes to +6 when the displayed hour changes to 16:16")
        let early = date("2026-09-25T16:09:59+02:00")
        check(FavoriteTripDisplay.clock(early) == "16:09" &&
              FavoriteTripDisplay.displayedDelayMinutes(expected: early, scheduled: planned) == -1,
              "A 16:09 displayed ETA is one displayed minute ahead of 16:10")
        check(FavoriteTripDisplay.displayedDelayMinutes(expected: planned.addingTimeInterval(59), scheduled: planned) == 0,
              "Seconds within the same displayed minute do not invent a +1 minute badge")
        check(FavoriteTripDisplay.displayedDelayMinutes(expected: planned, scheduled: planned.addingTimeInterval(59)) == 0,
              "Seconds within the same displayed minute do not invent a -1 minute badge")
        check(FavoriteTripDisplay.displayedDelayMinutes(expected: nextMinute.addingTimeInterval(-59), scheduled: planned.addingTimeInterval(59)) == 5,
              "Both the planned and expected visible minute boundaries are compared")

        let beforeMidnight = date("2026-09-25T23:59:59+02:00")
        let afterMidnight = date("2026-09-26T00:00:01+02:00")
        check(FavoriteTripDisplay.clock(beforeMidnight) == "23:59" && FavoriteTripDisplay.clock(afterMidnight) == "00:00",
              "The real dates render the expected local hours on both sides of midnight")
        check(FavoriteTripDisplay.displayedDelayMinutes(expected: afterMidnight, scheduled: beforeMidnight) == 1,
              "The minute badge retains the next day's offset instead of producing -1439")
        check(FavoriteTripDisplay.displayedDelayMinutes(expected: beforeMidnight, scheduled: afterMidnight) == -1,
              "An early arrival just before midnight retains its signed day offset")

        let serviceDate = date("2026-09-25T12:00:00+02:00")
        let extendedPlanned = FavoriteTripTrackingPolicy.scheduledDate("24:10:00", serviceDate: serviceDate)!
        let extendedExpected = date("2026-09-26T00:15:30+02:00")
        check(FavoriteTripDisplay.clock("24:10:00") == "00:10" && FavoriteTripDisplay.clock(extendedExpected) == "00:15" &&
              FavoriteTripDisplay.displayedDelayMinutes(expected: extendedExpected, scheduled: extendedPlanned) == 5,
              "A GTFS time above 24 hours keeps the correct service day and visible +5 delay")
        let overnightArrival = FavoriteTripTrackingPolicy.arrivalDate(departure: "23:59:00", arrival: "00:10:00", serviceDate: serviceDate)!
        check(FavoriteTripDisplay.displayedDelayMinutes(expected: extendedExpected, scheduled: overnightArrival) == 5,
              "A wrapped arrival clock uses the corrected arrival date rather than the departure day")

        let dstPlanned = date("2026-10-25T02:59:59+02:00")
        let dstExpected = date("2026-10-25T02:00:01+01:00")
        check(FavoriteTripDisplay.displayedDelayMinutes(expected: dstExpected, scheduled: dstPlanned) == 1,
              "The repeated daylight-saving hour does not convert a one-minute elapsed delay into an hour early")
        check(FavoriteTripDisplay.displayedDelayMinutes(expected: date("2026-03-29T03:00:01+02:00"), scheduled: date("2026-03-29T01:59:59+01:00")) == 1,
              "The missing daylight-saving hour does not invent an extra hour of delay")

        check(FavoriteTripDisplay.clock("16:10:30", delay: 5) == "16:15", "Manual integer delays preserve their existing visible time")
        check(FavoriteTripDisplay.clock("16:10:30", delay: -1) == "16:09", "Manual advances preserve their existing signed visible time")
        check(FavoriteTripDisplay.clock("23:59:00", delay: 2) == "00:01", "Manual delay formatting still wraps at midnight")
        check(FavoriteTripDisplay.clock(nil) == "—", "Unavailable timetable values are not fabricated")
        print("FavoriteTripTimeDisplayRegressionTests: \(checks) checks passed")
    }
}

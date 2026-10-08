import Foundation

struct BusRoute {}
struct StopTimeEntry {}

// EXTRACTED_PREDICTION_MODELS

@main struct FavoriteTripPredictionRegressionTests {
    static func main() {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            checks += 1
            precondition(condition(), message)
        }
        let now = ISO8601DateFormatter().date(from: "2026-09-25T13:25:00Z")!
        let expectedDeparture = now.addingTimeInterval(5 * 60)
        let expectedArrival = now.addingTimeInterval(8 * 60)
        let fresh = FavoriteTripPrediction(expectedDate: expectedDeparture, updatedAt: now.addingTimeInterval(-15))
        check(fresh.value(at: now) == expectedDeparture, "A fresh measured ETA keeps the exact provider date")
        check(FavoriteTripPrediction(expectedDate: expectedDeparture, updatedAt: now).value(at: now) == expectedDeparture,
              "A prediction measured now is valid")
        check(FavoriteTripPrediction(expectedDate: expectedDeparture, updatedAt: now.addingTimeInterval(-119)).value(at: now) == expectedDeparture,
              "An ETA younger than 120 seconds is fresh")
        check(FavoriteTripPrediction(expectedDate: expectedDeparture, updatedAt: now.addingTimeInterval(-120)).value(at: now) == nil,
              "An ETA expires at exactly 120 seconds")
        check(FavoriteTripPrediction(expectedDate: expectedDeparture, updatedAt: now.addingTimeInterval(-121)).value(at: now) == nil,
              "Expired predictions fall back to planned times")
        check(FavoriteTripPrediction(expectedDate: expectedDeparture, updatedAt: now.addingTimeInterval(30)).value(at: now) == nil,
              "An implausibly future measurement is not presented as live")
        check(fresh.value(at: now.addingTimeInterval(106)) == nil,
              "The same stored prediction expires as the display clock advances")

        var detail = FavoriteTripDetail(departureTime: "15:30:00", arrivalTime: "15:33:00",
                                        departureStopSequence: 3, arrivalStopSequence: 6, route: nil)
        detail.tracking = FavoriteTripTrackingInfo(source: "Admin GPS", observedAt: now, maxAge: 25)
        check(detail.departurePrediction == nil && detail.arrivalPrediction == nil,
              "A live GPS position alone does not fabricate either stop ETA")
        check(FavoriteTripTrackingPolicy.isFresh(detail.tracking?.observedAt, now: now, maxAge: 25),
              "The GPS-only fixture is genuinely live while its hours remain theoretical")

        detail.departurePrediction = FavoriteTripPrediction(expectedDate: expectedDeparture, updatedAt: now.addingTimeInterval(-121))
        detail.arrivalPrediction = FavoriteTripPrediction(expectedDate: expectedArrival, updatedAt: now.addingTimeInterval(-10))
        check(detail.departurePrediction?.value(at: now) == nil,
              "A newer GPS position does not refresh an older departure prediction")
        check(detail.arrivalPrediction?.value(at: now) == expectedArrival,
              "Arrival predictions have their own independent freshness")
        detail.departurePrediction = fresh
        detail.tracking = FavoriteTripTrackingInfo(source: "Position", observedAt: now.addingTimeInterval(-130))
        check(detail.departurePrediction?.value(at: now) == expectedDeparture,
              "A fresh timetable prediction remains valid independently of an older GPS position")

        let wallClock = Date()
        detail.tracking = FavoriteTripTrackingInfo(source: "Admin GPS", observedAt: wallClock, maxAge: 25)
        detail.departureDelayMinutes = 5
        detail.arrivalDelayMinutes = -2
        detail.departurePrediction = FavoriteTripPrediction(expectedDate: expectedDeparture, updatedAt: wallClock.addingTimeInterval(-180))
        detail.arrivalPrediction = nil
        check(detail.displayDepartureDelay == nil && detail.displayArrivalDelay == nil,
              "Fresh GPS alone cannot keep old delay coloring alive")
        detail.departurePrediction = FavoriteTripPrediction(expectedDate: expectedDeparture, updatedAt: wallClock)
        check(detail.displayDepartureDelay == 5 && detail.displayArrivalDelay == nil,
              "Departure realtime never fabricates a corresponding arrival prediction")
        detail.arrivalPrediction = FavoriteTripPrediction(expectedDate: expectedArrival, updatedAt: wallClock)
        check(detail.displayArrivalDelay == -2, "An explicit fresh early arrival keeps its own signed delta")
        detail.forecastUpdatedAt = wallClock

        let cleared = detail.withoutRealtime()
        check(cleared.departurePrediction == nil && cleared.arrivalPrediction == nil,
              "Clearing realtime also clears both stop predictions")
        check(cleared.departureTime == "15:30:00" && cleared.arrivalTime == "15:33:00",
              "Clearing realtime preserves the original scheduled hours")
        check(cleared.tracking == nil, "Clearing realtime removes stale vehicle tracking")
        check(cleared.forecastUpdatedAt == nil, "Clearing realtime removes the forecast freshness marker too")
        print("FavoriteTripPredictionRegressionTests: \(checks) checks passed")
    }
}

import Foundation

// EXTRACTED_STOP_MODELS
// EXTRACTED_STOP_SELECTION

@main
struct FavoriteTripStopSelectionRegressionTests {
    static func main() {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            checks += 1
            precondition(condition(), message)
        }
        func stop(_ id: String?, _ sequence: Int?, departure: String? = "08:00:00", arrival: String? = nil) -> StopTimeEntry {
            StopTimeEntry(stopId: id, arrivalTime: arrival, departureTime: departure, stopSequence: sequence, stops: nil)
        }
        func ids(_ stops: [StopTimeEntry]) -> [String] { stops.map(\.id) }

        let first = stop("gare", 10)
        let middle = stop("mairie", 20, departure: "08:10:00")
        let terminus = stop("hopital", 30, departure: nil, arrival: "08:20:00")
        let reversed = [terminus, middle, first]
        check(ids(FavoriteTripStopSelection.orderedStops(reversed)) == [first.id, middle.id, terminus.id], "Rows follow service sequence, even when input is reversed")
        check(ids(FavoriteTripStopSelection.departureStops(in: reversed)) == [first.id, middle.id], "Terminus is not a valid departure")
        let arrivals = FavoriteTripStopSelection.arrivalStops(in: reversed, after: first)
        check(ids(arrivals) == [middle.id, terminus.id], "The actual terminus remains a selectable arrival")
        check(arrivals.last?.arrivalTime == "08:20:00" && arrivals.last?.departureTime == nil, "An arrival-only terminus keeps its source times")
        check(arrivals.last?.displayTime == "08:20", "Arrival-only terminus displays its arrival time")
        check(ids(FavoriteTripStopSelection.arrivalStops(in: reversed, after: middle)) == [terminus.id], "Arrival follows the selected occurrence")
        check(FavoriteTripStopSelection.arrivalStops(in: reversed, after: terminus).isEmpty, "Nothing is invented after the actual terminus")

        let loopFirst = stop("gare", 0, departure: "08:00:00")
        let loopLast = stop("gare", 8, departure: nil, arrival: "08:30:00")
        let loopMiddle = stop("place", 4, departure: "08:15:00")
        let loop = [loopLast, loopFirst, loopMiddle]
        check(ids(FavoriteTripStopSelection.orderedStops(loop)) == [loopFirst.id, loopMiddle.id, loopLast.id], "Repeated stop IDs are separate occurrences; sequence zero is valid")
        check(ids(FavoriteTripStopSelection.departureStops(in: loop)) == [loopFirst.id, loopMiddle.id], "Only the last occurrence of the loop is excluded at departure")
        check(ids(FavoriteTripStopSelection.arrivalStops(in: loop, after: loopFirst)) == [loopMiddle.id, loopLast.id], "A return to the same stop may be the arrival")
        check(ids(FavoriteTripStopSelection.arrivalStops(in: loop, after: loopMiddle)) == [loopLast.id], "The return occurrence survives arrival filtering")
        check(FavoriteTripStopSelection.arrivalStops(in: loop, after: stop("gare", 2)).isEmpty, "A stop ID match alone cannot fabricate a departure occurrence")
        check(FavoriteTripStopSelection.arrivalStops(in: loop, after: stop("unknown", 0)).isEmpty, "An unknown departure cannot unlock arrivals")
        check(FavoriteTripStopSelection.arrivalStops(in: loop, after: nil).isEmpty, "No arrivals are offered before a departure is chosen")

        let invalid = [stop(nil, 1), stop("", 2), stop(" \n\t", 3), stop("missing-sequence", nil)]
        let mixed = invalid + reversed
        check(ids(FavoriteTripStopSelection.orderedStops(mixed)) == [first.id, middle.id, terminus.id], "Missing or blank stop IDs and missing sequences are excluded")
        check(ids(FavoriteTripStopSelection.departureStops(in: mixed)) == [first.id, middle.id], "Invalid records cannot become departure choices")
        check(ids(FavoriteTripStopSelection.arrivalStops(in: mixed, after: first)) == [middle.id, terminus.id], "Invalid records cannot become arrival choices")
        check(FavoriteTripStopSelection.orderedStops(invalid).isEmpty, "An invalid-only service has no fabricated stops")
        check(FavoriteTripStopSelection.departureStops(in: []).isEmpty, "Empty input has no departure")
        check(FavoriteTripStopSelection.arrivalStops(in: [], after: first).isEmpty, "Empty input has no arrival")
        check(ids(FavoriteTripStopSelection.orderedStops([terminus])) == [terminus.id], "A single actual terminus is retained for display")
        check(FavoriteTripStopSelection.departureStops(in: [terminus]).isEmpty, "A single stop cannot form a valid trip segment")

        let sameSequence = [stop("platform-a", 5), stop("platform-b", 5)]
        check(FavoriteTripStopSelection.departureStops(in: sameSequence).isEmpty, "A second row with the same sequence is not a later stop")
        check(FavoriteTripStopSelection.arrivalStops(in: sameSequence, after: sameSequence[0]).isEmpty, "An equal sequence cannot be the arrival")
        print("FavoriteTripStopSelectionRegressionTests: \(checks) checks passed")
    }
}

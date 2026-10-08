import Foundation
import SwiftUI

// Standalone harness: swiftc Features/Itinerary/ItineraryModels.swift this-file.
extension Color {
    init?(hex: String) { self = .blue }
    func darken(by amount: Double) -> Color { self }
    var readableTextColor: Color { .white }
}

@main
enum GTFSItineraryModelsTests {
    static func main() throws {
        func require(_ condition: @autoclosure () -> Bool, _ message: String) {
            precondition(condition(), message)
        }
        require(ItineraryFormatting.formatTime("25:10:00") == "01:10", "Overnight GTFS clock must display its civil hour")
        require(ItineraryFormatting.formatTime("9:05:00") == "09:05", "One-digit GTFS hour must remain readable")
        require(ItineraryFormatting.minutesBetween(departure: "23:55:00", arrival: "25:05:00") == 70, "Duration must keep hours above 24")
        func result(trip: String, day: String, clock: String, instant: Date) -> ItineraryResult {
            let leg = ItinerarySegment(routeId: "R", tripId: trip, routeName: "1", routeColor: nil, routeTextColor: nil,
                departureTime: clock, arrivalTime: clock, duration: 1, headsign: nil, networkId: "STAR", sourceVersion: "version",
                serviceDate: day, fromStopId: "S", toStopId: "E", fromSequence: 0, toSequence: 3)
            return ItineraryResult(kind: .direct, departureTime: clock, arrivalTime: clock, duration: 1,
                routeId: "R", routeName: "1", routeColor: nil, routeTextColor: nil, headsign: nil, segments: [leg],
                transferStop: nil, transferStops: [], waitTime: nil, waitTimes: [], intermediateStops: [],
                departureDate: instant, arrivalDate: instant)
        }
        let night = result(trip: "raw:/same", day: "2026-10-04", clock: "25:00:00", instant: Date(timeIntervalSince1970: 1000))
        let today = result(trip: "raw:/same", day: "2026-10-05", clock: "02:00:00", instant: Date(timeIntervalSince1970: 4600))
        let collision = result(trip: "another", day: "2026-10-04", clock: "25:00:00", instant: Date(timeIntervalSince1970: 1000))
        require(Set([night.id, today.id, collision.id]).count == 3, "Date and raw trip IDs must distinguish otherwise identical labels")
        let sorted = ItineraryFormatting.recommendedResults(direct: [today, night], transfer: [], transfer2: [])
        require(sorted.first?.id == night.id, "Previous service day 25:00 precedes current day 02:00")
        let check = { (cancelled: Set<String>, rows: [ItineraryManualRules.StopSuppression]) in
            ItineraryManualRules.rejectsLeg(tripId: "T", fromStopId: "S", fromSequence: 0,
                toStopId: "E", toSequence: 3, cancelledTripIds: cancelled, suppressions: rows)
        }
        require(check(["T"], []), "Exact cancellation removes the itinerary leg")
        require(!check(["T:other"], []), "Raw trip IDs must not fuzzy-match")
        require(check([], [.init(tripId: "T", stopId: "S", sequence: 0)]), "Sequence zero suppression is meaningful")
        require(!check([], [.init(tripId: "T", stopId: "S", sequence: 8)]), "Another visit to the same stop must not cancel boarding")
        require(!check([], [.init(tripId: "T", stopId: "MIDDLE", sequence: 1)]), "An intermediate skipped stop does not cancel the entire journey")
        require(check([], [.init(tripId: "T", stopId: "E", sequence: nil)]), "All-visit alighting suppression blocks the result")
        let arrival = Date(timeIntervalSince1970: 1000)
        require(ItineraryManualRules.permitsConnection(arrival: arrival, departure: arrival.addingTimeInterval(120), minimumSeconds: 120), "Exact minimum interchange is valid")
        require(!ItineraryManualRules.permitsConnection(arrival: arrival.addingTimeInterval(60), departure: arrival.addingTimeInterval(120), minimumSeconds: 120), "A manual delay can make a planned interchange impossible")
        print("GTFS itinerary models: civil clocks, overnight ordering, dated identities, exact cancellations, stop visits and delayed connections passed.")
    }
}

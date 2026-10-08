import CoreLocation
import Foundation

// The runner extracts the production view-model lifecycle and layout key.
// Framework state is replaced, while both temporal estimation and rail updates
// run the shipped implementations.
// EXTRACTED_MOTION
private enum IDFMTransportSource {
    static func matches(_ value: String) -> Bool { value == "IDFM" }
}
private struct RailRoute { var networkId = "IDFM"; var routeId = "IDFM:C01680" }
private struct RailTrip { let id: Int }
private struct RailStop { let order: Int; let id: Int }
private struct RailRow { let stop: RailStop; var id: Int { stop.id } }
private final class RailState {
    var progress: Double?
    var idfmSample: IDFMTimelineVehicleProgress.Sample?
}
private final class RailHarness {
    var route = RailRoute()
    var loadedDayKey: String? = "2026-09-28"
    var citywayDirection = 1
    var currentTrip: RailTrip? = RailTrip(id: 71)
    var timelineStops: [RailRow] = []
    var idfmRailLayoutKey: String?
    var idfmRailUpdatedAt: Date?
    var cachedTimelineRowSignature: Int? = 42
    var busRail = RailState()
    var idfmEstimatedJourney: IDFMEstimatedVehicleJourney?
    var selectedStopId: Int?
    var timelineScrollStopId: Int?
    var timelineScrollStopOrder: Int?
    var timelineFocusToken = 0
    var isCurrentTripStarted = true
    var currentTripVehicle: Int?
    var fallbackStopId: Int? = 99
    func upcomingStopId(for vehicle: Int) -> Int? { vehicle }
    func firstUpcomingTimelineStopId() -> Int? { fallbackStopId }
    // EXTRACTED_RAIL
}

@main private struct IDFMTimelineVehicleProgressTests {
    static func main() {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            count += 1
            precondition(condition(), message)
        }
        let zero = ISO8601DateFormatter().date(from: "2026-09-28T12:00:00Z")!
        func time(_ seconds: Double) -> Date { zero.addingTimeInterval(seconds) }
        let orders = [2, 7, 14]
        let stops = orders.enumerated().map { index, order in
            let event = time(Double(index * 120))
            return IDFMVehicleProgress.Stop(order: order, arrival: event, departure: event, isCancelled: false)
        }
        let coordinates = (0..<3).map { index in
            CLLocationCoordinate2D(latitude: 48, longitude: 2 + Double(index) * 0.001)
        }
        let matcher = TripShapeMatcher(shape: coordinates, stops: coordinates.map(Optional.some))!
        let calls = Dictionary(uniqueKeysWithValues: stops.enumerated().map { index, stop in
            (stop.order, IDFMPrimCall(id: "call-\(stop.order)", journeyRef: "gtfs:IDFM:exact-course",
                lineRef: "STIF:Line::C01680:", stopRef: "STIF:StopPoint:Q:\(stop.order):",
                stopName: "Stop \(index)", destination: "Terminus",
                expectedArrival: stop.arrival, expectedDeparture: stop.departure,
                monitored: true, order: stop.order, source: .idfmGTFS,
                collectionFetchedAt: time(95), collectionExpiresAt: time(155),
                feedTimestamp: time(85), serviceDay: "2026-09-28", isPriorAnchor: index == 0))
        })
        let snapshot = IDFMPrimSnapshot(calls: Array(calls.values), fetchedAt: time(95), expiresAt: time(155))
        let journey = IDFMEstimatedVehicleJourney(id: "selected", stops: stops, calls: calls,
            snapshot: snapshot, matcher: matcher)
        let approaching = journey.timelineProgress(at: time(96))!
        check(abs(approaching.progress - 96.0 / 108) < 0.000001,
              "The rail uses local row indexes and the same estimated incoming leg as the map")
        check(approaching.nextStopIndex == 1 && approaching.atStopIndex == nil && approaching.passedStopCount == 1,
              "An interstation position marks only the departure row as passed")
        let mapPosition = journey.position(at: time(96))!
        let mapFraction = (mapPosition.coordinate.longitude - coordinates[0].longitude)
            / (coordinates[1].longitude - coordinates[0].longitude)
        check(abs(mapFraction - approaching.progress) < 0.000001,
              "The vertical rail and geographical marker share one forecast calculation")
        let stopped = journey.timelineProgress(at: time(108))!
        check(stopped.progress == 1 && stopped.atStopIndex == 1 && stopped.nextStopIndex == 1,
              "The rail icon rests exactly on the stop during the bounded visual pause")
        check(stopped.passedStopCount == 1 && journey.timelineProgress(at: time(119)) == stopped,
              "The occupied stop remains upcoming until the vehicle leaves it")
        let departing = journey.timelineProgress(at: time(120))!
        check(departing.progress == 1 && departing.atStopIndex == nil
              && departing.nextStopIndex == 2 && departing.passedStopCount == 2,
              "The published departure changes the passed rows without jumping to another stop")
        let later = journey.timelineProgress(at: time(132))!
        check(abs(later.progress - (1 + 1.0 / 9)) < 0.000001 && later.nextStopIndex == 2,
              "A twelve-second later display sample advances one selected-course icon")
        check(journey.timelineProgress(at: time(155)) == nil && journey.position(at: time(155)) == nil,
              "Map and rail both disappear at original forecast expiry")
        let noRealtime = IDFMEstimatedVehicleJourney(id: "theoretical", stops: stops, calls: [:],
            snapshot: nil, matcher: matcher)
        check(noRealtime.timelineProgress(at: time(96)) == nil,
              "A theoretical schedule never creates a rail icon")
        let wrongEnvelope = IDFMEstimatedVehicleJourney(id: "undelivered", stops: stops, calls: calls,
            snapshot: IDFMPrimSnapshot(calls: [], fetchedAt: time(95), expiresAt: time(155)), matcher: matcher)
        check(wrongEnvelope.timelineProgress(at: time(96)) == nil,
              "Unassociated events cannot borrow another snapshot's validity")
        var expired = calls
        for key in expired.keys { expired[key]?.collectionExpiresAt = time(96) }
        let expiredJourney = IDFMEstimatedVehicleJourney(id: "expired-calls", stops: stops, calls: expired,
            snapshot: IDFMPrimSnapshot(calls: Array(expired.values), fetchedAt: time(95), expiresAt: time(155)), matcher: matcher)
        check(expiredJourney.timelineProgress(at: time(96)) == nil,
              "A new envelope cannot extend expired source events")
        var cancelled = calls
        cancelled[7]?.isCancelled = true
        let cancelledJourney = IDFMEstimatedVehicleJourney(id: "cancelled", stops: stops, calls: cancelled,
            snapshot: IDFMPrimSnapshot(calls: Array(cancelled.values), fetchedAt: time(95), expiresAt: time(155)), matcher: matcher)
        check(cancelledJourney.timelineProgress(at: time(96)) == nil,
              "Cancelled courses cannot receive a vertical icon")
        var bounded = journey
        bounded.serviceDay = DateInterval(start: time(0), end: time(130))
        check(bounded.timelineProgress(at: time(129)) != nil && bounded.timelineProgress(at: time(130)) == nil,
              "The vertical rail respects the same selected-day bounds as the map")
        let wrongShape = TripShapeMatcher(shape: coordinates, stops: [coordinates[0], coordinates[2]])!
        let independentRail = IDFMEstimatedVehicleJourney(id: "rail-without-shape", stops: stops,
            calls: calls, snapshot: snapshot, matcher: wrongShape)
        check(independentRail.position(at: time(96)) == nil && independentRail.timelineProgress(at: time(96)) != nil,
              "The timeline fraction needs verified forecasts but does not invent geographical coordinates")

        func sample(_ from: Int, _ to: Int, _ fraction: Double, count: Int = 6,
                    basis: IDFMVehiclePositionBasis = .primForecast) -> IDFMTimelineVehicleProgress.Sample? {
            IDFMTimelineVehicleProgress.resolve(position: .init(fromIndex: from, toIndex: to,
                fraction: fraction, basis: basis), stopCount: count)
        }
        let loop = sample(3, 4, 0.5)!
        check(loop.progress == 3.5 && loop.passedStopCount == 4 && loop.nextStopIndex == 4,
              "A later repeated station uses its own row instead of collapsing onto an earlier visit")
        check(sample(2, 2, 0)?.passedStopCount == 2 && sample(2, 2, 0)?.atStopIndex == 2,
              "Published dwell keeps the occupied row outside the passed prefix")
        check(sample(0, 1, 0.5, basis: .timetable) == nil, "The helper refuses a theoretical basis")
        check(sample(-1, 0, 0.5) == nil && sample(0, 6, 0.5) == nil,
              "Out-of-range row indexes cannot position a vertical icon")
        check(sample(3, 2, 0.5) == nil && sample(1, 3, 0.5) == nil,
              "The rail cannot move backwards or jump across missing intermediate calls")
        check(sample(0, 1, .nan) == nil && sample(0, 1, .infinity) == nil,
              "Non-finite fractions cannot reach SwiftUI layout")
        check(sample(0, 1, -0.1) == nil && sample(0, 1, 1) == nil,
              "The half-open interval keeps an arrival in the following stop interval")
        check(sample(0, 0, 0, count: 0) == nil, "An empty timeline never receives an icon")

        let rail = RailHarness()
        rail.timelineStops = orders.map { RailRow(stop: RailStop(order: $0, id: $0 * 10)) }
        rail.idfmEstimatedJourney = journey
        rail.refreshIDFMTimelineRail(at: time(96))
        check(rail.busRail.idfmSample == approaching && rail.busRail.progress == approaching.progress,
              "The actual view model publishes the selected course sample to the vertical rail")
        check(rail.idfmRailUpdatedAt == time(96) && rail.cachedTimelineRowSignature == nil,
              "Publishing progress invalidates row measurements immediately")
        rail.cachedTimelineRowSignature = 42
        rail.refreshIDFMTimelineRail(at: time(97))
        check(rail.busRail.idfmSample == approaching && rail.cachedTimelineRowSignature == 42,
              "One-second freshness checks do not redraw a valid position before the twelve-second cadence")
        rail.refreshIDFMTimelineRail(at: time(108))
        check(rail.busRail.idfmSample == stopped && rail.idfmRailUpdatedAt == time(108),
              "The actual refresh path advances at twelve seconds and preserves the estimated stop pause")
        rail.idfmEstimatedJourney = IDFMEstimatedVehicleJourney(id: journey.id, stops: stops, calls: calls,
            snapshot: snapshot, matcher: matcher)
        rail.refreshIDFMTimelineRail(at: time(109))
        check(rail.idfmRailUpdatedAt == time(108),
              "Replacing forecasts for the same selected layout does not restart the visual cadence")
        rail.idfmEstimatedJourney = IDFMEstimatedVehicleJourney(id: journey.id, stops: stops, calls: calls,
            snapshot: IDFMPrimSnapshot(calls: Array(calls.values), fetchedAt: time(95), expiresAt: time(115)), matcher: matcher)
        rail.refreshIDFMTimelineRail(at: time(115))
        check(rail.busRail.idfmSample == nil && rail.busRail.progress == nil,
              "Expiration removes the rail immediately instead of waiting until the next twelve-second movement")
        check(rail.idfmRailUpdatedAt == nil && rail.idfmRailLayoutKey == nil,
              "Clearing expired state also clears the sampling clock and layout identity")
        rail.idfmEstimatedJourney = journey
        rail.refreshIDFMTimelineRail(at: time(116))
        check(rail.busRail.idfmSample == stopped && rail.idfmRailUpdatedAt == time(116),
              "A fresh return after expiry immediately restores one selected-course icon")

        let historicalStop = IDFMVehicleProgress.Stop(order: 1, arrival: time(-300), departure: time(-300), isCancelled: false)
        let fullCoordinates = [CLLocationCoordinate2D(latitude: 48, longitude: 1.999)] + coordinates
        let fullMatcher = TripShapeMatcher(shape: fullCoordinates, stops: fullCoordinates.map(Optional.some))!
        rail.idfmEstimatedJourney = IDFMEstimatedVehicleJourney(id: journey.id, stops: [historicalStop] + stops,
            calls: calls, snapshot: snapshot, matcher: fullMatcher)
        rail.timelineStops.insert(RailRow(stop: RailStop(order: 1, id: 10)), at: 0)
        rail.refreshIDFMTimelineRail(at: time(117))
        check(rail.busRail.progress == 2 && rail.busRail.idfmSample?.atStopIndex == 2
              && rail.busRail.idfmSample?.passedStopCount == 2 && rail.idfmRailUpdatedAt == time(117),
              "Late full-trip history reindexes the selected icon immediately, without twelve seconds on a wrong row")
        let previousKey = rail.idfmRailLayoutKey
        rail.citywayDirection = 2
        rail.refreshIDFMTimelineRail(at: time(118))
        check(rail.idfmRailUpdatedAt == time(118) && rail.idfmRailLayoutKey != previousKey,
              "A direction change cannot retain a position indexed for the previous branch")
        rail.currentTrip = RailTrip(id: 72)
        rail.refreshIDFMTimelineRail(at: time(119))
        check(rail.idfmRailUpdatedAt == time(119),
              "Switching the selected course samples immediately")
        rail.refreshIDFMTimelineRail(at: time(118))
        check(rail.idfmRailUpdatedAt == time(118),
              "A wall-clock correction does not freeze the rail until the old timestamp catches up")
        rail.idfmEstimatedJourney = nil
        rail.refreshIDFMTimelineRail(at: time(119))
        check(rail.busRail.idfmSample == nil && rail.busRail.progress == nil,
              "Missing matched predictions remove the vertical icon")
        rail.route.networkId = "TOHM"
        rail.busRail.progress = 0.4
        rail.busRail.idfmSample = approaching
        rail.refreshIDFMTimelineRail(at: time(120))
        rail.clearIDFMTimelineRail()
        check(rail.busRail.progress == 0.4 && rail.busRail.idfmSample == approaching,
              "IDFM refresh and cleanup do not modify another network's GPS rail")
        let loopRail = RailHarness()
        loopRail.timelineStops = [RailRow(stop: RailStop(order: 3, id: 42)),
                                 RailRow(stop: RailStop(order: 8, id: 43)),
                                 RailRow(stop: RailStop(order: 15, id: 42))]
        loopRail.busRail.idfmSample = sample(1, 2, 0.5, count: 3)
        loopRail.selectedStopId = 43
        loopRail.focusTimelineOnUpcomingStop()
        check(loopRail.timelineScrollStopId == 42 && loopRail.timelineScrollStopOrder == 15,
              "Tapping the IDFM icon focuses the upcoming occurrence of a repeated physical stop, not its passed first visit")
        check(loopRail.selectedStopId == nil && loopRail.timelineFocusToken == 1,
              "The IDFM icon tap clears manual selection and issues one scroll request")
        loopRail.busRail.idfmSample = sample(2, 2, 0, count: 3)
        loopRail.focusTimelineOnUpcomingStop()
        check(loopRail.timelineScrollStopOrder == 15 && loopRail.timelineFocusToken == 2,
              "Tapping while dwelling retains the occupied occurrence of the repeated stop")
        loopRail.route.networkId = "TOHM"
        loopRail.currentTripVehicle = 88
        loopRail.focusTimelineOnUpcomingStop()
        check(loopRail.timelineScrollStopId == 88 && loopRail.timelineFocusToken == 3,
              "Other networks retain their existing GPS vehicle scroll target")
        print("IDFM vertical timeline: \(count) regression checks passed")
    }
}

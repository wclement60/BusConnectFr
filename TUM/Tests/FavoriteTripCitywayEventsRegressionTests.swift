import Foundation

struct BusRoute {}
struct StopTimeEntry {
    let stopId: String?
    let stopSequence: Int?
}
struct ActiveVehiclePosition {
    let vehicleId: String?; let vehicleLabel: String?; let networkId: String?; let routeId: String?; let tripId: String?
    let directionId: Int?; let stopId: String?; let stopSequence: Int?; let currentStatus: String?
    let latitude: Double?; let longitude: Double?; let lat: Double?; let lon: Double?; let bearing: Double?; let speed: Double?
    let timestamp: String?; let isApproximate: Bool
}
struct FavoriteTrip {
    var id = "favorite-a1"
    var networkId = "TOHM"
    var routeId: String? = "A1"
    var departureStopId = "gtfs-departure"
    var departureStopName = "Seuris"
    var arrivalStopId = "gtfs-arrival"
    var arrivalStopName = "Collège Aubrac"
    var scheduledDepartureTime: String? = "15:30:00"
    var scheduledArrivalTime: String? = "15:40:00"
}
enum CitywayScheduleMapStore {
    static var mapping: [String: [Int]] = ["gtfs-departure": [1], "gtfs-arrival": [2]]
    static func cachedCitywayStopIds(networkId: String, stopId: String) -> [Int] { mapping[stopId] ?? [] }
    static func cachedStopId(networkId: String, citywayStopId: Int) -> String? {
        let matches = mapping.filter { $0.value.contains(citywayStopId) }
        return matches.count == 1 ? matches.first?.key : nil
    }
}
enum CitywaySDHTimelineAnchor {
    private static let nameCacheLock = NSLock()
    private static var nameCache: [String: String] = [:]
    // PRODUCTION_NAME_NORMALIZER
}
// PRODUCTION_TYPES

@MainActor final class Subject {
    var favoriteTrips: [FavoriteTrip] = []
    var tripDetails: [String: FavoriteTripDetail] = [:]
    var tripsRunningOnDate: [String: Bool] = [:]
    var citywayPayloads: [String: CitywaySDHVehiclePayload] = [:]
    var trackingEnabled = true
    var trackingServiceDate = Date()
    var trackingGeneration = 1
    var citywayTasks: [String: Task<Void, Never>] = [:]
    var citywayTaskTokens: [String: UUID] = [:]
    // PRODUCTION_METHODS
}

@main struct FavoriteTripCitywayEventsRegressionTests {
    @MainActor static func main() throws {
        var count = 0
        func check(_ condition: Bool, _ reason: String) { precondition(condition, reason); count += 1 }
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
        let dep = FavoriteTripTrackingPolicy.scheduledDate("15:30:00", serviceDate: now)!
        let arr = FavoriteTripTrackingPolicy.scheduledDate("15:40:00", serviceDate: now)!
        let trip = FavoriteTrip()
        let correctJourney = 126785654
        let oldJourney = 125793805
        let iso = ISO8601DateFormatter()
        func payload(journey: Int = 126785654, delay: Int = 3, stamp: Date = now, cancelled: Bool = false,
                     cancellationFlags: [Bool?]? = nil) throws -> CitywaySDHVehiclePayload {
            let rows: [[String: Any]] = [(1, "Seuris", dep), (2, "Collège Aubrac", arr)].enumerated().map { index, call in
                let (stop, name, aimed) = call
                var row: [String: Any] = ["StopPointId": stop, "StopPointName": name, "AimedTime": iso.string(from: aimed),
                 "ExpectedTime": iso.string(from: aimed.addingTimeInterval(Double(delay * 60))),
                 "IsMonitored": true]
                if let cancellationFlags {
                    if let flag = cancellationFlags[index] { row["IsCancelled"] = flag }
                } else { row["IsCancelled"] = cancelled }
                return row
            }
            // No position coordinates: stop predictions alone are sufficient.
            let json: [String: Any] = ["VJourneyId": journey, "RecordedAtTime": String(Int(stamp.timeIntervalSince1970)),
                                       "VehicleAtStop": false, "StopTimeList": rows]
            return try JSONDecoder().decode(CitywaySDHVehiclePayload.self, from: JSONSerialization.data(withJSONObject: json))
        }
        func subject() -> Subject {
            let value = Subject()
            value.favoriteTrips = [trip]
            value.trackingServiceDate = now
            value.tripDetails[trip.id] = FavoriteTripDetail(departureTime: "15:30:00", arrivalTime: "15:40:00",
                departureStopSequence: 10, arrivalStopSequence: 30, route: nil, citywayJourneyId: correctJourney,
                citywayStopTimes: [.init(stopId: "1", stopSequence: 10), .init(stopId: "2", stopSequence: 30)],
                citywayDepartureStopSequence: 10)
            return value
        }
        func receive(_ value: Subject, _ data: CitywaySDHVehiclePayload) {
            value.receiveCityway(.upsert(data), networkId: "TOHM", routeId: "A1")
        }
        func batch(delay: Int, at stamp: Date, cancelled: Bool? = false) -> FavoriteTripCitywayRealtimeBatch {
            let calls = [(1, "Seuris", 10, dep), (2, "Collège Aubrac", 30, arr)].map { stop, name, sequence, aimed in
                FavoriteTripCitywayRealtimeCall(journeyID: correctJourney, directionId: 0, stopID: stop, stopName: name,
                    stopOrder: sequence, aimedDate: aimed, expectedDate: aimed.addingTimeInterval(Double(delay * 60)), isCancelled: cancelled)
            }
            return .init(fetchedAt: stamp, callsByJourney: [correctJourney: calls])
        }
        let event = try payload()
        do {
            let value = subject()
            receive(value, event)
            check(value.tripDetails[trip.id]?.departurePrediction?.expectedDate == dep.addingTimeInterval(180), "A matching event updates departure immediately, without any polling refresh")
            check(value.tripDetails[trip.id]?.arrivalPrediction?.expectedDate == arr.addingTimeInterval(180), "The same event immediately updates arrival")
            check(value.tripDetails[trip.id]?.effectiveDepartureTime == "15:33:00", "The view model publishes the actual +3 minute display detail")
            check(value.citywayPayloads[trip.id]?.vJourneyId == correctJourney, "The accepted event is cached under the saved favorite")
            check(value.tripsRunningOnDate[trip.id] == true, "An exact fresh event confirms service for that saved course")
            check(event.toActiveVehiclePosition(networkId: "TOHM", routeId: "A1") == nil, "Fixture verifies forecasts do not depend on GPS coordinates")
        }
        do {
            let value = subject()
            receive(value, try payload(journey: oldJourney))
            check(value.tripDetails[trip.id]?.departurePrediction == nil && value.citywayPayloads.isEmpty, "The obsolete dated-map VJourney cannot update the actual course")
            value.receiveCityway(.upsert(event), networkId: "OTHER", routeId: "A1")
            value.receiveCityway(.upsert(event), networkId: "TOHM", routeId: "A2")
            check(value.tripDetails[trip.id]?.departurePrediction == nil, "An event from another network or route cannot cross-bind")
        }
        do {
            let value = subject()
            value.tripDetails[trip.id]?.tracking = .init(source: "GPS conducteur", observedAt: now, maxAge: 25)
            receive(value, event)
            check(value.tripDetails[trip.id]?.departurePrediction?.expectedDate == dep.addingTimeInterval(180), "An active driver GPS badge must not block a measured Cityway forecast")
        }
        do {
            let value = subject()
            receive(value, event)
            var published = value.tripDetails[trip.id]!
            Subject.applyCitywayPredictions(batch(delay: 1, at: now.addingTimeInterval(-20)), to: &published, trip: trip, date: now)
            check(published.departurePrediction?.expectedDate == dep.addingTimeInterval(180) && published.arrivalPrediction?.expectedDate == arr.addingTimeInterval(180), "REST started before the event cannot overwrite either newer ETA when it finishes later")
            check(published.departureDelayMinutes == 3 && published.arrivalDelayMinutes == 3, "Out-of-order REST cannot overwrite the event's delay labels")
            Subject.applyCitywayPredictions(batch(delay: 1, at: now.addingTimeInterval(-20), cancelled: true), to: &published, trip: trip, date: now)
            check(!published.isCancelled, "An older cancelled REST result cannot override a newer running-course forecast")
            value.tripDetails[trip.id] = published
            receive(value, try payload(delay: 7, stamp: now.addingTimeInterval(-15)))
            check(value.tripDetails[trip.id]?.departurePrediction?.expectedDate == dep.addingTimeInterval(180), "An older SDH event cannot regress an already published ETA")
        }
        do {
            let value = subject()
            value.tripDetails[trip.id]?.manualStatus = "Retard manuel"
            value.tripDetails[trip.id]?.departureDelayMinutes = 5
            value.tripDetails[trip.id]?.arrivalDelayMinutes = 5
            receive(value, event)
            check(value.tripDetails[trip.id]?.departurePrediction == nil && value.tripDetails[trip.id]?.displayDepartureDelay == 5, "A manual delay stays authoritative during live events")
            value.tripDetails[trip.id]?.isCancelled = true
            value.tripDetails[trip.id]?.manualStatus = "Suppression manuelle"
            receive(value, event)
            check(value.tripDetails[trip.id]?.displayCancelled == true && value.tripDetails[trip.id]?.departurePrediction == nil, "A live event cannot revive a manually cancelled course")
        }
        do {
            let value = subject()
            receive(value, try payload(cancelled: true))
            check(value.tripDetails[trip.id]?.displayCancelled == true, "An exact fresh cancellation is published immediately")
        }
        do {
            let value = subject()
            receive(value, try payload(stamp: now.addingTimeInterval(-5), cancelled: true))
            receive(value, try payload(cancellationFlags: [nil, nil]))
            check(value.tripDetails[trip.id]?.displayCancelled == true, "An event without cancellation fields cannot lift an earlier cancellation")
            receive(value, try payload(cancellationFlags: [false, nil]))
            check(value.tripDetails[trip.id]?.displayCancelled == true, "One served departure alone cannot prove the arrival is served again")
            receive(value, try payload(cancellationFlags: [nil, false]))
            check(value.tripDetails[trip.id]?.displayCancelled == true, "One served arrival alone cannot prove the departure is served again")
            receive(value, try payload(stamp: now.addingTimeInterval(-10)))
            check(value.tripDetails[trip.id]?.displayCancelled == true, "An older served event cannot lift a newer cancellation")
            receive(value, event)
            check(value.tripDetails[trip.id]?.displayCancelled == false && value.tripDetails[trip.id]?.isCancelled == false,
                  "Both explicit served stops in a newer event immediately lift the cancellation without waiting for polling")
        }
        do {
            let value = subject()
            receive(value, try payload(stamp: now.addingTimeInterval(-5), cancelled: true))
            var published = value.tripDetails[trip.id]!
            Subject.applyCitywayPredictions(batch(delay: 3, at: now, cancelled: nil), to: &published, trip: trip, date: now)
            check(published.displayCancelled, "REST without explicit cancellation information cannot lift a cancellation")
            let full = batch(delay: 3, at: now)
            let single = FavoriteTripCitywayRealtimeBatch(fetchedAt: now, callsByJourney: [correctJourney: [full.callsByJourney[correctJourney]![0]]])
            Subject.applyCitywayPredictions(single, to: &published, trip: trip, date: now)
            check(published.displayCancelled, "REST with only one served endpoint cannot lift a cancellation")
            Subject.applyCitywayPredictions(batch(delay: 3, at: now.addingTimeInterval(-10)), to: &published, trip: trip, date: now)
            check(published.displayCancelled, "Older REST cannot revoke a newer cancellation")
            Subject.applyCitywayPredictions(full, to: &published, trip: trip, date: now)
            check(!published.displayCancelled && !published.isCancelled, "Newer REST explicitly serving both endpoints immediately lifts cancellation")
        }
        do {
            let value = subject()
            receive(value, event)
            value.receiveCityway(.obsolete(event), networkId: "TOHM", routeId: "A1")
            check(value.citywayPayloads.isEmpty && value.tripDetails[trip.id]?.tracking == nil, "An obsolete vehicle leaves the active location state")
            check(value.tripDetails[trip.id]?.departurePrediction?.value() != nil, "Losing a vehicle position does not erase an independently fresh operator ETA")
        }
        do {
            let value = subject()
            value.stopTracking()
            receive(value, event)
            check(!value.trackingEnabled && value.tripDetails[trip.id]?.departurePrediction == nil && value.citywayPayloads.isEmpty, "An event delivered after stopTracking cannot mutate the inactive screen")
        }
        print("FavoriteTripCitywayEventsRegressionTests: \(count) checks passed")
    }
}

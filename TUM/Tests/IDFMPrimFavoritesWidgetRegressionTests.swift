import Foundation
import CoreLocation

struct BusRoute {
    let routeId = "IDFM:C01371"
    let routeShortName: String? = "1"
    let routeColor: String? = "FFCC00"
}
struct StopTimeEntry {}
struct FavoriteTrip {
    let networkId: String
    let directionId: Int?
    let departureStopId: String
    let arrivalStopId: String
    var id = "favorite"
    var tripId = "456"
    var routeId: String? = "IDFM:C01371"
    var citywayVjourneyId: Int? = 456
    var scheduledDepartureTime: String? = "11:20:00"
    var scheduledArrivalTime: String? = "11:30:00"
}
enum IDFMTransportSource {
    static func matches(_ id: String) -> Bool { id == "IDFM" }
}
// EXTRACTED_CITYWAY
// EXTRACTED_PRIM
enum IDFMGTFSNativeSchedule {
    // EXTRACTED_NATIVE_CODEC
}
// EXTRACTED_BATCH
// EXTRACTED_FAVORITE_MODELS
// EXTRACTED_WIDGET

private actor IDFMPrimService {
    static let shared = IDFMPrimService()
    private var value: IDFMPrimSnapshot?
    func install(_ value: IDFMPrimSnapshot?) { self.value = value }
    func stopSnapshot(citywayStopId: String) throws -> IDFMPrimSnapshot {
        precondition(citywayStopId == "32121")
        guard let value else { throw NSError(domain: "offline", code: 1) }
        return value
    }
}
private actor IDFMTransportService {
    static let shared = IDFMTransportService()
    func cachedRoutes() -> [BusRoute]? { [BusRoute()] }
}
private enum WidgetFetcher {
    static func fetch() async -> [WidgetDeparture] { await fetchIDFMDepartures(stopId: "32121", limit: 10) }
    // EXTRACTED_WIDGET_FETCH
}

private enum FavoriteApplier {
    static func apply(_ batch: FavoriteTripIDFMRealtimeBatch, detail: inout FavoriteTripDetail, trip: FavoriteTrip, date: Date) {
        applyIDFMPrimPredictions(batch, to: &detail, trip: trip, date: date)
    }
    static func applyNative(_ batch: FavoriteTripIDFMRealtimeBatch, detail: inout FavoriteTripDetail, trip: FavoriteTrip, date: Date, at now: Date) {
        applyIDFMNativePredictions(batch, to: &detail, trip: trip, date: date, at: now)
    }
    // EXTRACTED_APPLY
}

private extension DateFormatter {
    static let shortDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: "Europe/Paris")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}
@MainActor private final class AuthStore {
    struct User { let id: String }
    static let shared = AuthStore()
    var currentUser: User? = User(id: "member")
}
@MainActor private final class FavoriteReceiver {
    var trackingEnabled = true
    var trackingGeneration = 1
    var loadedUserId: String? = "member"
    var detailsDate: String?
    var trackingServiceDate = Date()
    var favoriteTrips: [FavoriteTrip] = []
    var tripDetails: [String: FavoriteTripDetail] = [:]
    var tripsRunningOnDate: [String: Bool] = [:]
    func receive(_ batch: FavoriteTripIDFMRealtimeBatch, trip: FavoriteTrip, detail: FavoriteTripDetail, date: Date) {
        receiveIDFMPrimPredictions(batch, routeId: "IDFM:C01371", trips: [trip],
            requestedDetails: [trip.id: detail], date: date, isoDate: DateFormatter.shortDate.string(from: date),
            generation: 1, userId: "member")
    }
    // EXTRACTED_RECEIVE
    // EXTRACTED_APPLY
}

@main
private enum IDFMPrimFavoritesWidgetRegressionTests {
    static let now = Date()
    static let aimed = FavoriteTripTrackingPolicy.scheduledDate("11:20:00", serviceDate: now)!
    static let routeId = "IDFM:C01371"
    static var checks = 0
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        precondition(condition(), message)
    }
    static func call(_ order: Int, canceled: Bool = false, stale: Bool = false) -> IDFMPrimCall {
        let offset = Double(order - 1) * 300
        let ref = order == 3 ? "22105" : String(22104 + order)
        return IDFMPrimCall(id: "course|\(order)", journeyRef: "course", lineRef: "STIF:Line::C01371:",
                            stopRef: "STIF:StopPoint:Q:\(ref):", stopName: "Stop", destination: "Terminus",
                            sourceRecordedAt: now.addingTimeInterval(stale ? -121 : -10 - Double(order)),
                            aimedArrival: aimed.addingTimeInterval(offset), aimedDeparture: aimed.addingTimeInterval(offset),
                            expectedArrival: aimed.addingTimeInterval(offset + 120), expectedDeparture: aimed.addingTimeInterval(offset + 120),
                            monitored: true, isCancelled: canceled)
    }
    static func schedule(direction: Int = 1, repeatedTime: Bool = false) -> CitywayLineSchedule {
        let stops = (1...3).map { order in
            CitywayScheduleStop(id: order == 3 ? 32121 : 32120 + order, logicalId: nil,
                                code: "IDFM:\(order == 3 ? 22105 : 22104 + order)", name: "Stop", locality: nil,
                                latitude: 48.8, longitude: 2.4, order: order, isFirst: order == 1, isLast: order == 3)
        }
        let cells = Dictionary(uniqueKeysWithValues: stops.map { stop in
            (stop.order, [456: CitywayScheduleCell(date: aimed.addingTimeInterval(repeatedTime && stop.order == 3 ? 0 : Double(stop.order - 1) * 300),
                                                 displayTime: "11:20", isCanceled: false, isDisrupted: false)])
        })
        return CitywayLineSchedule(direction: direction, directionName: "Terminus", stops: stops,
                                   trips: [CitywayScheduleTrip(id: 456, destination: "Terminus", firstDate: aimed)], cells: cells)
    }
    static func batch(canceled: Bool = false, stale: Bool = false) -> FavoriteTripIDFMRealtimeBatch {
        let calls = (1...3).map { call($0, canceled: canceled, stale: stale) }
        let snapshot = IDFMPrimSnapshot(calls: calls, fetchedAt: now.addingTimeInterval(-1), expiresAt: now.addingTimeInterval(60))
        let schedule = schedule()
        return FavoriteTripIDFMRealtimeBatch(snapshot: snapshot, schedules: [1: schedule],
            matches: IDFMPrimMatcher.matches(snapshot: snapshot, routeId: routeId, schedules: [schedule], at: now))
    }
    static func detail() -> FavoriteTripDetail {
        FavoriteTripDetail(departureTime: "11:20:00", arrivalTime: "11:30:00",
                           departureStopSequence: 1, arrivalStopSequence: 3, route: nil, citywayJourneyId: 456)
    }
    static let trip = FavoriteTrip(networkId: "IDFM", directionId: 0, departureStopId: "32121", arrivalStopId: "32121")

    static func main() async throws {
        testNativeAggregateFavorites()
        testExactFavoriteOccurrence()
        testStationMinutePrecisionFavorite()
        testApplyFreshPredictionsWithoutGPS()
        try testTransitFavoriteCollectionFreshness()
        testTransitDelayUsesDisplayedFavoriteTime()
        testFavoritePreservesSourceExpiry()
        testProgressiveFavoriteUpdates()
        await testProgressiveFavoriteContextGuards()
        testWidgetExpiryBeforeSpecialStates()
        await testWidgetArrivalOnlyForecast()
        print("PASS IDFM PRIM favorites/widget: \(checks) checks — exact course occurrence, source timestamps, expiry, cancellation and no fictitious GPS")
    }

    static func testNativeAggregateFavorites() {
        let clock = Date(timeIntervalSince1970: 1_790_599_145) // 2026-09-28 12:39:05Z
        let day = IDFMPrimSnapshot.OfficialJourneyIdentity.serviceDay(for: clock)
        let canonical = "gtfs:IDFM:original-run"
        let stop = "STIF:StopPoint:Q:22105:"
        var nativeTrip = FavoriteTrip(networkId: "IDFM", directionId: 0,
            departureStopId: IDFMGTFSNativeSchedule.favoriteStopID(stopRef: stop, order: 5)!,
            arrivalStopId: IDFMGTFSNativeSchedule.favoriteStopID(stopRef: stop, order: 12)!)
        nativeTrip.tripId = IDFMGTFSNativeSchedule.favoriteID(journeyRef: canonical, day: day)!
        nativeTrip.citywayVjourneyId = nil
        nativeTrip.scheduledDepartureTime = nil; nativeTrip.scheduledArrivalTime = nil
        func event(_ order: Int, offset: TimeInterval, aimed: TimeInterval? = nil) -> IDFMPrimCall {
            .init(id: "native|\(order)", journeyRef: canonical, lineRef: "STIF:Line::C01371:", stopRef: stop,
                stopName: "Loop stop", destination: "Terminus",
                aimedArrival: aimed.map { clock.addingTimeInterval($0) },
                aimedDeparture: aimed.map { clock.addingTimeInterval($0) },
                expectedArrival: clock.addingTimeInterval(offset), expectedDeparture: clock.addingTimeInterval(offset),
                monitored: true, isCancelled: false, order: order, source: .idfmGTFS,
                collectionFetchedAt: clock, collectionExpiresAt: clock.addingTimeInterval(45),
                feedTimestamp: clock.addingTimeInterval(-30), serviceDay: day)
        }
        let first = event(5, offset: 300), last = event(12, offset: 900)
        let snapshot = IDFMPrimSnapshot(calls: [first, event(7, offset: 500), last], fetchedAt: clock, expiresAt: clock.addingTimeInterval(45))
        let batch = FavoriteTripIDFMRealtimeBatch(snapshot: snapshot, schedules: [:], matches: [])
        func segment(_ snapshot: IDFMPrimSnapshot = snapshot, trip: FavoriteTrip = nativeTrip, date: Date = clock, now: Date = clock) -> FavoriteTripIDFMNativeRealtime.Segment? {
            FavoriteTripIDFMNativeRealtime.segment(snapshot: snapshot, routeId: trip.routeId!, favoriteID: trip.tripId,
                departureStopID: trip.departureStopId, arrivalStopID: trip.arrivalStopId, serviceDate: date, at: now)
        }
        check(segment()?.departure?.order == 5 && segment()?.arrival?.order == 12,
              "Native favorite restores exact repeated-quay occurrences by original GTFS sequence")
        var detail = FavoriteTripDetail(departureTime: nil, arrivalTime: nil, departureStopSequence: 5, arrivalStopSequence: 12, route: nil)
        FavoriteApplier.applyNative(batch, detail: &detail, trip: nativeTrip, date: clock, at: clock)
        check(detail.departurePrediction?.expectedDate == first.expectedDeparture && detail.arrivalPrediction?.expectedDate == last.expectedArrival,
              "Native favorite uses explicit canonical-course forecasts without any Cityway schedule")
        check(detail.departureDelayMinutes == nil && detail.arrivalDelayMinutes == nil && detail.departureTime == nil && detail.tracking == nil,
              "Expected-only native favorite creates neither theory, a delay badge nor a GPS position")
        check(detail.departurePrediction?.value(at: snapshot.expiresAt) == nil,
              "Native favorite expires at its original aggregate collection ceiling")
        check(segment(date: clock.addingTimeInterval(86400)) == nil, "A saved native course is never reused on another service day")
        var other = nativeTrip; other.tripId = IDFMGTFSNativeSchedule.favoriteID(journeyRef: "gtfs:IDFM:other", day: day)!
        check(segment(trip: other) == nil, "Another canonical course cannot replace a saved native favorite")
        other = nativeTrip; other.routeId = "IDFM:C01680"
        check(segment(trip: other) == nil, "A matching stop and course string on a different route is rejected")
        other = FavoriteTrip(networkId: "IDFM", directionId: 0,
            departureStopId: IDFMGTFSNativeSchedule.favoriteStopID(stopRef: stop, order: 12)!,
            arrivalStopId: IDFMGTFSNativeSchedule.favoriteStopID(stopRef: stop, order: 5)!)
        other.tripId = nativeTrip.tripId
        check(segment(trip: other) == nil, "Reversed boarding and alighting occurrences are rejected")
        var conflicted = first; conflicted.expectedDeparture = clock.addingTimeInterval(350)
        let ambiguous = IDFMPrimSnapshot(calls: [first, conflicted, last], fetchedAt: clock, expiresAt: snapshot.expiresAt)
        check(segment(ambiguous)?.departure == nil && segment(ambiguous)?.arrival?.order == 12,
              "Conflicting duplicate occurrences never choose an arbitrary departure forecast")
        let completed = IDFMPrimSnapshot(calls: [event(5, offset: -100), event(12, offset: -10)], fetchedAt: clock, expiresAt: snapshot.expiresAt)
        check(segment(completed) == nil, "An inactive completed native course cannot present fresh tracking")
        var aimedSnapshot = snapshot
        aimedSnapshot = IDFMPrimSnapshot(calls: [event(5, offset: 300, aimed: 120), last], fetchedAt: clock, expiresAt: snapshot.expiresAt)
        FavoriteApplier.applyNative(.init(snapshot: aimedSnapshot, schedules: [:], matches: []), detail: &detail, trip: nativeTrip, date: clock, at: clock)
        check(detail.departureDelayMinutes == 3, "An explicitly published aimed clock enables the real minute delta")
        FavoriteApplier.applyNative(batch, detail: &detail, trip: nativeTrip, date: clock, at: clock)
        check(detail.departureDelayMinutes == nil, "A subsequent expected-only forecast clears an old delay instead of reusing theory")
        var prior = event(5, offset: -1800); prior.isPriorAnchor = true
        let inProgress = IDFMPrimSnapshot(calls: [prior, last], fetchedAt: clock, expiresAt: snapshot.expiresAt)
        check(segment(inProgress)?.departure?.expectedDeparture == prior.expectedDeparture,
              "An in-progress saved course retains its explicit prior boarding event and future arrival")
        var wrongDay = first; wrongDay.serviceDay = "2026-09-27"
        let foreignDay = IDFMPrimSnapshot(calls: [wrongDay], fetchedAt: clock, expiresAt: snapshot.expiresAt)
        check(segment(foreignDay) == nil, "A reused original course code on the wrong operating day cannot update the favorite")
    }

    static func testTransitFavoriteCollectionFreshness() throws {
        // Real bus 35 fixture: Cityway 126646116, Place de la Chapelle 16:54
        // and Cail-Demarquay 16:57, Transit forecasts 16:56:02 and 16:57:31.
        // Shift the whole fixture by one common interval so Date()-based UI
        // freshness remains testable without modifying any production clock.
        let fixtures = URL(fileURLWithPath: CommandLine.arguments[1])
        let transit = try JSONSerialization.jsonObject(with: Data(contentsOf:
            fixtures.appendingPathComponent("transit-departures-bus35-metro2-2026-09-27.json"))) as! [String: Any]
        let cityway = try JSONSerialization.jsonObject(with: Data(contentsOf:
            fixtures.appendingPathComponent("cityway-bus35-transit-matching-2026-09-27.json"))) as! [String: Any]
        let originalDeparture = Date(timeIntervalSince1970: 1_790_520_840)
        let scheduledDeparture = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 60) * 60 + 300)
        let shift = scheduledDeparture.timeIntervalSince(originalDeparture)
        let collected = now.addingTimeInterval(-1)
        let expiry = collected.addingTimeInterval(60)
        let journey = "IDFM:stif:local-255975-C01680-48177"
        var calls: [IDFMPrimCall] = []
        for route in transit["route_departures"] as! [[String: Any]] where route["real_time_route_id"] as? String == "C01680" {
            for merged in route["merged_itineraries"] as! [[String: Any]] {
                let stop = merged["closest_stop"] as! [String: Any]
                guard let rawStop = stop["raw_stop_id"] as? String,
                      ["IDFM:27889", "IDFM:22823"].contains(rawStop) else { continue }
                for item in merged["schedule_items"] as! [[String: Any]] where item["rt_trip_id"] as? String == journey {
                    check(item["is_real_time"] as? Bool == true, "the recorded Transit event explicitly declares realtime")
                    func event(_ key: String) -> Date {
                        Date(timeIntervalSince1970: (item[key] as! NSNumber).doubleValue + shift)
                    }
                    let ref = IDFMPrimIdentity.stopRef(citywayStopCode: rawStop)!
                    var call = IDFMPrimCall(id: "transit:\(journey)|\(ref)", journeyRef: "transit:\(journey)",
                        lineRef: "STIF:Line::C01680:", stopRef: ref, stopName: stop["stop_name"] as! String,
                        destination: "Gare du Nord", aimedArrival: event("scheduled_arrival_time"),
                        aimedDeparture: event("scheduled_departure_time"), expectedArrival: event("arrival_time"),
                        expectedDeparture: event("departure_time"), monitored: true, source: .transit,
                        collectionFetchedAt: collected, collectionExpiresAt: expiry)
                    call.isCancelled = false
                    calls.append(call)
                }
            }
        }
        calls.sort { $0.aimedDeparture! < $1.aimedDeparture! }
        check(calls.count == 2 && calls.allSatisfy { $0.sourceRecordedAt == nil },
              "Transit retains two real predictions without inventing a source observation")

        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(identifier: "Europe/Paris")
        parser.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        var stops: [CitywayScheduleStop] = []
        var cells: [Int: [Int: CitywayScheduleCell]] = [:]
        for row in cityway["stopHours"] as! [[String: Any]] {
            let raw = row["stop"] as! [String: Any]
            let order = row["order"] as! Int
            let stop = CitywayScheduleStop(id: raw["id"] as! Int, logicalId: nil,
                code: raw["code"] as? String, name: raw["name"] as! String, locality: nil,
                latitude: raw["latitude"] as! Double, longitude: raw["longitude"] as! Double,
                order: order, isFirst: false, isLast: false)
            stops.append(stop)
            for hour in row["hours"] as! [[String: Any]] {
                let destination = hour["destination"] as! [String: Any]
                guard destination["vehicleJourneyId"] as? Int == 126646116 else { continue }
                let date = parser.date(from: hour["dateTime"] as! String)!.addingTimeInterval(shift)
                cells[order] = [126646116: CitywayScheduleCell(date: date, displayTime: "", isCanceled: false, isDisrupted: false)]
            }
        }
        let schedule = CitywayLineSchedule(direction: 1, directionName: "Gare du Nord", stops: stops,
            trips: [CitywayScheduleTrip(id: 126646116, destination: "Gare du Nord", firstDate: scheduledDeparture)], cells: cells)
        let snapshot = IDFMPrimSnapshot(calls: calls, fetchedAt: collected, expiresAt: expiry)
        let matches = IDFMPrimMatcher.matches(snapshot: snapshot, routeId: "IDFM:C01680", schedules: [schedule], at: now)
        let batch = FavoriteTripIDFMRealtimeBatch(snapshot: snapshot, schedules: [1: schedule], matches: matches)
        check(matches.count == 1 && matches[0].tripId == 126646116, "two exact Transit stops identify the original numeric Cityway course")
        parser.dateFormat = "HH:mm:ss"
        let departureTime = parser.string(from: scheduledDeparture)
        let arrivalTime = parser.string(from: scheduledDeparture.addingTimeInterval(180))
        var detail = FavoriteTripDetail(departureTime: departureTime, arrivalTime: arrivalTime,
            departureStopSequence: 15, arrivalStopSequence: 16, route: nil, citywayJourneyId: 126646116)
        let favorite = FavoriteTrip(networkId: "IDFM", directionId: 0, departureStopId: "37076", arrivalStopId: "32749")
        FavoriteApplier.apply(batch, detail: &detail, trip: favorite, date: scheduledDeparture)
        check(detail.departurePrediction?.value(at: now) == calls[0].expectedDeparture,
              "the favorite timeline displays the Transit departure prediction")
        check(detail.arrivalPrediction?.value(at: now) == calls[1].expectedArrival,
              "the favorite timeline displays the Transit arrival prediction")
        check(detail.departurePrediction?.updatedAt == collected && detail.arrivalPrediction?.updatedAt == collected,
              "favorite freshness uses collection time while sourceRecordedAt stays absent")
        check(detail.forecastUpdatedAt == collected && detail.forecastValidUntil == expiry,
              "favorite status retains the 60-second provider collection validity")
        check(detail.displayDepartureDelay == 2 && detail.displayArrivalDelay == 1,
              "the fresh favorite presents the real 122-second and 31-second deltas")
        check(detail.tracking == nil && detail.citywayJourneyId == 126646116,
              "Transit neither fabricates GPS nor replaces the persisted Cityway identity")
        check(detail.departurePrediction?.value(at: expiry.addingTimeInterval(-0.01)) != nil,
              "a prediction remains usable just before collection expiry")
        check(detail.departurePrediction?.value(at: expiry) == nil && detail.arrivalPrediction?.value(at: expiry) == nil,
              "both predictions disappear exactly at the 60-second collection boundary")
        check(batch.call(journeyID: 126646116, directionId: 0, stopID: "37076", stopOrder: 15,
                         aimedDate: scheduledDeparture, isArrival: false, at: expiry) == nil,
              "expired Transit cannot be readopted by the favorite matcher")
        let expired = detail.withoutRealtime(keepingPredictionsAt: expiry)
        check(expired.departurePrediction == nil && expired.arrivalPrediction == nil
                && expired.displayDepartureDelay == nil && expired.displayArrivalDelay == nil,
              "expired favorite timeline has neither prediction nor stale delay")
        check(expired.departureTime == departureTime && expired.arrivalTime == arrivalTime
                && expired.citywayJourneyId == 126646116,
              "expiration preserves the scheduled favorite and its course identity")
        check(calls.allSatisfy { $0.sourceRecordedAt == nil }, "displaying a favorite never invents an observation date")
    }

    static func testExactFavoriteOccurrence() {
        let batch = batch()
        check(batch.matches.count == 1, "fixture has real unique multistop provider match")
        check(batch.call(journeyID: 456, directionId: 0, stopID: "32121", stopOrder: 1,
                         aimedDate: aimed, isArrival: false, at: now)?.id == call(1).id, "correct course/direction/occurrence")
        check(batch.call(journeyID: 456, directionId: 1, stopID: "32121", stopOrder: 1,
                         aimedDate: aimed, isArrival: false, at: now) == nil, "other direction with same Cityway integer rejected")
        check(batch.call(journeyID: 456, directionId: 0, stopID: "32121", stopOrder: 3,
                         aimedDate: aimed, isArrival: false, at: now) == nil, "loop's later visit cannot supply earlier departure")
        check(batch.call(journeyID: 456, directionId: 0, stopID: "32121", stopOrder: nil,
                         aimedDate: aimed.addingTimeInterval(30), isArrival: false, at: now) == nil, "nearby aimed time rejected")
        check(batch.call(journeyID: 456, directionId: 0, stopID: "32121", stopOrder: 3,
                         aimedDate: aimed.addingTimeInterval(600), isArrival: true, at: now)?.id == call(3).id, "exact final loop arrival retained")
        check(batch.call(journeyID: 456, directionId: 0, stopID: "IDFM:22105", stopOrder: 1,
                         aimedDate: aimed, isArrival: false, at: now) == nil, "opaque provider quay ID is not a Cityway physical ID")
        let ambiguous = FavoriteTripIDFMRealtimeBatch(snapshot: batch.snapshot, schedules: [1: schedule(repeatedTime: true)], matches: batch.matches)
        check(ambiguous.call(journeyID: 456, directionId: 0, stopID: "32121", stopOrder: nil,
                             aimedDate: aimed, isArrival: false, at: now) == nil, "repeated stop and identical time require occurrence identity")
        check(batch.call(journeyID: 456, directionId: 0, stopID: "32121", stopOrder: 1,
                         aimedDate: aimed, isArrival: false, at: now.addingTimeInterval(60)) == nil, "batch rejected exactly at snapshot expiry")
        let stale = Self.batch(stale: true)
        check(stale.call(journeyID: 456, directionId: 0, stopID: "32121", stopOrder: 1,
                         aimedDate: aimed, isArrival: false, at: now) == nil, "fresh fetch cannot refresh old source observation")
    }

    static func testTransitDelayUsesDisplayedFavoriteTime() {
        let departure = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 60) * 60 + 300)
        let arrival = departure.addingTimeInterval(600)
        let stops = schedule().stops
        let dates = [1: departure, 2: departure.addingTimeInterval(300), 3: arrival]
        let cells = dates.mapValues { [456: CitywayScheduleCell(date: $0, displayTime: "", isCanceled: false, isDisrupted: false)] }
        let schedule = CitywayLineSchedule(direction: 1, directionName: "Terminus", stops: stops,
            trips: [CitywayScheduleTrip(id: 456, destination: "Terminus", firstDate: departure)], cells: cells)
        let calls = dates.mapValues { date -> IDFMPrimCall in
            let order = dates.first(where: { $0.value == date })!.key
            var value = call(order)
            value.source = .transit
            value.sourceRecordedAt = nil
            value.collectionFetchedAt = now.addingTimeInterval(-1)
            value.collectionExpiresAt = now.addingTimeInterval(59)
            value.aimedArrival = date.addingTimeInterval(60)
            value.aimedDeparture = date.addingTimeInterval(60)
            value.expectedArrival = date.addingTimeInterval(180)
            value.expectedDeparture = date.addingTimeInterval(180)
            return value
        }
        let snapshot = IDFMPrimSnapshot(calls: Array(calls.values), fetchedAt: now.addingTimeInterval(-1), expiresAt: now.addingTimeInterval(59))
        // The course resolver owns identity evidence. This test supplies its
        // already-established match to isolate the favorite presentation path.
        let match = IDFMPrimMatchedJourney(tripId: 456, direction: 1,
            journeyRef: "course", callsByStopOrder: calls)
        let batch = FavoriteTripIDFMRealtimeBatch(snapshot: snapshot, schedules: [1: schedule], matches: [match])
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Europe/Paris")
        formatter.dateFormat = "HH:mm:ss"
        var detail = FavoriteTripDetail(departureTime: formatter.string(from: departure), arrivalTime: formatter.string(from: arrival),
            departureStopSequence: 1, arrivalStopSequence: 3, route: nil, citywayJourneyId: 456)
        FavoriteApplier.apply(batch, detail: &detail, trip: trip, date: departure)
        check(calls[1]!.aimedDeparture!.timeIntervalSince(departure) == 60,
              "Transit planned departure differs by one minute from the displayed Cityway favorite")
        check(detail.departurePrediction?.expectedDate == departure.addingTimeInterval(180)
                && detail.arrivalPrediction?.expectedDate == arrival.addingTimeInterval(180),
              "different planned clocks do not rewrite the exact Transit prediction")
        check(detail.displayDepartureDelay == 3 && detail.displayArrivalDelay == 3,
              "favorite delay compares expected times with its displayed Cityway times, not Transit planned times")
        check(detail.effectiveDepartureTime == formatter.string(from: departure.addingTimeInterval(180))
                && detail.effectiveArrivalTime == formatter.string(from: arrival.addingTimeInterval(180)),
              "the favorite effective clock agrees with its displayed delay")
        check(detail.departureTime == formatter.string(from: departure) && detail.arrivalTime == formatter.string(from: arrival),
              "the saved theoretical clocks remain unchanged")
    }

    static func testFavoritePreservesSourceExpiry() {
        let calls = Dictionary(uniqueKeysWithValues: (1...3).map { order -> (Int, IDFMPrimCall) in
            var value = call(order)
            value.sourceRecordedAt = now.addingTimeInterval(order == 3 ? -105 : -110)
            return (order, value)
        })
        let snapshot = IDFMPrimSnapshot(calls: Array(calls.values), fetchedAt: now.addingTimeInterval(-1),
                                        expiresAt: now.addingTimeInterval(60))
        let batch = FavoriteTripIDFMRealtimeBatch(snapshot: snapshot, schedules: [1: schedule()],
            matches: [IDFMPrimMatchedJourney(tripId: 456, direction: 1, journeyRef: "course", callsByStopOrder: calls)])
        var detail = detail()
        FavoriteApplier.apply(batch, detail: &detail, trip: trip, date: now)
        let departureExpiry = now.addingTimeInterval(10)
        let arrivalExpiry = now.addingTimeInterval(15)
        check(detail.departurePrediction?.validUntil == departureExpiry && detail.arrivalPrediction?.validUntil == arrivalExpiry,
              "nearly-expired PRIM observations retain each source's own 120-second boundary")
        check(detail.forecastValidUntil == departureExpiry,
              "favorite status expires at the oldest source even when the proxy envelope is newer")
        check(detail.departurePrediction?.value(at: departureExpiry.addingTimeInterval(-0.01)) != nil
                && detail.departurePrediction?.value(at: departureExpiry) == nil,
              "departure prediction disappears exactly at source expiry, before the envelope expiry")
        check(detail.arrivalPrediction?.value(at: departureExpiry) != nil
                && detail.arrivalPrediction?.value(at: arrivalExpiry) == nil,
              "independent arrival freshness is preserved without extending it")
        let remaining = detail.withoutRealtime(keepingPredictionsAt: departureExpiry)
        check(remaining.departurePrediction == nil && remaining.arrivalPrediction != nil,
              "a timeline tick retains only the still-valid arrival prediction")
    }

    static func testProgressiveFavoriteUpdates() {
        func update(stamp: Date, offset: TimeInterval, orders: [Int] = [1, 2, 3], canceled: Bool = false) -> FavoriteTripIDFMRealtimeBatch {
            let calls = Dictionary(uniqueKeysWithValues: orders.map { order -> (Int, IDFMPrimCall) in
                var value = call(order, canceled: canceled)
                value.sourceRecordedAt = stamp
                value.expectedDeparture = value.aimedDeparture?.addingTimeInterval(offset)
                value.expectedArrival = value.aimedArrival?.addingTimeInterval(offset)
                return (order, value)
            })
            let snapshot = IDFMPrimSnapshot(calls: Array(calls.values), fetchedAt: now.addingTimeInterval(-1),
                                            expiresAt: now.addingTimeInterval(60))
            return FavoriteTripIDFMRealtimeBatch(snapshot: snapshot, schedules: [1: schedule()],
                matches: [IDFMPrimMatchedJourney(tripId: 456, direction: 1, journeyRef: "course", callsByStopOrder: calls)])
        }
        var detail = detail()
        let initial = update(stamp: now.addingTimeInterval(-10), offset: 120)
        FavoriteApplier.apply(initial, detail: &detail, trip: trip, date: now)
        let firstDeparture = detail.departurePrediction!.expectedDate
        let firstArrival = detail.arrivalPrediction!.expectedDate
        FavoriteApplier.apply(update(stamp: now.addingTimeInterval(-50), offset: 300),
                              detail: &detail, trip: trip, date: now)
        check(detail.departurePrediction?.expectedDate == firstDeparture
                && detail.arrivalPrediction?.expectedDate == firstArrival,
              "a slower provider's older snapshot cannot overwrite already published fresh forecasts")
        FavoriteApplier.apply(update(stamp: now.addingTimeInterval(-50), offset: 300, canceled: true),
                              detail: &detail, trip: trip, date: now)
        check(!detail.displayCancelled && detail.departurePrediction?.expectedDate == firstDeparture,
              "an older cancellation cannot erase newer live predictions")
        FavoriteApplier.apply(update(stamp: now.addingTimeInterval(-1), offset: 180, orders: [1, 2]),
                              detail: &detail, trip: trip, date: now)
        check(detail.departurePrediction?.expectedDate == firstDeparture.addingTimeInterval(60)
                && detail.arrivalPrediction?.expectedDate == firstArrival,
              "a partial route result publishes its departure immediately while retaining a fresh arrival")
        check(detail.arrivalPrediction?.updatedAt == now.addingTimeInterval(-10),
              "a partial update never refreshes the age of an untouched arrival")
        FavoriteApplier.apply(update(stamp: now, offset: 180, canceled: true),
                              detail: &detail, trip: trip, date: now)
        check(detail.displayCancelled && detail.departurePrediction == nil && detail.arrivalPrediction == nil,
              "a newer authenticated cancellation clears previously published predictions")
        FavoriteApplier.apply(update(stamp: now.addingTimeInterval(-1), offset: 180),
                              detail: &detail, trip: trip, date: now)
        check(detail.displayCancelled && detail.departurePrediction == nil,
              "a late prior update cannot revive a freshly canceled trip")
    }

    @MainActor
    static func testProgressiveFavoriteContextGuards() async {
        func receiver() -> FavoriteReceiver {
            let value = FavoriteReceiver()
            value.detailsDate = DateFormatter.shortDate.string(from: now)
            value.trackingServiceDate = now
            value.favoriteTrips = [trip]
            value.tripDetails = [trip.id: detail()]
            AuthStore.shared.currentUser = .init(id: "member")
            return value
        }
        let accepted = receiver()
        accepted.receive(batch(), trip: trip, detail: detail(), date: now)
        check(accepted.tripDetails[trip.id]?.departurePrediction != nil,
              "current favorite receives its progressive forecast immediately")
        let stopped = receiver()
        stopped.trackingEnabled = false
        stopped.receive(batch(), trip: trip, detail: detail(), date: now)
        check(stopped.tripDetails[trip.id]?.departurePrediction == nil, "inactive screen rejects a late update")
        let generation = receiver()
        generation.trackingGeneration = 2
        generation.receive(batch(), trip: trip, detail: detail(), date: now)
        check(generation.tripDetails[trip.id]?.departurePrediction == nil, "old tracking generation is rejected")
        let changedDate = receiver()
        changedDate.trackingServiceDate = now.addingTimeInterval(86_400)
        changedDate.receive(batch(), trip: trip, detail: detail(), date: now)
        check(changedDate.tripDetails[trip.id]?.departurePrediction == nil, "different selected date is rejected")
        let changedAccount = receiver()
        AuthStore.shared.currentUser = .init(id: "other-member")
        changedAccount.receive(batch(), trip: trip, detail: detail(), date: now)
        check(changedAccount.tripDetails[trip.id]?.departurePrediction == nil, "different signed-in member is rejected")
        let removed = receiver()
        removed.favoriteTrips = []
        removed.receive(batch(), trip: trip, detail: detail(), date: now)
        check(removed.tripDetails[trip.id]?.departurePrediction == nil, "a removed favorite cannot be revived")
        let changedTrip = receiver()
        changedTrip.tripDetails[trip.id]?.citywayJourneyId = 789
        changedTrip.receive(batch(), trip: trip, detail: detail(), date: now)
        check(changedTrip.tripDetails[trip.id]?.departurePrediction == nil, "a new resolved course rejects the old forecast")
        let cancelledTask = receiver()
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            cancelledTask.receive(batch(), trip: trip, detail: detail(), date: now)
        }
        await task.value
        check(cancelledTask.tripDetails[trip.id]?.departurePrediction == nil, "a canceled refresh cannot publish")
    }

    static func testApplyFreshPredictionsWithoutGPS() {
        let batch = batch()
        var detail = detail()
        FavoriteApplier.apply(batch, detail: &detail, trip: trip, date: now)
        check(detail.departurePrediction?.expectedDate == call(1).expectedDeparture, "exact departure forecast")
        check(detail.arrivalPrediction?.expectedDate == call(3).expectedArrival, "exact arrival forecast")
        check(detail.departurePrediction?.updatedAt == call(1).sourceRecordedAt && detail.arrivalPrediction?.updatedAt == call(3).sourceRecordedAt,
              "source observation timestamps preserved independently")
        check(detail.departurePrediction?.validUntil == batch.snapshot.expiresAt && detail.forecastValidUntil == batch.snapshot.expiresAt,
              "proxy expiry preserved on predictions and cancellation status")
        check(detail.departurePrediction?.value(at: now.addingTimeInterval(60)) == nil, "forecast cannot survive proxy expiry")
        check(detail.departureDelayMinutes == 2 && detail.arrivalDelayMinutes == 2, "forecast deltas agree with the displayed favorite clocks")
        check(detail.tracking == nil, "predictions never fabricate GPS or stops-before-departure")
        var wrongDirection = Self.detail()
        FavoriteApplier.apply(batch, detail: &wrongDirection,
            trip: FavoriteTrip(networkId: "IDFM", directionId: 1, departureStopId: "32121", arrivalStopId: "32121"), date: now)
        check(wrongDirection.departurePrediction == nil && wrongDirection.arrivalPrediction == nil, "wrong direction remains theoretical")
        var canceled = Self.detail()
        FavoriteApplier.apply(Self.batch(canceled: true), detail: &canceled, trip: trip, date: now)
        check(canceled.displayCancelled && canceled.departurePrediction == nil && canceled.arrivalPrediction == nil, "explicit fresh cancellation, no forecast invented")
        canceled.forecastValidUntil = Date().addingTimeInterval(-1)
        check(!canceled.displayCancelled, "expired cancellation is no longer displayed")
        let cleared = detail.withoutRealtime()
        check(cleared.departurePrediction == nil && cleared.arrivalPrediction == nil && cleared.forecastValidUntil == nil && cleared.tracking == nil,
              "error refresh clears all PRIM state")
        check(cleared.departureTime == "11:20:00" && cleared.arrivalTime == "11:30:00", "theoretical favorite remains intact")
    }

    static func testStationMinutePrecisionFavorite() {
        let areas = ["43191", "43169", "45873"]
        let stops = areas.enumerated().map { index, area in
            CitywayScheduleStop(id: 59078 + index, logicalId: nil,
                code: "IDFM:monomodalStopPlace:\(area)", name: "RER station", locality: nil,
                latitude: 48.9, longitude: 2.1, order: index + 1,
                isFirst: index == 0, isLast: index == 2)
        }
        let cells = Dictionary(uniqueKeysWithValues: stops.enumerated().map { index, stop in
            (stop.order, [456: CitywayScheduleCell(date: aimed.addingTimeInterval(Double(index) * 300),
                displayTime: "11:20", isCanceled: false, isDisrupted: false)])
        })
        let schedule = CitywayLineSchedule(direction: 1, directionName: "Torcy", stops: stops,
            trips: [CitywayScheduleTrip(id: 456, destination: "Torcy", firstDate: aimed)], cells: cells)
        let calls = areas.enumerated().map { index, area in
            let preciseAimed = aimed.addingTimeInterval(Double(index) * 300 + 10)
            return IDFMPrimCall(id: "rer|\(index)", journeyRef: "opaque-rer-course", lineRef: "STIF:Line::C01742:",
                stopRef: "STIF:StopArea:SP:\(area):", stopName: "RER station", destination: "Torcy",
                sourceRecordedAt: now.addingTimeInterval(-10), aimedArrival: preciseAimed,
                aimedDeparture: preciseAimed, expectedArrival: preciseAimed.addingTimeInterval(120),
                expectedDeparture: preciseAimed.addingTimeInterval(120), monitored: true)
        }
        let snapshot = IDFMPrimSnapshot(calls: calls, fetchedAt: now.addingTimeInterval(-1), expiresAt: now.addingTimeInterval(60))
        let matches = IDFMPrimMatcher.matches(snapshot: snapshot, routeId: "IDFM:C01742", schedules: [schedule], at: now)
        let batch = FavoriteTripIDFMRealtimeBatch(snapshot: snapshot, schedules: [1: schedule], matches: matches)
        check(matches.count == 1, "station codes and published minute precision identify the saved RER course")
        check(batch.call(journeyID: 456, directionId: 0, stopID: "59078", stopOrder: 1,
                         aimedDate: aimed, isArrival: false, at: now)?.id == calls[0].id,
              "favorite occurrence uses the Cityway minute while preserving PRIM seconds")
        var detail = Self.detail()
        let trip = FavoriteTrip(networkId: "IDFM", directionId: 0, departureStopId: "59078", arrivalStopId: "59080")
        FavoriteApplier.apply(batch, detail: &detail, trip: trip, date: now)
        check(detail.departurePrediction?.expectedDate == calls[0].expectedDeparture,
              "RER station departure prediction reaches the favorite card")
        check(detail.arrivalPrediction?.expectedDate == calls[2].expectedArrival,
              "RER station arrival prediction reaches the favorite card")
        check(detail.departureDelayMinutes == 2 && detail.arrivalDelayMinutes == 2,
              "RER favorite delay remains consistent with its displayed Cityway clocks while prediction seconds are preserved")
        check(detail.tracking == nil, "station predictions do not invent a vehicle position")
    }

    static func widget(_ display: WidgetTimeDisplay, expires: Date? = now.addingTimeInterval(20), observed: Date? = now.addingTimeInterval(-5)) -> WidgetDeparture {
        WidgetDeparture(networkId: "IDFM", tripId: "prim-journey", lineName: "1", direction: "La Défense", routeColorHex: "FFCC00",
                        timeDisplay: display, sortKey: 0, delayMinutes: 2, isOnTime: false,
                        effectiveDate: now.addingTimeInterval(600), clockString: "11:22",
                        realtimeObservedAt: observed, realtimeValidUntil: expires)
    }
    static func testWidgetExpiryBeforeSpecialStates() {
        for display in [WidgetTimeDisplay.cancelled(displayTime: "11:22", reason: nil), .skipped(displayTime: "11:22", reason: nil), .atStop, .clock("11:22")] {
            let value = widget(display)
            check(value.recomputed(at: now) != nil, "fresh special state stays visible")
            check(value.recomputed(at: now.addingTimeInterval(20)) == nil, "expiry precedes cancellation/skipped/at-stop early return")
        }
        let expiredSource = widget(.atStop, expires: now.addingTimeInterval(60), observed: now.addingTimeInterval(-121))
        check(expiredSource.recomputed(at: now) == nil, "recent proxy envelope cannot keep stale at-stop observation")
        let futureSource = widget(.cancelled(displayTime: "11:22", reason: nil), observed: now.addingTimeInterval(1))
        check(futureSource.recomputed(at: now) == nil, "future cancellation observation rejected")
        let updated = widget(.clock("11:22")).recomputed(at: now.addingTimeInterval(5))!
        check(updated.realtimeObservedAt == now.addingTimeInterval(-5) && updated.realtimeValidUntil == now.addingTimeInterval(20),
              "countdown recomputation never refreshes observation or expiry")
        check(updated.recomputed(at: now.addingTimeInterval(20)) == nil, "recomputed countdown also expires")
        let theoretical = WidgetDeparture(networkId: "OTHER", tripId: "theory", lineName: "2", direction: nil, routeColorHex: nil,
            timeDisplay: .clock("11:22"), sortKey: 0, delayMinutes: 0, isOnTime: false,
            effectiveDate: now.addingTimeInterval(600), clockString: "11:22")
        check(theoretical.recomputed(at: now.addingTimeInterval(120)) != nil, "unrelated theoretical widget remains unchanged")
    }

    static func testWidgetArrivalOnlyForecast() async {
        var arrival = call(1)
        arrival.aimedDeparture = nil
        arrival.expectedDeparture = nil
        arrival.aimedArrival = now.addingTimeInterval(180)
        arrival.expectedArrival = now.addingTimeInterval(300)
        let envelope = IDFMPrimSnapshot(calls: [arrival], fetchedAt: now.addingTimeInterval(-1), expiresAt: now.addingTimeInterval(50))
        await IDFMPrimService.shared.install(envelope)
        let values = await WidgetFetcher.fetch()
        check(values.count == 1 && values[0].effectiveDate == arrival.expectedArrival && values[0].delayMinutes == 2,
              "arrival-only PRIM forecast appears with its actual aimed/expected delta")
        check(values[0].lineName == "1" && values[0].routeColorHex == "FFCC00" && values[0].realtimeObservedAt == arrival.sourceRecordedAt,
              "widget preserves catalogue identity and original observation")
        arrival.aimedArrival = nil
        arrival.expectedArrival = Date().addingTimeInterval(15)
        await IDFMPrimService.shared.install(IDFMPrimSnapshot(calls: [arrival], fetchedAt: now.addingTimeInterval(-1), expiresAt: now.addingTimeInterval(50)))
        let imminent = await WidgetFetcher.fetch()
        check(imminent.first?.timeDisplay == .minutes(0) && imminent.first?.isOnTime == false,
              "15-second expected-only arrival cannot invent approaching, at-stop, or on-time status")
        check(imminent.first?.recomputed(at: now.addingTimeInterval(50)) == nil, "arrival-only widget expiry also survives countdown conversion")
        await IDFMPrimService.shared.install(nil)
        let offline = await WidgetFetcher.fetch()
        check(offline.isEmpty, "HTTP failure does not reuse stale PRIM departures")
    }
}

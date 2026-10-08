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
enum ForecastParser {
    // PRODUCTION_PARSER
}
enum Subject {
    // PRODUCTION_METHODS
}

@main struct FavoriteTripForecastBindingTests {
    static func main() throws {
        var count = 0
        func check(_ condition: Bool, _ reason: String) { precondition(condition, reason); count += 1 }
        let now = Date()
        let serviceDate = now
        let dep = FavoriteTripTrackingPolicy.scheduledDate("15:30:00", serviceDate: serviceDate)!
        let arr = FavoriteTripTrackingPolicy.scheduledDate("15:40:00", serviceDate: serviceDate)!
        let trip = FavoriteTrip()
        func detail() -> FavoriteTripDetail {
            FavoriteTripDetail(departureTime: "15:30:00", arrivalTime: "15:40:00",
                departureStopSequence: 10, arrivalStopSequence: 30, route: nil, citywayJourneyId: 55,
                citywayStopTimes: [.init(stopId: "1", stopSequence: 10), .init(stopId: "2", stopSequence: 30)],
                citywayDepartureStopSequence: 10)
        }
        func call(journey: Int = 55, stop: Int, name: String, order: Int, aimed: Date, expected: Date?, cancelled: Bool? = nil) -> FavoriteTripCitywayRealtimeCall {
            .init(journeyID: journey, directionId: 0, stopID: stop, stopName: name, stopOrder: order,
                  aimedDate: aimed, expectedDate: expected, isCancelled: cancelled)
        }
        let calls = [call(stop: 1, name: "Seuris", order: 10, aimed: dep, expected: dep.addingTimeInterval(180)),
                     call(stop: 2, name: "Collège Aubrac", order: 30, aimed: arr, expected: arr.addingTimeInterval(180))]
        func batch(_ rows: [FavoriteTripCitywayRealtimeCall], at: Date = now) -> FavoriteTripCitywayRealtimeBatch {
            .init(fetchedAt: at, callsByJourney: Dictionary(grouping: rows, by: \.journeyID))
        }
        let iso = ISO8601DateFormatter()
        func payload(journey: Int = 55, rows: [[String: Any]] = [], stamp: Date = now, coordinates: Bool = false) throws -> CitywaySDHVehiclePayload {
            var json: [String: Any] = ["VJourneyId": journey, "RecordedAtTime": String(Int(stamp.timeIntervalSince1970)),
                                       "VehicleAtStop": false, "StopTimeList": rows]
            if coordinates { json["Latitude"] = 49.3; json["Longitude"] = 2.6 }
            return try JSONDecoder().decode(CitywaySDHVehiclePayload.self, from: JSONSerialization.data(withJSONObject: json))
        }
        func sdhCall(stop: Int, name: String, aimed: Date, expected: Date?, monitored: Bool = true, cancelled: Bool = false) -> [String: Any] {
            var row: [String: Any] = ["StopPointId": stop, "StopPointName": name, "AimedTime": iso.string(from: aimed),
                                      "IsMonitored": monitored, "IsCancelled": cancelled]
            if let expected { row["ExpectedTime"] = iso.string(from: expected) }
            return row
        }

        var forecast = detail()
        Subject.applyCitywayPredictions(batch(calls), to: &forecast, trip: trip, date: serviceDate)
        check(forecast.departurePrediction?.value() == dep.addingTimeInterval(180), "REST forecast sets the actual 15:33 departure ETA")
        check(forecast.arrivalPrediction?.value() == arr.addingTimeInterval(180), "REST forecast sets the actual 15:43 arrival ETA")
        check(forecast.effectiveDepartureTime == "15:33:00" && forecast.effectiveArrivalTime == "15:43:00", "Displayed clocks both include the measured +3 minutes")
        check(forecast.departureDelayMinutes == 3 && forecast.arrivalDelayMinutes == 3 && forecast.tracking == nil, "Real forecast does not require a GPS tracking object")
        check(forecast.departurePrediction?.updatedAt == now && forecast.forecastUpdatedAt == now, "Forecast retrieval time is retained")
        var stale = detail()
        Subject.applyCitywayPredictions(batch(calls, at: now.addingTimeInterval(-180)), to: &stale, trip: trip, date: serviceDate)
        check(stale.departurePrediction == nil && stale.displayDepartureDelay == nil, "Expired forecast never updates clocks")
        var wrongJourney = detail(); wrongJourney.citywayJourneyId = 999
        Subject.applyCitywayPredictions(batch(calls), to: &wrongJourney, trip: trip, date: serviceDate)
        check(wrongJourney.departurePrediction == nil, "REST forecast cannot cross journey identity")
        var wrongStop = detail()
        Subject.applyCitywayPredictions(batch([call(stop: 999, name: "Seuris", order: 10, aimed: dep, expected: dep.addingTimeInterval(180))]), to: &wrongStop, trip: trip, date: serviceDate)
        check(wrongStop.departurePrediction == nil, "REST forecast cannot use a homonym when exact mapped stop differs")
        var noForecast = detail()
        Subject.applyCitywayPredictions(batch([call(stop: 1, name: "Seuris", order: 10, aimed: dep, expected: nil)]), to: &noForecast, trip: trip, date: serviceDate)
        check(noForecast.departurePrediction == nil && noForecast.effectiveDepartureTime == "15:30:00", "Theoretical-only call never fabricates an ETA")
        var restLoop = detail()
        Subject.applyCitywayPredictions(batch(calls + [call(stop: 1, name: "Seuris", order: 50,
            aimed: dep.addingTimeInterval(1800), expected: dep.addingTimeInterval(2400))]), to: &restLoop, trip: trip, date: serviceDate)
        check(restLoop.effectiveDepartureTime == "15:33:00", "REST binding passes the actual loop sequence to the forecast selector")

        let predictedSDH = try payload(rows: [
            sdhCall(stop: 1, name: "Seuris", aimed: dep, expected: dep.addingTimeInterval(180)),
            sdhCall(stop: 2, name: "Collège Aubrac", aimed: arr, expected: arr.addingTimeInterval(180))
        ])
        check(predictedSDH.toActiveVehiclePosition(networkId: "TOHM", routeId: "A1") == nil, "Fixture carries predictions without any GPS coordinates")
        var noGPS = detail()
        Subject.applyCityway(predictedSDH, to: &noGPS, trip: trip, date: serviceDate)
        check(noGPS.effectiveDepartureTime == "15:33:00" && noGPS.effectiveArrivalTime == "15:43:00", "SDH predictions without GPS update both clocks")
        var wrongSDHJourney = detail()
        Subject.applyCityway(try payload(journey: 99, rows: [sdhCall(stop: 1, name: "Seuris", aimed: dep, expected: dep.addingTimeInterval(180))]), to: &wrongSDHJourney, trip: trip, date: serviceDate)
        check(wrongSDHJourney.departurePrediction == nil && wrongSDHJourney.tracking == nil, "SDH cannot update a different saved journey")
        var wrongSDHStop = detail()
        Subject.applyCityway(try payload(rows: [sdhCall(stop: 999, name: "Seuris", aimed: dep, expected: dep.addingTimeInterval(180))]), to: &wrongSDHStop, trip: trip, date: serviceDate)
        check(wrongSDHStop.departurePrediction == nil, "SDH mapped identity outranks a matching stop name")
        var sdhLoop = detail()
        Subject.applyCityway(try payload(rows: [
            sdhCall(stop: 1, name: "Seuris", aimed: dep.addingTimeInterval(1800), expected: dep.addingTimeInterval(2400)),
            sdhCall(stop: 1, name: "Seuris", aimed: dep, expected: dep.addingTimeInterval(180))
        ]), to: &sdhLoop, trip: trip, date: serviceDate)
        check(sdhLoop.effectiveDepartureTime == "15:33:00", "SDH repeated stop selects exact scheduled passage instead of the first call")
        CitywayScheduleMapStore.mapping = [:]
        var unmapped = detail()
        Subject.applyCityway(predictedSDH, to: &unmapped, trip: trip, date: serviceDate)
        check(unmapped.effectiveDepartureTime == "15:33:00", "No-map SDH fallback accepts unique exact name plus aimed date")
        var neighborMinute = detail()
        Subject.applyCityway(try payload(rows: [sdhCall(stop: 1, name: "Seuris", aimed: dep.addingTimeInterval(60), expected: dep.addingTimeInterval(180))]), to: &neighborMinute, trip: trip, date: serviceDate)
        check(neighborMinute.departurePrediction == nil, "No-map SDH fallback rejects a neighboring passage minute")
        var neighborDay = detail()
        Subject.applyCityway(try payload(rows: [sdhCall(stop: 1, name: "Seuris", aimed: dep.addingTimeInterval(86400), expected: dep.addingTimeInterval(86580))]), to: &neighborDay, trip: trip, date: serviceDate)
        check(neighborDay.departurePrediction == nil, "Matching wall clock on another service day is not the saved passage")
        CitywayScheduleMapStore.mapping = ["gtfs-departure": [1], "gtfs-arrival": [2]]

        var gpsOnly = forecast
        let predictionStamp = now.addingTimeInterval(-70)
        gpsOnly.departurePrediction = .init(expectedDate: dep.addingTimeInterval(180), updatedAt: predictionStamp)
        gpsOnly.arrivalPrediction = .init(expectedDate: arr.addingTimeInterval(180), updatedAt: predictionStamp)
        Subject.applyCityway(try payload(coordinates: true), to: &gpsOnly, trip: trip, date: serviceDate)
        check(gpsOnly.effectiveDepartureTime == "15:33:00" && gpsOnly.effectiveArrivalTime == "15:43:00", "GPS-only event keeps both explicit forecasts")
        check(gpsOnly.departurePrediction?.updatedAt == predictionStamp && gpsOnly.arrivalPrediction?.updatedAt == predictionStamp, "Fresh GPS does not refresh either forecast timestamp")
        Subject.applyCityway(try payload(rows: [sdhCall(stop: 1, name: "Seuris", aimed: dep.addingTimeInterval(300), expected: nil)], coordinates: true), to: &gpsOnly, trip: trip, date: serviceDate)
        check(gpsOnly.departureDelayMinutes == 3 && gpsOnly.effectiveDepartureTime == "15:33:00", "SDH aimed-only update cannot recompute an existing forecast delay")
        Subject.applyCityway(try payload(rows: [sdhCall(stop: 1, name: "Seuris", aimed: dep, expected: dep.addingTimeInterval(600), monitored: false)]), to: &gpsOnly, trip: trip, date: serviceDate)
        check(gpsOnly.departurePrediction?.updatedAt == predictionStamp && gpsOnly.departureDelayMinutes == 3, "Unmonitored SDH call cannot replace or recalculate a forecast")
        var expired = forecast
        expired.departurePrediction = .init(expectedDate: dep.addingTimeInterval(180), updatedAt: now.addingTimeInterval(-180))
        expired.arrivalPrediction = .init(expectedDate: arr.addingTimeInterval(180), updatedAt: now.addingTimeInterval(-180))
        Subject.applyCityway(try payload(coordinates: true), to: &expired, trip: trip, date: serviceDate)
        check(expired.displayDepartureDelay == nil && expired.effectiveDepartureTime == "15:30:00" && expired.tracking?.expectedDeparture == nil, "Fresh GPS cannot resurrect an expired forecast")

        let kept = gpsOnly.withoutRealtime(keepingPredictionsAt: now)
        check(kept.departurePrediction?.updatedAt == predictionStamp && kept.effectiveDepartureTime == "15:33:00", "Refresh without new forecasts keeps still-fresh predictions without redating")
        let cleared = expired.withoutRealtime(keepingPredictionsAt: now)
        check(cleared.departurePrediction == nil && cleared.arrivalPrediction == nil, "Refresh clears expired forecasts")
        check(forecast.withoutRealtime().departurePrediction == nil, "Unconditional realtime reset still removes predictions")

        var cancelled = detail()
        Subject.applyCitywayPredictions(batch([call(stop: 1, name: "Seuris", order: 10, aimed: dep, expected: nil, cancelled: true)]), to: &cancelled, trip: trip, date: serviceDate)
        check(cancelled.displayCancelled && cancelled.departurePrediction == nil, "REST cancellation is visible even without an ETA")
        var sdhCancelled = detail()
        Subject.applyCityway(try payload(rows: [sdhCall(stop: 1, name: "Seuris", aimed: dep, expected: nil, cancelled: true)]), to: &sdhCancelled, trip: trip, date: serviceDate)
        check(sdhCancelled.displayCancelled, "SDH cancellation is visible without GPS")
        var manual = detail(); manual.manualStatus = "Retard signalé par le réseau : 10 min"; manual.departureDelayMinutes = 10
        Subject.applyCitywayPredictions(batch(calls), to: &manual, trip: trip, date: serviceDate)
        Subject.applyCityway(predictedSDH, to: &manual, trip: trip, date: serviceDate)
        check(manual.departurePrediction == nil && manual.departureDelayMinutes == 10 && manual.effectiveDepartureTime == "15:40:00", "Explicit manual status remains authoritative")
        // A2 réelle : la map datée GTFS 2655 pointait le VJ absent 125793805,
        // tandis que le favori conservait le VJ 126785654 publié à 16:10/16:14.
        // Aucun compte ni coordonnée de véhicule dans cette fixture opérateur.
        let actualA2 = """
        {"stopHours":[
          {"order":8,"stop":{"id":64441,"name":"Marie Bray","isTimeout":true},"hours":[
            {"dateTime":"2026-09-25T16:10:00","realDateTime":"2026-09-25T16:10:00","destination":{"id":10065667,"vehicleJourneyId":126785654},"isCanceled":false}]},
          {"order":12,"stop":{"id":64451,"name":"Collège Aubrac","isTimeout":true},"hours":[
            {"dateTime":"2026-09-25T16:14:00","realDateTime":"2026-09-25T16:14:00","destination":{"id":10065667,"vehicleJourneyId":126785654},"isCanceled":false}]}]}
        """
        let actualDay = FavoriteTripCreationClock.parseLocalISO("2026-09-25T00:00:00")!
        let actualRows = try ForecastParser.parse(data: Data(actualA2.utf8), directionId: 0, serviceDate: actualDay)
        let actualBatch = batch(actualRows)
        var actualTrip = trip
        actualTrip.routeId = "A2"
        actualTrip.departureStopId = "64441"
        actualTrip.departureStopName = "Marie Bray"
        actualTrip.arrivalStopId = "64451"
        actualTrip.scheduledDepartureTime = "16:10:00"
        actualTrip.scheduledArrivalTime = "16:14:00"
        CitywayScheduleMapStore.mapping = [:]
        var actualDetail = FavoriteTripDetail(departureTime: "16:10:00", arrivalTime: "16:14:00",
            departureStopSequence: 8, arrivalStopSequence: 12, route: nil, citywayJourneyId: 125793805,
            citywayDepartureStopSequence: 8)
        Subject.applyCitywayPredictions(actualBatch, to: &actualDetail, trip: actualTrip, date: actualDay)
        check(actualDetail.departurePrediction == nil && actualDetail.arrivalPrediction == nil,
              "Real A2 stale mapping reproduces both missing forecasts despite valid REST predictions")
        check(actualDetail.displayDepartureDelay == nil && actualDetail.forecastUpdatedAt == nil,
              "Missing journey never borrows another course predictions or creates realtime status")
        actualDetail.citywayJourneyId = 126785654
        Subject.applyCitywayPredictions(actualBatch, to: &actualDetail, trip: actualTrip, date: actualDay)
        check(actualDetail.departurePrediction?.value() == FavoriteTripCreationClock.parseLocalISO("2026-09-25T16:10:00")
                && actualDetail.arrivalPrediction?.value() == FavoriteTripCreationClock.parseLocalISO("2026-09-25T16:14:00"),
              "Validated real journey restores both actual predictions without any stop map")
        check(actualDetail.displayDepartureDelay == 0 && actualDetail.displayArrivalDelay == 0,
              "Explicit on-time predictions restore both realtime clocks, not an invented zero delay")
        check(actualDetail.tracking == nil && actualDetail.forecastUpdatedAt == now,
              "A2 REST forecasts display without GPS and retain their own retrieval stamp")
        print("Favorite trip forecast binding: \(count) regression checks passed")
    }
}

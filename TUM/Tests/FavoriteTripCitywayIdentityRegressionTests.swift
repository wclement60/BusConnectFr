import Foundation

enum GTFSAppSource {
    static func resolve(networkId: String) async throws -> Bool {
        if networkId == "API-unknown" { throw URLError(.notConnectedToInternet) }
        return networkId.hasPrefix("API")
    }
    // EXTRACTED_GTFS_TIME
}
@MainActor final class GTFSAppDataService {
    struct Trip { let tripId: String; let routeId: String; let tripHeadsign: String? }
    static let shared = GTFSAppDataService()
    var missing = false
    var failure = false
    var runs = true
    var routeID = "route:07"
    var queries: [(String, String)] = []
    var rows: [StopTimeEntry] = []
    func lookupTrip(networkId: String, tripId: String) async throws -> Trip? {
        queries.append((networkId, tripId))
        if failure { throw URLError(.timedOut) }
        return missing ? nil : Trip(tripId: tripId, routeId: routeID, tripHeadsign: "Nouveau terminus")
    }
    func tripRunsOnDate(networkId: String, tripId: String, date: Date) async throws -> Bool {
        queries.append((networkId, tripId))
        if failure || missing { throw URLError(.resourceUnavailable) }
        return runs
    }
    func tripStopTimes(networkId: String, tripId: String) async throws -> [StopTimeEntry] {
        queries.append((networkId, tripId)); return rows
    }
}

struct Color {
    static let blue = Color()
    static let white = Color()
    init() {}
    init?(hex: String) {}
    func darken(by value: Double) -> Color { self }
    var readableTextColor: Color { self }
}
// EXTRACTED_MODELS

struct BusRoute { let networkId: String; let routeId: String; var routeShortName: String? = nil }
enum IDFMTransportSource { static func matches(_ id: String) -> Bool { id == "IDFM" } }
// Native IDFM expected-only identities have their own regression runner. This
// fixture covers legacy Cityway and published GTFS identities only.
enum IDFMGTFSNativeSchedule {
    struct Identity { let serviceDay: String }
    struct Stop { let order: Int }
    static func parseFavoriteID(_ value: String) -> Identity? { nil }
    static func parseFavoriteStopID(_ value: String) -> Stop? { nil }
}
enum IDFMPrimSnapshot {
    enum OfficialJourneyIdentity {
        static func serviceDay(for date: Date) -> String { FavoriteTripCreationClock.dayKey(date) }
    }
}
enum FavoriteTripIDFMRealtimeService {
    static func nativePredictions(routeId: String) async throws -> Int { fatalError("Unexpected native IDFM branch") }
}
struct IDFMStopMetadata { let stopName: String? }
@MainActor final class IDFMTransportService {
    static let shared = IDFMTransportService()
    var stops: [String: IDFMStopMetadata] = [:]
    var names: [Int: String] = [:]
    var stopQueries: [[String]] = []
    func stopMetadata(ids: [String]) async -> [String: IDFMStopMetadata] {
        stopQueries.append(ids)
        return stops.filter { ids.contains($0.key) }
    }
    func directionNames(routeId: String) async throws -> [Int: String] { names }
}
// EXTRACTED_CREATION_MODELS
// EXTRACTED_FORECAST_TYPES
enum ForecastParser {
    // EXTRACTED_FORECAST_PARSER
}
enum ForecastSubject {
    // EXTRACTED_FORECAST_APPLY
}
enum CitywaySDHTimelineAnchor {
    static func normalizeStopName(_ value: String) -> String { value.lowercased() }
}

@MainActor enum Fixture {
    static var rows: [StopTimeEntry] = []
    static var route: BusRoute? = BusRoute(networkId: "AXO", routeId: "A2")
    static var resolvedTripId: String?
    static var fallbackCalls = 0
    static var transportReads = 0
    static func reset() {
        rows = []; route = BusRoute(networkId: "AXO", routeId: "A2")
        resolvedTripId = nil; fallbackCalls = 0; transportReads = 0
        CitywayScheduleMapStore.journey = nil; CitywayScheduleMapStore.queries = []
        CitywayScheduleMapStore.stops = [:]
        FavoriteTripCreationService.shared.published = [:]
        FavoriteTripCreationService.shared.queries = []
        FavoriteTripCreationService.shared.fails = false
        IDFMTransportService.shared.stops = [:]
        IDFMTransportService.shared.names = [:]
        IDFMTransportService.shared.stopQueries = []
        SupabaseService.shared.responses = [
            "trips": "[{\"service_id\":\"S\"}]",
            "calendar_dates": "[]",
            "calendar": "[{\"monday\":true,\"tuesday\":true,\"wednesday\":true,\"thursday\":true,\"friday\":true,\"saturday\":true,\"sunday\":true,\"start_date\":\"20260101\",\"end_date\":\"20261231\"}]"
        ]
        SupabaseService.shared.queries = []
    }
}
enum CitywayScheduleMapStore {
    static var journey: Int?
    static var queries: [(String, String, Date)] = []
    static var stops: [Int: String] = [:]
    static func vJourneyId(networkId: String, tripId: String, date: Date) async -> Int? {
        queries.append((networkId, tripId, date))
        return journey
    }
    static func preloadStopMap(networkId: String) async {}
    static func cachedStopId(networkId: String, citywayStopId: Int) -> String? { stops[citywayStopId] }
    static func cachedCitywayStopIds(networkId: String, stopId: String) -> [Int] {
        stops.filter { $0.value == stopId }.map(\.key)
    }
}
@MainActor final class FavoriteTripCreationService {
    static let shared = FavoriteTripCreationService()
    var published: [Int: FavoriteTripPublishedCitywayTrip] = [:]
    var queries: [(String, String, Date, [Int])] = []
    var fails = false
    func resolvePublishedCitywayTrip(route: BusRoute, date: Date, journeyIDs: [Int], segment: FavoriteTripCitywaySavedSegment) async throws -> FavoriteTripPublishedCitywaySegment? {
        queries.append((route.networkId, route.routeId, date, journeyIDs))
        if fails { throw URLError(.timedOut) }
        return try Self.resolvePublishedCitywaySegment(in: Array(published.values), date: date, journeyIDs: journeyIDs, segment: segment)
    }
    // EXTRACTED_CREATION_METHODS

}
@MainActor final class SupabaseService {
    static let shared = SupabaseService()
    var responses: [String: String] = [:]
    var queries: [(String, [String: String])] = []
    func fetch<T: Decodable>(from table: String, query: [String: String], select: String, limit: Int) async throws -> [T] {
        queries.append((table, query))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([T].self, from: Data((responses[table] ?? "[]").utf8))
    }
    static func clocksMatch(_ lhs: String, _ rhs: String) -> Bool { lhs == rhs }
}
@MainActor final class BusScheduleService {
    static let shared = BusScheduleService()
    func supportsStorage(networkId: String) async -> Bool { false }
    func tripRunsOnDate(networkId: String, tripId: String, stopId: String, date: Date, screen: String) async -> Bool? { nil }
}

@MainActor final class MyTripsViewModel {
    static func applyIDFMNativePredictions(_ batch: Int, to detail: inout FavoriteTripDetail, trip: FavoriteTrip, date: Date) {
        fatalError("Unexpected native IDFM branch")
    }
    static func resolveStoredTripId(_ trip: FavoriteTrip, date: Date) async -> String {
        Fixture.transportReads += 1
        return Fixture.resolvedTripId ?? trip.tripId
    }
    static func fetchRoute(for trip: FavoriteTrip) async -> BusRoute? { Fixture.route }
    static func loadTripStopTimes(networkId: String, tripId: String, routeId: String?) async -> [StopTimeEntry] {
        Fixture.transportReads += 1
        return Fixture.rows
    }
    static func fetchCitywayTimes(for trip: FavoriteTrip, date: Date, departureClock: String?) async -> (departure: String?, arrival: String?)? {
        Fixture.fallbackCalls += 1
        return nil
    }
    static func stopIdsMatch(_ lhs: String?, _ rhs: String) -> Bool { lhs == rhs }
    // EXTRACTED_METHODS
}

private func favorite(tripId: String = "gtfs-trip", journey: Int? = 125793055,
                      departure: String = "BOARD", arrival: String = "END") -> FavoriteTrip {
    FavoriteTrip(networkId: "AXO", tripId: tripId, routeId: "A2", routeShortName: "A2",
        routeColor: nil, routeTextColor: nil, tripHeadsign: "Collège Aubrac",
        departureStopId: departure, departureStopName: "Jean de La Fontaine",
        arrivalStopId: arrival, arrivalStopName: "Collège Aubrac", directionId: 0,
        citywayVjourneyId: journey, scheduledDepartureTime: "15:14:00", scheduledArrivalTime: "15:16:00", createdAt: nil)
}
private func stop(_ id: String, _ sequence: Int, _ time: String, _ name: String) -> StopTimeEntry {
    StopTimeEntry(stopId: id, arrivalTime: time, departureTime: time, stopSequence: sequence,
                  stops: StopInfo(stopId: id, stopName: name, city: nil, stopDesc: nil, stopLat: nil, stopLon: nil))
}
private func published(_ journey: Int, _ rows: [StopTimeEntry] = []) -> FavoriteTripPublishedCitywayTrip {
    FavoriteTripPublishedCitywayTrip(departure: .init(tripId: String(journey), directionId: 0, headsign: "Collège Aubrac",
        departureTime: "15:14:00", departureDate: Date(), citywayVjourneyId: journey, source: .cityway), stopTimes: rows.isEmpty ? [
            stop("101", 10, "15:14:00", "Jean de La Fontaine"), stop("102", 30, "15:16:00", "Collège Aubrac")
        ] : rows)
}

@main struct FavoriteTripCitywayIdentityRegressionTests {
    @MainActor static func main() async throws {
        var checks = 0
        func check(_ value: Bool, _ message: String) { checks += 1; precondition(value, message) }
        let date = ISO8601DateFormatter().date(from: "2026-09-25T12:00:00Z")!
        Fixture.reset()
        let oldHash = favorite()
        check(await MyTripsViewModel.citywayLineRunsOnDate(for: oldHash, date: date) == nil,
              "Absence of an old GTFS map hash in Cityway is unknown, never negative service evidence")
        check(await MyTripsViewModel.tripRunsOnDate(oldHash, date: date),
              "An old map hash must not hide a course confirmed by its active GTFS calendar")
        check(SupabaseService.shared.queries.contains { $0.0 == "calendar" }, "The real GTFS calendar remains reachable")
        SupabaseService.shared.responses["calendar_dates"] = "[{\"exception_type\":2}]"
        check(!(await MyTripsViewModel.tripRunsOnDate(oldHash, date: date)),
              "Removing the hash false-negative does not ignore an actual GTFS exclusion")

        Fixture.reset()
        CitywayScheduleMapStore.journey = 456
        FavoriteTripCreationService.shared.published[456] = published(456)
        FavoriteTripCreationService.shared.published[125793055] = published(125793055)
        check(await MyTripsViewModel.citywayLineRunsOnDate(for: oldHash, date: date) == true,
              "The mapped journey published on this service date confirms presence")
        check(FavoriteTripCreationService.shared.queries.last?.3 == [456, 125793055], "Dated mapping has priority over an old stored ID")
        check(CitywayScheduleMapStore.queries.allSatisfy { $0.0 == "AXO" && $0.1 == "gtfs-trip" && $0.2 == date },
              "Journey mapping requests use the favorite's exact network, trip and selected day")
        Fixture.rows = [stop("BOARD", 10, "15:14:00", "Jean de La Fontaine"), stop("END", 30, "15:16:00", "Collège Aubrac")]
        let mapped = await MyTripsViewModel.fetchDetail(for: oldHash, date: date, route: Fixture.route)!
        check(mapped.citywayJourneyId == 456, "Realtime details subscribe using today's journey, not the old hash")
        check(mapped.departureStopSequence == 10 && mapped.arrivalStopSequence == 30,
              "Canonical GTFS boarding occurrences are preserved")

        Fixture.reset()
        let unverified = await MyTripsViewModel.fetchDetail(for: oldHash, date: date, route: Fixture.route)!
        check(unverified.citywayJourneyId == nil, "An unverified saved integer cannot bind live vehicles")
        check(unverified.departureTime == "15:14:00" && unverified.arrivalTime == "15:16:00",
              "Saved clocks remain visible while identities are unavailable")
        FavoriteTripCreationService.shared.fails = true
        check(await MyTripsViewModel.citywayLineRunsOnDate(for: oldHash, date: date) == nil,
              "A transport failure cannot say a favorite does not run")
        Fixture.route = nil
        check(await MyTripsViewModel.citywayLineRunsOnDate(for: oldHash, date: date) == nil,
              "An unresolved line is unknown rather than a negative calendar result")

        Fixture.reset()
        FavoriteTripCreationService.shared.published[123] = published(123, [
            stop("101", 10, "15:14:00", "Jean de La Fontaine"), stop("102", 30, "15:16:00", "Collège Aubrac")
        ])
        CitywayScheduleMapStore.stops = [101: "BOARD", 102: "END"]
        let legacy = favorite(tripId: "123", journey: nil, departure: "101", arrival: "102")
        let raw = await MyTripsViewModel.fetchDetail(for: legacy, date: date, route: Fixture.route)!
        check(raw.citywayJourneyId == 123, "A raw legacy Cityway ID is accepted only after confirmation in the dated grid")
        check(raw.stopTimes.map(\.stopId) == ["BOARD", "END"] && raw.resolvedDepartureStopId == "BOARD"
              && raw.resolvedArrivalStopId == "END", "Published raw calls and saved raw endpoints share canonical mapped stop identities")
        check(raw.departureStopSequence == 10 && raw.arrivalStopSequence == 30,
              "Published calls supply complete occurrence ranks even when GTFS rows are missing")
        check(raw.citywayStopTimes.map(\.stopId) == ["101", "102"] && raw.citywayDepartureStopSequence == 10,
              "Raw operator calls and their boarding rank remain available alongside mapped GTFS identities")
        CitywayScheduleMapStore.stops = [:]
        let unmapped = await MyTripsViewModel.fetchDetail(for: legacy, date: date, route: Fixture.route)!
        check(unmapped.stopTimes.map(\.stopId) == ["101", "102"] && unmapped.resolvedDepartureStopId == "101",
              "No stop map preserves consistent raw Cityway identities rather than inventing IDs")
        check(unmapped.citywayDepartureStopSequence == 10,
              "An exact raw boarding ID supplies its rank without any GTFS mapping")

        Fixture.reset()
        Fixture.rows = [stop("101", 10, "15:14:00", "Jean de La Fontaine"), stop("102", 30, "15:16:00", "Collège Aubrac")]
        CitywayScheduleMapStore.stops = [101: "OTHER-BOARD", 102: "OTHER-END"]
        let numericGTFS = await MyTripsViewModel.fetchDetail(
            for: favorite(departure: "101", arrival: "102"), date: date, route: Fixture.route
        )!
        check(numericGTFS.resolvedDepartureStopId == "101" && numericGTFS.resolvedArrivalStopId == "102",
              "An exact GTFS numeric stop ID wins over an unrelated Cityway numeric alias")
        check(numericGTFS.departureStopSequence == 10 && numericGTFS.arrivalStopSequence == 30,
              "Numeric identity preservation binds the actual GTFS occurrences")

        let loopCalls = [stop("101", 10, "15:14:00", "Jean de La Fontaine"),
                         stop("102", 30, "15:16:00", "Collège Aubrac"),
                         stop("101", 50, "15:25:00", "Jean de La Fontaine")]
        CitywayScheduleMapStore.stops = [:]
        check(MyTripsViewModel.citywayDepartureSequence(in: loopCalls, trip: legacy) == 10,
              "Repeated raw boarding stops are disambiguated using the saved service clock")
        let ambiguousCalls = loopCalls + [stop("101", 70, "15:14:00", "Jean de La Fontaine")]
        check(MyTripsViewModel.citywayDepartureSequence(in: ambiguousCalls, trip: legacy) == nil,
              "Repeated IDs at the same clock never invent a boarding rank")
        let numericBoarding = favorite(departure: "101", arrival: "102")
        let collision = [stop("101", 10, "15:10:00", "Autre arrêt"),
                         stop("500", 30, "15:14:00", "Jean de La Fontaine")]
        check(MyTripsViewModel.citywayDepartureSequence(in: collision, trip: numericBoarding) == 30,
              "A GTFS numeric ID collision cannot override the unique Cityway boarding call confirmed by name and clock")
        check(MyTripsViewModel.citywayDepartureSequence(in: [collision[0]], trip: numericBoarding) == nil,
              "A matching raw number with another stop name never invents a boarding rank")
        check(MyTripsViewModel.citywayDepartureSequence(
            in: [stop("101", 10, "15:10:00", "Jean de La Fontaine")], trip: numericBoarding
        ) == nil, "A matching raw number and name at a different saved clock remain unverified")
        check(MyTripsViewModel.citywayDepartureSequence(
            in: collision + [stop("600", 50, "15:14:00", "Jean de La Fontaine")], trip: numericBoarding
        ) == nil, "Ambiguous name-and-clock fallback cannot choose an arbitrary Cityway boarding call")
        // Public operator response captured on 2026-09-25, without account data.
        // Run the actual parser -> segment resolver -> fetchDetail -> forecast merge.
        Fixture.reset()
        let realData = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let parsed = try FavoriteTripCreationService.citywayDepartures(data: realData, direction: 0, date: date)
        let publishedTrips = parsed.0.departures.map {
            FavoriteTripPublishedCitywayTrip(departure: $0, stopTimes: parsed.1[$0.id]!)
        }
        for value in publishedTrips {
            FavoriteTripCreationService.shared.published[value.departure.citywayVjourneyId!] = value
        }
        check(!publishedTrips.contains { $0.departure.citywayVjourneyId == 125793805 },
              "Real dated mapping 2655 -> 125793805 is absent from actual A2 publication")
        Fixture.route = BusRoute(networkId: "TOHM", routeId: "A2")
        Fixture.rows = [stop("PSMMBR1", 8, "16:10:00", "Marie Bray"), stop("PSMCOA1", 12, "16:14:00", "Collège Aubrac")]
        CitywayScheduleMapStore.journey = 125793805
        func actualFavorite(journey: Int? = 126785654, departureTime: String? = "16:10:00", arrivalTime: String? = "16:14:00") -> FavoriteTrip {
            FavoriteTrip(networkId: "TOHM", tripId: "2655", routeId: "A2", routeShortName: "A2",
                routeColor: nil, routeTextColor: nil, tripHeadsign: "Collège Aubrac",
                departureStopId: "PSMMBR1", departureStopName: "Marie Bray",
                arrivalStopId: "PSMCOA1", arrivalStopName: "Collège Aubrac", directionId: 0,
                citywayVjourneyId: journey, scheduledDepartureTime: departureTime, scheduledArrivalTime: arrivalTime, createdAt: nil)
        }
        let actual = actualFavorite()
        var actualDetail = await MyTripsViewModel.fetchDetail(for: actual, date: date, route: Fixture.route)!
        check(actualDetail.citywayJourneyId == 126785654 && actualDetail.citywayDepartureStopSequence == 8,
              "Real favorite 2655 binds saved VJ126785654 after rejecting stale dated VJ125793805")
        check(actualDetail.citywayStopTimes.contains { $0.stopId == "64441" && $0.stopSequence == 8 }
              && actualDetail.citywayStopTimes.contains { $0.stopId == "64451" && $0.stopSequence == 12 },
              "Validated A2 detail contains actual raw Cityway boarding and arrival calls with no stop map")
        check(await MyTripsViewModel.citywayLineRunsOnDate(for: actual, date: date) == true,
              "Calendar uses the same validated published segment as realtime details")
        let realCalls = try ForecastParser.parse(data: realData, directionId: 0, serviceDate: date)
        let realBatch = FavoriteTripCitywayRealtimeBatch(fetchedAt: Date(), callsByJourney: Dictionary(grouping: realCalls, by: \.journeyID))
        ForecastSubject.applyCitywayPredictions(realBatch, to: &actualDetail, trip: actual, date: date)
        check(actualDetail.departurePrediction?.value() == FavoriteTripCreationClock.date("16:10:00", on: date)
              && actualDetail.arrivalPrediction?.value() == FavoriteTripCreationClock.date("16:14:00", on: date),
              "Actual A2 API predictions reach both favorite endpoints without assigning a journey ID in the test")
        check(actualDetail.displayDepartureDelay == 0 && actualDetail.displayArrivalDelay == 0 && actualDetail.tracking == nil,
              "On-time actual predictions are recognized as realtime even without a GPS position")
        let oldSaved = await MyTripsViewModel.fetchDetail(for: actualFavorite(journey: 125793805), date: date, route: Fixture.route)!
        check(oldSaved.citywayJourneyId == 126785654,
              "Two stale journey IDs recover only through the unique exact two-stop/two-clock segment")
        let noSavedClocks = await MyTripsViewModel.fetchDetail(
            for: actualFavorite(departureTime: nil, arrivalTime: nil), date: date, route: Fixture.route)!
        check(noSavedClocks.citywayJourneyId == 126785654,
              "Legacy favorite without saved clocks validates against its exact GTFS calls")
        let wrongArrival = await MyTripsViewModel.fetchDetail(for: actualFavorite(arrivalTime: "16:15:00"), date: date, route: Fixture.route)!
        check(wrongArrival.citywayJourneyId == nil, "Neither preferred identity nor fallback accepts a neighboring arrival minute")

        let segment = FavoriteTripCitywaySavedSegment(directionId: 0, departureStopIDs: [], arrivalStopIDs: [],
            departureName: "Marie Bray", arrivalName: "Collège Aubrac", departureTime: "16:10", arrivalTime: "16:14")
        let actualPublished = publishedTrips.first { $0.departure.citywayVjourneyId == 126785654 }!
        let duplicate = FavoriteTripPublishedCitywayTrip(departure: .init(tripId: "999", directionId: 0,
            headsign: actualPublished.departure.headsign, departureTime: actualPublished.departure.departureTime,
            departureDate: actualPublished.departure.departureDate, citywayVjourneyId: 999, source: .cityway),
            stopTimes: actualPublished.stopTimes)
        do {
            _ = try FavoriteTripCreationService.resolvePublishedCitywaySegment(in: publishedTrips + [duplicate], date: date,
                journeyIDs: [125793805], segment: segment)
            fatalError("Ambiguous identical service must not select one of two vehicles")
        } catch FavoriteTripCreationError.ambiguousIdentifier { checks += 1 }
        do {
            _ = try FavoriteTripCreationService.resolvePublishedCitywaySegment(in: [actualPublished, actualPublished], date: date,
                journeyIDs: [126785654], segment: segment)
            fatalError("Duplicated raw journey ID must not select the first record")
        } catch FavoriteTripCreationError.ambiguousIdentifier { checks += 1 }
        let opposite = FavoriteTripCitywaySavedSegment(directionId: 1, departureStopIDs: [], arrivalStopIDs: [],
            departureName: "Marie Bray", arrivalName: "Collège Aubrac", departureTime: "16:10:00", arrivalTime: "16:14:00")
        check(try FavoriteTripCreationService.resolvePublishedCitywaySegment(in: publishedTrips, date: date,
            journeyIDs: [126785654], segment: opposite) == nil, "Exact stop clocks in a different direction do not validate a favorite")
        let wrongMappedStops = FavoriteTripCitywaySavedSegment(directionId: 0, departureStopIDs: [999], arrivalStopIDs: [64451],
            departureName: "Marie Bray", arrivalName: "Collège Aubrac", departureTime: "16:10:00", arrivalTime: "16:14:00")
        check(try FavoriteTripCreationService.resolvePublishedCitywaySegment(in: publishedTrips, date: date,
            journeyIDs: [126785654], segment: wrongMappedStops) == nil, "Known mapped stop identity cannot fall through to a homonym")
        let midnight = published(88, [stop("1", 1, "23:50:00", "Jean de La Fontaine"), stop("2", 2, "24:10:00", "Collège Aubrac")])
        let midnightSegment = FavoriteTripCitywaySavedSegment(directionId: 0, departureStopIDs: [], arrivalStopIDs: [],
            departureName: "Jean de La Fontaine", arrivalName: "Collège Aubrac", departureTime: "23:50:00", arrivalTime: "00:10:00")
        check(try FavoriteTripCreationService.resolvePublishedCitywaySegment(in: [midnight], date: date,
            journeyIDs: [88], segment: midnightSegment)?.arrival.arrivalTime == "24:10:00",
            "Legacy arrival clocks after midnight validate the actual next-day service call")
        Fixture.reset()
        Fixture.route = BusRoute(networkId: "IDFM", routeId: "IDFM:C01371", routeShortName: "1 API")
        let idfm = FavoriteTrip(networkId: "IDFM", tripId: "999", routeId: "IDFM:C01371", routeShortName: "1",
            routeColor: nil, routeTextColor: nil, tripHeadsign: "Terminus",
            departureStopId: "101", departureStopName: "Ancien nom du départ",
            arrivalStopId: "102", arrivalStopName: "Ancien nom de l’arrivée", directionId: 0,
            citywayVjourneyId: 999, scheduledDepartureTime: "15:14:00", scheduledArrivalTime: "15:16:00", createdAt: nil)
        FavoriteTripCreationService.shared.published[456] = published(456, [
            stop("101", 10, "15:14:00", "Nouveau nom du départ"),
            stop("102", 20, "15:16:00", "Nouveau nom de l’arrivée")
        ])
        CitywayScheduleMapStore.stops = [101: "unrelated-gtfs-stop", 102: "other-gtfs-stop"]
        let idfmDetail = await MyTripsViewModel.fetchDetail(for: idfm, date: date, route: Fixture.route)!
        check(idfmDetail.departureTime == "15:14:00" && idfmDetail.stopTimes.map(\.stopId) == ["101", "102"],
              "IDFM resolves exact raw stops despite renamed stations and unrelated GTFS aliases")
        check(idfmDetail.citywayJourneyId == 456 && idfmDetail.scheduleNotice == nil
              && idfmDetail.departurePrediction == nil && idfmDetail.arrivalPrediction == nil,
              "IDFM keeps the verified published course for later strict PRIM matching without inventing realtime")
        let refreshedMetadata = FavoriteTripCardMetadata(trip: idfm, detail: idfmDetail)
        check(refreshedMetadata.lineName == "1 API" && refreshedMetadata.headsign == "Collège Aubrac",
              "IDFM card uses the current API line label and published journey terminus")
        check(refreshedMetadata.departureStopName == "Nouveau nom du départ"
              && refreshedMetadata.arrivalStopName == "Nouveau nom de l’arrivée",
              "IDFM card displays current names for its exact raw stop identities")
        check(IDFMTransportService.shared.stopQueries.isEmpty,
              "Published stop metadata does not trigger a redundant stop API request")
        check(idfm.tripId == "999" && idfm.routeShortName == "1" && idfm.departureStopName == "Ancien nom du départ",
              "Display enrichment never rewrites favorite identity or saved labels")
        let legacyMetadata = FavoriteTripCardMetadata(trip: oldHash, detail: idfmDetail)
        check(legacyMetadata.lineName == "A2" && legacyMetadata.departureStopName == "Jean de La Fontaine",
              "Non-IDFM cards keep their existing saved-label behavior")
        check(await MyTripsViewModel.tripRunsOnDate(idfm, date: date), "IDFM calendar confirms the exact API segment after journey ID rotation")
        check(Fixture.transportReads == 0 && SupabaseService.shared.queries.isEmpty && CitywayScheduleMapStore.queries.isEmpty,
              "IDFM calendar and detail never read GTFS or mapping data")
        FavoriteTripCreationService.shared.published = [:]
        IDFMTransportService.shared.stops = ["101": .init(stopName: "Départ API"), "102": .init(stopName: "Arrivée API")]
        IDFMTransportService.shared.names = [1: "Terminus catalogue"]
        check(await MyTripsViewModel.tripRunsOnDate(idfm, date: date) == false,
              "A successfully fetched IDFM grid without the segment excludes that service day")
        let missingIDFM = await MyTripsViewModel.fetchDetail(for: idfm, date: date, route: Fixture.route)!
        check(missingIDFM.departureTime == "15:14:00" && missingIDFM.scheduleNotice != nil,
              "An unavailable IDFM segment keeps saved times with an explicit notice")
        let dayOffMetadata = FavoriteTripCardMetadata(trip: idfm, detail: missingIDFM)
        check(dayOffMetadata.departureStopName == "Départ API" && dayOffMetadata.arrivalStopName == "Arrivée API"
              && dayOffMetadata.headsign == "Terminus catalogue",
              "A day without this journey still displays IDFM stop and direction metadata")
        check(IDFMTransportService.shared.stopQueries.last == ["101", "102"],
              "Fallback stop metadata uses one batch of the exact saved physical IDs")
        FavoriteTripCreationService.shared.fails = true
        IDFMTransportService.shared.stops = [:]
        IDFMTransportService.shared.names = [:]
        check(await MyTripsViewModel.tripRunsOnDate(idfm, date: date), "An IDFM API failure does not hide the favorite")
        let failedIDFM = await MyTripsViewModel.fetchDetail(for: idfm, date: date, route: Fixture.route)!
        check(failedIDFM.departureTime == "15:14:00" && failedIDFM.scheduleNotice?.contains("Actualisation indisponible") == true,
              "An IDFM API failure preserves saved schedule and reports the refresh failure")
        let offlineMetadata = FavoriteTripCardMetadata(trip: idfm, detail: failedIDFM)
        check(offlineMetadata.departureStopName == idfm.departureStopName
              && offlineMetadata.arrivalStopName == idfm.arrivalStopName && offlineMetadata.headsign == idfm.tripHeadsign,
              "Unavailable IDFM metadata preserves saved labels without erasing the favorite")
        Fixture.reset()
        let apiFavorite = FavoriteTrip(networkId: "API", tripId: "0007:raw/trip", routeId: "route:07", routeShortName: "7",
            routeColor: nil, routeTextColor: nil, tripHeadsign: "Ancien terminus",
            departureStopId: "0007", departureStopName: "Ancien arrêt", arrivalStopId: "finish", arrivalStopName: "Arrivée",
            directionId: 0, citywayVjourneyId: 123, scheduledDepartureTime: "25:10:00", scheduledArrivalTime: "25:30:00", createdAt: nil)
        let api = GTFSAppDataService.shared
        api.rows = [stop("0007", 0, "25:12:00", "Arrêt renommé"), stop("finish", 9, "25:35:00", "Terminus renommé")]
        let apiRoute = BusRoute(networkId: "API", routeId: "route:07", routeShortName: "C7")
        let publishedDetail = await MyTripsViewModel.fetchDetail(for: apiFavorite, date: date, route: apiRoute)!
        check(publishedDetail.departureTime == "25:12:00" && publishedDetail.arrivalTime == "25:35:00"
            && publishedDetail.gtfsScheduleConfirmed == true, "Published hours update saved favorite without changing its identity")
        check(publishedDetail.resolvedTripId == "0007:raw/trip" && publishedDetail.resolvedDepartureStopId == "0007"
            && publishedDetail.departureStopSequence == 0 && publishedDetail.citywayJourneyId == nil,
              "Raw IDs and zero sequence survive; legacy Cityway mapping cannot hijack a published favorite")
        let apiMetadata = FavoriteTripCardMetadata(trip: apiFavorite, detail: publishedDetail)
        check(apiMetadata.lineName == "C7" && apiMetadata.departureStopName == "Arrêt renommé"
            && apiMetadata.headsign == "Nouveau terminus", "Confirmed catalogue labels can refresh without rewriting the favorite")
        check(await MyTripsViewModel.tripRunsOnDate(apiFavorite, date: date), "Published calendar confirms active service")
        api.runs = false
        check(!(await MyTripsViewModel.tripRunsOnDate(apiFavorite, date: date)), "Confirmed API service exclusion can hide a day")
        let excluded = await MyTripsViewModel.fetchDetail(for: apiFavorite, date: date, route: apiRoute)!
        check(excluded.gtfsScheduleConfirmed == false && excluded.stopTimes.isEmpty && excluded.departureTime == "25:10:00",
              "Excluded service keeps saved hours clearly unconfirmed")
        api.runs = true; api.missing = true
        let missing = await MyTripsViewModel.fetchDetail(for: apiFavorite, date: date, route: apiRoute)!
        check(missing.gtfsScheduleConfirmed == false && missing.scheduleNotice?.contains("identifiant") == true,
              "Changed producer trip IDs require choosing a new trip, never a nearest-time substitution")
        check(await MyTripsViewModel.tripRunsOnDate(apiFavorite, date: date), "Missing identity keeps saved favorite visible")
        api.missing = false; api.routeID = "another-route"
        let mismatch = await MyTripsViewModel.fetchDetail(for: apiFavorite, date: date, route: apiRoute)!
        check(mismatch.gtfsScheduleConfirmed == false, "A reused trip ID on a different route does not remap the favorite")
        api.routeID = "route:07"; api.rows = [stop("7", 0, "25:10:00", "Ancien arrêt"), stop("finish", 9, "25:30:00", "Arrivée")]
        let changedStop = await MyTripsViewModel.fetchDetail(for: apiFavorite, date: date, route: apiRoute)!
        check(changedStop.gtfsScheduleConfirmed == false && changedStop.scheduleNotice?.contains("arrêts") == true,
              "Same stop names and times cannot replace a changed producer stop ID")
        api.failure = true
        let unavailable = await MyTripsViewModel.fetchDetail(for: apiFavorite, date: date, route: apiRoute)!
        check(unavailable.departureTime == apiFavorite.scheduledDepartureTime && unavailable.gtfsScheduleConfirmed == false
            && unavailable.scheduleNotice?.contains("Actualisation indisponible") == true,
              "API failure preserves saved hours and exposes failure instead of stale SQL")
        check(await MyTripsViewModel.tripRunsOnDate(apiFavorite, date: date), "Unavailable API never produces false no-service evidence")
        check(SupabaseService.shared.queries.isEmpty && Fixture.transportReads == 0 && Fixture.fallbackCalls == 0
            && CitywayScheduleMapStore.queries.isEmpty, "No legacy timetable or mapping reads occur for published favorite paths")
        check(api.queries.allSatisfy { $0.0 == "API" && $0.1 == "0007:raw/trip" }, "Every API request retains the exact network/trip identity")
        let suppression = FavoriteTripSuppressedStop(tripId: "0007:raw/trip", stopId: "0007", stopSequence: 0)
        check(suppression.matches(tripId: "0007:raw/trip", stopId: "0007", sequence: 0), "Suppression preserves stop sequence zero")
        check(!suppression.matches(tripId: "raw/trip", stopId: "0007", sequence: 0), "Suppression never matches a trip suffix")
        check(!suppression.matches(tripId: "0007:raw/trip", stopId: "7", sequence: 0), "Suppression never normalizes producer stop IDs")
        check(!suppression.matches(tripId: "0007:raw/trip", stopId: "0007", sequence: 4)
            && !suppression.matches(tripId: "0007:raw/trip", stopId: "0007", sequence: nil),
              "Occurrence-specific suppression does not cancel another loop visit or an unknown occurrence")
        print("Favorite trip Cityway / published GTFS identity: \(checks) checks passed")
    }
}

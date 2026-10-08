import Foundation
import CoreLocation

enum IDFMTransportSource { static func matches(_ id: String) -> Bool { false } }
enum GTFSAppDataError: Error { case inconsistentData }
enum GTFSAppSource {
    // GTFS_TIME
}
struct BusStop { let networkId: String; let stopId: String }
struct TripRealtimeSnapshot {
    var observedAt: Date?
    var expiresAt: Date? = nil
    func isFresh(at now: Date = Date()) -> Bool { expiresAt.map { now < $0 } ?? true }
    var tripCanceled = false
    var skippedByStopSequence: [Int: Bool] = [:]
    var delayByStopSequence: [Int: Int] = [:]
    var delayByStopId: [String: Int] = [:]
    var tripDelayMinutes: Int?
    func isStopSkipped(stopId: String?, stopSequence: Int?, strictIdentifiers: Bool) -> Bool {
        precondition(strictIdentifiers)
        return stopSequence.map { skippedByStopSequence[$0] == true } == true
    }
}
// PRODUCTION_MODELS

actor GTFSAppDataService {
    static let shared = GTFSAppDataService()
    struct Manifest { let timezone = "Europe/Paris" }
    var rows: [String: [GTFSPrototypeDeparture]] = [:]
    var calls: [(String, String, [String])] = []
    func configure(_ rows: [String: [GTFSPrototypeDeparture]]) { self.rows = rows; calls = [] }
    func manifest(networkId: String) -> Manifest { Manifest() }
    func stops(networkId: String) throws -> [GTFSPrototypeStop] {
        try JSONDecoder().decode([GTFSPrototypeStop].self, from: Data("""
        [{"stop_id":"0007","stop_name":"Gare","stop_lat":48.1,"stop_lon":-1.6,"parent_station":"parent"},
         {"stop_id":"quay-2","stop_name":"Gare","stop_lat":48.1001,"stop_lon":-1.6,"parent_station":"parent"},
         {"stop_id":"parent","stop_name":"Gare","stop_lat":48.1,"stop_lon":-1.6,"location_type":1},
         {"stop_id":"7","stop_name":"Gare","stop_lat":40.0,"stop_lon":-1.6}]
        """.utf8))
    }
    func departures(networkId: String, stopIds: [String], serviceDate: String, from: String) throws -> [GTFSPrototypeDeparture] {
        calls.append((networkId, serviceDate, stopIds))
        return (rows[serviceDate] ?? []).filter { stopIds.contains($0.stopId)
            && GTFSAppSource.secondsFromGTFS($0.departureTime)! >= GTFSAppSource.secondsFromGTFS(from)! }
    }
}

actor SupabaseService {
    static let shared = SupabaseService()
    var responses: [String: String] = [:]
    var failed = false
    var calls: [(String, [String: String])] = []
    func configure(_ responses: [String: String] = [:], failed: Bool = false) { self.responses = responses; self.failed = failed; calls = [] }
    func fetch<T: Decodable>(from table: String, query: [String: String], select: String) throws -> [T] {
        precondition(["cancelled_trips", "delayed_trips", "manual_stop_suppressions"].contains(table), "Widget cannot read a legacy GTFS table")
        calls.append((table, query))
        if failed { throw URLError(.notConnectedToInternet) }
        let day = query["cancellation_date"] ?? query["delay_date"] ?? query["date_from"] ?? ""
        let key = table + "|" + String(day.suffix(10))
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([T].self, from: Data((responses[key] ?? "[]").utf8))
    }
    nonisolated static func normalizedNetworkId(_ id: String) -> String { String(id.split(separator: ":")[0]) }
}

actor VehicleRealtimeService {
    static let shared = VehicleRealtimeService()
    var snapshots: [String: TripRealtimeSnapshot] = [:]
    var calls = 0
    var timeZones: [String?] = []
    var serviceDays: [String] = []
    func configure(_ snapshots: [String: TripRealtimeSnapshot] = [:]) {
        self.snapshots = snapshots; calls = 0; timeZones = []; serviceDays = []
    }
    func fetch(date: Date, timezone: String?) -> [String: TripRealtimeSnapshot] {
        calls += 1; timeZones.append(timezone); serviceDays.append(GTFSAppSource.serviceDateString(on: date))
        return snapshots
    }
    static func fetchAllTripSnapshots(networkId: String, scheduledStopTimesByTripId: [String: [StopTimeEntry]],
                                      serviceDate: Date, strictIdentifiers: Bool, serviceTimeZone: String? = nil, routeId: String? = nil) async -> [String: TripRealtimeSnapshot] {
        precondition(strictIdentifiers)
        return await shared.fetch(date: serviceDate, timezone: serviceTimeZone)
    }
}

enum WidgetScheduleFetcher {
    static let sameNameExpansionRadiusMeters: CLLocationDistance = 200
    // PRODUCTION_PIPELINE
}

@main struct Tests {
    static func main() async throws {
        var checks = 0
        func check(_ condition: Bool, _ message: String) { checks += 1; precondition(condition, message) }
        func instant(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
        func departure(day: String, time: String, trip: String = "0007:trip", sequence: Int = 0, stop: String = "0007") throws -> GTFSPrototypeDeparture {
            try JSONDecoder().decode(GTFSPrototypeDeparture.self, from: Data("""
            {"trip_id":"\(trip)","route_id":"route:07","stop_id":"\(stop)","departure_time":"\(time)","stop_sequence":\(sequence),"service_date":"\(day)","route_short_name":"C7"}
            """.utf8))
        }
        let api = GTFSAppDataService.shared, sql = SupabaseService.shared, rt = VehicleRealtimeService.shared
        let stops = [BusStop(networkId: "STAR:one", stopId: "0007")]
        let now = instant("2026-10-04T23:05:00Z")
        await api.configure([
            "2026-10-04": [try departure(day: "2026-10-04", time: "25:10:00"), try departure(day: "2026-10-04", time: "25:30:00", sequence: 2)],
            "2026-10-05": [try departure(day: "2026-10-05", time: "01:10:00")],
        ])
        await sql.configure([
            "cancelled_trips|2026-10-05": "[{\"trip_id\":\"0007:trip\",\"reason\":\"Aujourd’hui\"}]",
            "manual_stop_suppressions|2026-10-04": "[{\"trip_id\":\"0007:trip\",\"stop_id\":\"0007\",\"stop_sequence\":2,\"reason\":\"Deuxième passage\"}]",
        ])
        await rt.configure(["0007:trip": TripRealtimeSnapshot(observedAt: now, tripDelayMinutes: 20)])
        let rows = try await WidgetScheduleFetcher.fetchPublishedRawDepartures(networkId: "STAR:one", stops: stops, primaryStopId: "0007", now: now, rtLimit: 20)
        check(rows.count == 3, "Two service days and repeated visits to the same stop remain separate")
        check(Set(rows.map(WidgetScheduleFetcher.departureIdentity)).count == 3, "Widget identities include service day and stop sequence")
        let yesterday = rows.first { $0.gtfsServiceDate == "2026-10-04" && $0.stopSequence == 0 }!
        check(yesterday.scheduledDate == instant("2026-10-04T23:10:00Z"), "Previous service day 25h belongs to the correct absolute date")
        if case .theoretical = yesterday.rt { checks += 1 } else { fatalError("Today's cancellation leaked onto yesterday's service") }
        let cancelled = rows.first { $0.gtfsServiceDate == "2026-10-05" }!
        if case .cancelled = cancelled.rt { checks += 1 } else { fatalError("Dated cancellation missing") }
        let skipped = rows.first { $0.stopSequence == 2 }!
        if case .skipped = skipped.rt { checks += 1 } else { fatalError("Occurrence-specific suppression missing") }
        check(await rt.calls == 0, "Undated realtime cannot bind a trip ID active on two service days")
        let queries = await api.calls
        check(queries.allSatisfy { $0.0 == "STAR:one" && !$0.2.contains("7") }, "Raw network and stop IDs are preserved without numeric or agency aliasing")
        check(Set(queries.map { $0.1 }) == ["2026-10-04", "2026-10-05", "2026-10-06"], "Widget queries feed civil dates independently of device timezone")
        await sql.configure(failed: true)
        let cached = try await WidgetScheduleFetcher.fetchPublishedRawDepartures(networkId: "STAR:one", stops: stops, primaryStopId: "0007", now: now, rtLimit: 0)
        check(cached.allSatisfy(\.manualUnavailable), "Manual refresh failure is visible and retains previous overlays")
        if case .cancelled = cached.first(where: { $0.gtfsServiceDate == "2026-10-05" })!.rt { checks += 1 }
        else { fatalError("Manual outage restored an annulled departure") }
        do {
            _ = try await WidgetScheduleFetcher.fetchPublishedRawDepartures(networkId: "STAR:two", stops: stops, primaryStopId: "0007", now: now, rtLimit: 0)
            fatalError("Another agency must not inherit a cached manual status")
        } catch let error as URLError { check(error.code == .notConnectedToInternet, "Unknown manual state remains unavailable") }

        await api.configure(["2026-10-05": [try departure(day: "2026-10-05", time: "23:59:00")],
                             "2026-10-06": [try departure(day: "2026-10-06", time: "00:05:00", trip: "next")]])
        await sql.configure(); await rt.configure()
        let evening = instant("2026-10-05T21:55:00Z")
        let overnight = try await WidgetScheduleFetcher.fetchPublishedRawDepartures(networkId: "STAR:one", stops: stops, primaryStopId: "0007", now: evening, rtLimit: 0)
        check(overnight.count == 2 && overnight.last?.scheduledDate == instant("2026-10-05T22:05:00Z"), "Next service day is available before civil midnight")

        let liveNow = instant("2026-10-05T06:00:00Z")
        await api.configure(["2026-10-05": [try departure(day: "2026-10-05", time: "08:10:00"), try departure(day: "2026-10-05", time: "08:30:00", sequence: 2)]])
        await rt.configure(["0007:trip": TripRealtimeSnapshot(observedAt: liveNow, delayByStopSequence: [0: 2], delayByStopId: ["0007": 8])])
        let live = try await WidgetScheduleFetcher.fetchPublishedRawDepartures(networkId: "STAR:one", stops: stops, primaryStopId: "0007", now: liveNow, rtLimit: 20)
        check(live[0].delayMinutes == 2 && live[1].delayMinutes == 0, "A repeated stop uses only its exact sequence prediction")
        check(await rt.timeZones == ["Europe/Paris"], "Widget passes the feed timezone to the realtime parser")
        check(await rt.serviceDays == ["2026-10-05"], "Realtime receives the selected service day in both device timezones")
        let displayed = WidgetScheduleFetcher.toWidgetDeparture(live[0], now: liveNow, todayLoad: true)
        check(displayed.effectiveDate == instant("2026-10-05T06:12:00Z"), "Live delay is applied to the absolute service-date instant")
        let expired = displayed.recomputed(at: liveNow.addingTimeInterval(121))
        check(expired?.effectiveDate == instant("2026-10-05T06:10:00Z") && expired?.delayMinutes == 0, "Expired prediction returns to the published theoretical departure")

        let providerExpiry = liveNow.addingTimeInterval(20)
        await rt.configure(["0007:trip": TripRealtimeSnapshot(observedAt: liveNow, expiresAt: providerExpiry, delayByStopSequence: [0: 2])])
        // Use a theoretical input, as the production refresh does, so an older
        // forecast cannot prevent a newer provider deadline from being applied.
        var reset = live
        for i in reset.indices { reset[i].rt = .theoretical; reset[i].delayMinutes = 0; reset[i].realtimeObservedAt = nil; reset[i].realtimeValidUntil = nil }
        let bounded = await WidgetScheduleFetcher.applyPublishedRealtime(reset, networkId: "STAR:one", now: liveNow, limit: 20)
        let boundedDisplay = WidgetScheduleFetcher.toWidgetDeparture(bounded[0], now: liveNow, todayLoad: true)
        check(boundedDisplay.realtimeValidUntil == providerExpiry, "Provider expiry is retained rather than extended to 120 seconds")
        check(boundedDisplay.recomputed(at: providerExpiry)?.delayMinutes == 0, "Widget drops the forecast exactly at provider expiry")
        let rejected = await WidgetScheduleFetcher.applyPublishedRealtime(reset, networkId: "STAR:one", now: providerExpiry, limit: 20)
        check(rejected[0].realtimeObservedAt == nil && rejected[0].delayMinutes == 0, "Already expired provider snapshot cannot restore live delay")

        await api.configure(["2026-03-29": [try departure(day: "2026-03-29", time: "00:30:00")]])
        await rt.configure(["0007:trip": TripRealtimeSnapshot(observedAt: instant("2026-03-28T22:25:00Z"), tripDelayMinutes: 5)])
        let dst = try await WidgetScheduleFetcher.fetchPublishedRawDepartures(networkId: "STAR:one", stops: stops, primaryStopId: "0007", now: instant("2026-03-28T22:25:00Z"), rtLimit: 20)
        check(dst.count == 1 && dst[0].scheduledDate == instant("2026-03-28T22:30:00Z"), "GTFS DST origin is noon minus twelve hours")
        check(await rt.calls == 1, "GTFS-aware realtime now runs on the spring DST service day")
        check(await rt.timeZones == ["Europe/Paris"], "Spring DST realtime keeps its feed timezone")
        check(await rt.serviceDays == ["2026-03-29"], "Spring DST realtime keeps its service day")
        check(dst[0].delayMinutes == 5 && WidgetScheduleFetcher.toWidgetDeparture(dst[0], now: instant("2026-03-28T22:25:00Z"), todayLoad: true).effectiveDate == instant("2026-03-28T22:35:00Z"), "Spring DST live delay uses the GTFS absolute origin")

        let autumnNow = instant("2026-10-24T23:25:00Z")
        await api.configure(["2026-10-25": [try departure(day: "2026-10-25", time: "00:30:00")]])
        await rt.configure(["0007:trip": TripRealtimeSnapshot(observedAt: autumnNow, tripDelayMinutes: 3)])
        let autumn = try await WidgetScheduleFetcher.fetchPublishedRawDepartures(networkId: "STAR:one", stops: stops, primaryStopId: "0007", now: autumnNow, rtLimit: 20)
        check(autumn.count == 1 && autumn[0].scheduledDate == instant("2026-10-24T23:30:00Z"), "Autumn DST uses noon minus twelve elapsed hours")
        check(await rt.calls == 1, "GTFS-aware realtime runs on the autumn DST service day")
        check(await rt.timeZones == ["Europe/Paris"], "Autumn DST realtime receives the feed timezone")
        check(await rt.serviceDays == ["2026-10-25"], "Autumn DST realtime receives the unchanged service day")
        check(autumn[0].delayMinutes == 3 && WidgetScheduleFetcher.toWidgetDeparture(autumn[0], now: autumnNow, todayLoad: true).effectiveDate == instant("2026-10-24T23:33:00Z"), "Autumn DST live delay applies to the absolute scheduled departure")
        var invalidZone = autumn[0]; invalidZone.gtfsTimeZone = "invalid/timezone"
        check(WidgetScheduleFetcher.publishedRealtimeDate(invalidZone) == nil, "Invalid feed timezone still prevents realtime matching")
        print("GTFS widget schedule: \(checks) checks passed (\(TimeZone.current.identifier))")
    }
}

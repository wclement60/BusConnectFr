// Production declarations are extracted by run_gtfs_stop_schedule_tests.py.
// Only transport and unrelated UI types are replaced. No Supabase request runs.
import Foundation

struct Color {
    static let blue = Color()
    static let white = Color()
    init() {}
    init?(hex: String) {}
    func darken(by value: Double) -> Color { self }
    var readableTextColor: Color { self }
}
enum Config { static let gtfsServiceURL: String? = "http://127.0.0.1:8787" }
// EXTRACTED_IDFM_PRESENTATION
enum IDFMStopDepartureBuilder {
    static var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Paris")!; return c }
}
enum GTFSAppDataError: Error { case inconsistentData }
// EXTRACTED_SNAPSHOT_IDENTITY
struct TripRealtimeSnapshot {
    var tripCanceled = false
    var skippedByStopSequence: [Int: Bool] = [:]
    var delayByStopSequence: [Int: Int] = [:]
    var delayByStopId: [String: Int] = [:]
    var tripDelayMinutes: Int? = nil
    var skippedByStopId: [String: Bool] = [:]
    var observedAt: Date? = nil
    var expiresAt: Date? = nil
    // EXTRACTED_SNAPSHOT_LOGIC
}

// EXTRACTED_MODELS

actor GTFSAppDataService {
    static let shared = GTFSAppDataService()
    struct Snapshot { let timezone = "Europe/Paris" }
    var rows: [String: [GTFSPrototypeDeparture]] = [:]
    func manifest(networkId: String) async throws -> Snapshot { Snapshot() }
    func departures(networkId: String, stopIds: [String], serviceDate: String, from: String) async throws -> [GTFSPrototypeDeparture] {
        (rows[serviceDate] ?? []).filter { stopIds.contains($0.stopId) && GTFSAppSource.secondsFromGTFS($0.departureTime)! >= GTFSAppSource.secondsFromGTFS(from)! }
    }
    func setRows(_ value: [String: [GTFSPrototypeDeparture]]) { rows = value }
}

@MainActor
final class SupabaseService {
    enum Failure: Error { case unavailable }
    static let shared = SupabaseService()
    var payloads: [String: String] = [:]
    var failTable: String?
    var requests: [(String, [String: String])] = []
    func fetch<T: Decodable>(from table: String, query: [String: String], select: String) async throws -> [T] {
        requests.append((table, query))
        if failTable == table { throw Failure.unavailable }
        let day = query["cancellation_date"] ?? query["delay_date"] ?? query["date_from"] ?? ""
        let key = "\(table)|\(query["network_id"] ?? "")|\(day.dropFirst(3 + (day.hasPrefix("lte.") ? 1 : 0)))"
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([T].self, from: Data((payloads[key] ?? "[]").utf8))
    }
}
enum SharedSuppressionCache {
    static func save(networkId: String, date: Date, lookup: [String: ManualStopSuppressionInfo]) {}
}
enum ManualStopSuppressionLookup {
    static func load(networkId: String, date: Date) async -> (lookup: [String: ManualStopSuppressionInfo], messagesByTrip: [String: String]) { ([:], [:]) }
    static func info(in lookup: [String: ManualStopSuppressionInfo], tripId: String, stopId: String, stopSequence: Int?) -> ManualStopSuppressionInfo? { nil }
}

@MainActor
final class Harness {
    var networkId = "STAR"
    var isCollocatedMode = false
    var allDepartures: [StopDeparture] = []
    var selectedDate = Date()
    var now = Date()
    var scheduleLoadGeneration = UUID()
    var scheduleQueryKey = "initial"
    var error: String?
    var cachedCancelledMap: [String: String] = [:]
    var cachedDelayedMap: [String: DelayedTrip] = [:]
    var manualStopSuppressionByNetwork: [String: [String: ManualStopSuppressionInfo]] = [:]
    var gtfsAdminFlagsByDay: [String: GTFSAdminFlags] = [:]
    var ambiguousGTFSRealtimeTrips: Set<String> = []
    func networkIdsForSuppressions() -> [String] { [networkId] }
    func isDisruptionSkippedForDeparture(_ dep: StopDeparture, networkId: String) -> Bool { false }
    // EXTRACTED_LOGIC
}

@main
struct Tests {
    @MainActor static func main() async throws {
        var checks = 0
        func require(_ value: @autoclosure () -> Bool, _ message: String) {
            checks += 1; precondition(value(), message)
        }
        func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
            Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
        }
        func row(_ trip: String = "trip:007", time: String, sequence: Int = 0, stop: String = "stop:0007") throws -> GTFSPrototypeDeparture {
            try JSONDecoder().decode(GTFSPrototypeDeparture.self, from: Data("""
            {"trip_id":"\(trip)","route_id":"route:001","stop_id":"\(stop)","departure_time":"\(time)","stop_sequence":\(sequence),"trip_headsign":"EADO","trip_display_headsign":"Aéroport Charles de Gaulle 2"}
            """.utf8))
        }
        let h = Harness()
        let chosen = date(2026, 10, 5)
        await GTFSAppDataService.shared.setRows([
            "2026-10-04": [try row(time: "25:10:00"), try row(time: "25:30:00", sequence: 2)],
            "2026-10-05": [try row(time: "01:10:00"), try row("future", time: "25:10:00")],
        ])
        let rows = try await h.fetchPrototypeDepartures(networkId: "STAR", stopIds: ["stop:0007"], date: chosen, startTime: "00:00:00")
        require(rows.count == 4, "Both service days and repeated visits survive")
        require(rows.allSatisfy { $0.tripHeadsign == "Aéroport Charles de Gaulle 2" }, "Stop schedules display destinations while preserving every underlying visit")
        let previous = rows.filter { $0.gtfsServiceDate == "2026-10-04" }
        let today = rows.first { $0.gtfsServiceDate == "2026-10-05" && $0.tripId == "trip:007" }!
        require(previous[0].scheduledDate == today.scheduledDate, "Previous 25:10 and current 01:10 share one civil instant")
        require(previous[0].scheduledTime == "25:10:00", "Raw >24h is never normalized")
        require(previous[0].tripId == "trip:007" && previous[0].stopId == "stop:0007", "Producer IDs retained")
        require(previous[0].stopSequence == 0, "Sequence zero retained")
        require(Set(rows.map(\.id)).count == 4, "Identity includes service day and repeated visit")
        require(h.dedupeStopDepartures(rows + rows, primaryStopId: "stop:0007", networkId: "STAR").count == 4, "Dedupe retains all distinct visits")
        var anotherNetwork = today; anotherNetwork.sourceNetworkId = "OTHER"
        require(anotherNetwork.id != today.id, "Network identity is distinct")
        require(h.dedupeMergedCollocatedDepartures(rows + [anotherNetwork]).count == 5, "Network and date collisions preserved")
        h.ambiguousGTFSRealtimeTrips = h.ambiguousRealtimeTrips(in: rows)
        require(!h.permitsRealtime(for: today) && !h.permitsRealtime(for: previous[0]), "Undated RT cannot cross service days")
        require(h.permitsRealtime(for: rows.first { $0.tripId == "future" }!), "Unambiguous RT remains eligible")
        var refreshed = previous[1]; refreshed.rt = .delayed(7); refreshed.delayMinutes = 7
        var merged = rows
        h.mergeRT([refreshed], into: &merged)
        require(merged.first { $0.id == refreshed.id }!.delayMinutes == 7, "RT updates exact repeated visit")
        require(merged.first { $0.id == previous[0].id }!.delayMinutes == 0 && merged.first { $0.id == today.id }!.delayMinutes == 0, "RT leaves other day and sequence unchanged")

        let fall = date(2026, 10, 25)
        await GTFSAppDataService.shared.setRows(["2026-10-24": [try row(time: "24:30:00")]])
        let fallRows = try await h.fetchPrototypeDepartures(networkId: "STAR", stopIds: ["stop:0007"], date: fall, startTime: "00:00:00")
        require(fallRows.count == 1, "DST fall midnight uses civil origin; previous 24:30 retained")
        let civil = h.prototypeCivilThreshold("00:00:00", on: fall, timeZone: "Europe/Paris")!
        require(fallRows[0].scheduledDate!.timeIntervalSince(civil) == 1800, "00:30 is 30 minutes past civil midnight")
        require(GTFSAppSource.dateFromGTFS("00:00:00", on: fall)!.timeIntervalSince(civil) == 3600, "GTFS and civil origins differ by one hour on fall DST")
        require(h.prototypeCivilThreshold("25:00:00", on: fall, timeZone: "Europe/Paris") == nil, "Search clock rejects elapsed GTFS hours")
        await GTFSAppDataService.shared.setRows(["2026-10-25": [try row(time: "00:30:00")]])
        var dstDisplay = try await h.fetchPrototypeDepartures(networkId: "STAR", stopIds: ["stop:0007"], date: fall, startTime: "00:00:00").first!
        require(dstDisplay.scheduledDisplay == "01:30", "Displayed civil clock matches GTFS instant on DST day")
        dstDisplay.delayMinutes = 5
        require(dstDisplay.effectiveDisplay == "01:35", "Displayed delay uses same civil origin")
        require(dstDisplay.scheduledTime == "00:30:00", "Raw source clock remains untouched by civil formatting")
        require(!h.permitsRealtime(for: dstDisplay), "Time-only RT with ambiguous DST origin stays theoretical/manual")
        var idfmDST = dstDisplay
        idfmDST.sourceNetworkId = "IDFM"
        require(h.permitsRealtime(for: idfmDST), "Published IDFM absolute dated forecasts stay eligible on DST days")
        require(h.prototypeSequenceRelation(previous[0], vehicleSequence: 0) == .orderedSame, "Vehicle at first visit matches sequence zero")
        require(h.prototypeSequenceRelation(previous[1], vehicleSequence: 0) == .orderedAscending, "Vehicle at first visit is not at later visit of same stop")
        require(h.prototypeSequenceRelation(previous[0], vehicleSequence: 2) == .orderedDescending, "Later visit cannot revive first visit through GPS")
        require(h.prototypeSequenceRelation(previous[0], vehicleSequence: nil) == nil, "Without sequence GPS remains an available fallback")
        let liveInstant = ISO8601DateFormatter().date(from: "2026-10-05T06:00:00Z")!
        await GTFSAppDataService.shared.setRows(["2026-10-05": [try row(time: "08:10:00")]])
        let liveRows = try await h.fetchPrototypeDepartures(networkId: "STAR", stopIds: ["stop:0007"], date: liveInstant, startTime: "00:00:00", liveNow: liveInstant)
        require(liveRows.count == 1 && liveRows[0].gtfsServiceDate == "2026-10-05", "Live query uses Paris feed day even when device is still on previous day")
        require(liveRows[0].scheduledDate!.timeIntervalSince(liveInstant) == 600, "Live threshold is an absolute instant across device timezones")
        let repeatedHour = ISO8601DateFormatter().date(from: "2026-10-25T01:45:00Z")!
        await GTFSAppDataService.shared.setRows(["2026-10-25": [try row(time: "02:10:00"), try row(time: "02:40:00")]])
        let repeatedRows = try await h.fetchPrototypeDepartures(networkId: "STAR", stopIds: ["stop:0007"], date: repeatedHour, startTime: "02:30:00", liveNow: repeatedHour)
        require(repeatedRows.count == 1 && repeatedRows[0].scheduledTime == "02:40:00", "Live filtering uses absolute now during repeated DST hour")

        let expectedModes = [("IDFM:C01371", 1, "Métro"), ("IDFM:C01742", 2, "RER"),
                             ("IDFM:C01741", 2, "Train"), ("IDFM:C01389", 0, "Tram"),
                             ("IDFM:C09999", 3, "Bus")]
        let modalRows = try expectedModes.map { id, type, _ in
            try JSONDecoder().decode(GTFSPrototypeDeparture.self, from: JSONSerialization.data(withJSONObject: [
                "trip_id": "trip-" + id, "route_id": id, "stop_id": "IDFM:1", "route_type": type,
                "route_short_name": "A", "route_color": "E2231A", "departure_time": "12:00:00", "stop_sequence": 0,
            ]))
        }
        await GTFSAppDataService.shared.setRows(["2026-10-05": modalRows])
        let modalDepartures = try await h.fetchPrototypeDepartures(networkId: "IDFM", stopIds: ["IDFM:1"], date: chosen, startTime: "00:00:00")
        for (id, _, mode) in expectedModes {
            let departure = modalDepartures.first { $0.routeId == id }
            require(departure?.badgeMode == mode && departure?.displayRouteName == "A" && departure?.routeColorHex == "E2231A",
                    "Actual VPS departure retains \(mode) pictogram, published label and color independently of homonymous lines")
        }

        let db = SupabaseService.shared
        db.payloads["cancelled_trips|eq.STAR|2026-10-04"] = "[{\"trip_id\":\"trip:007\",\"reason\":\"Grève\"}]"
        db.payloads["delayed_trips|eq.STAR|2026-10-05"] = "[{\"trip_id\":\"trip:007\",\"delay_minutes\":4}]"
        h.gtfsAdminFlagsByDay = try await h.fetchPrototypeAdminFlags(for: rows)
        var old = previous[0]; h.applyTripAdminFlags(to: &old)
        var current = today; h.applyTripAdminFlags(to: &current)
        require(old.rt == .cancelled("Grève"), "Cancellation attaches to previous service day")
        require(current.rt == .delayed(4), "Current-day delay cannot cancel previous day")
        require(db.requests.contains { $0.0 == "manual_stop_suppressions" && $0.1["date_from"] == "lte.2026-10-04" }, "Suppression queried on original service day")
        db.payloads["cancelled_trips|eq.STAR|2026-10-04"] = "[]"
        db.payloads["manual_stop_suppressions|eq.STAR|2026-10-04"] = """
        [{"id":1,"network_id":"STAR","trip_id":"trip:007","stop_id":"stop:0007","stop_sequence":0,"date_from":"2026-10-04","date_to":"2026-10-04","reason":"Travaux"}]
        """
        h.gtfsAdminFlagsByDay = try await h.fetchPrototypeAdminFlags(for: rows)
        require(h.manualSuppressionInfo(for: previous[0])?.reason == "Travaux", "Exact sequence zero is suppressed")
        require(h.manualSuppressionInfo(for: previous[1]) == nil, "Repeated stop sequence two is not suppressed")
        require(h.manualSuppressionInfo(for: today) == nil, "Suppression does not cross service day")
        require(h.manualSuppressionInfo(for: anotherNetwork) == nil, "Suppression does not cross network")
        h.allDepartures = rows
        let realtime = TripRealtimeSnapshot(skippedByStopSequence: [0: true], delayByStopSequence: [0: 8], delayByStopId: ["stop:0007": 8])
        require(h.snapshotSkipsDeparture(previous[0], snapshot: realtime), "RT skip applies to sequence zero")
        require(!h.snapshotSkipsDeparture(previous[1], snapshot: realtime), "RT skip does not leak to repeated visit")
        require(h.snapshotDelay(for: previous[0], snapshot: realtime) == 8, "RT delay applies to exact visit")
        require(h.snapshotDelay(for: previous[1], snapshot: realtime) == nil, "Ambiguous stop ID delay does not leak to another visit")
        var tripCancelled = realtime; tripCancelled.tripCanceled = true
        require(h.snapshotSkipsDeparture(previous[1], snapshot: tripCancelled), "Full trip RT cancellation still applies to every visit")
        let statusInstant = ISO8601DateFormatter().date(from: "2026-10-05T00:00:00Z")!
        let expiry = statusInstant.addingTimeInterval(60)
        let skippedVisit = TripRealtimeSnapshot(skippedByStopSequence: [2: true],
            observedAt: statusInstant.addingTimeInterval(-10), expiresAt: expiry)
        var liveSkip = previous[1]
        require(h.applySnapshotSuppression(to: &liveSkip, snapshot: skippedVisit, at: statusInstant),
                "A status-only published snapshot marks the exact stop-board visit as unserved")
        require(liveSkip.rt == .skipped(nil) && liveSkip.realtimeStatusValidUntil == expiry
                && liveSkip.forecastValidUntil == nil && liveSkip.delayMinutes == 0 && !liveSkip.isAtStop,
                "A skipped visit retains its original expiry without inventing a forecast or at-stop GPS state")
        var firstVisit = previous[0]
        require(!h.applySnapshotSuppression(to: &firstVisit, snapshot: skippedVisit, at: statusInstant),
                "A skipped loop return cannot suppress the first stop-board visit")
        var lateSkip = previous[1]
        require(!h.applySnapshotSuppression(to: &lateSkip, snapshot: skippedVisit, at: expiry)
                && lateSkip.rt == .theoretical, "An expired status is rejected before stop-board presentation")
        require(h.realtimeSnapshot(for: liveSkip, in: ["007": skippedVisit]) == nil,
                "Published GTFS stop-board status never matches a foreign trip suffix")
        require(h.realtimeSnapshot(for: liveSkip, in: [liveSkip.tripId: skippedVisit]) != nil,
                "The exact raw trip retains its status-only snapshot")
        var legacy = liveSkip; legacy.gtfsServiceDate = nil
        require(h.realtimeSnapshot(for: legacy, in: ["007": skippedVisit]) != nil,
                "Legacy schedule identity policy remains unchanged")
        h.allDepartures = [liveSkip]
        h.now = expiry.addingTimeInterval(-1); h.expirePublishedRealtime()
        require(h.allDepartures[0].rt == .skipped(nil), "Fresh stop status survives until its original deadline")
        h.now = expiry; h.expirePublishedRealtime()
        require(h.allDepartures[0].rt == .theoretical && h.allDepartures[0].realtimeStatusValidUntil == nil,
                "The stop board returns to the published schedule at exact status expiry")
        var manuallySkipped = previous[0]; h.applyTripAdminFlags(to: &manuallySkipped)
        require(manuallySkipped.rt == .skipped("Travaux") && manuallySkipped.realtimeStatusValidUntil == nil,
                "Manual suppression keeps independent administrative validity")
        h.allDepartures = [manuallySkipped]; h.now = expiry.addingTimeInterval(1000); h.expirePublishedRealtime()
        require(h.allDepartures[0].rt == .skipped("Travaux"), "Realtime expiry never removes a manual suppression")
        var refreshedStatus = [liveSkip]
        h.mergeRT([previous[1]], into: &refreshedStatus)
        require(refreshedStatus[0].rt == .theoretical && refreshedStatus[0].realtimeStatusValidUntil == nil,
                "A refreshed published board can remove a superseded provider status")
        var protectedManual = [manuallySkipped]
        h.mergeRT([previous[0]], into: &protectedManual)
        require(protectedManual[0].rt == .skipped("Travaux"), "Provider refresh does not overwrite manual stop suppression")
        for table in ["cancelled_trips", "delayed_trips", "manual_stop_suppressions"] {
            db.failTable = table
            do { _ = try await h.fetchPrototypeAdminFlags(for: rows); preconditionFailure("Must throw on \(table) outage") }
            catch { checks += 1 }
            await h.refreshManualStopSuppressions()
            require(h.error != nil, "Refresh outage reports an error")
            require(h.manualSuppressionInfo(for: previous[0])?.reason == "Travaux", "Refresh outage keeps last verified suppression")
        }
        print("GTFS stop schedule: \(checks) checks PASS (\(TimeZone.current.identifier))")
    }
}

import Foundation

enum FixtureError: Error { case unavailable }
struct StopTimeEntry: Sendable {
    let stopId: String?
    let arrivalTime: String?
    let departureTime: String?
    let stopSequence: Int?
}
struct CancelledTrip: Decodable { let tripId: String; let reason: String? }
struct DelayedTrip: Decodable { let tripId: String; let delayMinutes: Int; let reason: String? }
struct ManualStopSuppression: Decodable { let tripId: String; let stopId: String; let stopSequence: Int? }
struct TripRealtimeSnapshot: Sendable {
    let tripDelayMinutes: Int?
    let delayByStopId: [String: Int]
    let delayByStopSequence: [Int: Int]
    var skippedByStopId: [String: Bool] = [:]
    var skippedByStopSequence: [Int: Bool] = [:]
    var tripCanceled = false
    var observedAt: Date? = nil
    var sourceName: String? = nil
    var expiresAt: Date? = nil
    var arrivalDelayByStopId: [String: Int] = [:]
    var arrivalDelayByStopSequence: [Int: Int] = [:]
    // PRODUCTION_FRESHNESS
}
enum GTFSAppSource { // PRODUCTION_TIME
}

/// Each transport announces arrival before it can complete. The test cannot
/// release manual IO until realtime has also started: no timing/sleep assertions.
actor IOBarrier {
    static let shared = IOBarrier()
    var started: Set<String> = []
    var held: Set<String> = []
    var releases: [String: CheckedContinuation<Void, Never>] = [:]
    var startWaiters: [(Set<String>, CheckedContinuation<Void, Never>)] = []
    func reset(holding: Set<String> = []) {
        precondition(releases.isEmpty && startWaiters.isEmpty)
        started = []; held = holding
    }
    func arrive(_ operation: String) async {
        started.insert(operation)
        var remaining: [(Set<String>, CheckedContinuation<Void, Never>)] = []
        for (wanted, continuation) in startWaiters {
            if wanted.isSubset(of: started) { continuation.resume() }
            else { remaining.append((wanted, continuation)) }
        }
        startWaiters = remaining
        if held.contains(operation) {
            await withCheckedContinuation { releases[operation] = $0 }
        }
    }
    func waitForStarts(_ operations: Set<String>) async {
        if operations.isSubset(of: started) { return }
        await withCheckedContinuation { startWaiters.append((operations, $0)) }
    }
    func release(_ operations: Set<String>) {
        held.subtract(operations)
        for operation in operations { releases.removeValue(forKey: operation)?.resume() }
    }
}
actor GTFSAppDataService {
    static let shared = GTFSAppDataService()
    struct Manifest { let timezone = "Europe/Paris" }
    var days: Set<String> = ["2026-10-05"]
    var unavailable = false
    func configure(days: Set<String> = ["2026-10-05"], unavailable: Bool = false) { self.days = days; self.unavailable = unavailable }
    func manifest(networkId: String) throws -> Manifest { if unavailable { throw FixtureError.unavailable }; return Manifest() }
    func tripRunsOnDate(networkId: String, tripId: String, date: Date) -> Bool { days.contains(GTFSAppSource.serviceDateString(on: date)) }
}
actor SupabaseService {
    static let shared = SupabaseService()
    var failing: String? = nil
    var responses: [String: String] = [:]
    var queries: [(String, [String: String])] = []
    func configure(failing: String? = nil, responses: [String: String] = [:]) { self.failing = failing; self.responses = responses; queries = [] }
    func fetchPublicTransitDisruptions<T: Decodable>(from table: String, query: [String: String], select: String) async throws -> T {
        precondition(["cancelled_trips", "delayed_trips", "manual_stop_suppressions"].contains(table))
        queries.append((table, query))
        await IOBarrier.shared.arrive(table)
        if failing == table { throw FixtureError.unavailable }
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: Data((responses[table] ?? "[]").utf8))
    }
}
actor VehicleRealtimeService {
    static let shared = VehicleRealtimeService()
    var snapshots: [String: TripRealtimeSnapshot] = [:]
    var requests: [(network: String, day: String, timezone: String?, strict: Bool, tripIds: Set<String>)] = []
    func configure(_ value: [String: TripRealtimeSnapshot]) { snapshots = value; requests = [] }
    func fetch(network: String, date: Date, timezone: String?, strict: Bool, tripIds: Set<String>) async -> [String: TripRealtimeSnapshot] {
        requests.append((network, GTFSAppSource.serviceDateString(on: date), timezone, strict, tripIds))
        await IOBarrier.shared.arrive("realtime")
        return snapshots
    }
    static func fetchAllTripSnapshots(networkId: String, scheduledStopTimesByTripId: [String: [StopTimeEntry]],
        serviceDate: Date, strictIdentifiers: Bool, serviceTimeZone: String?, routeId: String? = nil) async -> [String: TripRealtimeSnapshot] {
        await shared.fetch(network: networkId, date: serviceDate, timezone: serviceTimeZone,
            strict: strictIdentifiers, tripIds: Set(scheduledStopTimesByTripId.keys))
    }
}
// PRODUCTION_MAP

@main struct Tests {
    static func main() async throws {
        var checks = 0
        func check(_ condition: Bool, _ message: String) { precondition(condition, message); checks += 1 }
        let barrier = IOBarrier.shared, sql = SupabaseService.shared, rt = VehicleRealtimeService.shared, api = GTFSAppDataService.shared
        let operations: Set<String> = ["cancelled_trips", "delayed_trips", "manual_stop_suppressions", "realtime"]
        let now = ISO8601DateFormatter().date(from: "2026-10-04T23:05:00Z")!
        let day = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 5, hour: 12))!
        let stops = [StopTimeEntry(stopId: " 000|/.. ", arrivalTime: nil, departureTime: "01:00:00", stopSequence: 0),
            StopTimeEntry(stopId: " 000|/.. ", arrivalTime: nil, departureTime: "01:20:00", stopSequence: 5)]
        let fresh = TripRealtimeSnapshot(tripDelayMinutes: 3, delayByStopId: [" 000|/.. ": 9], delayByStopSequence: [0: 3], observedAt: now, sourceName: "feed")
        await api.configure()
        await sql.configure(responses: [
            "cancelled_trips": #"[{"trip_id":"trip|/.."}]"#,
            "delayed_trips": #"[{"trip_id":"trip|/..","delay_minutes":8}]"#,
            "manual_stop_suppressions": #"[{"trip_id":"trip|/..","stop_id":" 000|/.. ","stop_sequence":0}]"#,
        ])
        await rt.configure(["trip|/..": fresh]); await barrier.reset(holding: operations)
        let parallel = Task { await PublishedGTFSMapRealtime.snapshot(networkId: "NEW", tripId: "trip|/..", stops: stops, expectedServiceDate: day, now: now) }
        await barrier.waitForStarts(operations)
        check(await barrier.started == operations, "Realtime must start while all three manual requests are still suspended")
        await barrier.release(["realtime"])
        await barrier.release(operations.subtracting(["realtime"]))
        let merged = await parallel.value
        check(merged?.tripCanceled == true && merged?.tripDelayMinutes == 8 && merged?.delayByStopSequence[0] == 8,
              "Manual cancellation and delay remain authoritative after parallel IO")
        check(merged?.skippedByStopSequence[0] == true && merged?.skippedByStopSequence[5] != true,
              "Parallel merge retains exact repeated-stop occurrence including sequence zero")
        let request = await rt.requests.first
        check(request?.network == "NEW" && request?.day == "2026-10-05" && request?.timezone == "Europe/Paris"
              && request?.strict == true && request?.tripIds == ["trip|/.."], "Validated day, timezone and raw identities reach realtime")
        let queries = await sql.queries
        check(queries.allSatisfy { $0.1["network_id"] == "eq.NEW" && $0.1["trip_id"] == "eq.trip|/.." }, "Parallel manual queries remain exactly scoped")

        for failure in operations.subtracting(["realtime"]) {
            await sql.configure(failing: failure); await rt.configure(["trip|/..": fresh]); await barrier.reset(holding: operations)
            let failed = Task { await PublishedGTFSMapRealtime.snapshot(networkId: "NEW", tripId: "trip|/..", stops: stops, now: now) }
            await barrier.waitForStarts(operations)
            await barrier.release(operations)
            check(await failed.value == nil, "Failure of any manual table prevents a fresh realtime result from being returned")
        }
        await sql.configure(); await rt.configure(["trip|/..": fresh]); await barrier.reset(holding: operations)
        let canceled = Task { await PublishedGTFSMapRealtime.snapshot(networkId: "NEW", tripId: "trip|/..", stops: stops, now: now) }
        await barrier.waitForStarts(operations); canceled.cancel(); await barrier.release(operations)
        check(await canceled.value == nil, "Canceled request cannot publish even if transports return cached data")

        await barrier.reset(); await sql.configure(); await rt.configure(["trip|/..": fresh])
        let wrongDay = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        let rejected = await PublishedGTFSMapRealtime.snapshot(networkId: "NEW", tripId: "trip|/..", stops: stops, expectedServiceDate: wrongDay, now: now)
        check(rejected == nil, "Expected service date mismatch is rejected")
        check(await barrier.started.isEmpty, "No transport starts before service-day validation succeeds")
        await api.configure(unavailable: true)
        check(await PublishedGTFSMapRealtime.snapshot(networkId: "NEW", tripId: "trip|/..", stops: stops, now: now) == nil, "Unavailable manifest fails closed")
        check(await barrier.started.isEmpty, "Unavailable manifest does not start realtime or manual IO")
        await api.configure()
        for stamp in [now.addingTimeInterval(-120), now.addingTimeInterval(1)] {
            await barrier.reset(); await sql.configure()
            var stale = fresh; stale.observedAt = stamp; await rt.configure(["trip|/..": stale])
            let result = await PublishedGTFSMapRealtime.snapshot(networkId: "NEW", tripId: "trip|/..", stops: stops, now: now)
            check(result?.tripDelayMinutes == nil && result?.delayByStopSequence.isEmpty == true && result?.observedAt == nil,
                  "Expired or future-dated realtime cannot enter the parallel result")
        }
        print("GTFS map realtime concurrency: \(checks) checks PASS (\(TimeZone.current.identifier))")
    }
}

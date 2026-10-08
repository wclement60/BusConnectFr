// Executed by run_line_schedule_manual_status_tests.py. Production declarations
// are extracted at runtime; only unrelated providers, geometry and transport
// are replaced. No Supabase request, application defaults or device API is used.
import Foundation
enum LineScheduleSourcePolicy {
    static func usesLegacyIDFM(networkId: String) -> Bool { IDFMTransportSource.matches(networkId) }
    static func isPublishedIDFM(networkId: String) -> Bool { false }
}
import Combine

// EXTRACTED_PRODUCTION_MODELS

@MainActor
private enum Checks { static var count = 0 }

@MainActor
private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    Checks.count += 1
    precondition(condition(), message)
}

extension DateFormatter {
    static let shortDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

enum CitywayLineScheduleService {
    static func dayKey(_ date: Date) -> String { DateFormatter.shortDate.string(from: date) }
}

struct BusRoute { let networkId = "01-COROBVS" }
struct ScheduleTrip { let id: Int }
struct DirectionBundle { let directionNames: [Int: String] }
struct CitywayScheduleStop { let id: Int }
struct ScheduleCell { let isCanceled: Bool }
struct LineScheduleTimelineStop { let stop: CitywayScheduleStop; let cell: ScheduleCell }
struct CitywayStopTime { let isCancelled: Bool }
struct ManualStopSuppressionInfo: Equatable { let reason: String }
struct SuppressionMessage { let reason: String }
struct Disruptions { let skippedStopIds: Set<String> = []; let skippedNames: Set<String> = [] }

// Only the non-IDFM status paths are exercised here. IDFM dependencies retain
// their production shapes and fail if any test unexpectedly calls that provider.
enum IDFMTransportSource {
    static func matches(_ networkId: String) -> Bool {
        networkId.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare("IDFM") == .orderedSame
    }
}
enum IDFMGTFSNativeSchedule {
    struct NativeCourse {
        let journeyRef: String
        let serviceDay: String
    }
}
struct IDFMPrimCall { let isCancelled: Bool }

extension Collection {
    subscript(safe index: Index) -> Element? { indices.contains(index) ? self[index] : nil }
}

@MainActor
final class Gate {
    private(set) var entered = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async {
        entered = true
        await withCheckedContinuation { continuation = $0 }
    }
    func release() { continuation?.resume(); continuation = nil }
    func waitUntilEntered() async {
        for _ in 0..<10_000 {
            if entered { return }
            await Task.yield()
        }
        preconditionFailure("Deferred request did not start")
    }
}

@MainActor
final class SupabaseService {
    enum Failure: Error { case unavailable }
    struct Reply {
        let json: String
        var fails = false
        var gate: Gate?
    }
    static let shared = SupabaseService()
    var replies: [String: [Reply]] = [:]
    var requests: [(table: String, query: [String: String])] = []
    func reset() { replies = [:]; requests = [] }
    func fetchPublicTransitDisruptions<T: Decodable>(from table: String, query: [String: String], select: String) async throws -> [T] {
        try await fetch(from:table,query:query,select:select)
    }
    func fetch<T: Decodable>(from table: String, query: [String: String], select: String) async throws -> [T] {
        requests.append((table, query))
        let reply: Reply
        if var queued = replies[table], !queued.isEmpty {
            reply = queued.removeFirst()
            replies[table] = queued
        } else {
            reply = Reply(json: "[]")
        }
        if let gate = reply.gate { await gate.wait() }
        if reply.fails { throw Failure.unavailable }
        return try JSONDecoder().decode([T].self, from: Data(reply.json.utf8))
    }
    static func tripIdsMatch(_ lhs: String, _ rhs: String) -> Bool {
        lhs.caseInsensitiveCompare(rhs) == .orderedSame
    }
}

@MainActor
enum SharedSuppressionCache {
    static var savedDays: [String] = []
    static func load(networkId: String, date: Date) -> [String: ManualStopSuppressionInfo]? { nil }
    static func save(networkId: String, date: Date, lookup: [String: ManualStopSuppressionInfo]) {
        savedDays.append(CitywayLineScheduleService.dayKey(date))
    }
}

@MainActor
enum ManualStopSuppressionLookup {
    static var lookup: [String: ManualStopSuppressionInfo] = [:]
    static func load(networkId: String, date: Date) async -> (
        lookup: [String: ManualStopSuppressionInfo], messagesByTrip: [String: SuppressionMessage]
    ) { (lookup, [:]) }
}

@MainActor
final class LineScheduleMapViewModel {
    // EXTRACTED_PRODUCTION_DECLARATIONS

    // Minimal inputs supplied by the schedule, geometry and operator providers.
    let route = BusRoute()
    var currentServiceDate: Date { selectedDate }
    let hasFreshPublishedIDFMForecast = false
    struct Forecast { let tripCanceled: Bool }
    let publishedIDFMForecast: Forecast? = nil
    var citywayDirection = 1
    var gtfsDirectionId = 0
    var preloadedDirections: [RouteDirection] = []
    var bundle: DirectionBundle?
    var selectedTripId: Int? = 122636773
    var currentTrip: ScheduleTrip? { selectedTripId.map(ScheduleTrip.init) }
    private var idfmNativeCourses: [Int: IDFMGTFSNativeSchedule.NativeCourse] = [:]
    private var idfmNativeVersion = 0
    var isToday: Bool { Calendar.current.isDateInToday(selectedDate) }
    private func clearIDFMRealtime() {
        preconditionFailure("Unexpected IDFM realtime reset in a non-IDFM fixture")
    }
    private func startIDFMRealtime() {
        preconditionFailure("Unexpected IDFM realtime startup in a non-IDFM fixture")
    }
    private func idfmPrimCall(for row: LineScheduleTimelineStop) -> IDFMPrimCall? {
        preconditionFailure("Unexpected IDFM realtime lookup in a non-IDFM fixture")
    }
    let disruptionSkippedStops = Disruptions()
    let anchorCacheKey = 0 // Keep fixed to expose missing visual invalidation.
    let timelineStops = (0..<29).map { index in
        LineScheduleTimelineStop(stop: .init(id: index), cell: .init(isCanceled: index >= 11))
    }
    var directionMapStops: [CitywayScheduleStop] { timelineStops.map(\.stop) }
    var mapStopIndexByRow: [Int] { Array(timelineStops.indices) }
    var identityReplies: [(id: String?, gate: Gate?)] = []
    func resolvedFavoriteTripId() async -> String? {
        guard !identityReplies.isEmpty else { return nil }
        let reply = identityReplies.removeFirst()
        if let gate = reply.gate { await gate.wait() }
        return reply.id
    }
    func isStopManuallySkipped(_ row: LineScheduleTimelineStop) -> Bool { false }
    func citywayStopTime(for row: LineScheduleTimelineStop) -> CitywayStopTime? { nil }
    func isGtfsStopSkipped(_ row: LineScheduleTimelineStop) -> Bool { false }
    func isStopDisrupted(_ stop: CitywayScheduleStop) -> Bool { false }
}

// Same-file access permits assertions on actual private cache state without
// test hooks or visibility changes in the shipping implementation.
extension LineScheduleMapViewModel {
    fileprivate func primeVisualCaches() {
        cachedTimelineRowSignature = 777
        _ = mapDisruptedStopIds
    }
    fileprivate var visualCacheWasInvalidated: Bool {
        cachedTimelineRowSignature == nil && cachedMapDisruptedStopIdsKey == nil
    }
    fileprivate func resetIdentity() { resetResolvedGtfsTripId(for: nil) }
    fileprivate func updateDirection(_ direction: Int) { updateGtfsDirection(for: direction) }
}

@main
struct LineScheduleManualStatusRegressionTests {
    @MainActor
    static func fixture() -> LineScheduleMapViewModel {
        SupabaseService.shared.reset()
        SharedSuppressionCache.savedDays = []
        ManualStopSuppressionLookup.lookup = [:]
        let vm = LineScheduleMapViewModel()
        vm.selectedDate = DateFormatter.shortDate.date(from: "2026-09-11")!
        return vm
    }

    @MainActor
    static func queue(_ cancellation: String = "[]", delay: String = "[]") {
        SupabaseService.shared.replies["cancelled_trips"] = [.init(json: cancellation)]
        SupabaseService.shared.replies["delayed_trips"] = [.init(json: delay)]
    }

    @MainActor
    static func main() async {
        do {
            let vm = fixture()
            vm.updateDirection(2)
            require(vm.gtfsDirectionId == 1, "Cityway return maps to GTFS 1 without preloaded directions")
            vm.updateDirection(1)
            require(vm.gtfsDirectionId == 0, "Cityway outbound maps to GTFS 0 without preloaded directions")

            vm.preloadedDirections = [
                .init(directionId: 0, terminusNames: ["Hôpital"]),
                .init(directionId: 1, terminusNames: ["Gare"]),
            ]
            vm.bundle = .init(directionNames: [1: "Autre destination", 2: "Autre destination"])
            vm.updateDirection(2)
            require(vm.gtfsDirectionId == 1, "An unmatched return name uses the numeric fallback")
            vm.updateDirection(1)
            require(vm.gtfsDirectionId == 0, "An unmatched outbound name uses the numeric fallback")

            vm.bundle = .init(directionNames: [1: "GARE", 2: "Hopital"])
            vm.updateDirection(2)
            require(vm.gtfsDirectionId == 0, "A matching terminus takes priority over the return fallback")
            vm.updateDirection(1)
            require(vm.gtfsDirectionId == 1, "A matching terminus takes priority over the outbound fallback")
        }

        do {
            let vm = fixture()
            require(vm.timelineStops.filter(vm.isTimelineStopCanceled).count == 18, "Operator-only fixture has 18 skipped stops")
            queue(#"[{"tripId":"122636773","reason":""}]"#)
            await vm.refreshManualTripStatus()
            require(vm.currentTripCancelled, "An empty reason still cancels the whole trip")
            require(vm.cancellationReason.isEmpty, "The empty reason is preserved")
            require(vm.timelineStops.allSatisfy(vm.isTimelineStopCanceled), "Manual cancellation applies to all 29 rows")
            require(vm.mapDisruptedStopIds.count == 29, "Manual cancellation applies to all 29 map stops")
            vm.selectedTripId = 122636774
            vm.resetIdentity()
            require(!vm.currentTripCancelled, "The next uncancelled trip is unaffected")
            require(vm.mapDisruptedStopIds.count == 18, "The next trip keeps only its operator skipped stops")
        }

        do {
            let vm = fixture()
            queue(#"[{"tripId":"122636773","reason":"Original"}]"#,
                  delay: #"[{"tripId":"122636773","delayMinutes":3,"reason":"Original"}]"#)
            await vm.refreshManualTripStatus()
            require(vm.currentTripCancelled, "Warm cancellation cache")
            require(vm.currentTripManualDelayMinutes == 3, "Warm delay cache")
            vm.primeVisualCaches()
            queue(#"[{"tripId":"another-trip","reason":"Replacement"}]"#,
                  delay: #"[{"tripId":"122636773","delayMinutes":7,"reason":"Updated"}]"#)
            await vm.refreshManualTripStatus()
            require(vm.visualCacheWasInvalidated, "Status updates invalidate map and timeline before either reads")
            require(!vm.currentTripCancelled, "Same-count replacement restores the current trip")
            require(vm.currentTripManualDelayMinutes == 7, "Same-count delay change invalidates its memo")
            require(vm.currentTripManualDelayInfo?.reason == "Updated", "The updated delay reason is visible")
            require(vm.mapDisruptedStopIds.count == 18, "Restoration preserves Cityway-only skipped stops")
            queue(#"[{"tripId":"122636773","reason":"First reason"}]"#)
            await vm.refreshManualTripStatus()
            require(vm.cancellationReason == "First reason", "Warm the replacement cancellation reason")
            queue(#"[{"tripId":"122636773","reason":"Edited reason"}]"#)
            await vm.refreshManualTripStatus()
            require(vm.cancellationReason == "Edited reason", "Same-count reason edit is not cached forever")
        }

        do {
            let vm = fixture()
            queue(#"[{"tripId":"122636773","reason":"Absence conducteur"}]"#,
                  delay: #"[{"tripId":"122636773","delayMinutes":12,"reason":"Known"}]"#)
            await vm.refreshManualTripStatus()
            SupabaseService.shared.replies = [
                "cancelled_trips": [.init(json: "[]", fails: true)],
                "delayed_trips": [.init(json: "[]", fails: true)],
            ]
            await vm.refreshManualTripStatus()
            require(vm.currentTripCancelled, "A failed fetch retains known cancellation")
            require(vm.currentTripManualDelayMinutes == 12, "A failed fetch retains known delay")
            require(vm.mapDisruptedStopIds.count == 29, "Failure does not restore any cancelled map stop")
            queue()
            await vm.refreshManualTripStatus()
            require(!vm.currentTripCancelled, "A successful empty result restores the trip")
            require(vm.currentTripManualDelayInfo == nil, "A successful empty result removes its delay")
            require(vm.mapDisruptedStopIds.count == 18, "Successful restoration preserves operator cancellations")
        }

        do {
            let vm = fixture()
            queue(#"[{"tripId":"122636773","reason":"Old day"}]"#)
            await vm.refreshManualTripStatus()
            let gate = Gate()
            ManualStopSuppressionLookup.lookup = ["old-stop": .init(reason: "Old day")]
            SupabaseService.shared.replies["cancelled_trips"] = [
                .init(json: #"[{"tripId":"122636773","reason":"Stale response"}]"#, gate: gate),
            ]
            let old = Task { await vm.refreshManualTripStatus() }
            await gate.waitUntilEntered()
            vm.selectedDate = DateFormatter.shortDate.date(from: "2026-09-12")!
            require(!vm.currentTripCancelled, "Changing day immediately hides old cancellation for the same trip ID")
            require(vm.manualStopSuppressionLookup.isEmpty, "Changing day clears old manual stop state")
            gate.release()
            await old.value
            require(!vm.currentTripCancelled, "Old-day response cannot cancel the same trip ID on a new day")
            require(vm.manualStopSuppressionLookup.isEmpty, "Old-day response cannot restore stale stop suppression")
            require(SharedSuppressionCache.savedDays.isEmpty, "Rejected response cannot poison the new day's cache")
        }

        do {
            let vm = fixture()
            let gate = Gate()
            SupabaseService.shared.replies["cancelled_trips"] = [
                .init(json: #"[{"tripId":"122636773","reason":"Old request"}]"#, gate: gate),
                .init(json: #"[{"tripId":"122636773","reason":"Latest request"}]"#),
            ]
            let old = Task { await vm.refreshManualTripStatus() }
            await gate.waitUntilEntered()
            await vm.refreshManualTripStatus()
            require(vm.cancellationReason == "Latest request", "The latest overlapping status request wins")
            gate.release()
            await old.value
            require(vm.cancellationReason == "Latest request", "Late same-day response cannot overwrite the newer status")
        }

        do {
            let vm = fixture()
            let gate = Gate()
            vm.identityReplies = [("12092", gate)]
            let old = Task { await vm.refreshResolvedGtfsTripId() }
            await gate.waitUntilEntered()
            vm.selectedDate = DateFormatter.shortDate.date(from: "2026-09-12")!
            gate.release()
            await old.value
            require(vm.resolvedGtfsTripId == nil, "An identity resolved for yesterday cannot bind the same ID today")
        }

        do {
            let vm = fixture()
            queue(#"[{"tripId":"12092","reason":"Absence conducteur"}]"#)
            await vm.refreshManualTripStatus()
            require(!vm.currentTripCancelled, "A GTFS cancellation waits for the actual identity")
            require(vm.mapDisruptedStopIds.count == 18, "Warm partial map cache before identity is resolved")
            vm.primeVisualCaches()
            let gate = Gate()
            vm.identityReplies = [("old-trip", gate), ("12092", nil)]
            let old = Task { await vm.refreshResolvedGtfsTripId() }
            await gate.waitUntilEntered()
            await vm.refreshResolvedGtfsTripId()
            require(vm.visualCacheWasInvalidated, "Resolved identity invalidates partial timeline/map state")
            require(vm.resolvedGtfsTripId == "12092", "The latest identity request wins")
            require(vm.currentTripCancelled, "The resolved GTFS identity activates manual cancellation")
            require(vm.timelineStops.allSatisfy(vm.isTimelineStopCanceled), "Every timeline row is cancelled after identity resolution")
            require(vm.mapDisruptedStopIds.count == 29, "Map updates before any timeline cache rebuild")
            gate.release()
            await old.value
            require(vm.resolvedGtfsTripId == "12092", "Old identity cannot overwrite the current result")
            require(vm.mapDisruptedStopIds.count == 29, "Late identity does not remove cancelled map flags")
        }

        do {
            let vm = fixture()
            let gate = Gate()
            vm.identityReplies = [("12092", gate)]
            let old = Task { await vm.refreshResolvedGtfsTripId() }
            await gate.waitUntilEntered()
            vm.citywayDirection = 2
            gate.release()
            await old.value
            require(vm.resolvedGtfsTripId == nil, "Changing direction rejects an old identity even with the same trip ID")
        }

        print("LineSchedule manual-status regression tests passed: \(Checks.count) assertions")
    }
}

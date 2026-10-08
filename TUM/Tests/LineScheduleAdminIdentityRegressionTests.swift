// Executed by run_line_schedule_admin_identity_tests.py. The admin action and
// complete trip resolver are extracted from production; transport is isolated.
import Foundation

// EXTRACTED_MODELS

@MainActor private var checkCount = 0
@MainActor private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    checkCount += 1
    precondition(condition(), message)
}

extension DateFormatter {
    static let shortDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

@MainActor final class Gate {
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

struct BusRoute { var networkId = "TOHM"; var routeId = "A2" }
struct ScheduleTrip {
    let id: Int
    let destination = "Collège Aubrac"
    let idfmGTFSJourneyRef: String? = nil
}
struct ScheduleStop { var id = "gare" }
struct ScheduleCell { var displayTime = "16:48" }
struct Schedule {
    let trips: [ScheduleTrip]
    var stops = [ScheduleStop()]
    var departureClock = "16:48"
    func cell(stop: ScheduleStop, tripId: Int) -> ScheduleCell? { ScheduleCell(displayTime: departureClock) }
}
struct AdminTripNotificationRecord {}
struct AdminPermissions { func hasPermission(_ permission: String) -> Bool { true } }

enum GTFSAppSource {
    static var enabledNetworks: Set<String> = ["STAR"]
    static var resolutionFails = false
    static func resolve(networkId: String) async throws -> Bool {
        if resolutionFails { throw URLError(.notConnectedToInternet) }
        return isEnabled(networkId: networkId)
    }
    static func isEnabled(networkId: String) -> Bool { enabledNetworks.contains(networkId) }
}
struct AvailableTrip { let tripId: String }
@MainActor final class GTFSAppDataService {
    static let shared = GTFSAppDataService()
    var ids: [String] = []
    var queries: [(network: String, route: String, direction: Int?, date: Date)] = []
    var gate: Gate?
    var fails = false
    func trips(networkId: String, routeId: String, directionId: Int?, date: Date) async throws -> [AvailableTrip] {
        queries.append((networkId, routeId, directionId, date))
        if let gate { await gate.wait() }
        if fails { throw URLError(.timedOut) }
        return ids.map(AvailableTrip.init)
    }
}

// Published IDFM must use the raw VPS identity, never the legacy native wrapper.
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
    static func favoriteID(journeyRef: String, day: String) -> String? {
        preconditionFailure("Unexpected legacy native IDFM identity in an admin fixture")
    }
}

@MainActor enum CitywayScheduleMapStore {
    static var result: String?
    static var gate: Gate?
    static var callCount = 0
    static var requestedJourneyIds: [Int] = []
    static var journeyResult: Int?
    static var journeyQueries: [(network: String, trip: String, date: Date)] = []
    static func tripId(networkId: String, vJourneyId: Int, date: Date) async -> String? {
        callCount += 1
        requestedJourneyIds.append(vJourneyId)
        if let gate { await gate.wait() }
        return result
    }
    static func vJourneyId(networkId: String, tripId: String, date: Date) async -> Int? {
        journeyQueries.append((networkId, tripId, date))
        return journeyResult
    }
}

@MainActor final class SupabaseService {
    static let shared = SupabaseService()
    struct Lookup {
        let networkId: String
        let routeId: String
        let stopId: String
        let clock: String
        let directionId: Int
        let serviceDate: Date
    }
    var matchedTrip: String?
    var lookups: [Lookup] = []
    var statusQueries: [[String: String]] = []
    var statusGate: Gate?
    var missingTripIds: Set<String> = []
    var identityQueries: [[String: String]] = []
    var identityFails = false
    var statusFails = false
    func lookupTripId(networkId: String, routeId: String, stopId: String, clock: String,
                      directionId: Int, headsign: String?, serviceDate: Date) async -> String? {
        lookups.append(.init(networkId: networkId, routeId: routeId, stopId: stopId,
                             clock: clock, directionId: directionId, serviceDate: serviceDate))
        return matchedTrip
    }
    func fetch<T: Decodable>(from table: String, query: [String: String], select: String,
                             limit: Int) async throws -> [T] {
        if table == "trips" {
            identityQueries.append(query)
            if identityFails { throw URLError(.notConnectedToInternet) }
            let tripId = String(query["trip_id"]!.dropFirst(3))
            let data = try JSONSerialization.data(withJSONObject:
                missingTripIds.contains(tripId) ? [] : [["tripId": tripId]])
            return try JSONDecoder().decode([T].self, from: data)
        }
        statusQueries.append(query)
        if statusFails { throw URLError(.timedOut) }
        if table == "delayed_trips", let statusGate { await statusGate.wait() }
        return try JSONDecoder().decode([T].self, from: Data("[]".utf8))
    }
}

@MainActor enum TripAdminAPI {
    static var notificationQueries: [(network: String, trip: String, date: String)] = []
    static func fetchNotification(networkId: String, tripId: String,
                                   date: String) async -> AdminTripNotificationRecord? {
        notificationQueries.append((networkId, tripId, date))
        return nil
    }
}

@MainActor final class LineScheduleMapViewModel {
    var route = BusRoute()
    var selectedDate = DateFormatter.shortDate.date(from: "2026-09-11")!
    var gtfsServiceDateByInt: [Int: Date] = [:]
    // EXTRACTED_SERVICE_DATE
    var selectedTripId: Int? = 125793055
    var currentTrip: ScheduleTrip? { selectedTripId.map(ScheduleTrip.init) }
    var departureStopId = "gare"
    var departureClock = "16:48"
    var activeSchedule: Schedule? {
        currentTrip.map { Schedule(trips: [$0], stops: [.init(id: departureStopId)], departureClock: departureClock) }
    }
    var gtfsTripIdByInt: [Int: String] = [:]
    private var idfmNativeCourses: [Int: IDFMGTFSNativeSchedule.NativeCourse] = [:]
    private var adminTripResolutionGeneration = 0
    private var adminTripResolution: (sourceId: Int, tripId: String, date: Date, direction: Int, gtfsSource: Bool)?
    private var tripIdentityGeneration = 0
    var resolvedGtfsTripId: String?
    func setResolvedGtfsTripId(_ tripId: String?, for sourceId: Int) {
        resolvedGtfsTripId = tripId
    }
    var usesGtfsSource = false
    var gtfsDirectionId = 0
    var currentTripCancelled = false
    var cancellationReason = ""
    func favoriteStopId(for stop: ScheduleStop) -> String { stop.id }

    // EXTRACTED_RESOLVER
}

@MainActor final class AdminScreen {
    let vm = LineScheduleMapViewModel()
    var route: BusRoute { vm.route }
    let admin = AdminPermissions()
    var adminGtfsTripId: String?
    var adminTripError: String?
    var adminTripGeneration = 0
    var adminTripNotification: AdminTripNotificationRecord?
    var adminDelayInfo: DelayedTrip?
    var adminIsCancelled = false
    var adminCancelReason = ""
    func pushAdminGpsFixToViewModel() {}
    func refresh() async { await refreshAdminTripContext() }

    // EXTRACTED_ADMIN
}

@main struct LineScheduleAdminIdentityRegressionTests {
    @MainActor static func fixture() -> AdminScreen {
        GTFSAppSource.enabledNetworks = ["STAR"]
        GTFSAppSource.resolutionFails = false
        TripAdminAPI.notificationQueries = []
        GTFSAppDataService.shared.ids = []
        GTFSAppDataService.shared.queries = []
        GTFSAppDataService.shared.gate = nil
        GTFSAppDataService.shared.fails = false
        CitywayScheduleMapStore.result = nil
        CitywayScheduleMapStore.gate = nil
        CitywayScheduleMapStore.callCount = 0
        CitywayScheduleMapStore.requestedJourneyIds = []
        CitywayScheduleMapStore.journeyResult = nil
        CitywayScheduleMapStore.journeyQueries = []
        SupabaseService.shared.matchedTrip = nil
        SupabaseService.shared.lookups = []
        SupabaseService.shared.statusQueries = []
        SupabaseService.shared.statusGate = nil
        SupabaseService.shared.missingTripIds = []
        SupabaseService.shared.identityQueries = []
        SupabaseService.shared.identityFails = false
        SupabaseService.shared.statusFails = false
        return AdminScreen()
    }

    @MainActor static func main() async {
        let n12Trip = "IDFM:stif:local-264587-C01420-72023"
        let civilDay = DateFormatter.shortDate.date(from: "2026-10-08")!
        let serviceDay = DateFormatter.shortDate.date(from: "2026-10-07")!
        func publishedN12() -> AdminScreen {
            let screen = fixture()
            GTFSAppSource.enabledNetworks.insert("IDFM")
            screen.vm.route = BusRoute(networkId: "IDFM", routeId: "IDFM:C01420")
            screen.vm.usesGtfsSource = true
            screen.vm.selectedDate = civilDay
            screen.vm.gtfsServiceDateByInt[125793055] = serviceDay
            screen.vm.gtfsTripIdByInt[125793055] = n12Trip
            GTFSAppDataService.shared.ids = [n12Trip]
            return screen
        }
        do {
            let screen = publishedN12()
            await screen.refresh()
            require(screen.adminGtfsTripId == n12Trip, "Published IDFM admin retains the complete operator trip ID, never the map integer or mission")
            require(!LineScheduleSourcePolicy.usesLegacyIDFM(networkId: "IDFM"), "Published IDFM is eligible for manual course management")
            let query = GTFSAppDataService.shared.queries.first!
            require(query.network == "IDFM" && query.route == "IDFM:C01420" && query.direction == 0
                    && query.date == serviceDay && query.date != civilDay,
                    "N12 displayed after midnight validates the previous GTFS service day")
            require(SupabaseService.shared.statusQueries.count == 2 && SupabaseService.shared.statusQueries.allSatisfy {
                $0["network_id"] == "eq.IDFM" && $0["trip_id"] == "eq." + n12Trip
                    && ($0["cancellation_date"] ?? $0["delay_date"]) == "eq.2026-10-07"
            }, "Cancellation and delay contexts both use the raw N12 identity on service day 7, not civil day 8")
            let notification = TripAdminAPI.notificationQueries.first!
            require(notification.network == "IDFM" && notification.trip == n12Trip && notification.date == "2026-10-07",
                    "Manual notification context uses the same previous service day")
            require(SupabaseService.shared.identityQueries.isEmpty && SupabaseService.shared.lookups.isEmpty
                    && CitywayScheduleMapStore.callCount == 0,
                    "Published IDFM never validates against SQL schedules or guesses a Cityway course")
        }
        do {
            let screen = publishedN12()
            GTFSAppSource.enabledNetworks.remove("IDFM")
            await screen.refresh()
            require(LineScheduleSourcePolicy.usesLegacyIDFM(networkId: "IDFM") && screen.adminGtfsTripId == nil,
                    "Without published source activation IDFM does not expose a guessed GTFS admin identity")
            require(GTFSAppDataService.shared.queries.isEmpty && SupabaseService.shared.identityQueries.isEmpty
                    && SupabaseService.shared.statusQueries.isEmpty,
                    "An absent source cannot fall through to arbitrary SQL or admin status reads")
        }
        do {
            let screen = publishedN12()
            GTFSAppSource.resolutionFails = true
            await screen.refresh()
            require(screen.adminGtfsTripId == nil && screen.adminTripError != nil,
                    "Published source resolution failure leaves IDFM actions unavailable with a retryable error")
            require(SupabaseService.shared.identityQueries.isEmpty && SupabaseService.shared.statusQueries.isEmpty,
                    "A source outage cannot revive old SQL IDFM identities")
        }
        for missing in ["mapping", "service", "source"] {
            let screen = publishedN12()
            if missing == "mapping" { screen.vm.gtfsTripIdByInt = [:] }
            if missing == "service" { GTFSAppDataService.shared.ids = [] }
            if missing == "source" { screen.vm.usesGtfsSource = false }
            await screen.refresh()
            require(screen.adminGtfsTripId == nil && screen.adminTripError != nil,
                    "IDFM action stays unavailable when its \(missing) identity evidence is absent")
            require(SupabaseService.shared.statusQueries.isEmpty && SupabaseService.shared.identityQueries.isEmpty,
                    "Missing \(missing) evidence cannot enable a different course's admin status")
        }
        for change in ["course", "service-day", "direction"] {
            let screen = publishedN12(), gate = Gate()
            GTFSAppDataService.shared.gate = gate
            let request = Task { await screen.refresh() }
            await gate.waitUntilEntered()
            if change == "course" { screen.vm.selectedTripId = 125793056 }
            if change == "service-day" { screen.vm.gtfsServiceDateByInt[125793055] = civilDay }
            if change == "direction" { screen.vm.gtfsDirectionId = 1 }
            gate.release()
            await request.value
            require(screen.adminGtfsTripId == nil && SupabaseService.shared.statusQueries.isEmpty,
                    "Late N12 validation cannot authorize another \(change) while the civil calendar stays on day 8")
        }
        do {
            let screen = publishedN12(), gate = Gate()
            SupabaseService.shared.statusGate = gate
            let request = Task { await screen.refresh() }
            await gate.waitUntilEntered()
            screen.vm.gtfsServiceDateByInt[125793055] = civilDay
            screen.adminDelayInfo = DelayedTrip(tripId: "next-service-day", delayMinutes: 7, reason: nil)
            gate.release()
            await request.value
            require(screen.adminGtfsTripId == nil && screen.adminDelayInfo?.tripId == "next-service-day",
                    "Late previous-day admin status cannot overwrite the new service day's context")
        }
        do {
            let screen = fixture()
            screen.vm.route = BusRoute(networkId: "STAR", routeId: "7-0054")
            screen.vm.usesGtfsSource = true
            screen.vm.gtfsTripIdByInt[125793055] = "0007:trip/01"
            GTFSAppDataService.shared.ids = ["0007:trip/01"]
            SupabaseService.shared.identityFails = true
            await screen.refresh()
            require(screen.adminGtfsTripId == "0007:trip/01", "API-only STAR course keeps exact ID including leading zeroes")
            require(SupabaseService.shared.identityQueries.isEmpty && SupabaseService.shared.lookups.isEmpty,
                    "STAR admin actions do not require or substitute a SQL timetable identity")
            require(CitywayScheduleMapStore.callCount == 0, "STAR never guesses a Cityway identity")
            let query = GTFSAppDataService.shared.queries.first!
            require(query.network == "STAR" && query.route == "7-0054" && query.direction == 0
                    && query.date == screen.vm.selectedDate, "API validation is scoped to line, direction and service date")
            require(SupabaseService.shared.statusQueries.allSatisfy {
                $0["trip_id"] == "eq.0007:trip/01" && $0["network_id"] == "eq.STAR"
            }, "Manual statuses retain the exact STAR identity")
        }
        do {
            let screen = fixture()
            screen.vm.route.networkId = "STAR"
            screen.vm.usesGtfsSource = true
            screen.vm.gtfsTripIdByInt[125793055] = "absent-on-selected-day"
            SupabaseService.shared.matchedTrip = "unrelated-SQL-course"
            await screen.refresh()
            require(screen.adminGtfsTripId == nil && screen.adminTripError != nil,
                    "An inactive STAR course cannot be manually cancelled on another service date")
            require(SupabaseService.shared.identityQueries.isEmpty && SupabaseService.shared.lookups.isEmpty,
                    "Missing API course is never replaced by an old SQL match")
        }
        do {
            let screen = fixture()
            screen.vm.route.networkId = "STAR"
            screen.vm.usesGtfsSource = true
            screen.vm.gtfsTripIdByInt[125793055] = "original"
            GTFSAppDataService.shared.ids = ["original"]
            GTFSAppDataService.shared.fails = true
            await screen.refresh()
            require(screen.adminGtfsTripId == nil && screen.adminTripError != nil,
                    "Failed API validation exposes an error instead of leaving an admin action enabled")
        }
        do {
            let screen = fixture()
            screen.vm.route.networkId = "STAR"
            screen.vm.usesGtfsSource = true
            screen.vm.gtfsTripIdByInt[125793055] = "original"
            GTFSAppDataService.shared.ids = ["original"]
            let gate = Gate()
            GTFSAppDataService.shared.gate = gate
            let request = Task { await screen.refresh() }
            await gate.waitUntilEntered()
            screen.vm.selectedDate = screen.vm.selectedDate.addingTimeInterval(86400)
            gate.release()
            await request.value
            require(screen.adminGtfsTripId == nil && SupabaseService.shared.statusQueries.isEmpty,
                    "A late API response cannot enable cancellation for a different day")
        }
        do {
            let screen = fixture()
            screen.vm.usesGtfsSource = true
            let journey = await screen.vm.resolvedFavoriteCitywayJourneyId(tripId: "operator:trip:2657")
            require(journey == nil, "A GTFS map hash must never be saved as a Cityway journey when mapping is absent")
            let query = CitywayScheduleMapStore.journeyQueries.first!
            require(query.network == screen.vm.route.networkId && query.trip == "operator:trip:2657"
                    && query.date == screen.vm.selectedDate,
                    "Favorite journey resolution uses the canonical trip, exact network and selected service date")
        }
        do {
            let screen = fixture()
            screen.vm.usesGtfsSource = true
            CitywayScheduleMapStore.journeyResult = 7654321
            let journey = await screen.vm.resolvedFavoriteCitywayJourneyId(tripId: "operator:trip:2657")
            require(journey == 7654321 && journey != screen.vm.currentTrip?.id,
                    "A GTFS favorite saves the real dated Cityway journey instead of the internal map ID")
        }
        do {
            let screen = fixture()
            let journey = await screen.vm.resolvedFavoriteCitywayJourneyId(tripId: "operator:trip:2657")
            require(journey == screen.vm.currentTrip?.id && CitywayScheduleMapStore.journeyQueries.isEmpty,
                    "A native Cityway schedule keeps its actual journey without an unnecessary lookup")
            screen.vm.selectedTripId = nil
            let missing = await screen.vm.resolvedFavoriteCitywayJourneyId(tripId: "operator:trip:2657")
            require(missing == nil, "No selected course means no Cityway identity")
        }
        do {
            let screen = fixture()
            screen.vm.usesGtfsSource = true
            screen.vm.gtfsTripIdByInt[125793055] = "operator:trip:2657"
            await screen.refresh()
            require(screen.adminGtfsTripId == "operator:trip:2657", "Admin uses original GTFS id, never the internal integer")
            require(CitywayScheduleMapStore.callCount == 0, "GTFS identity needs no Cityway mapping")
            require(SupabaseService.shared.statusQueries.allSatisfy { $0["trip_id"] == "eq.operator:trip:2657" }, "Manual status reads use the same canonical id")
        }
        do {
            let screen = fixture()
            SupabaseService.shared.matchedTrip = "2657"
            await screen.refresh()
            require(screen.adminGtfsTripId == "2657", "A rotated TOHM Cityway journey resolves through its timetable")
            let lookup = SupabaseService.shared.lookups.first!
            require(lookup.networkId == "TOHM" && lookup.routeId == "A2", "Fallback stays on the selected line")
            require(lookup.stopId == "gare" && lookup.clock == "16:48", "Fallback matches the scheduled first departure")
            require(lookup.directionId == 0 && lookup.serviceDate == screen.vm.selectedDate, "Fallback preserves GTFS direction and service date")
            require(SupabaseService.shared.statusQueries.allSatisfy { $0["trip_id"] == "eq.2657" }, "Rotated Cityway id is never written as the admin trip id")
        }
        do {
            let screen = fixture()
            CitywayScheduleMapStore.result = "2657"
            await screen.refresh()
            require(screen.adminGtfsTripId == "2657", "Existing Cityway bindings remain supported")
            require(SupabaseService.shared.lookups.isEmpty, "Exact bindings do not invoke a timetable guess")
        }
        do {
            let screen = fixture()
            screen.vm.route = BusRoute(networkId: "KO2", routeId: "640")
            screen.vm.usesGtfsSource = true
            screen.vm.gtfsTripIdByInt[125793055] = "24142"
            SupabaseService.shared.missingTripIds = ["24142"]
            SupabaseService.shared.matchedTrip = "2024142"
            await screen.refresh()
            require(screen.adminGtfsTripId == "2024142", "A stale cached GTFS id resolves to the current trip before an admin action")
            require(screen.vm.resolvedGtfsTripId == "2024142", "The map immediately adopts the validated replacement identity")
            let favoriteId = await screen.vm.resolvedFavoriteTripId()
            require(favoriteId == "2024142", "Later status refreshes retain the validated replacement")
            require(SupabaseService.shared.identityQueries.count == 2, "Both the stale and replacement identities are checked live")
            require(SupabaseService.shared.identityQueries.allSatisfy {
                $0["network_id"] == "eq.KO2" && $0["route_id"] == "eq.640"
            }, "Live identity checks stay on the selected network and line")
            require(SupabaseService.shared.statusQueries.allSatisfy { $0["trip_id"] == "eq.2024142" }, "Status reads target the replacement trip")
        }
        do {
            let screen = fixture()
            screen.adminGtfsTripId = "previous-trip"
            screen.vm.usesGtfsSource = true
            screen.vm.gtfsTripIdByInt[125793055] = "24142"
            SupabaseService.shared.missingTripIds = ["24142"]
            await screen.refresh()
            require(screen.adminGtfsTripId == nil, "An unresolved missing trip never leaves the previous trip actionable")
            require(screen.adminTripError?.contains("horaires") == true, "Missing identity explains that schedules need refreshing")
            require(SupabaseService.shared.statusQueries.isEmpty, "Missing identity does not read another trip's status")
        }
        do {
            let screen = fixture()
            screen.adminGtfsTripId = "previous-trip"
            SupabaseService.shared.identityFails = true
            await screen.refresh()
            require(screen.adminGtfsTripId == nil, "A live identity request failure cannot retain stale actions")
            require(screen.adminTripError != nil, "A failed identity request is visible and can be retried")
        }
        do {
            let screen = fixture()
            screen.adminIsCancelled = true
            SupabaseService.shared.statusFails = true
            await screen.refresh()
            require(screen.adminGtfsTripId == nil, "Failed status reads cannot expose actions with a stale status")
            require(!screen.adminIsCancelled && screen.adminTripError != nil, "Stale cancellation status is cleared and the read failure shown")
        }
        do {
            let screen = fixture()
            // Live incident: Oise Mobilité's current journey remains valid,
            // while its stored GTFS correspondence points at a removed trip.
            screen.vm.route = BusRoute(networkId: "KO2", routeId: "640")
            screen.vm.selectedDate = DateFormatter.shortDate.date(from: "2026-09-15")!
            screen.vm.selectedTripId = 125363048
            screen.vm.gtfsDirectionId = 1
            screen.vm.departureStopId = "60:61205"
            screen.vm.departureClock = "16:15"
            CitywayScheduleMapStore.result = "24142"
            SupabaseService.shared.missingTripIds = ["24142"]
            SupabaseService.shared.matchedTrip = "2024142"
            await screen.refresh()
            require(CitywayScheduleMapStore.requestedJourneyIds == [125363048], "The source identity is Oise Mobilité's vehicleJourneyId, not a GTFS trip id")
            require(screen.adminGtfsTripId == "2024142", "A stale Oise Mobilité correspondence resolves to the current GTFS trip")
            let lookup = SupabaseService.shared.lookups.first!
            require(lookup.stopId == "60:61205" && lookup.clock == "16:15", "Recovery uses the college departure, not the other 16:15 trip")
            require(lookup.networkId == "KO2" && lookup.routeId == "640" && lookup.directionId == 1 && lookup.serviceDate == screen.vm.selectedDate, "Recovery stays on the Oise trip's line, direction and service day")
            require(screen.vm.gtfsTripIdByInt.isEmpty, "A Cityway correction does not pollute the undated GTFS mapping")
            var resolved = await screen.vm.resolvedFavoriteTripId()
            require(resolved == "2024142", "Cityway status refresh uses the verified replacement on the same date")
            screen.vm.selectedDate = screen.vm.selectedDate.addingTimeInterval(86400)
            CitywayScheduleMapStore.result = "next-day-trip"
            resolved = await screen.vm.resolvedFavoriteTripId()
            require(resolved == "next-day-trip", "Cityway replacements cannot leak into the next service date")
        }
        do {
            let screen = fixture()
            let gate = Gate()
            CitywayScheduleMapStore.result = "2657"
            SupabaseService.shared.statusGate = gate
            let first = Task { await screen.refresh() }
            await gate.waitUntilEntered()
            require(screen.adminGtfsTripId == nil, "Actions remain unavailable until cancellation and delay status finish loading")
            CitywayScheduleMapStore.result = "2658"
            SupabaseService.shared.statusGate = nil
            await screen.refresh()
            require(screen.adminGtfsTripId == "2658", "Newer refresh publishes its verified identity")
            gate.release()
            await first.value
            require(screen.adminGtfsTripId == "2658", "An older request for the same selection cannot overwrite a newer identity")
        }
        do {
            let screen = fixture()
            let gate = Gate()
            CitywayScheduleMapStore.gate = gate
            CitywayScheduleMapStore.result = "2657"
            let task = Task { await screen.refresh() }
            await gate.waitUntilEntered()
            screen.vm.selectedTripId = 125793054
            gate.release()
            await task.value
            require(screen.adminGtfsTripId == nil, "An old identity cannot replace a newly selected journey")
            require(SupabaseService.shared.statusQueries.isEmpty, "An obsolete identity performs no admin status reads")
        }
        do {
            let screen = fixture()
            let gate = Gate()
            CitywayScheduleMapStore.result = "2657"
            SupabaseService.shared.statusGate = gate
            let task = Task { await screen.refresh() }
            await gate.waitUntilEntered()
            screen.vm.selectedDate = screen.vm.selectedDate.addingTimeInterval(86400)
            screen.adminDelayInfo = DelayedTrip(tripId: "next-day", delayMinutes: 7, reason: nil)
            gate.release()
            await task.value
            require(screen.adminDelayInfo?.tripId == "next-day", "Old status results cannot clear the next day's admin state")
        }
        print("LineScheduleAdminIdentityRegressionTests: \(checkCount) checks passed")
    }
}

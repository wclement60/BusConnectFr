// Models, display context and sorting helpers are extracted from production.
// Only location/RT inputs, visibility and unrelated UI types are simulated.
import Foundation

struct Color {
    static let blue = Color()
    init() {}
    init?(hex: String) {}
    func darken(by value: Double) -> Color { self }
    var readableTextColor: Color { self }
}
enum IDFMTransportSource { static func matches(_ id: String) -> Bool { false } }
enum IDFMStopDepartureBuilder {
    static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Europe/Paris")!
        return value
    }
}

// EXTRACTED_MODELS

struct Vehicle {
    var meters: Double?
    var speed: Double? = 10
    var isVeryStale = false
}
struct ManualDelay { let delayMinutes: Int }

@MainActor
final class Harness {
    static let atStopMeters: Double = 40
    var now = ISO8601DateFormatter().date(from: "2026-10-07T12:00:00Z")!
    var isToday = true
    var usesLegacyIDFMSchedule: Bool { isIDFM }
    var isIDFM = false
    var isLiveNowSearch = true
    var boardDepartures: [StopDeparture] = []
    var selectedRouteIds: Set<String> = []
    var usesClientPagination = false
    var displayedCount = 3
    var hiddenIDs: Set<String> = []
    var vehicles: [String: Vehicle] = [:]
    var atStopIDs: Set<String> = []
    var approachingIDs: Set<String> = []
    var departingIDs: Set<String> = []
    var manualDelays: [String: Int] = [:]
    var contextCalls: [String: Int] = [:]

    func filterKey(for dep: StopDeparture) -> String { dep.routeId }
    func isDepartureVisible(_ dep: StopDeparture, at date: Date) -> Bool { !hiddenIDs.contains(dep.id) }
    func vehicleFor(_ dep: StopDeparture) -> Vehicle? { vehicles[dep.id] }
    func vehicleDistanceToStop(_ vehicle: Vehicle, dep: StopDeparture) -> Double? { vehicle.meters }
    func manualDelay(for dep: StopDeparture) -> ManualDelay? {
        manualDelays[dep.id].map { ManualDelay(delayMinutes: $0) }
    }
    func isDepartureAtStop(_ dep: StopDeparture) -> Bool { atStopIDs.contains(dep.id) }
    func isDepartureApproaching(_ dep: StopDeparture, atStop: Bool, minutesUntil: Int?) -> Bool {
        !atStop && approachingIDs.contains(dep.id)
    }
    func isDepartureDepartingSoon(_ dep: StopDeparture, atStop: Bool, approaching: Bool, minutesUntil: Int?) -> Bool {
        !atStop && !approaching && departingIDs.contains(dep.id)
    }
    func departureDisplayContext(for dep: StopDeparture) -> DepartureDisplayContext {
        contextCalls[dep.id, default: 0] += 1
        return resolvedDepartureDisplayContext(for: dep)
    }

    // EXTRACTED_LOGIC
}

@main
struct Tests {
    @MainActor static func main() {
        var checks = 0
        func require(_ result: @autoclosure () -> Bool, _ message: String) {
            checks += 1
            precondition(result(), message)
        }
        func row(_ trip: String, seconds: Double, now: Date,
                 route: String = "B", sequence: Int = 1,
                 time: String = "14:00:00", day: String = "2026-10-07") -> StopDeparture {
            StopDeparture(tripId: trip, routeId: route, stopId: "AnatoleFrance",
                          stopSequence: sequence, tripHeadsign: "Destination",
                          routeShortName: route, routeColorHex: nil, routeType: 0,
                          scheduledTime: time, scheduledDate: now.addingTimeInterval(seconds),
                          gtfsServiceDate: day, gtfsTimeZone: "Europe/Paris", sourceNetworkId: "tbm")
        }
        func trips(_ h: Harness) -> [String] { h.filteredDepartureEntries.map { $0.departure.tripId } }

        // TBM screenshot: stale timetable increases while GPS countdown decreases.
        // Sorting raw scheduled time produced 5, 4, 3, 2, approach, 1, 1, 2, 7.
        do {
            let h = Harness()
            let names = ["five", "four", "three", "two-later", "approach", "one-later", "one-first", "two-first", "seven"]
            let seconds = [300.0, 240, 180, 119, 20, 60, 45, 61, 420]
            h.boardDepartures = names.enumerated().map { index, name in
                row(name, seconds: index == 8 ? 420 : Double(-600 + index * 60), now: h.now)
            }
            for (index, dep) in h.boardDepartures.enumerated() where index < 8 {
                h.vehicles[dep.id] = Vehicle(meters: seconds[index] * 10)
            }
            h.approachingIDs = [h.boardDepartures[4].id]
            let entries = h.filteredDepartureEntries
            require(entries.map { $0.departure.tripId } == ["approach", "one-first", "one-later", "two-first", "two-later", "three", "four", "five", "seven"],
                    "TBM board sorts by the same GPS/official deadline shown in its rows")
            require(entries.dropFirst().map { $0.display.minutesUntilDeparture } == [1, 1, 2, 2, 3, 4, 5, 7],
                    "Visible countdowns increase, including sub-minute differences")
            require(entries.first!.display.isApproaching, "Approaching status is retained")
            require(h.contextCalls.count == names.count && h.contextCalls.values.allSatisfy { $0 == 1 },
                    "Every candidate context is computed once, not repeatedly by the comparator")
            require(h.boardDepartures.map(\.tripId) == names, "Presentation does not mutate source order")
            h.contextCalls = [:]
            h.usesClientPagination = true
            require(trips(h) == ["approach", "one-first", "one-later"], "Pagination selects earliest visible deadlines")
            require(h.contextCalls.count == names.count && h.contextCalls.values.allSatisfy { $0 == 1 },
                    "All candidate deadlines are resolved before prefix pagination")
        }

        // Computed position state can disagree with an old stored isAtStop flag.
        do {
            let h = Harness()
            var stored = row("old-stored-at-stop", seconds: 300, now: h.now)
            stored.isAtStop = true
            let current = row("actual-at-stop", seconds: 600, now: h.now)
            let soon = row("departing-soon", seconds: 900, now: h.now)
            h.boardDepartures = [stored, current, soon]
            h.atStopIDs = [current.id]
            h.departingIDs = [soon.id]
            require(trips(h) == [current.tripId, soon.tripId, stored.tripId], "Current display status outranks stale stored flags")
            let shown = h.filteredDepartureEntries
            require(!shown.last!.display.isAtStop && shown.first!.display.isAtStop, "Cell and key share computed at-stop state")
            h.isToday = false
            require(trips(h) == [stored.tripId, current.tripId, soon.tripId], "Historical searches retain absolute schedule order")
        }

        // Manual overlays and exact seconds must affect both display and ordering.
        do {
            let h = Harness()
            var delayed = row("delayed", seconds: 60, now: h.now)
            delayed.delayMinutes = 1
            delayed.rt = .delayed(1)
            let reference = row("reference", seconds: 180, now: h.now)
            let advanced = row("advanced", seconds: 600, now: h.now)
            var rtOnly = row("rt-only", seconds: 1, now: h.now)
            rtOnly.rt = .delayed(2)
            h.manualDelays[delayed.id] = 5
            h.manualDelays[advanced.id] = -8
            h.boardDepartures = [delayed, reference, rtOnly, advanced]
            require(trips(h) == ["advanced", "rt-only", "reference", "delayed"], "Manual delay/advance and RT-only delay are reflected in sorting")
            let shown = h.filteredDepartureEntries
            require(shown.map { $0.display.secondsUntilDeparture } == [120, 121, 180, 360], "Effective seconds include manual overrides exactly once")
            require(shown.map { $0.display.minutesUntilDeparture } == [2, 3, 3, 6], "Effective display matches manual sort deadlines")
            require(delayed.delayMinutes == 1 && advanced.delayMinutes == 0, "Display delay probes do not overwrite source data")
            h.manualDelays[delayed.id] = 0
            require(trips(h).first == "delayed", "A manual zero delay overrides stale RT delay")
        }

        // PRIM's absolute expected date has priority over raw schedule and delay.
        do {
            let h = Harness()
            h.isIDFM = true
            var official = row("prim", seconds: -600, now: h.now)
            official.primExpectedDate = h.now.addingTimeInterval(90)
            official.delayMinutes = 20
            official.isPrimRealtime = true
            let timetable = row("timetable", seconds: 120, now: h.now)
            h.vehicles[official.id] = Vehicle(meters: 20)
            h.boardDepartures = [timetable, official]
            let shown = h.filteredDepartureEntries
            require(shown.map { $0.departure.tripId } == ["prim", "timetable"], "PRIM full expected date sorts before later theoretical departures")
            require(shown[0].display.secondsUntilDeparture == 90 && shown[0].display.minutesUntilDeparture == 2,
                    "PRIM prediction is neither double-delayed nor replaced by GPS")
            require(shown[0].display.isLive, "PRIM realtime presentation is preserved")
        }

        // GTFS >24h retains the true service date, independent of device timezone.
        do {
            let h = Harness()
            h.now = ISO8601DateFormatter().date(from: "2026-10-06T21:50:00Z")! // Paris 23:50
            let after = row("after-midnight", seconds: 4800, now: h.now, time: "25:10:00", day: "2026-10-06")
            let before = row("before-midnight", seconds: 300, now: h.now, time: "23:55:00", day: "2026-10-06")
            let tomorrow = row("tomorrow", seconds: 87600, now: h.now, time: "24:10:00", day: "2026-10-07")
            h.boardDepartures = [tomorrow, after, before]
            require(trips(h) == ["before-midnight", "after-midnight", "tomorrow"], "Midnight and later service days sort by full date")
            require(after.scheduledTime == "25:10:00" && after.scheduledDisplay == "01:10", "Raw GTFS hour and displayed civil time remain distinct")
            h.isToday = false
            h.isLiveNowSearch = false
            let shown = h.filteredDepartureEntries
            require(shown.map { $0.departure.tripId } == ["before-midnight", "after-midnight", "tomorrow"], "Date ordering is preserved outside live countdown mode")
            require(shown.allSatisfy { $0.display.secondsUntilDeparture == nil && $0.display.minutesUntilDeparture == nil },
                    "Future-date boards do not show today's countdowns")
        }

        // Suppressed rows show their original, struck-through schedule, never GPS.
        do {
            let h = Harness()
            var cancelled = row("cancelled", seconds: 80, now: h.now)
            cancelled.rt = .cancelled("Manual cancellation")
            cancelled.delayMinutes = 10
            cancelled.primExpectedDate = h.now.addingTimeInterval(800)
            var skipped = row("skipped", seconds: 140, now: h.now)
            skipped.rt = .skipped("Stop closed")
            let normal = row("normal", seconds: 120, now: h.now)
            h.atStopIDs = [cancelled.id, skipped.id]
            h.vehicles[cancelled.id] = Vehicle(meters: 0)
            h.vehicles[skipped.id] = Vehicle(meters: 0)
            h.manualDelays[skipped.id] = -4
            h.boardDepartures = [skipped, normal, cancelled]
            let shown = h.filteredDepartureEntries
            require(shown.map { $0.departure.tripId } == ["cancelled", "normal", "skipped"], "Cancelled/skipped sort by their displayed original schedule")
            require(shown[0].display.rtState == cancelled.rt && shown[2].display.rtState == skipped.rt,
                    "Manual cancellation reasons and stop suppression survive sorting")
            require(h.departureSortKey(for: cancelled, display: shown[0].display) == 80,
                    "Cancellation ignores GPS, PRIM expected date, and inherited delay")
            require(h.departureSortKey(for: skipped, display: shown[2].display) == 140,
                    "Stop suppression ignores GPS and manual delay for the struck-through time")
        }

        // Priority/boundaries of the existing official-time then GPS fallback.
        do {
            let h = Harness()
            let future = row("official", seconds: 119, now: h.now)
            let grace = row("grace", seconds: -29, now: h.now)
            let cutoff = row("cutoff", seconds: -30, now: h.now)
            let past = row("past", seconds: -600, now: h.now)
            for dep in [future, grace, cutoff, past] { h.vehicles[dep.id] = Vehicle(meters: 900, speed: 10) }
            require(h.effectiveSecondsUntilDeparture(future, atStop: false, delayMinutes: 0) == 119,
                    "Valid official prediction takes priority over conflicting GPS")
            require(h.effectiveMinutesUntilDeparture(future, atStop: false, delayMinutes: 0) == 2,
                    "Minutes keep the ceiling used by the board")
            require(h.effectiveSecondsUntilDeparture(grace, atStop: false, delayMinutes: 0) == 0,
                    "Official -29 second grace clamps to zero without GPS substitution")
            require(h.effectiveSecondsUntilDeparture(cutoff, atStop: false, delayMinutes: 0) == 90,
                    "At exactly -30 seconds official countdown expires and fresh GPS can take over")
            h.vehicles[past.id] = Vehicle(meters: 480, speed: 0.5)
            require(h.effectiveSecondsUntilDeparture(past, atStop: false, delayMinutes: 0) == 60,
                    "Stationary GPS uses the existing 8 m/s fallback")
            h.vehicles[past.id] = Vehicle(meters: 39, speed: 10)
            require(h.effectiveSecondsUntilDeparture(past, atStop: false, delayMinutes: 0) == 0,
                    "Sub-40 metre proximity still gives zero seconds")
            h.vehicles[past.id] = Vehicle(meters: 600, speed: 10, isVeryStale: true)
            require(h.effectiveSecondsUntilDeparture(past, atStop: false, delayMinutes: 0) == nil,
                    "Stale GPS cannot resurrect an expired official departure")
            h.vehicles[past.id] = Vehicle(meters: nil)
            require(h.effectiveSecondsUntilDeparture(past, atStop: false, delayMinutes: 0) == nil,
                    "Missing position distance cannot create a GPS countdown")
            h.vehicles[past.id] = nil
            require(h.effectiveSecondsUntilDeparture(past, atStop: false, delayMinutes: 0) == nil,
                    "No vehicle means no invented countdown")
            h.isToday = false
            require(h.effectiveSecondsUntilDeparture(future, atStop: true, delayMinutes: 0) == nil,
                    "At-stop input cannot manufacture a countdown for another day")
        }

        // Filtering is retained, and ties use the complete occurrence identity.
        do {
            let h = Harness()
            let first = row("same-trip", seconds: 120, now: h.now, sequence: 1)
            let repeatVisit = row("same-trip", seconds: 120, now: h.now, sequence: 2)
            var otherNetwork = first
            otherNetwork.sourceNetworkId = "another-network"
            var otherDay = first
            otherDay.gtfsServiceDate = "2026-10-06"
            let excluded = row("different-route", seconds: 1, now: h.now, route: "A")
            let hidden = row("hidden", seconds: 1, now: h.now)
            h.boardDepartures = [repeatVisit, first, hidden, otherDay, excluded, otherNetwork]
            h.hiddenIDs = [hidden.id]
            h.selectedRouteIds = ["B"]
            let expected = [first, repeatVisit, otherNetwork, otherDay].map(\.id).sorted()
            let shown = h.filteredDepartureEntries
            require(shown.map { $0.departure.id } == expected, "Equal deadlines have deterministic full service/network/visit identity order")
            require(h.contextCalls[hidden.id] == nil && h.contextCalls[excluded.id] == nil,
                    "Hidden or filtered routes are excluded before resolving RT contexts")
            h.boardDepartures.reverse()
            require(h.filteredDepartureEntries.map { $0.departure.id } == expected,
                    "Tie order is independent of upstream arrival order")
            h.isLiveNowSearch = false
            require(trips(h).contains("hidden"), "Non-live history keeps departures according to existing visibility semantics")
            var malformed = row("malformed", seconds: 0, now: h.now, time: "invalid")
            malformed.scheduledDate = nil
            h.boardDepartures = [malformed, first]
            require(trips(h) == ["same-trip", "malformed"], "Missing usable time sorts after valid departures")
        }

        print("PASS: \(checks) StopSchedule ordering checks (TZ=\(TimeZone.current.identifier))")
    }
}

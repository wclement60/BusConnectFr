import Foundation
import CoreLocation

// The runner inserts production models, the departure builder and the actual
// bounded task-group body. Only UI colours and external service dependencies
// are stubbed; the tested conversion and concurrency implementation is not copied.
struct Color {
    init() {}
    init?(hex: String) {}
    static let blue = Color()
    func darken(by: Double) -> Color { self }
    var readableTextColor: Color { self }
}

struct BusRoute {
    let routeId: String
    let routeShortName: String?
    let routeColor: String?
    let routeType: Int
}

enum IDFMTransportSource {
    static let networkId = "IDFM"
    static func matches(_ networkId: String) -> Bool { networkId == self.networkId }
    static func badgeMode(for route: BusRoute) -> String? { route.routeType == 1 ? "Métro" : "Bus" }
}
enum CitywayLineScheduleError: Error { case empty }
enum GTFSAppSource { static func isEnabled(networkId: String) -> Bool { false } }
private enum FixtureError: Error { case offline }

// EXTRACTED_CITYWAY_MODELS
// EXTRACTED_STOP_BOARD
// EXTRACTED_MAP_LAUNCH
// EXTRACTED_SOURCE_POLICY

private struct FixtureMapRoute { let networkId: String }
private final class FixtureMapLauncher {
    let route: FixtureMapRoute
    var stopScheduleLaunch: LineScheduleStopLaunch?
    init(networkId: String) { route = FixtureMapRoute(networkId: networkId) }
    func open(_ stop: CitywayScheduleStop) { openStopSchedule(stop) }
    // EXTRACTED_OPEN_STOP
}

private struct FixtureTimelineRow {
    let stop: CitywayScheduleStop
    var id: Int { stop.id }
}
private final class FixtureTimelineSelection {
    var selectedIds: [Int] = []
    func selectTimelineStop(id: Int) { selectedIds.append(id) }
}
private final class FixtureTimelineTaps {
    let stops: [FixtureTimelineRow]
    let onOpenStopSchedule: (CitywayScheduleStop) -> Void
    let vm = FixtureTimelineSelection()
    var lastStopTap: (id: Int, at: Date)?
    init(stops: [CitywayScheduleStop], onOpen: @escaping (CitywayScheduleStop) -> Void) {
        self.stops = stops.map { FixtureTimelineRow(stop: $0) }
        onOpenStopSchedule = onOpen
    }
    func tap(_ stopId: Int) { handleTimelineStopTap(stopId) }
    // EXTRACTED_DOUBLE_TAP
}

private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
private let day = date("2026-09-27T00:00:00+02:00")
private let bus = BusRoute(routeId: "IDFM:LINE:BUS:001", routeShortName: "1", routeColor: "123456", routeType: 3)

private func stop(_ id: Int, _ order: Int) -> CitywayScheduleStop {
    CitywayScheduleStop(id: id, logicalId: 777, code: "same-name", name: "Gare", locality: nil,
                        latitude: 48.85, longitude: 2.35, order: order, isFirst: order == 1, isLast: false)
}

private func trip(_ id: Int, _ destination: String = "Terminus") -> CitywayScheduleTrip {
    CitywayScheduleTrip(id: id, destination: destination, firstDate: day)
}

private func cell(_ text: String, realtime: Bool = false, arrival: String? = nil) -> CitywayScheduleCell {
    let aimed = date(text)
    return CitywayScheduleCell(date: aimed, displayTime: "ignored", isCanceled: realtime,
                              isDisrupted: realtime, realDate: realtime ? aimed.addingTimeInterval(600) : nil,
                              arrivalDate: arrival.map(date))
}

private func ordinarySchedule(direction: Int = 1) -> CitywayLineSchedule {
    CitywayLineSchedule(direction: direction, directionName: "Aller", stops: [stop(7, 1), stop(8, 2)],
                        trips: [trip(11)], cells: [
                            1: [11: cell("2026-09-27T08:00:00+02:00", realtime: true)],
                            2: [11: cell("2026-09-27T08:10:00+02:00")],
                        ])
}

private struct FixtureBundle { let schedules: [Int: CitywayLineSchedule] }

private actor CitywayLineScheduleService {
    static let shared = CitywayLineScheduleService()
    private var active = 0
    private var peak = 0
    private var routeIds: [String] = []

    func reset() {
        precondition(active == 0)
        peak = 0
        routeIds = []
    }

    func observations() -> (peak: Int, routeIds: [String]) { (peak, routeIds) }

    func load(networkId: String, routeShortName: String, routeId: String, date: Date) async throws -> FixtureBundle {
        precondition(networkId == "IDFM" && routeShortName == "1")
        active += 1
        peak = max(peak, active)
        routeIds.append(routeId)
        defer { active -= 1 }
        try await Task.sleep(nanoseconds: 5_000_000)
        if routeId.hasSuffix(":empty") { throw CitywayLineScheduleError.empty }
        if routeId.hasSuffix(":offline") { throw FixtureError.offline }
        return FixtureBundle(schedules: [1: ordinarySchedule()])
    }
}

private func loadServingLines(
    routes: [BusRoute], date: Date, minimumDate: Date, numericStopId: Int
) async throws -> [StopDeparture] {
    // EXTRACTED_BOUNDED_LOADER
    return departures
}

@main
private enum IDFMStopScheduleRegressionTests {
    static func main() async throws {
        testMapDoubleTapStopIdentity()
        testTerminiLoopsAndOvernight()
        testNormalizedDwellDeparture()
        testFullLineAndDirectionIdentity()
        testCivilDayAndAbsoluteCountdown()
        try await testBoundedLoading()
        print("PASS IDFM stop board: map doubletap, exact stop identity, termini, loops, dates, modes, theoretical state, bounded loading and errors")
    }

    private static func testMapDoubleTapStopIdentity() {
        // Exact public Cityway identity of Bérault / Vincennes, métro 1:
        // the API numeric Id, opaque Code and logicalId are different concepts.
        func berault(code: String?) -> CitywayScheduleStop {
            CitywayScheduleStop(id: 32121, logicalId: 76030, code: code,
                                name: "Bérault", locality: "Vincennes",
                                latitude: 48.84545, longitude: 2.4289728,
                                order: 47, isFirst: false, isLast: false)
        }
        let stop = berault(code: "IDFM:22105")
        let map = FixtureMapLauncher(networkId: "IDFM")
        let taps = FixtureTimelineTaps(stops: [stop], onOpen: map.open)
        taps.tap(stop.id)
        precondition(map.stopScheduleLaunch == nil && taps.vm.selectedIds == [stop.id],
                     "One tap selects the stop without opening its departure board")
        taps.tap(stop.id)
        guard let launch = map.stopScheduleLaunch else {
            preconditionFailure("A second quick tap must open the same stop's departure board")
        }
        precondition(launch.stopId == "32121" && launch.id == "32121",
                     "IDFM StopIds must receive the numeric API Id, never the opaque stop code or logical ID")
        precondition(launch.stopName == "Bérault" && launch.city == "Vincennes")
        precondition(launch.stopLat == 48.84545 && launch.stopLon == 2.4289728)
        precondition(taps.lastStopTap == nil && taps.vm.selectedIds == [stop.id])

        for code in ["22105", "76030", "  IDFM:22105  ", "", nil] {
            map.open(berault(code: code))
            precondition(map.stopScheduleLaunch?.stopId == "32121",
                         "Even numeric-looking codes must not replace the real IDFM platform Id")
        }

        let next = CitywayScheduleStop(id: 32122, logicalId: nil, code: "IDFM:22106",
            name: "Château de Vincennes", locality: "Vincennes", latitude: 48.8444, longitude: 2.4392,
            order: 48, isFirst: false, isLast: true)
        let schedule = CitywayLineSchedule(direction: 1, directionName: "Château de Vincennes",
            stops: [stop, next], trips: [trip(11)], cells: [
                47: [11: cell("2026-09-27T08:00:00+02:00")],
                48: [11: cell("2026-09-27T08:02:00+02:00")],
            ])
        guard let numericStopId = Int(launch.stopId) else {
            preconditionFailure("The map launch must pass StopScheduleView's numeric identity guard")
        }
        let board = IDFMStopDepartureBuilder.departures(route: bus, schedules: [schedule],
            stopId: numericStopId, day: day, from: day)
        precondition(board.count == 1 && board[0].stopId == launch.stopId,
                     "Opening Bérault from the map must match its actual Cityway schedule stop")

        let otherNetwork = FixtureMapLauncher(networkId: "SIBRA")
        for code in [" GTFS:22105 ", "22105"] {
            otherNetwork.open(berault(code: code))
            precondition(otherNetwork.stopScheduleLaunch?.stopId == code.trimmingCharacters(in: .whitespacesAndNewlines),
                         "Other networks must keep their existing stop-code identity")
        }
        for code: String? in [nil, "", " \n "] {
            otherNetwork.open(berault(code: code))
            precondition(otherNetwork.stopScheduleLaunch?.stopId == "32121")
        }
    }

    private static func testNormalizedDwellDeparture() {
        // These are the normalized cells of captured métro 4 journey 126604017.
        // Schedule parser coverage separately uses the original 56-row response.
        let simplon = stop(32149, 2)
        let next = stop(51605, 4)
        let schedule = CitywayLineSchedule(direction: 2, directionName: "Bagneux - Lucie Aubrac",
            stops: [simplon, next], trips: [trip(126604017)], cells: [
                2: [126604017: cell("2026-09-27T09:38:00+02:00", arrival: "2026-09-27T09:37:00+02:00")],
                4: [126604017: cell("2026-09-27T09:39:00+02:00", arrival: "2026-09-27T09:38:00+02:00")],
            ])
        let departures = IDFMStopDepartureBuilder.departures(
            route: bus, schedules: [schedule], stopId: 32149, day: day,
            from: date("2026-09-27T09:37:30+02:00")
        )
        precondition(departures.count == 1 && departures[0].scheduledTime == "09:38:00",
                     "The arrival must not become a duplicate 09:37 departure or hide the upcoming 09:38 departure")
        precondition(schedule.cell(stop: simplon, tripId: 126604017)?.arrivalDate == date("2026-09-27T09:37:00+02:00"))
    }

    private static func testTerminiLoopsAndOvernight() {
        // Same physical stop occurs at departure and at the end of the loop.
        // Trip 14 terminates before the nominal end of the route.
        let schedule = CitywayLineSchedule(
            direction: 1, directionName: "Aller", stops: [stop(7, 1), stop(8, 2), stop(7, 3)],
            trips: [trip(11), trip(12, ""), trip(13), trip(14)], cells: [
                1: [11: cell("2026-09-27T08:00:00+02:00"), 12: cell("2026-09-27T00:10:00+02:00"),
                    13: cell("2026-09-28T00:10:00+02:00"), 14: cell("2026-09-27T09:00:00+02:00")],
                2: [11: cell("2026-09-27T08:10:00+02:00"), 12: cell("2026-09-27T00:20:00+02:00"),
                    13: cell("2026-09-28T00:20:00+02:00")],
                3: [11: cell("2026-09-27T08:20:00+02:00")],
            ])
        let departures = IDFMStopDepartureBuilder.departures(route: bus, schedules: [schedule], stopId: 7, day: day, from: day)
        precondition(departures.count == 2, "Only departures with downstream service belong on the board")
        precondition(Set(departures.map(\.scheduledTime)) == ["08:00:00", "00:10:00"], "Merged overnight service must remain")
        precondition(departures.first { $0.scheduledTime == "00:10:00" }?.tripHeadsign == "Aller")
        precondition(IDFMStopDepartureBuilder.departures(
            route: bus, schedules: [schedule], stopId: 7, day: day,
            from: date("2026-09-27T08:01:00+02:00")
        ).isEmpty, "A selected time must exclude earlier departures")
        precondition(IDFMStopDepartureBuilder.departures(
            route: bus, schedules: [schedule], stopId: 777, day: day, from: day
        ).isEmpty, "Logical IDs and another platform with the same name must not match the raw stop ID")

        // A repeated stop that still has downstream service remains a departure.
        let repeating = CitywayLineSchedule(direction: 1, directionName: "Boucle",
            stops: [stop(7, 1), stop(8, 2), stop(7, 3), stop(9, 4)], trips: [trip(11)], cells: [
                1: [11: cell("2026-09-27T08:00:00+02:00")],
                2: [11: cell("2026-09-27T08:10:00+02:00")],
                3: [11: cell("2026-09-27T08:20:00+02:00")],
                4: [11: cell("2026-09-27T08:30:00+02:00")],
            ])
        let repeated = IDFMStopDepartureBuilder.departures(route: bus, schedules: [repeating], stopId: 7, day: day, from: day)
        precondition(repeated.count == 2 && Set(repeated.map(\.id)).count == 2)
        precondition(Set(repeated.compactMap(\.stopSequence)) == [1, 3])
    }

    private static func testFullLineAndDirectionIdentity() {
        let metro = BusRoute(routeId: "IDFM:LINE:METRO:001", routeShortName: "1", routeColor: "ABCDEF", routeType: 1)
        let busDepartures = IDFMStopDepartureBuilder.departures(route: bus, schedules: [ordinarySchedule()], stopId: 7, day: day, from: day)
        let metroDepartures = IDFMStopDepartureBuilder.departures(route: metro, schedules: [ordinarySchedule()], stopId: 7, day: day, from: day)
        precondition(busDepartures.count == 1 && metroDepartures.count == 1)
        precondition(busDepartures[0].routeId == bus.routeId && busDepartures[0].routeType == 3)
        precondition(metroDepartures[0].routeId == metro.routeId && metroDepartures[0].routeType == 1)
        precondition(busDepartures[0].badgeMode == "Bus" && metroDepartures[0].badgeMode == "Métro",
                     "The badge chooses its pictogram using the catalogue mode")
        precondition(busDepartures[0].displayRouteName == "1" && metroDepartures[0].displayRouteName == "1",
                     "The mode badge must not modify the raw line name used by existing navigation")
        var otherNetwork = metroDepartures[0]
        otherNetwork.sourceNetworkId = "OTHER"
        precondition(otherNetwork.badgeMode == nil && otherNetwork.displayRouteName == "1",
                     "Mode pictograms are restricted to IDFM")
        precondition(busDepartures[0].id != metroDepartures[0].id, "Matching printed numbers must not merge modes or lines")
        precondition(busDepartures[0].rt == .theoretical && busDepartures[0].delayMinutes == 0)
        precondition(busDepartures[0].scheduledTime == "08:00:00", "Do not apply realtime fields in this integration")
        let bothDirections = IDFMStopDepartureBuilder.departures(
            route: bus, schedules: [ordinarySchedule(), ordinarySchedule(direction: 2)], stopId: 7, day: day, from: day
        )
        precondition(Set(bothDirections.map(\.id)).count == 2, "Opposite directions retain distinct identity")
    }

    private static func testCivilDayAndAbsoluteCountdown() {
        var departure = IDFMStopDepartureBuilder.departures(
            route: bus, schedules: [ordinarySchedule()], stopId: 7, day: day, from: day
        )[0]
        departure.scheduledDate = date("2026-09-28T00:15:00+02:00")
        let beforeMidnight = date("2026-09-27T23:55:00+02:00")
        precondition(departure.secondsFromNow(now: beforeMidnight) == 1200)
        precondition(departure.scheduledSecondsFromNow(now: beforeMidnight) == 1200)
        precondition(departure.minutesFromNow(now: beforeMidnight, isToday: true) == 20)
        precondition(departure.minutesFromNow(now: beforeMidnight, isToday: false) == nil)

        let winterDay = date("2026-10-25T00:00:00+02:00")
        let winter = CitywayLineSchedule(direction: 1, directionName: "Nuit", stops: [stop(7, 1), stop(8, 2)],
            trips: [trip(22), trip(23)], cells: [
                1: [22: cell("2026-10-25T23:55:00+01:00"), 23: cell("2026-10-26T00:00:00+01:00")],
                2: [22: cell("2026-10-26T00:05:00+01:00"), 23: cell("2026-10-26T00:10:00+01:00")],
            ])
        let departures = IDFMStopDepartureBuilder.departures(route: bus, schedules: [winter], stopId: 7, day: winterDay, from: winterDay)
        precondition(departures.count == 1 && departures[0].scheduledTime == "23:55:00", "Paris DST day is 25 hours, never a fixed 24-hour interval")
    }

    private static func testBoundedLoading() async throws {
        let service = CitywayLineScheduleService.shared
        await service.reset()
        let routes = (0..<11).map {
            BusRoute(routeId: "IDFM:LINE:\($0)", routeShortName: "1", routeColor: nil, routeType: 3)
        }
        let departures = try await loadServingLines(routes: routes, date: day, minimumDate: day, numericStopId: 7)
        let observed = await service.observations()
        precondition(observed.peak > 1 && observed.peak <= 3, "Bound serving-line requests to three simultaneous loads")
        precondition(Set(observed.routeIds) == Set(routes.map(\.routeId)) && observed.routeIds.count == routes.count)
        precondition(departures.count == routes.count && Set(departures.map(\.id)).count == routes.count)

        await service.reset()
        let empty = BusRoute(routeId: "IDFM:LINE:empty", routeShortName: "1", routeColor: nil, routeType: 3)
        let withEmpty = try await loadServingLines(routes: [bus, empty], date: day, minimumDate: day, numericStopId: 7)
        precondition(withEmpty.count == 1, "A line without service does not fail the whole board")

        let offline = BusRoute(routeId: "IDFM:LINE:offline", routeShortName: "1", routeColor: nil, routeType: 3)
        do {
            _ = try await loadServingLines(routes: [bus, offline], date: day, minimumDate: day, numericStopId: 7)
            preconditionFailure("Transport errors must remain retryable, not appear as a complete board")
        } catch FixtureError.offline {}

        let cancelled = Task { try await loadServingLines(routes: routes, date: day, minimumDate: day, numericStopId: 7) }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            preconditionFailure("Cancelled searches must not publish a completed result")
        } catch is CancellationError {}
    }
}

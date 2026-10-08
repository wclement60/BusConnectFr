import Foundation
import CoreLocation

// Only platform effects and network I/O are stubbed. Selection, locks, terminal
// matching/freshness and the actual five-second polling loop come from the app.
// EXTRACTED_MODELS
// EXTRACTED_PRIM
// EXTRACTED_PRESENTATION

private enum IDFMTransportSource {
    static func matches(_ network: String) -> Bool { network == "IDFM" }
}
enum CitywayLineScheduleService {
    static func dayKey(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: "Europe/Paris")!
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
    static func clock(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = TimeZone(identifier: "Europe/Paris")!
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}
private struct Transaction { var disablesAnimations = false }
private func withTransaction(_ transaction: Transaction, _ body: () -> Void) { body() }
private enum UIApplication {
    enum State { case active, background }
    static let shared = Application()
    final class Application { var applicationState = State.active }
}
@MainActor
private final class IDFMRealtimeService {
    static let shared = IDFMRealtimeService()
    struct PreparedSnapshot {
        let snapshot: IDFMPrimSnapshot
        let matches: [IDFMPrimMatchedJourney]
        let nativeCourses: [IDFMGTFSNativeSchedule.NativeCourse]
    }
    var fetches = 0
    var requestedTripIDs: [Int?] = []
    var preloads = 0
    func preload(routeId: String) async { preloads += 1 }
    func lineSnapshot(routeId: String, schedules: [CitywayLineSchedule], preferredTripID: Int?, preferredDirection: Int?,
                      allowNativeCourses: Bool = false, onUpdate: (@Sendable (IDFMPrimSnapshot) async -> Void)? = nil,
                      onPreparedUpdate: (@Sendable (PreparedSnapshot) async -> Void)? = nil) async throws -> IDFMPrimSnapshot {
        fetches += 1
        requestedTripIDs.append(preferredTripID)
        let snapshot = IDFMPrimSnapshot(calls: [], fetchedAt: Date(), expiresAt: Date().addingTimeInterval(90))
        let prepared = PreparedSnapshot(snapshot: snapshot,
            matches: IDFMPrimMatcher.matches(snapshot: snapshot, routeId: routeId, schedules: schedules),
            nativeCourses: IDFMGTFSNativeSchedule.nativeCourses(snapshot: snapshot, routeId: routeId,
                metadata: schedules, at: Date()))
        await onUpdate?(snapshot)
        await onPreparedUpdate?(prepared)
        return snapshot
    }
}

@MainActor
private final class SelectionHarness {
    struct Route { var networkId = "IDFM"; var routeId = "IDFM:C01372" }
    struct Bundle { var schedules: [Int: CitywayLineSchedule] }
    struct Vehicle { let id: String }
    var route = Route()
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        return calendar
    }
    var selectedDate = Date()
    var hasExplicitTime = false
    var isToday: Bool { calendar.isDateInToday(selectedDate) }
    var loadedDayKey: String? = CitywayLineScheduleService.dayKey(Date())
    var citywayDirection = 1
    var bundle: Bundle?
    var activeSchedule: CitywayLineSchedule? { selectedTripId.flatMap { idfmNativeCourses[$0]?.schedule } ?? bundle?.schedules[citywayDirection] }
    var trips: [CitywayScheduleTrip] { availableTrips(in: citywayDirection) }
    var scheduleVersion = 0
    var idfmNativeVersion = 0
    var cachedIDFMTripLists: [Int: (version: Int, trips: [CitywayScheduleTrip])] = [:]
    var idfmNativeCourses: [Int: IDFMGTFSNativeSchedule.NativeCourse] = [:] { didSet { idfmNativeVersion += 1 } }
    var selectedTripId: Int?
    var currentTrip: CitywayScheduleTrip? { trips.first { $0.id == selectedTripId } ?? trips.first }
    var allowAutoLiveTrip = true
    var selectedDepotDestination: Int?
    var currentTripVehicle: Vehicle?
    var selectedVehicleId: String?
    var isCurrentTripVehicleConnected = false
    var usesGtfsSource = false
    var usesCitywayVehicles = false
    var gtfsTripIdByInt: [Int: String] = [:]
    var gtfsTripTimesCache: [String: CitywayLineSchedule] = [:]
    var selectedStopId: Int?
    var cachedTimelineRowSignature: Int?
    var preserveTimelineScroll = false
    var preferTimelineStart = false
    var smoothedDistanceByStopId: [Int: Double] = [:]
    var lastDistanceCoordinate: CLLocationCoordinate2D?
    var timelineScrollStopId: Int?
    var timelineBusFloor: Double?
    var timelineBusFloorTripId: Int?
    var timelineFocusToken = 0
    var idfmPrimSnapshot: IDFMPrimSnapshot?
    var idfmPrimMatches: [IDFMPrimMatchedJourney] = []
    var idfmPrimTask: Task<Void, Never>?
    var idfmPrimGeneration = 0
    var isIDFMRealtimeInitialLoading = false
    var invalidations = 0
    var initialPolls = 0
    func updateIDFMRealtimeMatches() { initialPolls += 1 }
    func acceptIDFMRealtimeSnapshot(_ snapshot: IDFMPrimSnapshot,
        prepared: IDFMRealtimeService.PreparedSnapshot? = nil) {
        idfmPrimSnapshot = snapshot
        idfmPrimMatches = (prepared?.matches ?? []) + (prepared?.nativeCourses.map(\.match) ?? [])
        isIDFMRealtimeInitialLoading = false
        updateIDFMRealtimeMatches()
    }
    func invalidateIDFMRealtimeRows() { invalidations += 1 }
    func applyGtfsTripSchedule(_ schedule: CitywayLineSchedule) {}
    func resetResolvedGtfsTripId(for id: Int?) {}
    func adoptCurrentTripVehicleDetails() {}
    func updateBusRailProgress() {}
    func clearRealtimeDelays() {}
    func refreshDisruptionSkippedStops() {}
    func focusTimelineOnUpcomingStop() {}
    func resetTimelineBusFloor() {}
    func syncSelectedVehicleFromCurrentTrip() {}
    func refreshResolvedGtfsTripId() async {}
    func hydrateCurrentTripStopTimes() async {}
    func refreshCitywayScheduleDelays() async {}
    func restartIDFMRealtimeForSelection() {}
    func hashedVehicleTripIds() -> Set<Int> { [] }
    func running(_ trip: CitywayScheduleTrip, at date: Date) -> Bool {
        tripIsRunning(trip, now: date)
    }
    func adopt() { adoptLiveTripIfNeeded() }
    func start() { startIDFMRealtime() }
    func stop() { idfmPrimGeneration += 1; idfmPrimTask?.cancel(); idfmPrimTask = nil }
    // EXTRACTED_SELECTION
}

@main
private enum IDFMLiveTripSelectionTests {
    @MainActor static func main() async throws {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            precondition(condition(), message)
            count += 1
        }
        func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
        func schedule(_ dates: [(id: Int, start: Date, end: Date)], direction: Int = 1) -> CitywayLineSchedule {
            let stops = [1, 2].map { order in
                CitywayScheduleStop(id: order, logicalId: nil, code: "IDFM:\(order)", name: "Stop \(order)",
                                    locality: nil, latitude: 48, longitude: 2, order: order,
                                    isFirst: order == 1, isLast: order == 2)
            }
            var cells: [Int: [Int: CitywayScheduleCell]] = [1: [:], 2: [:]]
            for trip in dates {
                cells[1]![trip.id] = .init(date: trip.start, displayTime: "start", isCanceled: false, isDisrupted: false)
                cells[2]![trip.id] = .init(date: trip.end, displayTime: "end", isCanceled: false, isDisrupted: false)
            }
            return .init(direction: direction, directionName: "Destination", stops: stops,
                         trips: dates.map { .init(id: $0.id, destination: "Destination", firstDate: $0.start) }, cells: cells)
        }
        func install(_ schedule: CitywayLineSchedule) -> SelectionHarness {
            let model = SelectionHarness()
            model.bundle = .init(schedules: [schedule.direction: schedule])
            model.citywayDirection = schedule.direction
            model.selectedTripId = schedule.trips.first?.id
            return model
        }
        func forecast(_ model: SelectionHarness, trip: Int = 1, direction: Int = 1, order: Int = 2,
                      at now: Date, expected: Date, expired: Bool = false, cancelled: Bool = false) {
            let call = IDFMPrimCall(id: "journey-\(trip)-\(order)", journeyRef: "journey-\(trip)",
                                    lineRef: "STIF:Line::C01372:", stopRef: "quay-\(order)", stopName: "Stop",
                                    destination: "Destination", sourceRecordedAt: now.addingTimeInterval(-10),
                                    expectedDeparture: expected, monitored: true, isCancelled: cancelled)
            model.idfmPrimSnapshot = .init(calls: [call], fetchedAt: now.addingTimeInterval(-5),
                                          expiresAt: now.addingTimeInterval(expired ? -1 : 90))
            model.idfmPrimMatches = [.init(tripId: trip, direction: direction, journeyRef: call.journeyRef,
                                          callsByStopOrder: [order: call])]
        }

        // Exact screenshot timing: the old global 20-minute allowance accepted
        // a 14:56 terminus at 15:15 and selected it ahead of active metro trains.
        let capturedNow = date("2026-09-27T15:15:00+02:00")
        let captured = install(schedule([(1, date("2026-09-27T14:20:00+02:00"), date("2026-09-27T14:56:00+02:00"))]))
        let capturedTrip = captured.trips[0]
        check(!captured.running(capturedTrip, at: capturedNow), "IDFM 14:56 is finished at 15:15")
        captured.route.networkId = "OTHER"
        check(captured.running(capturedTrip, at: capturedNow), "other networks retain their existing 20-minute grace")
        captured.route.networkId = "IDFM"
        forecast(captured, at: capturedNow, expected: capturedNow.addingTimeInterval(300))
        check(captured.running(capturedTrip, at: capturedNow), "fresh uniquely matched terminal delay keeps exact course active")
        captured.idfmPrimMatches += captured.idfmPrimMatches
        check(!captured.running(capturedTrip, at: capturedNow), "ambiguous match cannot extend course")
        forecast(captured, direction: 2, at: capturedNow, expected: capturedNow.addingTimeInterval(300))
        check(!captured.running(capturedTrip, at: capturedNow), "opposite direction cannot extend course")
        forecast(captured, trip: 99, at: capturedNow, expected: capturedNow.addingTimeInterval(300))
        check(!captured.running(capturedTrip, at: capturedNow), "another train cannot extend course")
        forecast(captured, at: capturedNow, expected: capturedNow.addingTimeInterval(300), expired: true)
        check(!captured.running(capturedTrip, at: capturedNow), "expired prediction cannot extend course")
        forecast(captured, order: 1, at: capturedNow, expected: capturedNow.addingTimeInterval(300))
        check(!captured.running(capturedTrip, at: capturedNow), "upstream prediction is not extrapolated onto terminal")
        forecast(captured, at: capturedNow, expected: capturedNow.addingTimeInterval(300), cancelled: true)
        check(!captured.running(capturedTrip, at: capturedNow), "cancelled terminal cannot invent an active delay")

        let midnight = install(schedule([(1, date("2026-09-27T23:50:00+02:00"), date("2026-09-28T00:15:00+02:00"))]))
        check(midnight.running(midnight.trips[0], at: date("2026-09-28T00:05:00+02:00")), "overnight course uses absolute dates")
        let afterMidnight = date("2026-09-28T00:16:00+02:00")
        check(!midnight.running(midnight.trips[0], at: afterMidnight), "overnight course has no fictitious post-midnight grace")
        forecast(midnight, at: afterMidnight, expected: afterMidnight.addingTimeInterval(300))
        check(midnight.running(midnight.trips[0], at: afterMidnight), "fresh terminal delay survives midnight")

        let now = Date()
        let choices = schedule([(1, now.addingTimeInterval(-3600), now.addingTimeInterval(-1140)),
                                (2, now.addingTimeInterval(-1200), now.addingTimeInterval(600)),
                                (3, now.addingTimeInterval(-600), now.addingTimeInterval(1200)),
                                (4, now.addingTimeInterval(1800), now.addingTimeInterval(3600))])
        let automatic = install(choices)
        check(automatic.liveTripId() == 2, "opening chooses an active train, not the one ended 19 minutes ago")
        automatic.adopt()
        check(automatic.selectedTripId == 2 && automatic.allowAutoLiveTrip, "auto advances and retains automatic mode")
        automatic.selectedTripId = 3
        check(automatic.liveTripId() == 3, "a current active course is stable across refreshes")
        automatic.adopt()
        check(automatic.selectedTripId == 3, "automatic mode does not jump backwards to another active train")
        automatic.selectTrip(at: 0)
        automatic.adopt()
        check(automatic.selectedTripId == 1 && !automatic.allowAutoLiveTrip, "manual previous/next selection stays locked")

        let same = install(choices)
        same.selectTrip(at: 0)
        same.adopt()
        check(same.selectedTripId == 1 && !same.allowAutoLiveTrip, "explicit same-ID selection locks before early return")
        same.allowAutoLiveTrip = true
        same.selectTrip(at: -1)
        check(same.allowAutoLiveTrip, "invalid selection cannot lock automatic mode")

        let explicit = install(choices)
        explicit.hasExplicitTime = true
        explicit.adopt()
        check(explicit.selectedTripId == 1, "today's explicit time does not auto-advance even if load restored allowAuto")
        explicit.hasExplicitTime = false
        explicit.selectedDate = now.addingTimeInterval(-86400)
        explicit.loadedDayKey = CitywayLineScheduleService.dayKey(explicit.selectedDate)
        explicit.adopt()
        check(explicit.selectedTripId == 1, "historical day does not auto-advance")
        explicit.selectedDate = now
        explicit.adopt()
        check(explicit.selectedTripId == 1, "new selected day cannot adopt from previous loaded day's bundle")
        explicit.loadedDayKey = CitywayLineScheduleService.dayKey(now)
        explicit.allowAutoLiveTrip = false // the real favorite focus sets this guard
        explicit.adopt()
        check(explicit.selectedTripId == 1, "favorite focus stays on its saved course")

        // Native GTFS courses are created by the production adapter. Their
        // identity and events are never attached to the theoretical trip.
        let nativeModel = install(choices)
        nativeModel.selectedTripId = 2
        func nativeCalls(_ name: String, start: Double, end: Double) -> [IDFMPrimCall] {
            [start, end].enumerated().map { index, offset in
                IDFMPrimCall(id:"gtfs-\(name)-\(index)",journeyRef:"gtfs:IDFM:test:\(name)",lineRef:"STIF:Line::C01372:",
                    stopRef:"STIF:StopPoint:Q:\(index + 1):",stopName:"",destination:"",
                    expectedArrival:now.addingTimeInterval(offset),expectedDeparture:now.addingTimeInterval(offset),
                    monitored:true,order:index,source:.idfmGTFS,collectionFetchedAt:now,
                    collectionExpiresAt:now.addingTimeInterval(60),feedTimestamp:now.addingTimeInterval(-10),
                    serviceDay:CitywayLineScheduleService.dayKey(now))
            }
        }
        var nativeEvents=nativeCalls("current",start:-30,end:180)
        func installNativeEvents() {
            let snapshot=IDFMPrimSnapshot(calls:nativeEvents,fetchedAt:now,expiresAt:now.addingTimeInterval(60))
            let courses=IDFMGTFSNativeSchedule.nativeCourses(snapshot:snapshot,routeId:nativeModel.route.routeId,metadata:[choices],at:now)
            nativeModel.idfmNativeCourses=Dictionary(uniqueKeysWithValues:courses.map { ($0.tripID,$0) })
            nativeModel.idfmPrimSnapshot=snapshot
            nativeModel.idfmPrimMatches=courses.map(\.match)
        }
        installNativeEvents()
        let nativeID=nativeModel.idfmNativeCourses.keys.first!
        nativeModel.adopt()
        check(nativeModel.selectedTripId == nativeID, "A fresh native course replaces an unmatched theoretical selection in automatic mode")
        check(nativeModel.currentTrip?.idfmGTFSJourneyRef == "gtfs:IDFM:test:current", "Selection retains the original producer identity")
        nativeEvents += nativeCalls("other",start:-60,end:240)
        installNativeEvents()
        nativeModel.adopt()
        check(nativeModel.selectedTripId == nativeID, "A fresh selected native course stays selected when another earlier-starting course appears")
        nativeModel.selectTrip(at:nativeModel.trips.firstIndex { $0.id == 2 }!)
        nativeModel.adopt()
        check(nativeModel.selectedTripId == 2 && !nativeModel.allowAutoLiveTrip, "Manual theoretical selection stays locked despite native realtime availability")
        nativeModel.allowAutoLiveTrip = true
        nativeModel.selectedTripId = nativeID
        for index in nativeEvents.indices { nativeEvents[index].collectionExpiresAt = now.addingTimeInterval(-1) }
        nativeModel.idfmPrimSnapshot = .init(calls:nativeEvents,fetchedAt:now.addingTimeInterval(-60),expiresAt:now.addingTimeInterval(-1))
        nativeModel.idfmPrimMatches = nativeModel.idfmPrimMatches.map { match in
            .init(tripId:match.tripId,direction:match.direction,journeyRef:match.journeyRef,
                callsByStopOrder:match.callsByStopOrder.mapValues { call in nativeEvents.first { $0.id == call.id }! })
        }
        nativeModel.adopt()
        check(nativeModel.selectedTripId == 2, "Expired native forecasts cannot remain an automatically selected live course")

        check(IDFMLineRealtimeStatus.resolve(isToday: true, hasFreshCalls: false, isInitialLoading: false,
                                            isFinished: true) == .finished, "finished course is not presented as a realtime failure")
        check(IDFMLineRealtimeStatus.resolve(isToday: true, hasFreshCalls: true, isInitialLoading: true,
                                            isFinished: true) == .finished, "finished course label has priority")
        check(IDFMLineRealtimeStatus.resolve(isToday: false, hasFreshCalls: false, isInitialLoading: false,
                                            isFinished: true) == .theoretical, "historical date stays theoretical")
        check(IDFMLineRealtimeStatus.resolve(isToday: true, hasFreshCalls: true, isInitialLoading: false) == .live, "matched course predictions retain their own status")

        // Real production polling: keep the active trip after the first fetch,
        // then automatically advance on the local 5-second tick without another request.
        let pollingNow = Date()
        let polling = install(schedule([(1, pollingNow.addingTimeInterval(-1200), pollingNow.addingTimeInterval(1)),
                                        (2, pollingNow.addingTimeInterval(-600), pollingNow.addingTimeInterval(600))]))
        polling.start()
        for _ in 0..<100 where polling.initialPolls == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        check(polling.initialPolls == 1 && polling.selectedTripId == 1, "first poll keeps the course that is still active")
        for _ in 0..<650 where polling.invalidations == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        check(polling.invalidations == 1 && polling.selectedTripId == 2, "five-second tick advances after finish")
        check(IDFMRealtimeService.shared.fetches == 2 && IDFMRealtimeService.shared.requestedTripIDs == [1, 2],
              "automatic advance refreshes the newly selected course identity through the cached realtime pipeline")
        check(IDFMRealtimeService.shared.preloads == 1, "Shared realtime loading starts before schedule-dependent matching")
        polling.stop()
        print("IDFM live course selection: \(count) assertions passed")
    }
}

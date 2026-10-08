#!/usr/bin/env python3
"""Compile production map identity/focus and initial-opening lifecycle offline."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / 'Features/Lines/LineScheduleMapView.swift').read_text()
def extract(marker, code=None):
    source = code if code is not None else globals()["source"]
    start = source.index(marker)
    opening = source.index('{', start)
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == '{') - (source[end] == '}')
        end += 1
    return source[start:end]
methods = '\n'.join(extract(marker) for marker in [
    '    enum FavoriteFocusResult:',
    '    func focusFavoriteTrip(',
    '    private func favoriteMatchesCitywayTrip(',
    '    private static func favoriteClockSeconds(',
    '    static func favoriteScheduleTime(',
])
view_method = extract('    private func focusInitialFavoriteIfNeeded()')
native_source = (root / 'Core/IDFM/IDFMGTFSNativeSchedule.swift').read_text()
prim_source = (root / 'Core/IDFM/IDFMPrimService.swift').read_text()
codec = '\n'.join(extract(marker, native_source) for marker in [
    '    struct StoredIdentity:', '    struct StoredStop:', '    static func favoriteID(',
    '    static func parseFavoriteID(', '    static func favoriteStopID(', '    static func parseFavoriteStopID(',
    '    private static func validJourney(', '    private static func validDay(',
])
identity = extract('enum IDFMPrimIdentity', prim_source)
service_day = extract('        static func serviceDay(for date:', prim_source)
fixture = r'''
import Foundation
enum GTFSAppSource { static func isEnabled(networkId: String) -> Bool { false } }
enum LineScheduleSourcePolicy { static func usesLegacyIDFM(networkId: String) -> Bool { IDFMTransportSource.matches(networkId) } }
struct FavoriteTrip {
 let networkId: String; let tripId: String; let routeId: String?
 let citywayVjourneyId: Int?; let departureStopId: String; let departureStopName: String
 let arrivalStopId: String; let arrivalStopName: String; let directionId: Int?
 let scheduledDepartureTime: String?; let scheduledArrivalTime: String?
}
struct Route { let networkId: String; let routeId: String }
enum IDFMTransportSource { static func matches(_ id: String) -> Bool { id == "IDFM" } }
struct CitywayScheduleTrip { let id: Int; let firstDate: Date }
// PRIM_IDENTITY
enum IDFMGTFSNativeSchedule {
// NATIVE_CODEC
 struct NativeCourse { let journeyRef: String; let serviceDay: String; let schedule: CitywayLineSchedule; let match: Match; let tripID: Int; var layoutCallsByStopOrder: [Int:Call] = [:] }
 struct Match { let callsByStopOrder: [Int:Call] }
 struct Call { let order: Int? }
}
struct IDFMPrimSnapshot {
 struct OfficialJourneyIdentity {
 // SERVICE_DAY
 }
 let courses: [Int:IDFMGTFSNativeSchedule.NativeCourse]
}
@MainActor final class IDFMGTFSService {
 static let shared = IDFMGTFSService()
 var response: IDFMPrimSnapshot?
 var requests = 0
 var onLoad: (() -> Void)?
 func lineSnapshot(routeId: String) async throws -> IDFMPrimSnapshot {
  requests += 1; onLoad?()
  guard let response else { throw NSError(domain:"offline",code:1) }; return response
 }
 func reset() { response = nil; requests = 0; onLoad = nil }
}
struct CitywayScheduleStop { let id: Int; let code: String; let name: String; let order: Int }
struct Cell { let date: Date; var realDate: Date? = nil; var arrivalDate: Date? = nil }
struct Timeline { let stop: CitywayScheduleStop }
struct CitywayLineSchedule {
 let direction: Int; var trips: [CitywayScheduleTrip]; var stops: [CitywayScheduleStop]; var cells: [Int:[Int:Cell]]
 func cell(stop: CitywayScheduleStop, tripId: Int) -> Cell? { cells[stop.order]?[tripId] }
}
struct Bundle { var schedules: [Int: CitywayLineSchedule] }
func moment(_ clock: String) -> Date {
 let parser = ISO8601DateFormatter()
 return parser.date(from: "2026-09-25T\(clock)+02:00")!
}
enum CitywayLineScheduleService {
 static func dayKey(_ date: Date) -> String {
   let formatter = DateFormatter()
   formatter.timeZone = TimeZone(identifier:"Europe/Paris")
   formatter.dateFormat = "yyyy-MM-dd"
   return formatter.string(from:date)
 }
}
@MainActor enum CitywayScheduleMapStore {
 static var inverse = ["canonical":111]
 static var canonical = [111:"canonical"]
 static var onLookup: (() -> Void)?
 static var forwardCalls = 0
 static var inverseCalls = 0
 static func vJourneyId(networkId: String, tripId: String, date: Date) async -> Int? {
   inverseCalls += 1
   precondition(Calendar(identifier:.gregorian).isDate(date, inSameDayAs:moment("12:00:00")))
   if IDFMTransportSource.matches(networkId) { return Int(tripId) }
   onLookup?(); return inverse[tripId]
 }
 static func tripId(networkId: String, vJourneyId: Int, date: Date) async -> String? {
   forwardCalls += 1; onLookup?(); return canonical[vJourneyId]
 }
 static func reset() { inverse = ["canonical":111]; canonical = [111:"canonical"]; onLookup = nil; forwardCalls = 0; inverseCalls = 0 }
}
@MainActor final class Subject {
    var selectedDate = moment("12:00:00")
    var loadedDayKey: String? = "2026-09-25"
    var route = Route(networkId: "network", routeId:"A1")
    var bundle: Bundle? = Subject.makeBundle()
    var usesGtfsSource = true
    var sourceVersion = 1
    var intByGtfsTripId = ["target": 222, "canonical":111]
    var gtfsTripIdByInt: [Int:String] = [:]
    var allowAutoLiveTrip = true
    var isLoading = false
    var error: String?
    var trips: [CitywayScheduleTrip] = []
    var timelineStops = [Timeline(stop: CitywayScheduleStop(id:42,code:"boarding",name:"Seuris",order:1))]
    var timelineScrollStopId: Int?
    var timelineScrollStopOrder: Int?
    var timelineFocusToken = 0
    var selected: Int?
    var idfmNativeCourses: [Int: IDFMGTFSNativeSchedule.NativeCourse] = [:]
    var hydrationCount = 0
    var preparationCount = 0
    var onPrepare: (() -> Void)?
    var onHydrate: (() -> Void)?
    var currentTrip: CitywayScheduleTrip? { trips.first { $0.id == selected } }
    static func makeBundle() -> Bundle {
      let stops = [CitywayScheduleStop(id:42,code:"boarding",name:"Seuris",order:1),
                   CitywayScheduleStop(id:43,code:"alighting",name:"Collège Aubrac",order:2)]
      return Bundle(schedules:[1:CitywayLineSchedule(direction:1,
       trips:[CitywayScheduleTrip(id:111,firstDate:moment("15:20:00")),CitywayScheduleTrip(id:222,firstDate:moment("16:20:00"))],
       stops:stops,cells:[1:[111:Cell(date:moment("15:30:00"), realDate:moment("15:33:00")),222:Cell(date:moment("16:30:00"))],
                          2:[111:Cell(date:moment("15:40:00")),222:Cell(date:moment("16:40:00"))]])])
    }
    func applyDirection(_ direction: Int, tripId: Int?, clearStop: Bool) {
      if let tripId, let native = idfmNativeCourses[tripId] { trips = native.schedule.trips }
      else { trips = bundle!.schedules[direction]!.trips }
    }
    func acceptIDFMRealtimeSnapshot(_ snapshot: IDFMPrimSnapshot) { idfmNativeCourses = snapshot.courses }
    func selectTrip(at index: Int, lockLiveTrip: Bool, preserveScroll: Bool) { selected = trips[index].id }
    func hydrateCurrentTripStopTimes() async { hydrationCount += 1; onHydrate?() }
    func prepareFavoriteIdentifiers() async { preparationCount += 1; onPrepare?() }
    func favoriteStopId(for stop: CitywayScheduleStop) -> String {
        if let selected, let native = idfmNativeCourses[selected],
           let rawOrder = native.layoutCallsByStopOrder[stop.order]?.order,
           let ref = IDFMPrimIdentity.stopRef(citywayStopCode: stop.code) {
            return IDFMGTFSNativeSchedule.favoriteStopID(stopRef: ref, order: rawOrder) ?? ""
        }
        return IDFMTransportSource.matches(route.networkId) ? String(stop.id) : stop.code
    }
    // METHODS
}
@MainActor final class Opening {
 var vm = Subject()
 var didFocusInitialFavorite = false
 var isFocusingInitialFavorite = false
 var showMissingFavorite = false
 var initialFavoriteTrip: FavoriteTrip?
 func focus() async { await focusInitialFavoriteIfNeeded() }
 // VIEW_METHOD
}
@main struct Tests {
 @MainActor static func main() async {
    var count = 0
    func check(_ predicate: Bool, _ message: String) { precondition(predicate,message); count += 1 }
    func favorite(_ id: String = "target", network: String = "network", route: String? = "A1", cityway: Int? = nil,
                  departure: String? = "15:30:00", arrival: String? = "15:40:00", direction: Int? = 0,
                  depId: String = "boarding", depName: String = "Seuris", arrId: String = "alighting") -> FavoriteTrip {
        .init(networkId:network, tripId:id, routeId:route, citywayVjourneyId:cityway,
              departureStopId:depId, departureStopName:depName, arrivalStopId:arrId, arrivalStopName:"Collège Aubrac",
              directionId:direction, scheduledDepartureTime:departure, scheduledArrivalTime:arrival)
    }
    func cityway() -> Subject { let s = Subject(); s.usesGtfsSource = false; return s }
    CitywayScheduleMapStore.reset()
    let gtfs = Subject()
    check(await gtfs.focusFavoriteTrip(favorite()) == .focused && gtfs.selected == 222 && gtfs.timelineScrollStopId == 42 && !gtfs.allowAutoLiveTrip,
          "Exact GTFS identity must focus its trip and saved boarding stop")
    check(gtfs.hydrationCount == 1, "GTFS trip details must hydrate")
    let stale = Subject()
    check(await stale.focusFavoriteTrip(favorite("removed-after-import",cityway:111)) == .notFound && stale.selected == nil,
          "Stale GTFS hash must never choose arbitrary current bus")
    let legacyGtfs = Subject()
    check(await legacyGtfs.focusFavoriteTrip(favorite("111")) == .focused && legacyGtfs.selected == 111,
          "Old raw Cityway favorite opens through this day's canonical GTFS mapping")
    let collision = Subject(); collision.intByGtfsTripId["111"] = 222
    let calls = CitywayScheduleMapStore.forwardCalls
    check(await collision.focusFavoriteTrip(favorite("111")) == .focused && collision.selected == 222 && CitywayScheduleMapStore.forwardCalls == calls,
          "Exact numeric GTFS identity takes precedence over homonymous Cityway journey")
    let mapped = cityway()
    check(await mapped.focusFavoriteTrip(favorite("canonical",cityway:987654)) == .focused && mapped.selected == 111,
          "Dated Cityway mapping takes precedence over old stored GTFS hash")
    let recovered = cityway()
    check(await recovered.focusFavoriteTrip(favorite("old-canonical",cityway:987654)) == .focused && recovered.selected == 111 && recovered.hydrationCount == 0,
          "Two unique exact planned passages recover same Cityway course, ignoring GPS +3 minutes")
    let shifted = cityway()
    check(await shifted.focusFavoriteTrip(favorite("old",cityway:111,departure:"15:33:00")) == .notFound && shifted.selected == nil,
          "Real-time ETA must never identify another course")
    let oldMapped = cityway(); CitywayScheduleMapStore.inverse["old-map"] = 999
    check(await oldMapped.focusFavoriteTrip(favorite("old-map",cityway:999)) == .focused && oldMapped.selected == 111,
          "Mapping absent from today's grid may only recover through both exact passages")
    let noClocks = cityway()
    check(await noClocks.focusFavoriteTrip(favorite("old",cityway:111,departure:nil,arrival:nil)) == .notFound,
          "Stored Cityway field alone cannot prove identity")
    let duplicate = Subject(); duplicate.bundle!.schedules[2] = duplicate.bundle!.schedules[1]
    check(await duplicate.focusFavoriteTrip(favorite()) == .notFound && duplicate.selected == nil,
          "Duplicate identity across schedules is ambiguous")
    let identical = cityway()
    var copy = identical.bundle!.schedules[1]!
    copy.trips.append(.init(id:333,firstDate:moment("15:20:00")))
    copy.cells[1]![333] = copy.cells[1]![111]; copy.cells[2]![333] = copy.cells[2]![111]
    identical.bundle!.schedules[1] = copy
    check(await identical.focusFavoriteTrip(favorite("old")) == .notFound && identical.selected == nil,
          "Two identical passage pairs cannot choose a course arbitrarily")
    let wrongDirection = cityway()
    check(await wrongDirection.focusFavoriteTrip(favorite("old",direction:1)) == .notFound,
          "Pair recovery must retain saved direction")
    let wrong = Subject()
    check(await wrong.focusFavoriteTrip(favorite(network:"other")) == .notFound && wrong.selected == nil,"Wrong network rejected")
    check(await wrong.focusFavoriteTrip(favorite(route:"A2")) == .notFound && wrong.selected == nil,"Wrong route rejected")
    let reversed = cityway()
    check(await reversed.focusFavoriteTrip(favorite("old",departure:"15:40:00",arrival:"15:30:00",depId:"alighting",arrId:"boarding")) == .notFound,
          "Arrival must follow departure")
    let raw = cityway()
    check(await raw.focusFavoriteTrip(favorite("old",depId:"42",arrId:"43")) == .focused,
          "Raw historic StopPoints with corroborated names and exact clocks can recover")
    let numericCollision = cityway()
    check(await numericCollision.focusFavoriteTrip(favorite("old",depId:"42",depName:"Other stop",arrId:"43")) == .notFound,
          "Raw numeric stop collision requires name corroboration")
    let loading = Subject(); loading.isLoading = true
    check(await loading.focusFavoriteTrip(favorite()) == .interrupted && loading.selected == nil,"Loading is not unavailable")
    let oldGrid = Subject(); oldGrid.loadedDayKey = "2026-09-24"
    check(await oldGrid.focusFavoriteTrip(favorite()) == .interrupted && oldGrid.selected == nil,
          "Stable selectedDate cannot select from previous day's grid when spinner is false")
    oldGrid.loadedDayKey = "2026-09-25"
    check(await oldGrid.focusFavoriteTrip(favorite()) == .focused && oldGrid.selected == 222,
          "Normal opening resumes after applyLoadedBundle records the requested day")
    let changedGridDay = cityway()
    CitywayScheduleMapStore.onLookup = { changedGridDay.loadedDayKey = "2026-09-24" }
    check(await changedGridDay.focusFavoriteTrip(favorite("canonical")) == .interrupted && changedGridDay.selected == nil,
          "A different day's grid arriving during lookup must invalidate the focus result")
    CitywayScheduleMapStore.reset()
    let failed = Subject(); failed.error = "offline"
    check(await failed.focusFavoriteTrip(favorite()) == .notFound && failed.selected == nil,"Failed load stays explicit and retryable")
    let changing = cityway()
    CitywayScheduleMapStore.onLookup = { changing.selectedDate = moment("12:00:00").addingTimeInterval(86400) }
    check(await changing.focusFavoriteTrip(favorite("canonical")) == .interrupted && changing.selected == nil,"Date changed during mapping must not select or alert")
    CitywayScheduleMapStore.reset()
    let reloaded = cityway()
    CitywayScheduleMapStore.onLookup = { reloaded.sourceVersion += 1 }
    check(await reloaded.focusFavoriteTrip(favorite("canonical")) == .interrupted && reloaded.selected == nil,"Reloaded source must not consume stale identity")
    CitywayScheduleMapStore.reset()
    let refreshedGrid = cityway()
    CitywayScheduleMapStore.onLookup = {
        var schedule = refreshedGrid.bundle!.schedules[1]!
        schedule.trips.removeAll { $0.id == 111 }
        refreshedGrid.bundle!.schedules[1] = schedule
    }
    check(await refreshedGrid.focusFavoriteTrip(favorite("canonical")) == .notFound && refreshedGrid.selected == nil,
          "Resolver must search the current grid after awaits, never a captured obsolete bundle")
    CitywayScheduleMapStore.reset()
    let canceled = Subject()
    let canceledTask = Task { @MainActor in
        withUnsafeCurrentTask { $0?.cancel() }
        return await canceled.focusFavoriteTrip(favorite())
    }
    check(await canceledTask.value == .interrupted && canceled.selected == nil,"Canceled opening never reports absence or chooses another trip")
    let changedSelection = Subject()
    changedSelection.onHydrate = { changedSelection.selected = 111 }
    check(await changedSelection.focusFavoriteTrip(favorite()) == .interrupted && changedSelection.preparationCount == 0,
          "User changing course during hydration must not focus wrong boarding stop")
    let opening = Opening(); opening.initialFavoriteTrip = favorite(); opening.vm.isLoading = true
    await opening.focus()
    check(!opening.didFocusInitialFavorite && !opening.showMissingFavorite && !opening.isFocusingInitialFavorite,
          "Interrupted opening is not consumed or shown as unavailable")
    opening.vm.isLoading = false
    await opening.focus()
    check(opening.didFocusInitialFavorite && !opening.showMissingFavorite && opening.vm.selected == 222,"Opening can retry after loading")
    let missing = Opening(); missing.initialFavoriteTrip = favorite("missing")
    await missing.focus()
    check(missing.didFocusInitialFavorite && missing.showMissingFavorite,"Completed unresolved lookup produces explicit retry option")
    func idfm() -> Subject { let s = cityway(); s.route = Route(networkId:"IDFM",routeId:"IDFM:C01371"); return s }
    func idfmFavorite(_ id: String = "222", departure: String = "15:30:00", direction: Int = 0,
                      depId: String = "42", depName: String = "Ancien nom") -> FavoriteTrip {
        favorite(id,network:"IDFM",route:"IDFM:C01371",cityway:Int(id),departure:departure,direction:direction,
                 depId:depId,depName:depName,arrId:"43")
    }
    let reusedIDFM = idfm()
    check(await reusedIDFM.focusFavoriteTrip(idfmFavorite()) == .focused && reusedIDFM.selected == 111,
          "A reused IDFM journey ID cannot select the wrong course; exact saved raw stops and times recover the intended segment")
    check(reusedIDFM.timelineScrollStopId == 42 && reusedIDFM.hydrationCount == 0,
          "IDFM focus scrolls to the raw saved stop without GTFS hydration")
    let validIDFM = idfm()
    check(await validIDFM.focusFavoriteTrip(idfmFavorite("111")) == .focused && validIDFM.selected == 111,
          "A validated IDFM journey is retained despite changed station names")
    let dwellIDFM = idfm()
    dwellIDFM.bundle!.schedules[1]!.cells[1]![111] = Cell(date:moment("15:30:00"),arrivalDate:moment("15:29:00"))
    dwellIDFM.bundle!.schedules[1]!.cells[2]![111] = Cell(date:moment("15:41:00"),arrivalDate:moment("15:40:00"))
    check(await dwellIDFM.focusFavoriteTrip(idfmFavorite("111")) == .focused,
          "Normalized IDFM dwell uses departure time when boarding and arrival time when alighting")
    check(await dwellIDFM.focusFavoriteTrip(idfmFavorite("111",departure:"15:29:00")) == .notFound,
          "Arrival at the boarding stop must not replace its exact departure clock")
    let wrongDwellArrival = favorite("111",network:"IDFM",route:"IDFM:C01371",cityway:111,
        arrival:"15:41:00",depId:"42",arrId:"43")
    check(await dwellIDFM.focusFavoriteTrip(wrongDwellArrival) == .notFound,
          "Departure from the destination stop must not replace its exact arrival clock")
    let wrongIDFMStop = idfm()
    check(await wrongIDFMStop.focusFavoriteTrip(idfmFavorite("111",depId:"999",depName:"Seuris")) == .notFound,
          "A matching name and stored journey cannot replace a different raw IDFM stop")
    let wrongIDFMClock = idfm()
    check(await wrongIDFMClock.focusFavoriteTrip(idfmFavorite("111",departure:"15:33:00")) == .notFound,
          "Preferred IDFM identity requires exact theoretical clocks, never a realtime ETA")
    let wrongIDFMDirection = idfm()
    check(await wrongIDFMDirection.focusFavoriteTrip(idfmFavorite("111",direction:1)) == .notFound,
          "Preferred IDFM identity requires the saved direction")
    let ambiguousIDFM = idfm()
    var ambiguousSchedule = ambiguousIDFM.bundle!.schedules[1]!
    ambiguousSchedule.trips.append(.init(id:333,firstDate:moment("15:20:00")))
    ambiguousSchedule.cells[1]![333] = ambiguousSchedule.cells[1]![111]
    ambiguousSchedule.cells[2]![333] = ambiguousSchedule.cells[2]![111]
    ambiguousIDFM.bundle!.schedules[1] = ambiguousSchedule
    check(await ambiguousIDFM.focusFavoriteTrip(idfmFavorite("999")) == .notFound && ambiguousIDFM.selected == nil,
          "Ambiguous IDFM segment fallback cannot choose an arbitrary course")
    IDFMGTFSService.shared.reset()
    CitywayScheduleMapStore.reset()
    let nativeJourney = "gtfs:IDFM:original-native"
    let originalRef = "STIF:StopPoint:Q:22105:"
    let nativeStops = [CitywayScheduleStop(id:42,code:"IDFM:22105",name:"Loop",order:6),
                       CitywayScheduleStop(id:42,code:"IDFM:22105",name:"Loop",order:13)]
    let nativeSchedule = CitywayLineSchedule(direction:1,trips:[.init(id:-97,firstDate:moment("15:30:00"))],stops:nativeStops,cells:[:])
    let nativeCourse = IDFMGTFSNativeSchedule.NativeCourse(journeyRef:nativeJourney,serviceDay:"2026-09-25",schedule:nativeSchedule,
        match:.init(callsByStopOrder:[6:.init(order:5),13:.init(order:12)]),tripID:-97,
        layoutCallsByStopOrder:[6:.init(order:5),13:.init(order:12)])
    func nativeFavorite(day:String = "2026-09-25", journey:String = nativeJourney,
                        depRef:String = originalRef, depOrder:Int = 5, arrOrder:Int = 12) -> FavoriteTrip {
        favorite(IDFMGTFSNativeSchedule.favoriteID(journeyRef:journey,day:day)!,network:"IDFM",route:"IDFM:C01371",
            departure:nil,arrival:nil,depId:IDFMGTFSNativeSchedule.favoriteStopID(stopRef:depRef,order:depOrder)!,
            arrId:IDFMGTFSNativeSchedule.favoriteStopID(stopRef:originalRef,order:arrOrder)!)
    }
    let native = idfm(); native.idfmNativeCourses[-97] = nativeCourse
    check(await native.focusFavoriteTrip(nativeFavorite()) == .focused && native.selected == -97 && native.timelineScrollStopId == 42 && native.timelineScrollStopOrder == 6,
          "Native favorite restores canonical course, service day and original stop occurrence without planned clocks")
    check(CitywayScheduleMapStore.inverseCalls == 0 && CitywayScheduleMapStore.forwardCalls == 0 && native.hydrationCount == 0,
          "Native favorites never invoke a Cityway VJourney resolver or schedule hydration")
    let historicalCourse = IDFMGTFSNativeSchedule.NativeCourse(journeyRef:nativeJourney,serviceDay:"2026-09-25",schedule:nativeSchedule,
        match:.init(callsByStopOrder:[13:.init(order:12)]),tripID:-97,
        layoutCallsByStopOrder:[6:.init(order:5),13:.init(order:12)])
    let historicalBoarding = idfm(); historicalBoarding.idfmNativeCourses[-97] = historicalCourse
    check(await historicalBoarding.focusFavoriteTrip(nativeFavorite()) == .focused
            && historicalBoarding.timelineScrollStopId == 42 && historicalBoarding.timelineScrollStopOrder == 6,
          "Restored course history resolves the exact saved boarding occurrence even though it is no longer a fresh forecast")
    check(historicalBoarding.favoriteStopId(for:nativeStops[0]) == IDFMGTFSNativeSchedule.favoriteStopID(stopRef:originalRef,order:5),
          "Saving a historical boarding row retains its original official stop reference and GTFS sequence")
    check(historicalCourse.match.callsByStopOrder[6] == nil,
          "Favorite restoration does not promote a historical boarding event into fresh realtime")
    let wrongNativeDay = idfm(); wrongNativeDay.idfmNativeCourses[-97] = nativeCourse
    check(await wrongNativeDay.focusFavoriteTrip(nativeFavorite(day:"2026-09-24")) == .notFound && wrongNativeDay.selected == nil,
          "Native favorite refuses the wrong operating day")
    let wrongNativeJourney = idfm(); wrongNativeJourney.idfmNativeCourses[-97] = nativeCourse
    check(await wrongNativeJourney.focusFavoriteTrip(nativeFavorite(journey:"gtfs:IDFM:different")) == .notFound && wrongNativeJourney.selected == nil,
          "Native favorite never binds a same-direction neighboring course")
    let wrongNativeOccurrence = idfm(); wrongNativeOccurrence.idfmNativeCourses[-97] = nativeCourse
    check(await wrongNativeOccurrence.focusFavoriteTrip(nativeFavorite(depOrder:7)) == .notFound && wrongNativeOccurrence.selected == nil,
          "A matching repeated quay does not replace a missing saved GTFS sequence")
    let reversedNative = idfm(); reversedNative.idfmNativeCourses[-97] = nativeCourse
    check(await reversedNative.focusFavoriteTrip(nativeFavorite(depOrder:12,arrOrder:5)) == .notFound && reversedNative.selected == nil,
          "A native loop favorite cannot reverse the original boarding and alighting sequence")
    let wrongNativeReference = idfm(); wrongNativeReference.idfmNativeCourses[-97] = nativeCourse
    check(await wrongNativeReference.focusFavoriteTrip(nativeFavorite(depRef:"STIF:StopPoint:Q:999:")) == .notFound,
          "A matching sequence cannot replace another official stop reference")
    let activeStops = [CitywayScheduleStop(id:43,code:"IDFM:22106",name:"Previous stop",order:11), nativeStops[1]]
    let activeSchedule = CitywayLineSchedule(direction:1,trips:nativeSchedule.trips,stops:activeStops,cells:[:])
    let activeCourse = IDFMGTFSNativeSchedule.NativeCourse(journeyRef:nativeJourney,serviceDay:"2026-09-25",schedule:activeSchedule,
        match:.init(callsByStopOrder:[11:.init(order:10),13:.init(order:12)]),tripID:-97,
        layoutCallsByStopOrder:[11:.init(order:10),13:.init(order:12)])
    let passedBoarding = idfm(); passedBoarding.idfmNativeCourses[-97] = activeCourse
    check(await passedBoarding.focusFavoriteTrip(nativeFavorite()) == .focused && passedBoarding.selected == -97
            && passedBoarding.timelineScrollStopId == 43 && passedBoarding.timelineScrollStopOrder == 11,
          "A native favorite keeps its active original course when boarding precedes the remaining feed, focusing the first explicit event")
    let inRangeWrongReference = idfm(); inRangeWrongReference.idfmNativeCourses[-97] = activeCourse
    check(await inRangeWrongReference.focusFavoriteTrip(nativeFavorite(depOrder:10)) == .notFound && inRangeWrongReference.selected == nil,
          "A mismatched boarding reference inside the published sequence cannot use the already-passed shortcut")
    let inRangeMissingOrder = idfm(); inRangeMissingOrder.idfmNativeCourses[-97] = activeCourse
    check(await inRangeMissingOrder.focusFavoriteTrip(nativeFavorite(depOrder:11)) == .notFound && inRangeMissingOrder.selected == nil,
          "An absent boarding sequence inside the current feed range must fail closed")
    let missingNativeArrival = idfm(); missingNativeArrival.idfmNativeCourses[-97] = activeCourse
    check(await missingNativeArrival.focusFavoriteTrip(nativeFavorite(arrOrder:13)) == .notFound && missingNativeArrival.selected == nil,
          "A boarding event already passed never permits replacing the saved arrival occurrence")
    check(CitywayScheduleMapStore.inverseCalls == 0 && CitywayScheduleMapStore.forwardCalls == 0,
          "Resolving an active native favorite after boarding still makes no Cityway identity requests")
    let downloadedNative = idfm(); IDFMGTFSService.shared.response = .init(courses:[-97:nativeCourse])
    check(await downloadedNative.focusFavoriteTrip(nativeFavorite()) == .focused && downloadedNative.selected == -97,
          "An uncached native favorite resolves directly from the aggregate response")
    let changedNativeDate = idfm()
    IDFMGTFSService.shared.onLoad = { changedNativeDate.selectedDate = moment("12:00:00").addingTimeInterval(86400) }
    check(await changedNativeDate.focusFavoriteTrip(nativeFavorite()) == .interrupted && changedNativeDate.selected == nil,
          "Native fetch finishing after a date change cannot change the selected course")
    IDFMGTFSService.shared.reset()
    print("Favorite trip focus: \(count) regression checks passed")
 }
}
'''
with tempfile.TemporaryDirectory(prefix='tum-favorite-focus-') as directory:
    temp = Path(directory)
    swift = temp / 'Focus.swift'
    swift.write_text(fixture.replace('// METHODS', methods).replace('// VIEW_METHOD', view_method).replace('// NATIVE_CODEC',codec).replace('// PRIM_IDENTITY',identity).replace('// SERVICE_DAY',service_day))
    binary = temp / 'focus-tests'
    subprocess.run(['swiftc', '-parse-as-library', '-module-cache-path', str(temp / 'cache'), str(swift), '-o', str(binary)], check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=20)

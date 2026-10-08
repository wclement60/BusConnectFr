import Foundation
// MODELS
struct RouteDirection: Equatable, Sendable { let directionId: Int; let terminusNames: [String] }
struct BusRoute { let networkId: String; var routeId = "line" }
struct StopPopupDeparture { let lineName: String; let time: String; let routeColorHex: String? }
enum FakeError: Error { case unavailable }
enum IDFMTransportSource {
    static func matches(_ networkId: String) -> Bool { networkId == "IDFM" }
}
// LINE_SOURCE_POLICY
enum GTFSAppSource {
    static var enabled = false
    static var unavailable = false
    static func isEnabled(networkId: String) -> Bool { enabled }
    static func resolve(networkId: String) async throws -> Bool {
        if unavailable { throw FakeError.unavailable }
        return enabled
    }
    // TIME_HELPERS
}
actor GTFSAppDataService {
    static let shared = GTFSAppDataService()
    struct Manifest { let timezone = "Europe/Paris" }
    var version = "v1"
    var unavailable = false
    var boards: [String:[GTFSPrototypeDeparture]] = [:]
    var calls: [(String,String)] = []
    var calendarDays: Set<String> = []
    var rawStops: [StopTimeEntry] = []
    func setRawStops(_ rows:[StopTimeEntry]) { rawStops = rows }
    func tripStopTimes(networkId:String,tripId:String) throws -> [StopTimeEntry] { if unavailable { throw FakeError.unavailable }; return rawStops }
    func setCalendar(_ dates: Set<String>) { calendarDays = dates }
    func tripRunsOnDate(networkId: String, tripId: String, date: Date) throws -> Bool { calendarDays.contains(GTFSAppSource.serviceDateString(on: date)) }
    func set(version: String, unavailable: Bool = false) { self.version = version; self.unavailable = unavailable }
    func setBoards(_ value: [String:[GTFSPrototypeDeparture]]) { boards = value; calls = [] }
    func manifest(networkId: String) throws -> Manifest { if unavailable { throw FakeError.unavailable }; return Manifest() }
    func directions(networkId: String, routeId: String) throws -> [RouteDirection] {
        if unavailable { throw FakeError.unavailable }
        return [RouteDirection(directionId: 0, terminusNames: [version])]
    }
    func departures(networkId: String, stopIds: [String], serviceDate: String, from: String) throws -> [GTFSPrototypeDeparture] {
        if unavailable { throw FakeError.unavailable }
        calls.append((serviceDate, from))
        return (boards[serviceDate] ?? []).filter { stopIds.contains($0.stopId) && GTFSAppSource.secondsFromGTFS($0.departureTime)! >= GTFSAppSource.secondsFromGTFS(from)! }
    }
}
actor SupabaseService {
    static let shared = SupabaseService()
    var calls = 0
    var failManual = false
    var overlay: [String:String] = [:]
    func setOverlay(_ values: [String:String], fail: Bool = false) { overlay = values; failManual = fail }
    func rpc<T>(_ name: String, params: [String:String]) throws -> T {
        calls += 1
        precondition(name == "get_route_directions")
        return [RouteDirection(directionId: 0, terminusNames: ["old SQL"])] as! T
    }
    func fetchPublicTransitDisruptions<T: Decodable>(from table: String, query: [String:String], select: String) throws -> T {
        try fetch(from:table,query:query,select:select)
    }
    func fetch<T: Decodable>(from: String, query: [String:String], select: String) throws -> T {
        precondition(["cancelled_trips", "delayed_trips", "manual_stop_suppressions"].contains(from), "Unexpected GTFS SQL read")
        if failManual { throw FakeError.unavailable }
        let day = query["cancellation_date"] ?? query["delay_date"] ?? query["date_from"] ?? ""
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: Data((overlay["\(from)|\(day)"] ?? "[]").utf8))
    }
}
@MainActor struct DirectionCache {
    static var directionsCache: [String:[RouteDirection]] = [:]
    static var directionsInFlight: [String:Task<[RouteDirection],Error>] = [:]
    // CACHE_METHODS
}
struct Popup {
    let route = BusRoute(networkId: "new:agency")
    let selectedDate: Date
    // POPUP_METHOD
}
struct StopTimeEntry {
    let stopId: String?
    let arrivalTime: String?
    let departureTime: String?
    let stopSequence: Int?
    let stops: String?
}
struct TripRealtimeSnapshot {
    let tripDelayMinutes: Int?
    let delayByStopId: [String:Int]
    let delayByStopSequence: [Int:Int]
    var skippedByStopId: [String:Bool] = [:]
    var skippedByStopSequence: [Int:Bool] = [:]
    var tripCanceled = false
    var observedAt: Date? = nil
    var sourceName: String? = nil
    var expiresAt: Date? = nil
    var arrivalDelayByStopId: [String:Int] = [:]
    var arrivalDelayByStopSequence: [Int:Int] = [:]
    // SNAPSHOT_FRESHNESS
    func isStopSkipped(stopId: String?, stopSequence: Int?, strictIdentifiers: Bool) -> Bool {
        tripCanceled || stopSequence.map { skippedByStopSequence[$0] == true } == true || stopId.map { skippedByStopId[$0] == true } == true
    }
}
enum VehicleRealtimeService {
    static var snapshots: [String:TripRealtimeSnapshot] = [:]
    static var pauseNextSnapshot = false
    static var pendingSnapshot: CheckedContinuation<Void,Never>?
    static var singleCalls = 0
    static var requestedStops: [StopTimeEntry] = []
    static func fetchTripRealtime(networkId:String,routeId:String,tripId:String,scheduledStopTimes:[StopTimeEntry]) async -> TripRealtimeSnapshot? { singleCalls += 1; return snapshots[tripId] }
    static var requestedTimeZone: String?
    static var requestedServiceDate: Date?
    static var requestedRouteId: String?
    static func fetchAllTripSnapshots(networkId: String, scheduledStopTimesByTripId: [String:[StopTimeEntry]], serviceDate: Date?, strictIdentifiers: Bool, serviceTimeZone: String? = nil, routeId: String? = nil) async -> [String:TripRealtimeSnapshot] {
        if pauseNextSnapshot {
            pauseNextSnapshot = false
            await withCheckedContinuation { pendingSnapshot = $0 }
        }
        precondition(strictIdentifiers && serviceDate != nil)
        requestedStops = scheduledStopTimesByTripId.values.flatMap { $0 }
        requestedTimeZone = serviceTimeZone
        requestedServiceDate = serviceDate
        requestedRouteId = routeId
        return snapshots
    }
}
struct NearbyRouteArrivalInfo {
    let minutes: Int
    var hasConnectedVehicle = false
    var delayMinutes = 0
    var isAtStop = false
    var isApproaching = false
    var tripHeadsign: String? = nil
    var clockTime: String? = nil
    var theoreticalClockTime: String? = nil
    var effectiveClockTime: String? = nil
}
struct GlobalMap {
    // MAP_METHODS
}
struct VehicleStopRow { }
enum Animation { static func spring(duration:Double) -> Animation { .fixture }; case fixture }
func withAnimation(_ animation:Animation, _ body:() -> Void) { body() }
@MainActor final class LineRefresh {
    struct Trip { let id = 1 }
    var route = BusRoute(networkId:"new:agency")
    let currentTrip: Trip? = Trip()
    let gtfsTripIdByInt = [1:"same"]
    var selectedDate = Date()
    var serviceDateOverride: Date?
    var currentServiceDate: Date { serviceDateOverride ?? selectedDate }
    var isCurrentTripLiveGpsOverride = false
    var usesGtfsSource = true
    var usesCitywayVehicles = false
    var prefersCitywayDelays = false
    var isToday = true
    var realtimeGeneration = 0
    var citywayDirection = 1
    var sourceVersion = 0
    var scheduleLoadGeneration = 0
    var realtimeStopDelaysByStopId: [String:Int] = [:]
    var realtimeStopDelaysBySequence: [Int:Int] = [:]
    var realtimeTripDelay: Int?
    var realtimeSkippedStopIds: Set<String> = []
    var realtimeSkippedStopSequences: Set<Int> = []
    var realtimeTripCanceled = false
    var publishedIDFMForecast: TripRealtimeSnapshot?
    var publishedIDFMForecastContext: (tripId: String, day: String)?
    var publishedForecastExpiryTask: Task<Void,Never>?
    var cachedTimelineRowSignature: Int?
    var reconstructedCalls = 0
    func scheduledStopTimesForRealtime() -> [StopTimeEntry] { reconstructedCalls += 1; return [] }
    // LINE_REFRESH
}
enum TripRealtimeDelaySanitizer {
    static func sanitize(delayByStopSequence: inout [Int:Int], delayByStopId: inout [String:Int], scheduledStopTimes:[StopTimeEntry], tripDelayMinutes:Int?, skippedStopSequences:Set<Int>, skippedStopIds:Set<String>) -> Int? { tripDelayMinutes }

    static func sanitize(delayByStopSequence: inout [Int:Int], delayByStopId: inout [String:Int], vehicleStops:[VehicleStopRow], tripDelayMinutes:Int?, skippedStopSequences:Set<Int>, skippedStopIds:Set<String>) -> Int? { tripDelayMinutes }
}
enum MapPanel { // SANITIZER
}
struct MapStopItem { let stopId: String; let stopSequence: Int; let stopName = "Stop" }
struct NoDisruptions { func matches(stopId: String, stopName: String) -> Bool { false } }
struct MarkerCoordinator {
    let suppressedStopIds: Set<String>
    let suppressedStopOccurrences: Set<PublishedGTFSMapSuppression.Occurrence>
    let disruptionSkippedStops = NoDisruptions()
    // MARKER_PREDICATE
}
// MAP_PANEL

@main struct Tests {
    @MainActor static func main() async throws {
        var checks = 0
        func check(_ value: Bool, _ label: String) { precondition(value,label); checks += 1 }
        let legacy = try await DirectionCache.loadRouteDirections(networkId: "new:agency", routeId: "line")
        check(legacy.first?.terminusNames == ["old SQL"], "Legacy source works")
        GTFSAppSource.enabled = true
        let published = try await DirectionCache.loadRouteDirections(networkId: "new:agency", routeId: "line")
        check(published.first?.terminusNames == ["v1"], "Fresh registry overrides warm legacy cache")
        check(DirectionCache.cachedDirections(networkId: "new:agency", routeId: "line") == nil, "Synchronous UI cache cannot retain migrated directions")
        await GTFSAppDataService.shared.set(version: "v2")
        let second = try await DirectionCache.loadRouteDirections(networkId: "new:agency", routeId: "line")
        check(second.first?.terminusNames == ["v2"], "Published version replaces screen cache")
        GTFSAppSource.unavailable = true
        do { _ = try await DirectionCache.loadRouteDirections(networkId: "new:agency", routeId: "line"); fatalError("Unknown source used cache") } catch { checks += 1 }
        GTFSAppSource.unavailable = false
        await GTFSAppDataService.shared.set(version: "v2", unavailable: true)
        do { _ = try await DirectionCache.loadRouteDirections(networkId: "new:agency", routeId: "line"); fatalError("API failure used SQL") } catch { checks += 1 }
        check(await SupabaseService.shared.calls == 1, "No migrated SQL fallback")
        await GTFSAppDataService.shared.set(version: "v3")
        func row(_ trip: String, _ time: String, sequence: Int = 0, stop: String = "quay:001") throws -> GTFSPrototypeDeparture {
            let json: [String:Any] = ["trip_id":trip,"route_id":"line","stop_id":stop,"departure_time":time,"stop_sequence":sequence,"route_short_name":trip,"trip_headsign":"EADO","trip_display_headsign":"Aéroport Charles de Gaulle 2"]
            return try JSONDecoder().decode(GTFSPrototypeDeparture.self,from:JSONSerialization.data(withJSONObject:json))
        }
        let day = Calendar.current.date(from:DateComponents(year:2026,month:10,day:5,hour:0))!
        let yesterday = [try row("same", "25:00:00"), try row("skip", "25:05:00"), try row("loop", "25:10:00",sequence:0), try row("loop","25:20:00",sequence:5)]
        let today = [try row("same","01:00:00"),try row("delay","01:30:00"),try row("wrong stop","00:01:00",stop:"001")]
        await GTFSAppDataService.shared.setBoards(["2026-10-04":yesterday,"2026-10-05":today])
        await SupabaseService.shared.setOverlay([
            "cancelled_trips|eq.2026-10-04":"[{\"trip_id\":\"same\"}]",
            "delayed_trips|eq.2026-10-05":"[{\"trip_id\":\"delay\",\"delay_minutes\":-25}]",
            "manual_stop_suppressions|lte.2026-10-04":"[{\"id\":1,\"network_id\":\"new:agency\",\"trip_id\":\"skip\",\"stop_id\":\"quay:001\",\"stop_sequence\":0,\"date_from\":\"2026-10-04\",\"date_to\":\"2026-10-04\",\"reason\":\"test\"},{\"id\":2,\"network_id\":\"new:agency\",\"trip_id\":\"loop\",\"stop_id\":\"quay:001\",\"stop_sequence\":0,\"date_from\":\"2026-10-04\",\"date_to\":\"2026-10-04\",\"reason\":\"test\"}]"
        ])
        let popup = Popup(selectedDate: day)
        let result = try await popup.loadPublishedNextDepartures(stopId:"quay:001")
        check(result.map(\.lineName) == ["same", "delay", "loop"], "Service dates and repeated stop occurrences isolated")
        check(result.map(\.time) == ["01:00","01:05","01:20"], "Previous 25h, sequence0 skip and current delay correct in feed timezone")
        let calls = await GTFSAppDataService.shared.calls
        check(calls.first?.0 == "2026-10-04" && calls.first?.1 == "24:00:00", "Explicit previous service date")
        await SupabaseService.shared.setOverlay([:],fail:true)
        do { _ = try await popup.loadPublishedNextDepartures(stopId:"quay:001"); fatalError("Lost manual status silently") } catch { checks += 1 }
        await SupabaseService.shared.setOverlay([:])
        let now = ISO8601DateFormatter().date(from: "2026-10-04T22:30:00Z")!
        var snapshot = TripRealtimeSnapshot(tripDelayMinutes: 3, delayByStopId: [:], delayByStopSequence: [0:3])
        snapshot.observedAt = now
        VehicleRealtimeService.snapshots = ["same": snapshot, "delay": snapshot]
        let mapRows = try await GlobalMap.fetchPublishedStopScheduleRows(networkId: "new:agency", stopId: "quay:001", now: now)
        check(mapRows.allSatisfy { $0.tripHeadsign == "Aéroport Charles de Gaulle 2" }, "Published map stop rows use destinations without changing GTFS visit identities")
        check(Set(mapRows.filter { $0.tripId == "same" }.compactMap(\.gtfsServiceDate)) == ["2026-10-04", "2026-10-05"], "Global map keeps previous25h and today01h identities")
        check(mapRows.filter { $0.tripId == "same" }.allSatisfy { $0.gtfsRealtimeDelay == nil }, "Undated realtime cannot target two service days")
        check(mapRows.first { $0.tripId == "delay" }?.gtfsRealtimeDelay == 3, "Unambiguous realtime uses exact ID and sequence")
        let arrival = GlobalMap.nextPublishedDepartureInfo(rows: mapRows, routeId: "line", direction: nil, now: now)
        check(arrival?.tripHeadsign == "Aéroport Charles de Gaulle 2", "Map arrival popup retains the display destination")
        check(arrival?.minutes == 30 && arrival?.theoreticalClockTime == "01:00", "Global map midnight clock follows feed timezone")
        VehicleRealtimeService.snapshots = ["007": snapshot]
        let exactRows = try await GlobalMap.fetchPublishedStopScheduleRows(networkId: "new:agency", stopId: "quay:001", now: now)
        check(exactRows.allSatisfy { $0.gtfsRealtimeDelay == nil }, "No numeric/suffix trip attachment")
        snapshot.observedAt = now.addingTimeInterval(-121)
        VehicleRealtimeService.snapshots = ["delay": snapshot]
        let staleRows = try await GlobalMap.fetchPublishedStopScheduleRows(networkId: "new:agency", stopId: "quay:001", now: now)
        check(staleRows.allSatisfy { $0.gtfsRealtimeDelay == nil }, "Expired global map realtime returns to theoretical")
        let panelNow = now.addingTimeInterval(1800)
        let panelStops = [StopTimeEntry(stopId: "quay:001", arrivalTime:nil, departureTime:"01:00:00", stopSequence:0, stops:nil), StopTimeEntry(stopId: "quay:001", arrivalTime:nil, departureTime:"01:20:00", stopSequence:5, stops:nil)]
        await GTFSAppDataService.shared.setCalendar(["2026-10-05"])
        await SupabaseService.shared.setOverlay(["manual_stop_suppressions|lte.2026-10-05":"[{\"id\":9,\"network_id\":\"new:agency\",\"trip_id\":\"same\",\"stop_id\":\"quay:001\",\"stop_sequence\":0,\"date_from\":\"2026-10-05\",\"date_to\":\"2026-10-05\",\"reason\":\"test\"}]", "delayed_trips|eq.2026-10-05":"[{\"trip_id\":\"same\",\"delay_minutes\":8}]"])
        let panel = await PublishedGTFSMapRealtime.snapshot(networkId:"new:agency",tripId:"same",stops:panelStops,now:panelNow)
        check(panel?.tripDelayMinutes == 8 && panel?.delayByStopSequence[0] == 8, "Vehicle panel applies dated exact manual delay")
        check(panel?.arrivalDelayByStopSequence == [0:8,5:8], "Dated manual correction also applies to station arrivals")
        check(panel?.skippedByStopSequence[0] == true && panel?.skippedByStopSequence[5] != true && panel?.skippedByStopId.isEmpty == true, "Vehicle panel suppresses only sequence0 visit")
        let manualToday = try await PublishedGTFSMapSuppression.load(networkId:"new:agency",tripId:"same",selectedDate:day,liveStops:nil,now:panelNow)
        let markers = MarkerCoordinator(suppressedStopIds:manualToday.stopIds,suppressedStopOccurrences:manualToday.occurrences)
        check(markers.isStopSuppressed(.init(stopId:"quay:001",stopSequence:0)), "Map marker preserves suppression at sequence0")
        check(!markers.isStopSuppressed(.init(stopId:"quay:001",stopSequence:5)), "Second visit at identical stop remains served")
        check(!markers.isStopSuppressed(.init(stopId:"001",stopSequence:0)), "Marker does not strip raw stop namespace")
        let wholeMarker = MarkerCoordinator(suppressedStopIds:["quay:001"],suppressedStopOccurrences:[])
        check(wholeMarker.isStopSuppressed(.init(stopId:"quay:001",stopSequence:5)), "Stop-wide legacy/manual suppressions still apply")
        await GTFSAppDataService.shared.setCalendar(["2026-10-04"])
        let nightStops = panelStops.map { StopTimeEntry(stopId:$0.stopId,arrivalTime:nil,departureTime:$0.departureTime?.replacingOccurrences(of:"01:",with:"25:"),stopSequence:$0.stopSequence,stops:nil) }
        await SupabaseService.shared.setOverlay(["manual_stop_suppressions|lte.2026-10-04": #"[{"id":9,"network_id":"new:agency","trip_id":"same","stop_id":"quay:001","stop_sequence":5,"date_from":"2026-10-04","date_to":"2026-10-04","reason":"test"}]"#])
        let nightDate = try await PublishedGTFSMapRealtime.serviceDate(networkId:"new:agency",tripId:"same",stops:nightStops,now:panelNow)
        check(nightDate.map { GTFSAppSource.serviceDateString(on:$0) } == "2026-10-04", "Shared map/approximate helper chooses yesterday for 25h trip")
        let night = try await PublishedGTFSMapSuppression.load(networkId:"new:agency",tripId:"same",selectedDate:day,liveStops:nightStops,now:panelNow)
        check(night.occurrences == [.init(stopId:"quay:001",sequence:5)] && night.stopIds.isEmpty, "Live vehicle uses yesterday's overlay despite today's calendar selection")
        let loading = try await PublishedGTFSMapSuppression.load(networkId:"new:agency",tripId:"same",selectedDate:day,liveStops:[],now:panelNow)
        check(loading.stopIds.isEmpty && loading.occurrences.isEmpty, "Pending live trip cannot borrow selected calendar overlays")
        await GTFSAppDataService.shared.setCalendar(["2026-10-04","2026-10-05"])
        let longTrip = [StopTimeEntry(stopId:"A",arrivalTime:nil,departureTime:"00:00:00",stopSequence:0,stops:nil), StopTimeEntry(stopId:"B",arrivalTime:nil,departureTime:"26:00:00",stopSequence:1,stops:nil)]
        let ambiguous = try await PublishedGTFSMapRealtime.serviceDate(networkId:"new:agency",tripId:"same",stops:longTrip,now:panelNow)
        check(ambiguous == nil, "Two active service days never receive an arbitrary dated overlay")
        let canceled = TripRealtimeSnapshot(tripDelayMinutes:8,delayByStopId:[:],delayByStopSequence:[0:8],skippedByStopId:[:],skippedByStopSequence:[0:true],tripCanceled:true,observedAt:panelNow,sourceName:"feed")
        let sanitized = MapPanel.sanitizedRealtime(canceled,stops:[VehicleStopRow()])
        check(sanitized?.tripCanceled == true && sanitized?.observedAt == panelNow && sanitized?.sourceName == "feed", "Map sanitizer preserves cancellation and measurement provenance")
        let wrongDay = await PublishedGTFSMapRealtime.snapshot(networkId:"new:agency",tripId:"same",stops:nightStops,expectedServiceDate:day,now:panelNow)
        check(wrongDay == nil, "Today's timeline cannot borrow yesterday's 25h realtime for a reused trip ID")
        let dstDay = Calendar.current.date(from:DateComponents(year:2026,month:3,day:29,hour:12))!
        let dstNow = ISO8601DateFormatter().date(from:"2026-03-29T00:05:00Z")!
        let dstStops = [StopTimeEntry(stopId:"quay:001",arrivalTime:nil,departureTime:"01:00:00",stopSequence:0,stops:nil),StopTimeEntry(stopId:"quay:001",arrivalTime:nil,departureTime:"01:20:00",stopSequence:5,stops:nil)]
        await GTFSAppDataService.shared.setCalendar(["2026-03-29"])
        await SupabaseService.shared.setOverlay([:])
        VehicleRealtimeService.snapshots = ["same":TripRealtimeSnapshot(tripDelayMinutes:4,delayByStopId:[:],delayByStopSequence:[0:4],observedAt:dstNow)]
        let dstSnapshot = await PublishedGTFSMapRealtime.snapshot(networkId:"new:agency",tripId:"same",stops:dstStops,expectedServiceDate:dstDay,now:dstNow)
        check(dstSnapshot?.tripDelayMinutes == 4, "DST GTFS-origin trip accepts fresh realtime")
        check(VehicleRealtimeService.requestedTimeZone == "Europe/Paris" && VehicleRealtimeService.requestedServiceDate.map { GTFSAppSource.serviceDateString(on:$0) } == "2026-03-29", "Shared RT transport receives feed timezone and exact DST service date outside device timezone")
        var official = TripRealtimeSnapshot(tripDelayMinutes: nil, delayByStopId: ["quay:001":9],
            delayByStopSequence: [0:0,5:3], observedAt: dstNow, sourceName: "IDFM GTFS-RT",
            expiresAt: dstNow.addingTimeInterval(60), arrivalDelayByStopId: ["quay:001":8],
            arrivalDelayByStopSequence: [5:1])
        VehicleRealtimeService.snapshots = ["same":official]
        let officialPanel = await PublishedGTFSMapRealtime.snapshot(networkId:"IDFM",tripId:"same",stops:dstStops,
            expectedServiceDate:dstDay,now:dstNow,routeId:"IDFM:C01742")
        check(officialPanel?.delayByStopSequence == [0:0,5:3], "Official zero and delayed stop predictions remain separate")
        check(officialPanel?.arrivalDelayByStopSequence == [5:1], "Distinct arrival prediction survives without borrowing repeated stop IDs")
        check(officialPanel?.expiresAt == official.expiresAt && officialPanel?.sourceName == "IDFM GTFS-RT", "Map wrapper preserves provider expiry and provenance using supplied now")
        check(VehicleRealtimeService.requestedRouteId == "IDFM:C01742", "Map realtime forwards exact route ID to shared IDFM transport")
        official.expiresAt = dstNow
        official.tripCanceled = true
        VehicleRealtimeService.snapshots = ["same":official]
        let expiredPanel = await PublishedGTFSMapRealtime.snapshot(networkId:"IDFM",tripId:"same",stops:dstStops,
            expectedServiceDate:dstDay,now:dstNow,routeId:"IDFM:C01742")
        check(expiredPanel?.delayByStopSequence.isEmpty == true && expiredPanel?.arrivalDelayByStopSequence.isEmpty == true && expiredPanel?.tripCanceled == false,
            "Expired forecasts and cancellations are removed at the provider deadline")
        await SupabaseService.shared.setOverlay(["delayed_trips|eq.2026-03-29":#"[{"trip_id":"same","delay_minutes":7}]"#])
        let expiredManual = await PublishedGTFSMapRealtime.snapshot(networkId:"IDFM",tripId:"same",stops:dstStops,
            expectedServiceDate:dstDay,now:dstNow,routeId:"IDFM:C01742")
        check(expiredManual?.delayByStopSequence == [0:7,5:7] && expiredManual?.arrivalDelayByStopSequence == [0:7,5:7],
            "Provider expiry cannot erase independently dated manual corrections")
        await SupabaseService.shared.setOverlay([:])
        let liveNow = Date()
        var paris = Calendar(identifier:.gregorian); paris.timeZone = TimeZone(identifier:"Europe/Paris")!
        let liveParts = paris.dateComponents([.year,.month,.day],from:liveNow)
        let liveDate = Calendar.current.date(from:DateComponents(year:liveParts.year,month:liveParts.month,day:liveParts.day,hour:12))!
        let liveDay = GTFSAppSource.serviceDateString(on:liveDate)
        let elapsed = Int(liveNow.timeIntervalSince(GTFSAppSource.dateFromGTFS("00:00:00",on:liveDate,timeZone:"Europe/Paris")!))
        func clock(_ seconds:Int) -> String { String(format:"%02d:%02d:%02d",seconds/3600,seconds/60%60,seconds%60) }
        let liveStops = [StopTimeEntry(stopId:"quay:001",arrivalTime:nil,departureTime:clock(max(0,elapsed-300)),stopSequence:0,stops:nil),StopTimeEntry(stopId:"quay:001",arrivalTime:nil,departureTime:clock(elapsed+600),stopSequence:5,stops:nil)]
        await GTFSAppDataService.shared.setRawStops(liveStops)
        await GTFSAppDataService.shared.setCalendar([liveDay])
        VehicleRealtimeService.snapshots = ["same":TripRealtimeSnapshot(tripDelayMinutes:3,delayByStopId:[:],delayByStopSequence:[0:3],skippedByStopSequence:[0:true],tripCanceled:true,observedAt:liveNow)]
        let line = LineRefresh(); line.selectedDate = liveDate
        line.realtimeStopDelaysByStopId = ["obsolete":99]
        await line.refreshGtfsTripRealtime()
        check(line.reconstructedCalls == 0 && VehicleRealtimeService.singleCalls == 0, "Published timeline uses raw GTFS times and shared strict RT path")
        check(line.realtimeTripCanceled && line.realtimeSkippedStopSequences == [0] && line.realtimeStopDelaysByStopId.isEmpty, "Published timeline retains cancellation and sequence0 while removing obsolete snapshot keys")
        check(VehicleRealtimeService.requestedStops.first?.stopId == "quay:001" && VehicleRealtimeService.requestedStops.first?.stopSequence == 0, "Timeline preserves exact stop identity and sequence0 through RT transport")
        check(VehicleRealtimeService.requestedRouteId == "line", "Timeline passes its displayed route into realtime source selection")
        line.cachedTimelineRowSignature = 42
        VehicleRealtimeService.snapshots = ["same":TripRealtimeSnapshot(tripDelayMinutes:3,
            delayByStopId:[:],delayByStopSequence:[0:3],skippedByStopSequence:[5:true],observedAt:liveNow)]
        await line.refreshGtfsTripRealtime()
        check(line.realtimeSkippedStopSequences == [5] && !line.realtimeTripCanceled && line.cachedTimelineRowSignature == nil,
            "A replacement snapshot moves the skipped visit with unchanged count and restores stale cancellation in visible rows")
        let idfmLine = LineRefresh(); idfmLine.route = BusRoute(networkId:"IDFM",routeId:"IDFM:C01742"); idfmLine.selectedDate = liveDate
        let forecastNow = Date()
        VehicleRealtimeService.snapshots = ["same":TripRealtimeSnapshot(tripDelayMinutes:99,
            delayByStopId:[:],delayByStopSequence:[0:0],observedAt:forecastNow,sourceName:"IDFM GTFS-RT",
            expiresAt:forecastNow.addingTimeInterval(0.5))]
        await idfmLine.refreshGtfsTripRealtime()
        check(idfmLine.realtimeStopDelaysBySequence == [0:0] && idfmLine.realtimeTripDelay == nil,
            "Published IDFM keeps a proven zero delay without propagating a trip delay to unknown stops")
        check(idfmLine.publishedIDFMForecast?.sourceName == "IDFM GTFS-RT" && idfmLine.publishedForecastExpiryTask != nil,
            "Published IDFM retains the forecast deadline independently from GPS")
        idfmLine.cachedTimelineRowSignature = 42
        try await Task.sleep(nanoseconds: 650_000_000)
        check(idfmLine.publishedIDFMForecast == nil && idfmLine.realtimeStopDelaysBySequence.isEmpty && idfmLine.cachedTimelineRowSignature == nil,
            "Timeline removes expired forecast state and invalidates visible rows without another poll")
        for mutation in 0..<6 {
            let gated = LineRefresh(); gated.selectedDate = liveDate
            gated.realtimeTripDelay = 99
            VehicleRealtimeService.pauseNextSnapshot = true
            let task = Task { await gated.refreshGtfsTripRealtime() }
            for _ in 0..<10_000 {
                if VehicleRealtimeService.pendingSnapshot != nil { break }
                await Task.yield()
            }
            precondition(VehicleRealtimeService.pendingSnapshot != nil,"RT transport did not suspend")
            switch mutation {
            case 0: gated.selectedDate.addTimeInterval(86400)
            case 1: gated.citywayDirection += 1
            case 2: gated.sourceVersion += 1
            case 3: gated.scheduleLoadGeneration += 1
            case 4: gated.realtimeGeneration += 1
            default: task.cancel()
            }
            VehicleRealtimeService.pendingSnapshot?.resume(); VehicleRealtimeService.pendingSnapshot = nil
            await task.value
            check(gated.realtimeTripDelay == 99 && !gated.realtimeTripCanceled,"Late realtime cannot publish across date/direction/source/publication/selection/cancel")
        }
        print("PASS \(checks) GTFS screen source checks (\(TimeZone.current.identifier))")
    }
}

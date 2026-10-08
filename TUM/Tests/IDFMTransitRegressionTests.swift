import Foundation

private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
private let formatter = ISO8601DateFormatter()
private let instant = IDFMPrimParser.date("2026-09-27T14:48:00Z")!

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = instant
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return date }
    func advance(_ value: TimeInterval) { lock.lock(); defer { lock.unlock() }; date.addTimeInterval(value) }
}

private actor Transport {
    var requests: [URLRequest] = []
    var body: Data
    var status = 200
    var headers: [String: String] = [:]
    init(_ body: Data) { self.body = body }
    func configure(status: Int, headers: [String: String] = [:]) { self.status = status; self.headers = headers }
    func load(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        try await Task.sleep(nanoseconds: 10_000_000)
        return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }
}

private actor Counter {
    private(set) var count = 0
    func increment() { count += 1 }
}

private actor Publications {
    private(set) var snapshots: [IDFMPrimSnapshot] = []
    private(set) var beforePrimaryFinished = false
    func record(_ snapshot: IDFMPrimSnapshot, primaryFinished: Bool = true) {
        snapshots.append(snapshot)
        if !primaryFinished { beforePrimaryFinished = true }
    }
}

private actor PreparedPublications {
    private(set) var values: [IDFMRealtimeService.PreparedSnapshot] = []
    func record(_ value: IDFMRealtimeService.PreparedSnapshot) { values.append(value) }
}

/// Model a shared request which completes even after its consumer cancels.
private actor SnapshotGate {
    let snapshot: IDFMPrimSnapshot
    private var waiting: CheckedContinuation<IDFMPrimSnapshot, Never>?
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    init(_ snapshot: IDFMPrimSnapshot) { self.snapshot = snapshot }
    func load() async -> IDFMPrimSnapshot {
        await withCheckedContinuation { continuation in
            waiting = continuation
            startWaiters.forEach { $0.resume() }
            startWaiters = []
        }
    }
    func waitUntilStarted() async {
        if waiting != nil { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }
    func finish() {
        waiting?.resume(returning: snapshot)
        waiting = nil
    }
}

private actor JourneyTransport {
    let body: Data
    var requests = 0
    var active = 0
    var peak = 0
    init(body: Data) { self.body = body }
    func load(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests += 1; active += 1; peak = max(peak, active)
        try await Task.sleep(nanoseconds: 15_000_000)
        defer { active -= 1 }
        let id = Int(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "VehicleJourneyId" }!.value!)!
        var root = try JSONSerialization.jsonObject(with: body) as! [String: Any]
        if id != 126600349 {
            var value = root["Data"] as! [String: Any]
            value["Id"] = id; value["Code"] = "IDFM:fixture:\(id)"; value["OperatorJourneyId"] = value["Code"]
            root["Data"] = value
        }
        return (try JSONSerialization.data(withJSONObject: root), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

private final class FixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "idfm-fixture.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let data: Data
        if url.path.contains("Schedules/Line"), query["date"] == "2026-09-27_00-00", query["direction"] == "2" {
            let fixture = url.path.hasSuffix("/15436")
                ? "cityway-bus35-transit-matching-2026-09-27.json"
                : "cityway-metro2-transit-conflict-2026-09-27.json"
            data = try! Data(contentsOf: fixtures.appendingPathComponent(fixture))
        } else if url.path.contains("Schedules/Line") { data = Data("{\"stopHours\":[],\"totalVehicleJourneys\":0}".utf8) }
        else { data = Data("{\"Data\":[]}".utf8) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Replays recorded public schedule values into the documented proxy contract.
/// Collection time is controlled by the test; provider event times are intact.
private func recordedCalls(line: String) throws -> [[String: Any]] {
    let data = try Data(contentsOf: fixtures.appendingPathComponent("transit-departures-bus35-metro2-2026-09-27.json"))
    let root = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    var result: [[String: Any]] = []
    for route in root["route_departures"] as! [[String: Any]] where route["real_time_route_id"] as? String == line {
        for itinerary in route["merged_itineraries"] as! [[String: Any]] {
            let stop = itinerary["closest_stop"] as! [String: Any]
            let ref = IDFMPrimIdentity.stopRef(citywayStopCode: stop["raw_stop_id"] as? String)!
            for item in itinerary["schedule_items"] as! [[String: Any]] {
                let journey = "transit:" + (item["rt_trip_id"] as! String)
                var call: [String: Any] = ["id": journey + ":" + ref, "journeyRef": journey,
                    "lineRef": "STIF:Line::\(line):", "stopRef": ref,
                    "stopName": stop["stop_name"]!, "destination": "",
                    "monitored": item["is_real_time"]!, "isCancelled": item["is_cancelled"]!]
                for (source, target) in [("scheduled_arrival_time", "aimedArrival"), ("scheduled_departure_time", "aimedDeparture"),
                                         ("arrival_time", "expectedArrival"), ("departure_time", "expectedDeparture")] {
                    if let seconds = item[source] as? Double { call[target] = formatter.string(from: Date(timeIntervalSince1970: seconds)) }
                }
                result.append(call)
            }
        }
    }
    return result
}

private func envelope(_ calls: [[String: Any]], at date: Date = instant, ttl: TimeInterval = 60) -> Data {
    try! JSONSerialization.data(withJSONObject: ["source": "transit", "fetchedAt": formatter.string(from: date),
        "expiresAt": formatter.string(from: date.addingTimeInterval(ttl)), "calls": calls])
}

@main private struct Tests {
    static func main() async throws {
        var checks = 0
        func require(_ condition: Bool, _ message: String) { precondition(condition, message); checks += 1 }
        let raw = try recordedCalls(line: "C01680")
        let refs = Set(raw.compactMap { $0["stopRef"] as? String })
        func parse(_ calls: [[String: Any]], date: Date = instant, ttl: TimeInterval = 60) throws -> IDFMPrimSnapshot {
            try IDFMTransitParser.snapshot(data: envelope(calls, at: date, ttl: ttl), routeId: "IDFM:C01680", stopRefs: refs, now: date)
        }
        let snapshot = try parse(raw)
        require(snapshot.calls.count == 4, "Only four real events survive; scheduled-only neighbouring buses stay theoretical")
        require(snapshot.calls.allSatisfy { $0.source == .transit && $0.sourceRecordedAt == nil }, "Collection never invents an operator observation timestamp")
        require(snapshot.freshCalls(at: instant.addingTimeInterval(59)).count == 4, "Collection cache is usable inside its original lifetime")
        require(snapshot.freshCalls(at: instant.addingTimeInterval(60)).isEmpty, "Transit expires exactly at original TTL")
        do { _ = try parse(raw, ttl: 61); preconditionFailure("Invalid prolonged Transit TTL accepted") } catch { checks += 1 }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        let cityway = CitywayLineScheduleService(session: URLSession(configuration: config), now: { instant })
        let bundle = try await cityway.load(networkId: "IDFM", routeShortName: "35", routeId: "IDFM:C01680", date: instant)
        let schedules = Array(bundle.schedules.values)
        let grid = bundle.schedules[2]!
        let matches = IDFMPrimMatcher.matches(snapshot: snapshot, routeId: "IDFM:C01680", schedules: schedules, at: instant)
        let bus = matches.first { $0.journeyRef.hasSuffix("-48177") }!
        require(grid.trips.count == 97 && bus.tripId == 126646116 && bus.callsByStopOrder.count == 2,
                "Real Transit 48177 uniquely identifies Cityway126646116 among all97 courses at two official stops")
        let chapelle = bus.callsByStopOrder.values.first { $0.stopRef == "STIF:StopPoint:Q:27889:" }!
        require(IDFMPrimDisplay.delayMinutes(scheduled: chapelle.aimedDeparture!, expected: chapelle.expectedDeparture!) == 2,
                "Recorded bus35 PlaceChapelle16:54→16:56:02 shows+2min")
        require(IDFMPrimNextPassages.calls(snapshot: snapshot, routeId: "IDFM:C01680", citywayStopCode: "IDFM:27889", at: instant).count == 2,
                "Stop departures can display Transit using collection freshness without sourceRecordedAt")

        var foreign = raw
        foreign[0]["lineRef"] = "STIF:Line::C99999:"
        foreign[1]["stopRef"] = "STIF:StopPoint:Q:999999:"
        let filtered = try parse(foreign)
        require(filtered.calls.count == 2 && filtered.calls.allSatisfy { refs.contains($0.stopRef) && $0.lineRef == "STIF:Line::C01680:" },
                "Wrong line and wrong official stop never enter the snapshot")
        var missing = raw
        for index in missing.indices { missing[index]["monitored"] = nil }
        require(try parse(missing).calls.isEmpty, "Absent realtime flag is not treated as true")
        var obsolete = raw
        for index in obsolete.indices {
            obsolete[index]["expectedDeparture"] = "2026-09-26T14:55:00Z"
            obsolete[index]["expectedArrival"] = "2026-09-26T14:55:00Z"
        }
        require(try parse(obsolete).calls.isEmpty, "A stale previous-day event is not revived by new collection time")
        var reversed = raw.filter { ($0["journeyRef"] as? String)?.hasSuffix("-48177") == true }
        reversed[1]["expectedArrival"] = "2026-09-27T14:55:00Z"
        reversed[1]["expectedDeparture"] = "2026-09-27T14:55:00Z"
        require(try parse(reversed).calls.count == 2, "Independent authentic predictions are preserved; inconsistent motion is rejected by the position engine")
        var sameMinute = raw.filter { ($0["journeyRef"] as? String)?.hasSuffix("-48177") == true }
        sameMinute[1]["aimedArrival"] = sameMinute[0]["aimedArrival"]
        sameMinute[1]["aimedDeparture"] = sameMinute[0]["aimedDeparture"]
        require(try parse(sameMinute).calls.count == 2, "Identical aimed minutes at adjacent stops do not invent a reversed stop order")
        var conflict = raw
        var copy = raw[0]
        copy["expectedArrival"] = "2026-09-27T14:59:00Z"
        copy["expectedDeparture"] = "2026-09-27T14:59:00Z"
        conflict.append(copy)
        require(try parse(conflict).calls.allSatisfy { !$0.journeyRef.hasSuffix("-48177") }, "Conflicting equal-collection copies reject their course")

        let metroRaw = try recordedCalls(line: "C01372")
        let metro = try IDFMTransitParser.snapshot(data: envelope(metroRaw), routeId: "IDFM:C01372",
            stopRefs: Set(metroRaw.compactMap { $0["stopRef"] as? String }), now: instant)
        let stalingrad = metro.calls.first { $0.journeyRef.hasSuffix("Daup02Nat201-20") && $0.stopRef == "STIF:StopPoint:Q:22107:" }!
        require(IDFMPrimDisplay.delayMinutes(scheduled: stalingrad.aimedDeparture!, expected: stalingrad.expectedDeparture!) == -2,
                "Recorded metro2 Stalingrad16:50→16:48:23 retains its actual advance")
        require(Set(metro.calls.filter { $0.journeyRef == stalingrad.journeyRef }.map(\.stopRef)).count >= 2,
                "Metro forecast identity remains the same across multiple official stops")

        // A later live métro response is not usable just because HTTP succeeds.
        // Preserve the captured contradictions instead of relaxing the matcher
        // until those data happen to look like the selected course.
        let conflictData = try Data(contentsOf: fixtures.appendingPathComponent("transit-metro2-conflict-2026-09-27.json"))
        let conflictEnvelope = try JSONSerialization.jsonObject(with: conflictData) as! [String: Any]
        let conflictDate = IDFMPrimParser.date(conflictEnvelope["fetchedAt"])!
        let conflictRaw = conflictEnvelope["calls"] as! [[String: Any]]
        let conflictSnapshot = try IDFMTransitParser.snapshot(data: conflictData, routeId: "IDFM:C01372",
            stopRefs: Set(conflictRaw.compactMap { $0["stopRef"] as? String }), now: conflictDate)
        require(conflictRaw.count == 15 && conflictSnapshot.calls.count == 15,
                "Captured17:07 observations retain exact timestamps without silently repairing the conflicting chronology")
        let metroBundle = try await cityway.load(networkId: "IDFM", routeShortName: "2", routeId: "IDFM:C01372", date: conflictDate)
        let metroGrid = metroBundle.schedules[2]!
        require(metroGrid.trips.count == 3, "The actual Cityway parser retains all three reduced comparison courses")
        let nation = metroGrid.stops.first { $0.code == "IDFM:22072" }!
        let transitNation = conflictSnapshot.calls.first {
            $0.stopRef == "STIF:StopPoint:Q:22072:" && $0.journeyRef.hasSuffix("Daup03Daup08-20")
        }!
        require(metroGrid.cell(stop: nation, tripId: 126600355)?.date == IDFMPrimParser.date("2026-09-27T15:16:00Z")
                && transitNation.aimedDeparture == IDFMPrimParser.date("2026-09-27T15:17:00Z"),
                "The second captured métro course differs by a full published minute at Nation")
        require(IDFMPrimMatcher.matches(snapshot: conflictSnapshot, routeId: "IDFM:C01372",
            schedules: Array(metroBundle.schedules.values), at: conflictDate).isEmpty,
                "One matching stop plus one conflicting aimed time never claims to identify a métro course")
        let identityData = try Data(contentsOf: fixtures.appendingPathComponent("cityway-metro2-official-course-2026-09-27.json"))
        let identityTarget = IDFMPrimSnapshot.OfficialJourneyIdentity(routeId: "IDFM:C01372", tripId: 126600349,
            direction: 2, serviceDay: "2026-09-27", journeyRef: "")
        let official = IDFMTransitJourneyResolver.identity(data: identityData, target: identityTarget)!
        require(official.journeyRef == "transit:IDFM:RATP:COU_RATP_02DIMARGUERITE1_2026_Daup02Nat201-21",
                "GetVehicleJourney proves the original IDFM course code directly")
        var identified = conflictSnapshot
        identified.officialJourneyIdentities = [official]
        let officialMatches = IDFMPrimMatcher.matches(snapshot: identified, routeId: "IDFM:C01372",
            schedules: Array(metroBundle.schedules.values), at: conflictDate)
        require(officialMatches.count == 1 && officialMatches[0].tripId == 126600349 && officialMatches[0].callsByStopOrder.count == 10,
                "The exact official code associates all ten live métro events despite differing planned minute values")
        let withoutAimed = conflictRaw.map { value -> [String: Any] in
            var call = value; call["aimedArrival"] = nil; call["aimedDeparture"] = nil; return call
        }
        var noAimedEnvelope = conflictEnvelope
        noAimedEnvelope["calls"] = withoutAimed
        var noAimed = try IDFMTransitParser.snapshot(data: JSONSerialization.data(withJSONObject: noAimedEnvelope),
            routeId: "IDFM:C01372", stopRefs: Set(conflictRaw.compactMap { $0["stopRef"] as? String }), now: conflictDate)
        require(noAimed.calls.count == 15 && IDFMPrimMatcher.matches(snapshot: noAimed, routeId: "IDFM:C01372", schedules: [metroGrid], at: conflictDate).isEmpty,
                "Genuine expected-only events remain unassociated without an official code or a multi-stop aimed signature")
        noAimed.officialJourneyIdentities = [official]
        require(IDFMPrimMatcher.matches(snapshot: noAimed, routeId: "IDFM:C01372", schedules: [metroGrid], at: conflictDate).first?.callsByStopOrder.count == 10,
                "An official course code can associate expected-only events at unique served quays without fabricating aimed times")
        let arrivalOnly = officialMatches[0].callsByStopOrder.values.first { $0.stopRef == "STIF:StopPoint:Q:22124:" }!
        require(arrivalOnly.expectedDeparture == IDFMPrimParser.date("2026-09-27T15:12:51Z"),
                "Identity resolution preserves the exact provider forecast")
        for (key, replacement) in [("Id", 126600350 as Any), ("JourneyDirection", 1 as Any),
                                   ("Code", "IDFM:other" as Any), ("OperatorJourneyId", "OTHER:course" as Any)] {
            var root = try JSONSerialization.jsonObject(with: identityData) as! [String: Any]
            var body = root["Data"] as! [String: Any]; body[key] = replacement; root["Data"] = body
            require(IDFMTransitJourneyResolver.identity(data: try JSONSerialization.data(withJSONObject: root), target: identityTarget) == nil,
                    "Official resolution rejects inconsistent returned \(key)")
        }
        var wrongDay = identified
        wrongDay.officialJourneyIdentities = [.init(routeId: official.routeId, tripId: official.tripId, direction: official.direction,
            serviceDay: "2026-09-28", journeyRef: official.journeyRef)]
        require(IDFMPrimMatcher.matches(snapshot: wrongDay, routeId: "IDFM:C01372", schedules: [metroGrid], at: conflictDate).isEmpty,
                "A repeated operator code from another service day cannot identify this daily course")
        let previousGrid = CitywayLineSchedule(direction: metroGrid.direction, directionName: metroGrid.directionName,
            stops: metroGrid.stops, trips: metroGrid.trips.map {
                CitywayScheduleTrip(id: $0.id, destination: $0.destination, firstDate: $0.firstDate.addingTimeInterval(-86400))
            }, cells: metroGrid.cells.mapValues { row in row.mapValues {
                CitywayScheduleCell(date: $0.date.addingTimeInterval(-86400), displayTime: $0.displayTime,
                    isCanceled: false, isDisrupted: false, arrivalDate: $0.arrivalDate?.addingTimeInterval(-86400))
            } })
        var previousIdentity = identified
        previousIdentity.officialJourneyIdentities = [.init(routeId: official.routeId, tripId: official.tripId,
            direction: official.direction, serviceDay: "2026-09-26", journeyRef: official.journeyRef)]
        require(IDFMPrimMatcher.matches(snapshot: previousIdentity, routeId: "IDFM:C01372", schedules: [previousGrid], at: conflictDate).isEmpty,
                "Today's live course cannot refresh yesterday's saved trip even when the operator repeats the exact same code")
        noAimed.officialJourneyIdentities = previousIdentity.officialJourneyIdentities
        require(IDFMPrimMatcher.matches(snapshot: noAimed, routeId: "IDFM:C01372", schedules: [previousGrid], at: conflictDate).isEmpty,
                "Expected-only events also reject reuse of the official code for yesterday's course")
        let repeated = CitywayScheduleStop(id: nation.id, logicalId: nation.logicalId, code: nation.code, name: nation.name,
            locality: nation.locality, latitude: nation.latitude, longitude: nation.longitude, order: 999, isFirst: false, isLast: true)
        var loopCells = metroGrid.cells
        loopCells[999] = metroGrid.cells[nation.order]
        let loop = CitywayLineSchedule(direction: 2, directionName: "", stops: metroGrid.stops + [repeated], trips: metroGrid.trips, cells: loopCells)
        let loopMatch = IDFMPrimMatcher.matches(snapshot: identified, routeId: "IDFM:C01372", schedules: [loop], at: conflictDate).first!
        require(loopMatch.callsByStopOrder[nation.order] == nil && loopMatch.callsByStopOrder[999] == nil,
                "An official course code does not choose between repeated visits with an ambiguous aimed clock")
        var arrivalCall = identified.calls.first {
            $0.stopRef == "STIF:StopPoint:Q:22072:" && $0.journeyRef == official.journeyRef
        }!
        arrivalCall.aimedDeparture = nil
        let arrivalTime = arrivalCall.aimedArrival!
        loopCells[nation.order]?[official.tripId] = CitywayScheduleCell(date: arrivalTime.addingTimeInterval(60),
            displayTime: "", isCanceled: false, isDisrupted: false, arrivalDate: arrivalTime)
        loopCells[999]?[official.tripId] = CitywayScheduleCell(date: arrivalTime.addingTimeInterval(240),
            displayTime: "", isCanceled: false, isDisrupted: false, arrivalDate: arrivalTime.addingTimeInterval(180))
        let arrivalLoop = CitywayLineSchedule(direction: 2, directionName: "", stops: loop.stops, trips: loop.trips, cells: loopCells)
        let arrivalSnapshot = IDFMPrimSnapshot(calls: [arrivalCall], fetchedAt: identified.fetchedAt, expiresAt: identified.expiresAt,
            officialJourneyIdentities: [official])
        let arrivalMatch = IDFMPrimMatcher.matches(snapshot: arrivalSnapshot, routeId: "IDFM:C01372",
            schedules: [arrivalLoop], at: conflictDate).first
        require(arrivalMatch?.callsByStopOrder.count == 1 && arrivalMatch?.callsByStopOrder[nation.order] != nil,
                "An arrival-only loop forecast matches the published arrival rather than another visit's departure")
        let journeyTransport = JourneyTransport(body: identityData)
        let resolver = IDFMTransitJourneyResolver(now: { conflictDate }, loader: { try await journeyTransport.load($0) })
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 { group.addTask {
                _ = await resolver.identities(routeId: "IDFM:C01372", schedules: [metroGrid], tripIDs: [126600349])
            } }
        }
        require(await journeyTransport.requests == 1, "Concurrent official lookups of the same service/course coalesce")
        let identitySet = await resolver.identities(routeId: "IDFM:C01372", schedules: [metroGrid], tripIDs: [126600349, -999])
        require(identitySet == [official], "Only requested courses actually present in the schedule are resolved")
        require(await journeyTransport.requests == 1, "Successful course identities are cached")
        let manyTrips = (1...12).map { CitywayScheduleTrip(id: 9000 + $0, destination: "", firstDate: conflictDate) }
        let manyGrid = CitywayLineSchedule(direction: 2, directionName: "", stops: [], trips: manyTrips, cells: [:])
        let manyIdentities = await resolver.identities(routeId: "IDFM:C01372", schedules: [manyGrid], tripIDs: Set(manyTrips.map(\.id)))
        require(manyIdentities.count == 4, "A large favourites refresh performs at most four uncached lookups")
        let nextIdentities = await resolver.identities(routeId: "IDFM:C01372", schedules: [manyGrid], tripIDs: Set(manyTrips.map(\.id)))
        require(nextIdentities.count == 8, "A later refresh retains cached identities and progresses to the next four favourites")
        require(await journeyTransport.peak == 4, "Official lookup concurrency is bounded globally to four HTTP requests")

        let midnight = IDFMPrimParser.date("2026-09-27T21:58:00Z")!
        var overnight = raw[0]
        overnight["aimedArrival"] = "2026-09-27T23:59:00+02:00"
        overnight["aimedDeparture"] = "2026-09-27T23:59:00+02:00"
        overnight["expectedArrival"] = "2026-09-28T00:02:00+02:00"
        overnight["expectedDeparture"] = "2026-09-28T00:02:00+02:00"
        let overnightCall = try parse([overnight], date: midnight).calls.first!
        require(IDFMPrimDisplay.delayMinutes(scheduled: overnightCall.aimedDeparture!, expected: overnightCall.expectedDeparture!) == 3,
                "Midnight uses complete dates and remains+3min in either device timezone")
        var midnightMetro = identified.calls.first { $0.journeyRef == official.journeyRef && $0.stopRef == "STIF:StopPoint:Q:22072:" }!
        midnightMetro.aimedArrival = midnight.addingTimeInterval(120)
        midnightMetro.aimedDeparture = midnight.addingTimeInterval(120)
        midnightMetro.expectedArrival = midnight.addingTimeInterval(180)
        midnightMetro.expectedDeparture = midnight.addingTimeInterval(180)
        midnightMetro.collectionFetchedAt = midnight
        midnightMetro.collectionExpiresAt = midnight.addingTimeInterval(60)
        let midnightGrid = CitywayLineSchedule(direction: 2, directionName: "", stops: [nation],
            trips: [CitywayScheduleTrip(id: official.tripId, destination: "", firstDate: midnight)],
            cells: [nation.order: [official.tripId: CitywayScheduleCell(date: midnight.addingTimeInterval(60),
                displayTime: "23:59", isCanceled: false, isDisrupted: false)]])
        let midnightSnapshot = IDFMPrimSnapshot(calls: [midnightMetro], fetchedAt: midnight, expiresAt: midnight.addingTimeInterval(60),
            officialJourneyIdentities: [official])
        require(IDFMPrimMatcher.matches(snapshot: midnightSnapshot, routeId: "IDFM:C01372", schedules: [midnightGrid], at: midnight).count == 1,
                "The day-reuse guard permits a proven course with Cityway23:59 and Transit00:00 across midnight")

        let primaryCalls = bus.callsByStopOrder.values.map { value -> IDFMPrimCall in
            var call = value; call.source = .prim; call.collectionFetchedAt = nil; call.collectionExpiresAt = nil
            call.sourceRecordedAt = instant; return call
        }
        let primary = IDFMPrimSnapshot(calls: primaryCalls, fetchedAt: instant, expiresAt: instant.addingTimeInterval(30))
        let merged = IDFMRealtimeService.merged(prim: primary, transit: snapshot, routeId: "IDFM:C01680", schedules: schedules, at: instant)
        let mergedMatches = IDFMPrimMatcher.matches(snapshot: merged, routeId: "IDFM:C01680", schedules: schedules, at: instant)
        require(mergedMatches.first { $0.tripId == bus.tripId }?.callsByStopOrder.values.allSatisfy { $0.source == .prim } == true,
                "A PRIM-associated course stays wholly PRIM; Transit cannot invalidate it through duplicate ownership")
        require(merged.expiresAt == snapshot.expiresAt
                && merged.calls.filter { $0.source == .prim }.allSatisfy { $0.collectionExpiresAt == primary.expiresAt },
                "A merged envelope retains the newer provider while keeping each PRIM response's original ceiling")
        let briefCalls = primaryCalls.map { value -> IDFMPrimCall in
            var call = value; call.sourceRecordedAt = instant.addingTimeInterval(-10); return call
        }
        let briefPrimary = IDFMPrimSnapshot(calls: briefCalls, fetchedAt: instant.addingTimeInterval(-10),
                                           expiresAt: instant.addingTimeInterval(5))
        let staggered = IDFMRealtimeService.merged(prim: briefPrimary, transit: snapshot,
            routeId: "IDFM:C01680", schedules: schedules, at: instant)
        let remaining = staggered.freshCalls(at: instant.addingTimeInterval(10))
        require(!remaining.isEmpty && remaining.allSatisfy { $0.source == .transit },
                "When PRIM expires at t+5, independent Transit forecasts still remain at t+10")
        require(staggered.calls.filter { $0.source == .prim }.allSatisfy {
            $0.collectionFetchedAt == briefPrimary.fetchedAt && $0.collectionExpiresAt == briefPrimary.expiresAt
                && $0.sourceRecordedAt == briefPrimary.fetchedAt
        }, "Merging preserves original PRIM collection and source timestamps")
        require(staggered.freshCalls(at: snapshot.expiresAt).isEmpty,
                "The remaining Transit course still expires at its original TTL")
        require(Set(staggered.calls.map(\.journeyRef)).count == 2
                && staggered.calls.contains { $0.source == .prim }
                && staggered.calls.contains { $0.source == .transit },
                "The independent-expiry fixture covers two distinct courses across both providers")
        let sameCourseOnly = IDFMPrimSnapshot(calls: snapshot.calls.filter { $0.journeyRef == bus.journeyRef },
            fetchedAt: snapshot.fetchedAt, expiresAt: snapshot.expiresAt)
        let noAdditional = IDFMRealtimeService.merged(prim: briefPrimary, transit: sameCourseOnly,
            routeId: "IDFM:C01680", schedules: schedules, at: instant)
        require(noAdditional.calls == briefPrimary.calls && noAdditional.expiresAt == briefPrimary.expiresAt
                && noAdditional.freshCalls(at: instant.addingTimeInterval(5)).isEmpty,
                "When every Transit course overlaps PRIM, the early return keeps PRIM's original envelope instead of extending it")
        var historicalCall = primaryCalls[0]
        historicalCall.source = .idfmGTFS; historicalCall.monitored = false
        historicalCall.expectedArrival = instant.addingTimeInterval(-1800)
        historicalCall.expectedDeparture = historicalCall.expectedArrival
        var primaryWithHistory = briefPrimary; primaryWithHistory.gtfsHistory = [historicalCall]
        let mergedHistory = IDFMRealtimeService.merged(prim: primaryWithHistory, transit: snapshot,
            routeId: "IDFM:C01680", schedules: schedules, at: instant)
        require(mergedHistory.gtfsHistory == [historicalCall] && mergedHistory.calls == staggered.calls,
                "Provider merging retains separate historical layout without adding it to realtime calls")
        let earlyHistory = IDFMRealtimeService.merged(prim: primaryWithHistory, transit: sameCourseOnly,
            routeId: "IDFM:C01680", schedules: schedules, at: instant)
        require(earlyHistory.gtfsHistory == [historicalCall] && earlyHistory.expiresAt == briefPrimary.expiresAt,
                "The overlapping-course early return retains history without extending the envelope")
        let expiredPrimaryHistory = IDFMRealtimeService.merged(prim: primaryWithHistory, transit: snapshot,
            routeId: "IDFM:C01680", schedules: schedules, at: instant.addingTimeInterval(10))
        require(expiredPrimaryHistory.gtfsHistory == [historicalCall]
                && expiredPrimaryHistory.calls == snapshot.calls && expiredPrimaryHistory.expiresAt == snapshot.expiresAt,
                "An expired provider can retain display-only history while only the fresh provider owns realtime validity")
        let duplicateRaw = raw.filter { ($0["journeyRef"] as? String)?.hasSuffix("-48177") == true }.map { value -> [String: Any] in
            var copy = value; copy["id"] = "copy:" + (copy["id"] as! String)
            copy["journeyRef"] = (copy["journeyRef"] as! String) + ":alternate"; return copy
        }
        let ambiguousSecondary = try parse(raw + duplicateRaw)
        let protected = IDFMRealtimeService.merged(prim: primary, transit: ambiguousSecondary,
            routeId: "IDFM:C01680", schedules: schedules, at: instant)
        require(IDFMPrimMatcher.matches(snapshot: protected, routeId: "IDFM:C01680", schedules: schedules, at: instant).contains { $0.tripId == bus.tripId },
                "Two colliding Transit IDs cannot remove a previously valid PRIM course")

        let requested = IDFMRealtimeService.requestStops(schedules: schedules, preferredTripID: bus.tripId, preferredDirection: 2, at: instant)
        require(Set(requested.map(\.ref)) == refs && requested.count == 2, "Discovery sends official references once with public coordinates")
        let large = (1...2).map { direction -> CitywayLineSchedule in
            let tripID = direction + 1000
            let stops = (1...150).map { index in
                CitywayScheduleStop(id: direction * 1000 + index, logicalId: nil, code: "IDFM:\(direction * 1000 + index)",
                    name: "", locality: nil, latitude: 48.8, longitude: 2.3, order: index, isFirst: index == 1, isLast: index == 150)
            }
            return CitywayLineSchedule(direction: direction, directionName: "", stops: stops,
                trips: [CitywayScheduleTrip(id: tripID, destination: "", firstDate: instant)],
                cells: Dictionary(uniqueKeysWithValues: stops.map { ($0.order,
                    [tripID: CitywayScheduleCell(date: instant.addingTimeInterval(Double($0.order * 60)), displayTime: "", isCanceled: false, isDisrupted: false)]) }))
        }
        let bounded = IDFMRealtimeService.requestStops(schedules: large, preferredTripID: nil, preferredDirection: nil,
            at: instant, preferredTripIDs: [1001, 1002])
        require(bounded.count == 100 && bounded.filter { $0.ref.hasPrefix("STIF:StopPoint:Q:1") }.count == 50,
                "Two long branches share the bounded query budget instead of starving the second favourite")
        let clock = Clock(), transport = Transport(envelope(raw))
        let client = IDFMTransitService(now: { clock.now() }, loader: { try await transport.load($0) })
        let concurrent = try await withThrowingTaskGroup(of: IDFMPrimSnapshot.self) { group in
            for _ in 0..<8 { group.addTask { try await client.lineSnapshot(routeId: "IDFM:C01680", stops: requested) } }
            var result: [IDFMPrimSnapshot] = []
            for try await value in group { result.append(value) }
            return result
        }
        let concurrentRequests = await transport.requests.count
        require(concurrent.count == 8 && concurrentRequests == 1, "Concurrent callers share one HTTP request")
        _ = try await client.lineSnapshot(routeId: "IDFM:C01680", stops: requested.reversed())
        require(await transport.requests.count == 1, "Reordering the same requested stops reuses the bounded cache")
        let request = await transport.requests.first!
        require(request.httpMethod == "POST" && request.value(forHTTPHeaderField: "apikey") == nil && request.value(forHTTPHeaderField: "Authorization") == nil,
                "The iOS request contains no provider credentials")
        let payload = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        require(payload["routeId"] as? String == "IDFM:C01680" && (payload["stops"] as? [Any])?.count == 2, "Proxy receives the documented body")
        do { _ = try await client.lineSnapshot(routeId: "OISE:C01680", stops: requested); preconditionFailure("Foreign network queried Transit") } catch { checks += 1 }
        require(await transport.requests.count == 1, "Non-IDFM requests fail before any HTTP request")
        clock.advance(61)
        await transport.configure(status: 429, headers: ["Retry-After": "120"])
        do { _ = try await client.lineSnapshot(routeId: "IDFM:C01680", stops: requested); preconditionFailure("429 accepted") } catch { checks += 1 }
        do { _ = try await client.lineSnapshot(routeId: "IDFM:C01372", stops: requested); preconditionFailure("Quota cooldown ignored") } catch { checks += 1 }
        require(await transport.requests.count == 2, "Quota backoff also prevents another line from immediately retrying")
        clock.advance(121)
        do { _ = try await client.lineSnapshot(routeId: "IDFM:C01680", stops: requested) } catch { }
        require(await transport.requests.count == 3, "Retry-After expiry permits a subsequent request")

        let refreshingClock = Clock(), refreshingTransport = Transport(envelope(raw))
        let refreshingClient = IDFMTransitService(now: { refreshingClock.now() }, loader: { try await refreshingTransport.load($0) })
        let originalTransit = try await refreshingClient.lineSnapshot(routeId: "IDFM:C01680", stops: requested)
        refreshingClock.advance(45)
        await refreshingTransport.configure(status: 503, headers: ["Retry-After": "120"])
        let retainedTransit = try await withThrowingTaskGroup(of: IDFMPrimSnapshot.self) { group in
            for _ in 0..<4 { group.addTask { try await refreshingClient.lineSnapshot(routeId: "IDFM:C01680", stops: requested) } }
            var snapshots: [IDFMPrimSnapshot] = []
            for try await snapshot in group { snapshots.append(snapshot) }
            return snapshots
        }
        require(retainedTransit.count == 4 && retainedTransit.allSatisfy {
            $0.calls == originalTransit.calls && $0.fetchedAt == originalTransit.fetchedAt && $0.expiresAt == originalTransit.expiresAt
        }, "An early failed refresh retains all coalesced callers' original Transit predictions for their remaining 15 seconds")
        require(await refreshingTransport.requests.count == 2,
                "Transit refreshes at 45 seconds and coalesces the failed request")
        _ = try await refreshingClient.lineSnapshot(routeId: "IDFM:C01680", stops: requested)
        require(await refreshingTransport.requests.count == 2,
                "Per-request backoff retains valid forecasts without repeatedly hitting a failing route")
        await refreshingTransport.configure(status: 200)
        _ = try await refreshingClient.lineSnapshot(routeId: "IDFM:C01372", stops: requested)
        require(await refreshingTransport.requests.count == 3,
                "A 503 for one route does not block an unrelated IDFM route")
        refreshingClock.advance(15)
        do { _ = try await refreshingClient.lineSnapshot(routeId: "IDFM:C01680", stops: requested); preconditionFailure("Expired cooldown fallback accepted") }
        catch IDFMTransitError.unavailable(503, _) { checks += 1 }
        require(await refreshingTransport.requests.count == 3,
                "At the exact original TTL, stale Transit data disappear even during cooldown")
        refreshingClock.advance(106)
        do { _ = try await refreshingClient.lineSnapshot(routeId: "IDFM:C01680", stops: requested) } catch { }
        require(await refreshingTransport.requests.count == 4, "Only the affected request resumes when its 503 backoff expires")

        let count = Counter()
        let fastUpdates = Publications()
        let pipeline = IDFMRealtimeService(now: { instant }, prim: { _ in primary }, transit: { _, _ in await count.increment(); return snapshot }, identities: { _, _, _ in [] })
        let result = try await pipeline.lineSnapshot(routeId: "IDFM:C01680", schedules: schedules, preferredTripID: bus.tripId, preferredDirection: 2,
            onUpdate: { await fastUpdates.record($0) })
        let fallbackCalls = await count.count
        require(result.calls == primary.calls && fallbackCalls == 0, "A preferred PRIM course uses no Transit quota")
        require(await fastUpdates.snapshots.count == 1, "A fast covered PRIM course publishes once before cancelling the hedge timer")
        _ = try await pipeline.lineSnapshot(routeId: "IDFM:C01680", schedules: schedules,
                                           preferredTripIDs: Set(matches.map(\.tripId)))
        require(await count.count == 1, "Batch favourites fetch missing courses even when another favourite has PRIM coverage")
        let fallback = IDFMRealtimeService(now: { instant }, prim: { _ in throw IDFMPrimError.unavailable(503) }, transit: { _, _ in snapshot }, identities: { _, _, _ in [] })
        let recovered = try await fallback.lineSnapshot(routeId: "IDFM:C01680", schedules: schedules, preferredTripID: bus.tripId, preferredDirection: 2)
        require(recovered.calls == snapshot.calls, "Transit can recover a PRIM outage without changing timetable or favourites IDs")
        let unavailable = IDFMRealtimeService(now: { instant }, prim: { _ in primary }, transit: { _, _ in throw IDFMTransitError.unavailable(429, retryAfter: 60) }, identities: { _, _, _ in [] })
        let retained = try await unavailable.lineSnapshot(routeId: "IDFM:C01680", schedules: schedules, preferredTripID: -1)
        require(retained.calls == primary.calls && retained.expiresAt == primary.expiresAt, "Transit unavailability retains PRIM without prolonging its original freshness")

        let primaryCompleted = Counter(), progressiveUpdates = Publications(), hedgedCalls = Counter()
        let progressive = IDFMRealtimeService(now: { instant }, prim: { _ in
            // A detached delay models a shared underlying request that is not
            // cancelled merely because this screen's hedge found its answer.
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                Task.detached {
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    continuation.resume()
                }
            }
            await primaryCompleted.increment()
            return primary
        }, transit: { _, _ in await hedgedCalls.increment(); return snapshot }, identities: { _, _, _ in [] })
        let progressiveResult = try await progressive.lineSnapshot(routeId: "IDFM:C01680", schedules: schedules,
            preferredTripID: bus.tripId, preferredDirection: 2, onUpdate: { value in
                await progressiveUpdates.record(value, primaryFinished: await primaryCompleted.count > 0)
            })
        require(await progressiveUpdates.beforePrimaryFinished,
                "The 750ms hedge publishes genuine Transit forecasts before a 1.2-second PRIM request completes")
        require(await hedgedCalls.count == 1, "A slow PRIM request starts only one shared fallback")
        let progressivePublications = await progressiveUpdates.snapshots
        require(progressiveResult.calls == snapshot.calls && progressivePublications.allSatisfy {
            $0.calls.allSatisfy { $0.source == .transit }
        }, "The primary request completing after cancellation cannot publish late over the accepted Transit result")

        let delayedSecondary = SnapshotGate(snapshot), cancellationUpdates = Publications()
        let cancellable = IDFMRealtimeService(now: { instant }, prim: { _ in primary },
            transit: { _, _ in await delayedSecondary.load() }, identities: { _, _, _ in [] })
        let pending = Task {
            try await cancellable.lineSnapshot(routeId: "IDFM:C01680", schedules: schedules,
                preferredTripID: -1, onUpdate: { await cancellationUpdates.record($0) })
        }
        await delayedSecondary.waitUntilStarted()
        let countBeforeCancellation = await cancellationUpdates.snapshots.count
        pending.cancel()
        await delayedSecondary.finish()
        do { _ = try await pending.value; preconditionFailure("Cancelled realtime request returned success") }
        catch is CancellationError { checks += 1 }
        let countAfterCancellation = await cancellationUpdates.snapshots.count
        require(countBeforeCancellation == 1 && countAfterCancellation == countBeforeCancellation,
                "A shared Transit response arriving after cancellation never publishes a late update")
        // The aggregate used by Bus Tracker is now the primary source. Its
        // official code, not a nearest forecast, binds it to the selected trip.
        let gtfsDay = IDFMPrimSnapshot.OfficialJourneyIdentity.serviceDay(for:
            schedules.first { $0.direction == 2 }!.trips.first { $0.id == bus.tripId }!.firstDate)
        let gtfsCode = "IDFM:TEST:\(bus.tripId)"
        let gtfsIdentity = IDFMPrimSnapshot.OfficialJourneyIdentity(routeId: "IDFM:C01680", tripId: bus.tripId,
            direction: 2, serviceDay: gtfsDay, journeyRef: "transit:" + gtfsCode)
        let gtfsCalls = bus.callsByStopOrder.values.map { original -> IDFMPrimCall in
            var call = IDFMPrimCall(id: "gtfs:" + original.id, journeyRef: "gtfs:" + gtfsCode,
                lineRef: original.lineRef, stopRef: original.stopRef, stopName: "", destination: "",
                expectedArrival: original.expectedArrival, expectedDeparture: original.expectedDeparture,
                monitored: true, isCancelled: false)
            call.source = .idfmGTFS
            call.feedTimestamp = instant.addingTimeInterval(-1)
            call.serviceDay = gtfsDay
            call.collectionFetchedAt = instant
            call.collectionExpiresAt = instant.addingTimeInterval(60)
            return call
        }
        let gtfsSnapshot = IDFMPrimSnapshot(calls: gtfsCalls, fetchedAt: instant, expiresAt: instant.addingTimeInterval(60))
        let backupPrimCount = Counter(), backupTransitCount = Counter(), aggregateCount = Counter()
        let aggregatePipeline = IDFMRealtimeService(now: { instant }, gtfs: { _ in
            await aggregateCount.increment(); return gtfsSnapshot
        }, prim: { _ in await backupPrimCount.increment(); return primary }, transit: { _, _ in
            await backupTransitCount.increment(); return snapshot
        }, identities: { _, _, _ in [gtfsIdentity] })
        let aggregateResult = try await aggregatePipeline.lineSnapshot(routeId: "IDFM:C01680", schedules: schedules,
            preferredTripID: bus.tripId, preferredDirection: 2)
        require(aggregateResult.calls.allSatisfy { $0.source == .idfmGTFS },
                "The Bus Tracker IDFM feed is returned as primary when its official course is identified")
        require(IDFMPrimMatcher.matches(snapshot: aggregateResult, routeId: "IDFM:C01680", schedules: schedules, at: instant)
            .contains { $0.tripId == bus.tripId }, "Expected-only GTFS forecasts use the official course identity")
        let unusedPrimCount = await backupPrimCount.count, unusedTransitCount = await backupTransitCount.count
        require(unusedPrimCount == 0 && unusedTransitCount == 0,
                "A usable aggregate does not consume PRIM or Transit quota")
        await aggregatePipeline.preload(routeId: "IDFM:C01680")
        let warmedAggregateCount = await aggregateCount.count, warmedPrimCount = await backupPrimCount.count
        require(warmedAggregateCount == 2 && warmedPrimCount == 0,
                "Line preloading requests the aggregate rather than a legacy provider")
        let aggregateOutage = IDFMRealtimeService(now: { instant }, gtfs: { _ in throw IDFMGTFSError.unavailable(503, retryAfter: 30) },
            prim: { _ in primary }, transit: { _, _ in await backupTransitCount.increment(); return snapshot }, identities: { _, _, _ in [] })
        let outageResult = try await aggregateOutage.lineSnapshot(routeId: "IDFM:C01680", schedules: schedules,
            preferredTripID: bus.tripId, preferredDirection: 2)
        require(outageResult.calls == primary.calls, "An aggregate outage falls back to actual PRIM without changing the UI")
        require(await backupTransitCount.count == 0, "A sufficient PRIM backup does not trigger Transit")
        let nativeCalls = gtfsCalls.compactMap { original -> IDFMPrimCall? in
            guard let stop = schedules.first(where: { $0.direction == 2 })?.stops.first(where: {
                IDFMPrimIdentity.stopRef(citywayStopCode: $0.code) == original.stopRef
            }) else { return nil }
            var call = original
            call.order = stop.order
            return call
        }
        let nativeSnapshot = IDFMPrimSnapshot(calls: nativeCalls, fetchedAt: instant, expiresAt: instant.addingTimeInterval(60))
        let nativeIdentityRequests = Counter(), nativeBackups = Counter(), preparedNative = PreparedPublications()
        let nativePipeline = IDFMRealtimeService(now: { instant }, gtfs: { _ in
            try await Task.sleep(nanoseconds: 1_400_000_000)
            return nativeSnapshot
        }, prim: { _ in await nativeBackups.increment(); return primary }, transit: { _, _ in
            await nativeBackups.increment(); return snapshot
        }, identities: { _, _, _ in await nativeIdentityRequests.increment(); return [] })
        let nativeResult = try await nativePipeline.lineSnapshot(routeId: "IDFM:C01680", schedules: schedules,
            preferredTripID: bus.tripId, preferredDirection: 2, allowNativeCourses: true,
            onPreparedUpdate: { await preparedNative.record($0) })
        let nativeCourses = IDFMGTFSNativeSchedule.nativeCourses(snapshot: nativeResult, routeId: "IDFM:C01680", metadata: schedules, at: instant)
        require(!nativeCourses.isEmpty && nativeCourses.allSatisfy { $0.tripID < 0 && $0.tripID != bus.tripId },
                "A native producer course keeps an independent identity when Cityway cannot identify it")
        require(nativeResult.officialJourneyIdentities.isEmpty,
                "Native forecasts do not invent a Cityway course identity")
        let identityRequests = await nativeIdentityRequests.count, quotaRequests = await nativeBackups.count
        require(identityRequests == 0 && quotaRequests == 0,
                "A healthy native feed neither waits for Cityway identities nor starts PRIM/Transit hedges")
        let preparedValues = await preparedNative.values
        require(preparedValues.count == 1 && preparedValues[0].snapshot.calls == nativeResult.calls
                && preparedValues[0].nativeCourses.map(\.tripID) == nativeCourses.map(\.tripID),
                "A healthy feed publishes its prepared courses once, ready for direct UI application")
        require(preparedValues[0].matches.isEmpty,
                "Prepared Cityway matches stay separate from native courses to avoid duplicate timeline bindings")
        let identityGate = SnapshotGate(nativeSnapshot), rawBeforeIdentity = PreparedPublications()
        let wrongDirectionIdentityRequests = Counter(), wrongDirectionBackups = Counter()
        let wrongDirectionPipeline = IDFMRealtimeService(now: { instant }, gtfs: { _ in nativeSnapshot },
            prim: { _ in await wrongDirectionBackups.increment(); return primary },
            transit: { _, _ in await wrongDirectionBackups.increment(); return snapshot },
            identities: { _, _, _ in
                await wrongDirectionIdentityRequests.increment()
                _ = await identityGate.load()
                return [gtfsIdentity]
            })
        let partialPending = Task {
            try await wrongDirectionPipeline.lineSnapshot(routeId: "IDFM:C01680", schedules: schedules,
                preferredTripID: bus.tripId, preferredDirection: 1, allowNativeCourses: true,
                onPreparedUpdate: { await rawBeforeIdentity.record($0) })
        }
        await identityGate.waitUntilStarted()
        let immediateRaw = await rawBeforeIdentity.values
        require(immediateRaw.count == 1 && immediateRaw[0].snapshot.calls == nativeSnapshot.calls,
                "Unmatched raw aggregate forecasts publish before a slow exact-identity resolver finishes")
        require(await wrongDirectionIdentityRequests.count == 1,
                "Native courses in another direction do not suppress the selected direction's identity lookup")
        require(await wrongDirectionBackups.count == 0,
                "Raw publication gives a cached exact identity a short head start before consuming backup quota")
        partialPending.cancel()
        await identityGate.finish()
        do { _ = try await partialPending.value; preconditionFailure("Cancelled prepared pipeline succeeded") }
        catch is CancellationError { checks += 1 }
        require(await rawBeforeIdentity.values.count == 1,
                "Cancellation suppresses a later identity-bound prepared publication")
        print("IDFM Transit: \(checks) regression checks passed")
    }
}

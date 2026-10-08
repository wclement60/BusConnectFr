import Foundation

struct BusNetwork: Hashable {
    let networkId: String; let networkName: String; let networkDescription: String?; let region: String?; let logoUrl: String?
    var agencyName = "Inconnu"; var networkType: String?
}
struct BusRoute {
    let routeId: String; let networkId: String; let routeShortName: String?; let routeLongName: String?; let routeDesc: String?
    let routeType: Int; let routeColor: String?; let routeTextColor: String?; let etat: Int?; let displayOrder: Int?; let routeSortOrder: Int?
}
struct CitywaySDHResolvedLine { let lineId: Int; let baseURL: String; let networkId: String; let routeId: String; let lineNumber: String? }
struct CitywayScheduleStop { let id: Int; let code: String?; let order: Int }
struct CitywayScheduleTrip { let id: Int; var firstDate: Date { Date() } }
struct CitywayScheduleCell { let date: Date; let arrivalDate: Date? }
struct CitywayLineSchedule {
    let direction: Int; let stops: [CitywayScheduleStop]; let trips: [CitywayScheduleTrip]
    let cells: [Int: [Int: CitywayScheduleCell]]
    func cell(stop: CitywayScheduleStop, tripId: Int) -> CitywayScheduleCell? { cells[stop.order]?[tripId] }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = IDFMPrimParser.date("2026-09-27T02:49:54Z")!
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return date }
    func advance(_ seconds: TimeInterval) { lock.lock(); defer { lock.unlock() }; date.addTimeInterval(seconds) }
}
private actor Transport {
    var requests: [URLRequest] = []
    var body: Data
    var status = 200
    var failure = false
    init(_ body: Data) { self.body = body }
    func configure(body: Data? = nil, status: Int = 200, failure: Bool = false) {
        if let body { self.body = body }; self.status = status; self.failure = failure
    }
    func load(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        try await Task.sleep(nanoseconds: 10_000_000)
        if failure { throw URLError(.notConnectedToInternet) }
        return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

private func fixture(_ name: String) throws -> [String: Any] {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/prim-\(name)-2026-09-27.json")
    return try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
}
private func envelope(_ siri: [String: Any], at date: Date, lifetime: TimeInterval = 30) -> Data {
    let formatter = ISO8601DateFormatter()
    return try! JSONSerialization.data(withJSONObject: ["fetchedAt": formatter.string(from: date),
        "expiresAt": formatter.string(from: date.addingTimeInterval(lifetime)), "siri": siri])
}

@main private struct Tests {
    static func main() async throws {
        var checks = 0
        func require(_ condition: Bool, _ message: String) { precondition(condition, message); checks += 1 }
        let clock = Clock()
        let now = clock.now()
        func displayedDelay(_ scheduled: String, _ expected: String) -> Int {
            IDFMPrimDisplay.delayMinutes(scheduled: IDFMPrimParser.date(scheduled)!,
                                         expected: IDFMPrimParser.date(expected)!)
        }
        require(displayedDelay("2026-09-27T05:23:55+02:00", "2026-09-27T05:26:00+02:00") == 3,
                "Displayed 05:23 to 05:26 has a +3 badge, even when the precise delay is 125 seconds")
        require(displayedDelay("2026-09-27T05:25:59+02:00", "2026-09-27T05:27:01+02:00") == 2,
                "Displayed 05:25 to 05:27 has a +2 badge")
        require(displayedDelay("2026-09-27T05:26:06+02:00", "2026-09-27T05:25:58+02:00") == -1,
                "An advance crossing the displayed minute uses the same display rule")
        require(displayedDelay("2026-09-27T05:26:06+02:00", "2026-09-27T05:26:58+02:00") == 0,
                "Two identical displayed clock values have no contradictory minute badge")
        require(displayedDelay("2026-09-27T23:59:55+02:00", "2026-09-28T00:02:00+02:00") == 3,
                "Departure after midnight retains its full date")
        require(displayedDelay("2026-09-28T00:00:06+02:00", "2026-09-27T23:59:58+02:00") == -1,
                "Advance into the preceding date retains its sign")
        require(displayedDelay("2026-10-25T02:59:55+02:00", "2026-10-25T02:02:00+01:00") == 3,
                "Autumn clock change uses actual dates and offsets, not a negative clock-string difference")
        require(IDFMPrimIdentity.lineRef(routeId: "IDFM:C01371") == "STIF:Line::C01371:"
                && IDFMPrimIdentity.routeId(lineRef: "STIF:Line::C01371:") == "IDFM:C01371", "Exact official line identities round-trip")
        require(IDFMPrimIdentity.lineRef(routeId: "1") == nil && IDFMPrimIdentity.lineRef(routeId: "IDFM:C1&mode=stop") == nil,
                "Display numbers and malformed values never select a PRIM line")
        require(IDFMPrimIdentity.quayRef(citywayStopCode: "IDFM:22105") == "STIF:StopPoint:Q:22105:"
                && IDFMPrimIdentity.quayRef(citywayStopCode: "32121") == nil, "Use the official code, never the physical Cityway integer")
        require(IDFMPrimIdentity.stopRef(citywayStopCode: "IDFM:monomodalStopPlace:43169") == "STIF:StopArea:SP:43169:"
                && IDFMPrimIdentity.quayRef(citywayStopCode: "IDFM:monomodalStopPlace:43169") == nil,
                "Keep official RER stop-area and physical-quay namespaces distinct")
        require(IDFMPrimIdentity.stopRef(citywayStopCode: "IDFM:monomodalStopPlace:43169:") == nil
                && IDFMPrimIdentity.stopRef(citywayStopCode: "IDFM:monomodalStopPlace:") == nil
                && IDFMPrimIdentity.stopRef(citywayStopCode: "43169") == nil,
                "Malformed area references and bare Cityway integers are not official identities")
        let n01 = try fixture("n01-line")
        let n01Calls = try IDFMPrimParser.calls(siri: n01)
        require(!n01Calls.isEmpty && n01Calls.allSatisfy { $0.aimedDeparture == nil && $0.expectedDeparture != nil },
                "Real N01 has predicted times without aimed times; do not invent a delay or schedule identity")
        require(n01Calls.allSatisfy { $0.journeyRef.hasPrefix("MeC_Bus_PC:VehicleJourney:") && $0.departureStatus == "ON_TIME" },
                "Read object-valued ET course refs and preserve original status values")
        let n01Snapshot = try IDFMPrimParser.snapshot(data: envelope(n01, at: now), now: now)
        require(n01Snapshot.freshCalls(at: now).count < n01Calls.count,
                "Fresh proxy collection cannot rejuvenate old upstream RecordedAtTime values")
        let railCalls = try IDFMPrimParser.calls(siri: fixture("rera-line"))
        require(railCalls.contains { $0.stopRef.hasPrefix("STIF:StopArea:") && $0.expectedQuayRef != nil && $0.aimedArrival != nil },
                "Real RER area calls retain physical platform aliases and independent arrival/departure aimed times")
        require(railCalls.contains { $0.departurePlatform != nil && $0.expectedArrival != nil }, "Preserve the operator's platform and arrival forecast")
        require(IDFMPrimParser.date("2026-09-27T04:49:54+02:00") == now,
                "PRIM ISO offsets represent absolute instants, independent of the device timezone")
        let stopJSON = try fixture("n01-stop")
        let stopCalls = try IDFMPrimParser.calls(siri: stopJSON)
        require(stopCalls.count == 2 && stopCalls.allSatisfy { $0.stopRef == "STIF:StopPoint:Q:28394:" && !$0.stopName.isEmpty },
                "StopMonitoring resolves the stop from MonitoringRef when MonitoredCall omits StopPointRef")
        let staleStop = try IDFMPrimParser.snapshot(data: envelope(stopJSON, at: now), now: now)
        require(staleStop.freshCalls(at: now).isEmpty, "The live bus-stop sample contains only stale visits and cannot be labelled live")
        let empty = try IDFMPrimParser.snapshot(data: envelope(try fixture("metro1-line"), at: now), now: now)
        require(empty.calls.isEmpty, "A successful ET frame with no current journeys is a valid empty result")

        var call = IDFMPrimCall(id: "call", journeyRef: "opaque:journey", lineRef: "STIF:Line::C01371:",
                               stopRef: "STIF:StopPoint:Q:22105:", stopName: "Bérault", destination: "La Défense",
                               sourceRecordedAt: now.addingTimeInterval(-1), expectedDeparture: now.addingTimeInterval(60))
        func fresh(_ value: IDFMPrimCall) -> [IDFMPrimCall] {
            IDFMPrimSnapshot(calls: [value], fetchedAt: now, expiresAt: now.addingTimeInterval(30)).freshCalls(at: now)
        }
        require(fresh(call).count == 1, "A recent explicit prediction is eligible even if Monitored is omitted")
        var changed = call; changed.monitored = false
        require(fresh(changed).isEmpty, "Monitored=false never becomes realtime")
        changed = call; changed.sourceRecordedAt = nil
        require(fresh(changed).isEmpty, "Missing source timestamps do not inherit fetch time")
        changed = call; changed.sourceRecordedAt = now.addingTimeInterval(1)
        require(fresh(changed).isEmpty, "Future upstream timestamps are rejected")
        changed = call; changed.sourceRecordedAt = now.addingTimeInterval(-121)
        require(fresh(changed).isEmpty, "Forecast freshness is limited to 120 seconds")
        changed = call; changed.collectionFetchedAt = now; changed.collectionExpiresAt = now.addingTimeInterval(5)
        require(changed.isFreshRealtime(at: now.addingTimeInterval(4)) && changed.realtimeValidUntil == now.addingTimeInterval(5),
                "PRIM preserves its response ceiling independently of a later merged envelope")
        require(!changed.isFreshRealtime(at: now.addingTimeInterval(5)),
                "A fresh PRIM observation still expires exactly at its original collection ceiling")
        changed.collectionExpiresAt = now.addingTimeInterval(300)
        changed.collectionFetchedAt = now.addingTimeInterval(-121)
        require(!changed.isFreshRealtime(at: now), "A merged envelope never rejuvenates an old PRIM collection")
        changed.collectionFetchedAt = now.addingTimeInterval(2)
        require(!changed.isFreshRealtime(at: now), "PRIM per-call collection preserves the one-second clock tolerance")
        changed.collectionFetchedAt = now; changed.collectionExpiresAt = now.addingTimeInterval(-1)
        require(!changed.isFreshRealtime(at: now), "A malformed original collection interval is rejected")
        require(call.isFreshRealtime(at: now.addingTimeInterval(30)),
                "Legacy PRIM calls without collection metadata keep their original source-age policy")
        changed = call; changed.expectedDeparture = nil; changed.departureStatus = "onTime"
        require(fresh(changed).isEmpty, "An onTime label without any prediction or event does not manufacture realtime")
        require(IDFMPrimSnapshot(calls: [call], fetchedAt: now, expiresAt: now).freshCalls(at: now).isEmpty,
                "The proxy expiry is enforced independently from source freshness")
        require(IDFMPrimSnapshot(calls: [call], fetchedAt: now.addingTimeInterval(1), expiresAt: now.addingTimeInterval(30)).isFresh(at: now),
                "A proxy clock ahead by at most one second is accepted without rewriting collection time")
        require(!IDFMPrimSnapshot(calls: [call], fetchedAt: now.addingTimeInterval(1.001), expiresAt: now.addingTimeInterval(30)).isFresh(at: now),
                "The one-second collection clock allowance is a strict upper bound")
        require(IDFMPrimSnapshot(calls: [call], fetchedAt: now.addingTimeInterval(-1), expiresAt: now.addingTimeInterval(30)).isFresh(at: now),
                "A proxy clock one second behind remains a normal fresh snapshot")
        require(!IDFMPrimSnapshot(calls: [call], fetchedAt: now.addingTimeInterval(-1), expiresAt: now).isFresh(at: now),
                "Clock tolerance never extends the server's explicit expiry")
        var futureSource = call
        futureSource.sourceRecordedAt = now.addingTimeInterval(0.1)
        require(IDFMPrimSnapshot(calls: [futureSource], fetchedAt: now.addingTimeInterval(0.172), expiresAt: now.addingTimeInterval(30))
            .freshCalls(at: now).isEmpty, "Even a small future source RecordedAtTime remains forbidden")
        for date in [now.addingTimeInterval(2), now.addingTimeInterval(-121)] {
            do { _ = try IDFMPrimParser.snapshot(data: envelope(n01, at: date, lifetime: 300), now: now); fatalError("Bad envelope freshness") }
            catch IDFMPrimError.expired { checks += 1 }
        }

        var synthetic = stopJSON
        var root = synthetic["Siri"] as! [String: Any]
        var delivery = root["ServiceDelivery"] as! [String: Any]
        var monitor = (delivery["StopMonitoringDelivery"] as! [[String: Any]])[0]
        var visit = (monitor["MonitoredStopVisit"] as! [[String: Any]])[0]
        visit["RecordedAtTime"] = "2026-09-27T02:49:53Z"
        var journey = visit["MonitoredVehicleJourney"] as! [String: Any]
        var passage = journey["MonitoredCall"] as! [String: Any]
        passage["DepartureStatus"] = "CANCELLED"
        passage["ExpectedDepartureTime"] = NSNull()
        journey["MonitoredCall"] = passage; visit["MonitoredVehicleJourney"] = journey
        monitor["MonitoredStopVisit"] = [visit, visit]
        monitor["MonitoredStopVisitCancellation"] = [["ItemRef": "unrelated-course"]]
        delivery["StopMonitoringDelivery"] = [monitor]; root["ServiceDelivery"] = delivery; synthetic["Siri"] = root
        let cancellation = try IDFMPrimParser.snapshot(data: envelope(synthetic, at: now), now: now)
        require(cancellation.calls.count == 1 && cancellation.freshCalls(at: now).first?.isCancelled == true,
                "Deduplicate exact visits and preserve explicit cancellations even without an ETA")
        require(cancellation.calls.first?.collectionFetchedAt == cancellation.fetchedAt
                && cancellation.calls.first?.collectionExpiresAt == cancellation.expiresAt
                && cancellation.calls.first?.sourceRecordedAt == now.addingTimeInterval(-1),
                "PRIM parser keeps response validity on every call without rewriting the operator observation")
        journey["Cancellation"] = true
        passage["Cancellation"] = false
        passage["DepartureStatus"] = "ON_TIME"
        journey["MonitoredCall"] = passage; visit["MonitoredVehicleJourney"] = journey
        monitor["MonitoredStopVisit"] = [visit]
        monitor["ErrorCondition"] = NSNull()
        delivery["StopMonitoringDelivery"] = [monitor]; root["ServiceDelivery"] = delivery
        require(try IDFMPrimParser.calls(siri: ["Siri": root]).first?.isCancelled == true,
                "Journey cancellation dominates a false call flag; a null ErrorCondition is not an API failure")
        monitor["MonitoredStopVisit"] = []
        delivery["StopMonitoringDelivery"] = [monitor]; root["ServiceDelivery"] = delivery
        require(try IDFMPrimParser.calls(siri: ["Siri": root]).isEmpty,
                "MonitoredStopVisitCancellation withdraws a passed visit; it is not a cancelled course")
        monitor["Status"] = "false"; delivery["StopMonitoringDelivery"] = [monitor]; root["ServiceDelivery"] = delivery
        do { _ = try IDFMPrimParser.calls(siri: ["Siri": root]); fatalError("SIRI error must not appear as no departures") }
        catch IDFMPrimError.invalidResponse { checks += 1 }
        do {
            _ = try IDFMPrimParser.calls(siri: ["Siri": ["ServiceDelivery": ["StopMonitoringDelivery": "malformed"]]])
            fatalError("Malformed delivery is not an empty service")
        } catch IDFMPrimError.invalidResponse { checks += 1 }

        let transport = Transport(envelope(n01, at: now))
        let service = IDFMPrimService(now: { clock.now() }, loader: { try await transport.load($0) })
        async let first = service.lineSnapshot(routeId: "IDFM:C01413")
        async let second = service.lineSnapshot(routeId: "IDFM:C01413")
        let _ = try await (first, second)
        _ = try await service.lineSnapshot(routeId: "IDFM:C01413")
        var requests = await transport.requests
        require(requests.count == 1, "Coalesce parallel PRIM requests and cache fresh snapshots for thirty seconds")
        let query = URLComponents(url: requests[0].url!, resolvingAgainstBaseURL: false)!.queryItems!
        require(requests[0].url!.host == "bus-connect-idfm-api.vercel.app" && query.contains(URLQueryItem(name: "mode", value: "line"))
                && query.contains(URLQueryItem(name: "lineRef", value: "STIF:Line::C01413:"))
                && requests[0].value(forHTTPHeaderField: "apikey") == nil && requests[0].value(forHTTPHeaderField: "Authorization") == nil,
                "Requests go to the public proxy, with no PRIM key or account credential in the app")
        clock.advance(31)
        await transport.configure(failure: true)
        do { _ = try await service.lineSnapshot(routeId: "IDFM:C01413"); fatalError("Never reuse stale RT after a failed refresh") }
        catch is URLError { checks += 1 }
        requests = await transport.requests
        require(requests.count == 2, "An expired snapshot triggers a new request rather than stale fallback")
        await transport.configure(status: 429)
        do { _ = try await service.lineSnapshot(routeId: "IDFM:C01413"); fatalError("Quota failures are not empty successful snapshots") }
        catch IDFMPrimError.unavailable(429) { checks += 1 }

        let retentionClock = Clock()
        let retentionTransport = Transport(envelope(n01, at: now, lifetime: 60))
        let retentionService = IDFMPrimService(now: { retentionClock.now() }, loader: { try await retentionTransport.load($0) })
        let original = try await retentionService.lineSnapshot(routeId: "IDFM:C01413")
        retentionClock.advance(31)
        await retentionTransport.configure(failure: true)
        let retained = try await withThrowingTaskGroup(of: IDFMPrimSnapshot.self) { group in
            for _ in 0..<4 { group.addTask { try await retentionService.lineSnapshot(routeId: "IDFM:C01413") } }
            var snapshots: [IDFMPrimSnapshot] = []
            for try await snapshot in group { snapshots.append(snapshot) }
            return snapshots
        }
        require(retained.count == 4 && retained.allSatisfy {
            $0.fetchedAt == original.fetchedAt && $0.expiresAt == original.expiresAt && $0.calls == original.calls
        }, "Every coalesced caller retains still-valid PRIM data after a transient refresh failure without altering dates")
        require(await retentionTransport.requests.count == 2, "Failed PRIM refresh is shared by simultaneous screens")
        retentionClock.advance(29)
        do { _ = try await retentionService.lineSnapshot(routeId: "IDFM:C01413"); fatalError("Expired fallback accepted") }
        catch is URLError { checks += 1 }

        let stopTransport = Transport(envelope(stopJSON, at: now))
        let stopService = IDFMPrimService(now: { now }, stopResolver: { id in
            IDFMStopMetadata(stopId: id, stopName: "Arrêt", city: nil, primQuayRef: "STIF:StopPoint:Q:28394:", transportMode: 0)
        }, loader: { try await stopTransport.load($0) })
        let stop = try await stopService.stopSnapshot(citywayStopId: "32121", routeId: "IDFM:C01413")
        let stopRequest = await stopTransport.requests[0]
        require(stop.calls.count == 2 && stop.requestedStopRef == "STIF:StopPoint:Q:28394:"
                && stop.resolvedStopRefs == ["STIF:StopPoint:Q:28394:"], "Stop snapshots use and retain the verified official monitoring point")
        require(URLComponents(url: stopRequest.url!, resolvingAgainstBaseURL: false)!.queryItems!
            .contains(URLQueryItem(name: "stopRef", value: "STIF:StopPoint:Q:28394:")), "No raw Cityway integer is sent as a PRIM reference")
        let noArea = IDFMPrimService(now: { now }, stopResolver: { id in
            IDFMStopMetadata(stopId: id, stopName: nil, city: nil, primQuayRef: "STIF:StopPoint:Q:28394:", transportMode: 4)
        }, loader: { _ in fatalError("A train without a verified area must not guess MonitoringRef") })
        do { _ = try await noArea.stopSnapshot(citywayStopId: "32121"); fatalError("Missing train area") }
        catch IDFMPrimError.invalidIdentity { checks += 1 }
        let areaService = IDFMPrimService(now: { now }, stopResolver: { id in
            IDFMStopMetadata(stopId: id, stopName: nil, city: nil, primQuayRef: "STIF:StopPoint:Q:28394:",
                              primStopAreaRef: "STIF:StopArea:SP:42318:", transportMode: 4)
        }, loader: { try await stopTransport.load($0) })
        let areaSnapshot = try await areaService.stopSnapshot(citywayStopId: "32121")
        require(areaSnapshot.requestedStopRef == "STIF:StopArea:SP:42318:",
                "Train monitoring uses the verified published area rather than a synthetic Cityway logical id")

        // Exact multi-stop matching into the production Cityway value contract.
        let t1 = now.addingTimeInterval(60), t2 = now.addingTimeInterval(120)
        let stops = [CitywayScheduleStop(id: 1, code: "IDFM:22105", order: 1), CitywayScheduleStop(id: 2, code: "IDFM:22106", order: 2)]
        func schedule(trips: [Int] = [11], loop: Bool = false) -> CitywayLineSchedule {
            var rows = stops
            var cells = [1: Dictionary(uniqueKeysWithValues: trips.map { ($0, CitywayScheduleCell(date: t1, arrivalDate: nil)) }),
                         2: Dictionary(uniqueKeysWithValues: trips.map { ($0, CitywayScheduleCell(date: t2, arrivalDate: nil)) })]
            if loop { rows.append(CitywayScheduleStop(id: 1, code: "IDFM:22105", order: 3)); cells[3] = cells[1] }
            return CitywayLineSchedule(direction: 2, stops: rows, trips: trips.map(CitywayScheduleTrip.init), cells: cells)
        }
        call.aimedDeparture = t1
        var next = IDFMPrimCall(id: "call2", journeyRef: call.journeyRef, lineRef: call.lineRef,
                               stopRef: "STIF:StopPoint:Q:22106:", stopName: "Autre", destination: call.destination,
                               sourceRecordedAt: now, aimedDeparture: t2, expectedDeparture: t2.addingTimeInterval(60))
        func matches(_ calls: [IDFMPrimCall], _ grid: CitywayLineSchedule? = nil) -> [IDFMPrimMatchedJourney] {
            IDFMPrimMatcher.matches(snapshot: IDFMPrimSnapshot(calls: calls, fetchedAt: now, expiresAt: now.addingTimeInterval(30)),
                                    routeId: "IDFM:C01371", schedules: [grid ?? schedule()], at: now)
        }
        let exact = matches([call, next])
        require(exact.count == 1 && exact[0].tripId == 11 && exact[0].direction == 2 && Set(exact[0].callsByStopOrder.keys) == [1, 2],
                "Two exact official stop references and aimed clocks identify one Cityway course and its stop orders")
        let thirdStop = CitywayScheduleStop(id: 3, code: "IDFM:22107", order: 3)
        let t3 = now.addingTimeInterval(180)
        let third = IDFMPrimCall(id: "call3", journeyRef: call.journeyRef, lineRef: call.lineRef,
            stopRef: "STIF:StopPoint:Q:22107:", stopName: "Troisième", destination: call.destination,
            sourceRecordedAt: now, expectedDeparture: t3.addingTimeInterval(180))
        func extendedSchedule(repeated: Bool = false, includeRepeatedCell: Bool = true) -> CitywayLineSchedule {
            var rows = stops + [thirdStop]
            var cells = schedule().cells
            cells[3] = [11: CitywayScheduleCell(date: t3, arrivalDate: nil)]
            if repeated {
                rows.append(CitywayScheduleStop(id: 3, code: "IDFM:22107", order: 4))
                if includeRepeatedCell {
                    cells[4] = [11: CitywayScheduleCell(date: t3.addingTimeInterval(600), arrivalDate: nil)]
                }
            }
            return CitywayLineSchedule(direction: 2, stops: rows, trips: [CitywayScheduleTrip(id: 11)], cells: cells)
        }
        let enriched = matches([call, next, third], extendedSchedule())
        require(enriched.count == 1 && enriched[0].callsByStopOrder[3] == third,
                "An identified course retains its fresh expected-only third stop using exact official identity")
        require(IDFMPrimDisplay.delayMinutes(scheduled: t3,
                expected: enriched[0].callsByStopOrder[3]!.expectedDeparture!) == 3,
                "The identified theoretical row provides a valid +3 minute badge for an expected-only event")
        require(enriched[0].callsByStopOrder[1] == call && enriched[0].callsByStopOrder[2] == next,
                "Enrichment preserves the original aimed signature and exact source calls")
        var earlyThird = third
        earlyThird.expectedDeparture = t3.addingTimeInterval(-60)
        let early = matches([call, next, earlyThird], extendedSchedule())[0].callsByStopOrder[3]!
        require(IDFMPrimDisplay.delayMinutes(scheduled: t3, expected: early.expectedDeparture!) == -1,
                "The same identified course supports a measured advance without nearest-time selection")
        for includeCell in [true, false] {
            let loop = matches([call, next, third], extendedSchedule(repeated: true, includeRepeatedCell: includeCell))
            require(loop.count == 1 && loop[0].callsByStopOrder[3] == nil && loop[0].callsByStopOrder[4] == nil,
                    "An expected-only loop visit remains ambiguous even if the other visit has no cell for this course")
        }
        var conflictThird = third
        conflictThird.expectedDeparture = t3.addingTimeInterval(300)
        require(matches([call, next, third, conflictThird], extendedSchedule())[0].callsByStopOrder[3] == nil,
                "Contradictory duplicate predictions for an added stop are excluded")
        require(matches([call, next, third, third], extendedSchedule())[0].callsByStopOrder[3] == third,
                "Byte-identical duplicate calls do not erase an unambiguous forecast")
        let distinctThird = IDFMPrimCall(id: "another-visit", journeyRef: third.journeyRef, lineRef: third.lineRef,
            stopRef: third.stopRef, stopName: third.stopName, destination: third.destination,
            sourceRecordedAt: now, expectedDeparture: t3.addingTimeInterval(300))
        require(matches([call, next, third, distinctThird], extendedSchedule())[0].callsByStopOrder[3] == nil,
                "Two different unanchored visits at the same station cannot be selected by their expected times")
        for timestamp in [now.addingTimeInterval(-121), now.addingTimeInterval(0.1)] {
            var datedThird = third
            datedThird.sourceRecordedAt = timestamp
            require(matches([call, next, datedThird], extendedSchedule())[0].callsByStopOrder[3] == nil,
                    "Expected-only enrichment never bypasses stale or future source timestamp checks")
        }
        var unmonitoredThird = third
        unmonitoredThird.monitored = false
        require(matches([call, next, unmonitoredThird], extendedSchedule())[0].callsByStopOrder[3] == nil,
                "Unmonitored predicted calls stay theoretical after course identification")
        var canceledThird = third
        canceledThird.expectedDeparture = nil
        canceledThird.isCancelled = true
        require(matches([call, next, canceledThird], extendedSchedule())[0].callsByStopOrder[3]?.isCancelled == true,
                "An explicit cancellation can attach to an identified unique stop without inventing an ETA")
        let unrelatedThird = IDFMPrimCall(id: "unrelated", journeyRef: "other-course", lineRef: third.lineRef,
            stopRef: third.stopRef, stopName: third.stopName, destination: third.destination,
            sourceRecordedAt: now, expectedDeparture: third.expectedDeparture)
        require(matches([call, next, unrelatedThird], extendedSchedule())[0].callsByStopOrder[3] == nil,
                "A matching stop and prediction never connect a different opaque journey to this course")
        let wrongLineThird = IDFMPrimCall(id: "wrong-line", journeyRef: third.journeyRef,
            lineRef: "STIF:Line::C01372:", stopRef: third.stopRef, stopName: third.stopName,
            destination: third.destination, sourceRecordedAt: now, expectedDeparture: third.expectedDeparture)
        require(matches([call, next, wrongLineThird], extendedSchedule())[0].callsByStopOrder[3] == nil,
                "A reused opaque journey ID on another line never enriches the selected course")
        let areaThird = IDFMPrimCall(id: "area-third", journeyRef: third.journeyRef, lineRef: third.lineRef,
            stopRef: "STIF:StopArea:SP:42319:", stopName: third.stopName, destination: third.destination,
            sourceRecordedAt: now, expectedArrival: third.expectedDeparture, expectedQuayRef: third.stopRef)
        require(matches([call, next, areaThird], extendedSchedule())[0].callsByStopOrder[3] == areaThird,
                "Expected-arrival-only events retain a published official quay alias for an identified course")
        var firstWithoutAimed = call, nextWithoutAimed = next
        firstWithoutAimed.aimedDeparture = nil
        nextWithoutAimed.aimedDeparture = nil
        require(matches([firstWithoutAimed, nextWithoutAimed, third], extendedSchedule()).isEmpty,
                "An entirely expected-only metro course still cannot be identified from nearby theoretical clocks")
        require(matches([call]).isEmpty && matches(n01Calls).isEmpty, "One call or expected-only N01 data cannot identify a scheduled course")
        require(matches([call, next], schedule(trips: [11, 12])).isEmpty, "Indistinguishable scheduled courses are rejected")
        require(matches([call, next], schedule(loop: true)).isEmpty, "Repeated loop visits at equal aimed times cannot be guessed")
        var secondCall = call; secondCall = IDFMPrimCall(id: "other1", journeyRef: "other-course", lineRef: call.lineRef,
            stopRef: call.stopRef, stopName: call.stopName, destination: call.destination, sourceRecordedAt: now,
            aimedDeparture: t1, expectedDeparture: t1)
        let secondNext = IDFMPrimCall(id: "other2", journeyRef: "other-course", lineRef: next.lineRef,
            stopRef: next.stopRef, stopName: next.stopName, destination: next.destination, sourceRecordedAt: now,
            aimedDeparture: t2, expectedDeparture: t2)
        require(matches([call, next, secondCall, secondNext]).isEmpty, "Two PRIM courses may not be assigned to the same Cityway course")
        require(matches([call, next, third, secondCall, secondNext], extendedSchedule()).isEmpty,
                "Additional expected-only stops do not disambiguate two live courses claiming the same theoretical course")
        next.aimedDeparture = t2.addingTimeInterval(1)
        require(matches([call, next]).isEmpty, "Never use closest-time matching when an aimed event disagrees")
        next.aimedDeparture = t2
        let stationCall = IDFMPrimCall(id: "station", journeyRef: call.journeyRef, lineRef: call.lineRef,
            stopRef: "STIF:StopArea:SP:42318:", stopName: call.stopName, destination: call.destination,
            sourceRecordedAt: now, aimedDeparture: t1, expectedDeparture: t1, expectedQuayRef: call.stopRef)
        require(matches([stationCall, next]).count == 1, "A published RER ExpectedQuayRef can identify the exact theoretical physical stop")
        let minute = IDFMPrimParser.date("2026-09-27T03:14:00Z")!
        require(IDFMPrimMatcher.matchesAimedTime(minute.addingTimeInterval(59.999), scheduled: minute)
                && IDFMPrimMatcher.matchesAimedTime(minute, scheduled: minute),
                "A whole-minute Cityway timestamp compares the same published minute, including its last second")
        require(!IDFMPrimMatcher.matchesAimedTime(minute.addingTimeInterval(-0.001), scheduled: minute)
                && !IDFMPrimMatcher.matchesAimedTime(minute.addingTimeInterval(60), scheduled: minute),
                "Adjacent minute buckets never become a closest-time match")
        require(!IDFMPrimMatcher.matchesAimedTime(minute.addingTimeInterval(11), scheduled: minute.addingTimeInterval(10)),
                "A schedule publishing seconds retains the strict seconds comparison")
        var minuteCall = call
        minuteCall.aimedDeparture = minute.addingTimeInterval(10)
        minuteCall.aimedArrival = minute.addingTimeInterval(-30)
        var minuteNext = next
        minuteNext.aimedDeparture = minute.addingTimeInterval(70)
        let minuteGrid = CitywayLineSchedule(direction: 2, stops: stops, trips: [CitywayScheduleTrip(id: 11)], cells: [
            1: [11: CitywayScheduleCell(date: minute, arrivalDate: nil)],
            2: [11: CitywayScheduleCell(date: minute.addingTimeInterval(60), arrivalDate: nil)]])
        require(matches([minuteCall, minuteNext], minuteGrid).count == 1,
                "A departure-only timetable row does not invent an arrival timestamp that contradicts the real arrival")
        print("IDFM PRIM: \(checks) regression checks passed")
    }
}

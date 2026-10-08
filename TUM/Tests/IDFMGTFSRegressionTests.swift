import Foundation

private let instant = IDFMPrimParser.date("2026-09-28T11:39:05Z")!
private let iso = ISO8601DateFormatter()

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = instant
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return date }
    func advance(_ seconds: TimeInterval) { lock.lock(); defer { lock.unlock() }; date.addTimeInterval(seconds) }
}

private actor Transport {
    var body: Data
    var status = 200
    var headers: [String: String] = [:]
    private(set) var requests: [URLRequest] = []
    init(_ body: Data) { self.body = body }
    func configure(status: Int, headers: [String: String] = [:]) { self.status = status; self.headers = headers }
    func load(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        try await Task.sleep(nanoseconds: 15_000_000)
        return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }
}

private actor PausedTransport {
    private let body: Data
    private(set) var count = 0
    private var waiting: CheckedContinuation<Void, Never>?
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    init(_ body: Data) { self.body = body }
    func load(_ request: URLRequest) async -> (Data, HTTPURLResponse) {
        count += 1
        await withCheckedContinuation { continuation in
            waiting = continuation
            startWaiters.forEach { $0.resume() }; startWaiters = []
        }
        return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    func waitUntilStarted() async {
        if waiting != nil { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }
    func finish() { waiting?.resume(); waiting = nil }
}

@main private struct Tests {
    static func main() async throws {
        var checks = 0
        func require(_ condition: Bool, _ message: String) { precondition(condition, message); checks += 1 }
        let fixtureURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/idfm-gtfs-five-modes-2026-09-28.json")
        let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as! [String: Any]
        let cases = fixture["cases"] as! [[String: Any]]
        require(Set(cases.compactMap { $0["mode"] as? String }) == ["bus", "metro", "rer", "train", "tram"],
                "Recorded aggregate samples cover bus, metro, RER, train and tram")
        func data(_ envelope: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: envelope) }
        func parse(_ envelope: [String: Any], route: String = "IDFM:C01680", at now: Date = instant) throws -> IDFMPrimSnapshot {
            try IDFMGTFSParser.snapshot(data: data(envelope), routeId: route, now: now)
        }
        func grid(_ snapshot: IDFMPrimSnapshot, tripId: Int = 1) -> CitywayLineSchedule {
            let ordered = snapshot.calls.sorted { ($0.order ?? 0) < ($1.order ?? 0) }
            let stops = ordered.enumerated().map { index, call in
                let code: String
                if call.stopRef.hasPrefix("STIF:StopArea:SP:") {
                    code = "IDFM:monomodalStopPlace:" + call.stopRef.dropFirst("STIF:StopArea:SP:".count).dropLast()
                } else { code = "IDFM:" + call.stopRef.dropFirst("STIF:StopPoint:Q:".count).dropLast() }
                return CitywayScheduleStop(id: index + 100, logicalId: nil, code: code, name: "",
                    locality: nil, latitude: 48.8, longitude: 2.3, order: index + 1, isFirst: index == 0, isLast: index == ordered.count - 1)
            }
            let cells = Dictionary(uniqueKeysWithValues: zip(stops, ordered).map { stop, call in
                (stop.order, [tripId: CitywayScheduleCell(date: call.aimedDeparture ?? call.expectedDeparture ?? call.expectedArrival!,
                    displayTime: "", isCanceled: false, isDisrupted: false, arrivalDate: call.aimedArrival)])
            })
            return CitywayLineSchedule(direction: 2, directionName: "", stops: stops,
                trips: [CitywayScheduleTrip(id: tripId, destination: "", firstDate: instant)], cells: cells)
        }
        func identity(_ snapshot: IDFMPrimSnapshot, route: String, tripId: Int = 1) -> IDFMPrimSnapshot.OfficialJourneyIdentity {
            .init(routeId: route, tripId: tripId, direction: 2, serviceDay: "2026-09-28", journeyRef: snapshot.calls[0].journeyRef)
        }
        for sample in cases {
            let route = sample["routeId"] as! String, mode = sample["mode"] as! String
            let envelope = sample["envelope"] as! [String: Any]
            let raw = envelope["calls"] as! [[String: Any]]
            var snapshot = try parse(envelope, route: route)
            require(snapshot.calls.count == 3 && snapshot.freshCalls(at: instant).count == 3, "\(mode) preserves all three recorded explicit predictions")
            require(snapshot.calls.allSatisfy {
                $0.source == .idfmGTFS && $0.sourceRecordedAt == nil && $0.actualArrival == nil
                    && $0.actualDeparture == nil && $0.vehicleAtStop == nil && $0.serviceDay == "2026-09-28"
            }, "\(mode) is an aggregate forecast without a manufactured observation or GPS event")
            require(snapshot.calls.allSatisfy { call in
                let original = raw.first { $0["id"] as? String == call.id }!
                return call.expectedArrival == IDFMPrimParser.date(original["expectedArrival"])
                    && call.expectedDeparture == IDFMPrimParser.date(original["expectedDeparture"])
                    && call.aimedArrival == IDFMPrimParser.date(original["aimedArrival"])
                    && call.aimedDeparture == IDFMPrimParser.date(original["aimedDeparture"])
            }, "\(mode) retains exact event clocks and never substitutes another course's time")
            let timetable = grid(snapshot)
            require(IDFMPrimMatcher.matches(snapshot: snapshot, routeId: route, schedules: [timetable], at: instant).isEmpty,
                    "\(mode) requires an official code even if recalculated clocks happen to match")
            snapshot.officialJourneyIdentities = [identity(snapshot, route: route)]
            let matches = IDFMPrimMatcher.matches(snapshot: snapshot, routeId: route, schedules: [timetable], at: instant)
            require(matches.count == 1 && matches[0].callsByStopOrder.count == 3,
                    "\(mode) associates the exact canonical course, declared service day and served official stops")
            require(snapshot.freshCalls(at: snapshot.expiresAt).isEmpty,
                    "\(mode) disappears at the original response expiry without extending provider timestamps")
        }

        let busEnvelope = cases.first { $0["mode"] as? String == "bus" }!["envelope"] as! [String: Any]
        let bus = try parse(busEnvelope), busRaw = busEnvelope["calls"] as! [[String: Any]], busGrid = grid(bus)
        let skippedRecord: [String: Any] = ["id": "explicit-skip", "journeyRef": busRaw[0]["journeyRef"]!,
            "lineRef": "STIF:Line::C01680:", "stopRef": "STIF:StopPoint:Q:1234:", "serviceDay": "2026-09-28",
            "order": 0, "isSkipped": true, "monitored": true]
        var skippedEnvelope = busEnvelope
        skippedEnvelope["calls"] = []
        skippedEnvelope["skippedStops"] = [skippedRecord]
        let skippedSnapshot = try parse(skippedEnvelope)
        require(skippedSnapshot.calls.isEmpty && skippedSnapshot.gtfsSkippedStops.count == 1,
                "An explicit skipped stop with no ETA remains a status, never a fabricated forecast")
        require(skippedSnapshot.gtfsSkippedStops[0].order == 0 && skippedSnapshot.gtfsSkippedStops[0].isFresh(at: instant),
                "Skipped sequence zero retains original source freshness")
        require(!skippedSnapshot.gtfsSkippedStops[0].isFresh(at: skippedSnapshot.expiresAt),
                "Stop suppression expires with the feed and cannot persist as an inferred cancellation")
        for patch in [["isSkipped": false], ["monitored": false], ["isCancelled": true], ["order": -1],
                      ["order": 1_000_000], ["serviceDay": "2026-09-26"], ["stopRef": "OTHER:1234"],
                      ["lineRef": "STIF:Line::C01372:"], ["expectedDeparture": "2026-09-28T11:40:00Z"]] as [[String: Any]] {
            var rejected = skippedEnvelope
            rejected["skippedStops"] = [skippedRecord.merging(patch) { _, new in new }]
            require(try parse(rejected).gtfsSkippedStops.isEmpty, "Malformed or ambiguous skipped status is rejected: \(patch)")
        }
        var conflicting = skippedEnvelope
        conflicting["calls"] = [busRaw[0]]
        conflicting["skippedStops"] = [skippedRecord.merging(["stopRef": busRaw[0]["stopRef"]!, "order": busRaw[0]["order"]!]) { _, new in new }]
        let skippedConflict = try parse(conflicting)
        require(skippedConflict.calls.isEmpty && skippedConflict.gtfsSkippedStops.isEmpty,
                "A visit cannot simultaneously show a forecast and an explicit skipped state")
        var proven = bus
        proven.officialJourneyIdentities = [identity(bus, route: "IDFM:C01680")]
        for (field, value) in [("lineRef", "STIF:Line::C01372:" as Any), ("stopRef", "CITYWAY:40025" as Any),
                               ("journeyRef", "transit:IDFM:wrong" as Any), ("serviceDay", "2026-02-30" as Any),
                               ("serviceDay", "2026-09-25" as Any), ("monitored", false as Any), ("order", -1 as Any)] {
            var envelope = busEnvelope
            envelope["calls"] = busRaw.map { original -> [String: Any] in var call = original; call[field] = value; return call }
            require(try parse(envelope).calls.isEmpty, "Foreign or invalid \(field)=\(value) cannot create a forecast")
        }
        var withoutETA = busEnvelope
        withoutETA["calls"] = busRaw.map { original -> [String: Any] in
            var call = original; call["expectedArrival"] = nil; call["expectedDeparture"] = nil; return call
        }
        require(try parse(withoutETA).calls.isEmpty, "Aimed clocks alone are never labelled aggregate realtime")
        var noAimed = busEnvelope
        noAimed["calls"] = busRaw.map { original -> [String: Any] in
            var call = original; call["aimedArrival"] = nil; call["aimedDeparture"] = nil; return call
        }
        var expectedOnly = try parse(noAimed)
        expectedOnly.officialJourneyIdentities = proven.officialJourneyIdentities
        require(expectedOnly.calls.allSatisfy { $0.aimedArrival == nil && $0.aimedDeparture == nil }
                && IDFMPrimMatcher.matches(snapshot: expectedOnly, routeId: "IDFM:C01680", schedules: [busGrid], at: instant).count == 1,
                "Expected-only forecasts associate through the official code without fabricating aimed clocks")
        var previousDayEnvelope = busEnvelope
        previousDayEnvelope["calls"] = busRaw.map { original -> [String: Any] in
            var call = original; call["serviceDay"] = "2026-09-27"; return call
        }
        var previousDay = try parse(previousDayEnvelope)
        previousDay.officialJourneyIdentities = proven.officialJourneyIdentities
        require(!previousDay.calls.isEmpty && IDFMPrimMatcher.matches(snapshot: previousDay, routeId: "IDFM:C01680", schedules: [busGrid], at: instant).isEmpty,
                "A previous-day trip reusing the same canonical code cannot update today's Cityway course")
        for alternate in [IDFMPrimSnapshot.OfficialJourneyIdentity(routeId: "IDFM:C01372", tripId: 1, direction: 2, serviceDay: "2026-09-28", journeyRef: bus.calls[0].journeyRef),
                          .init(routeId: "IDFM:C01680", tripId: 1, direction: 1, serviceDay: "2026-09-28", journeyRef: bus.calls[0].journeyRef),
                          .init(routeId: "IDFM:C01680", tripId: 2, direction: 2, serviceDay: "2026-09-28", journeyRef: bus.calls[0].journeyRef),
                          .init(routeId: "IDFM:C01680", tripId: 1, direction: 2, serviceDay: "2026-09-28", journeyRef: "gtfs:IDFM:other")] {
            var mismatch = bus; mismatch.officialJourneyIdentities = [alternate]
            require(IDFMPrimMatcher.matches(snapshot: mismatch, routeId: "IDFM:C01680", schedules: [busGrid], at: instant).isEmpty,
                    "Wrong route, direction, Cityway trip or canonical code does not identify a course")
        }
        var spoofedObservation = busEnvelope
        spoofedObservation["calls"] = busRaw.map { original -> [String: Any] in
            var call = original; call["sourceRecordedAt"] = iso.string(from: instant); call["vehicleAtStop"] = true
            call["actualDeparture"] = iso.string(from: instant); return call
        }
        require(try parse(spoofedObservation).calls.allSatisfy { $0.sourceRecordedAt == nil && $0.vehicleAtStop == nil && $0.actualDeparture == nil },
                "Aggregate response fields cannot claim a measured vehicle observation")
        var anchor = busRaw[0]
        anchor["id"] = "prior-anchor"
        anchor["order"] = 0
        anchor["expectedArrival"] = iso.string(from: instant.addingTimeInterval(-1800))
        anchor["expectedDeparture"] = iso.string(from: instant.addingTimeInterval(-1800))
        anchor["aimedArrival"] = nil; anchor["aimedDeparture"] = nil
        anchor["isPriorAnchor"] = true
        var anchored = busEnvelope; anchored["calls"] = busRaw + [anchor]
        let anchoredSnapshot = try parse(anchored)
        require(anchoredSnapshot.calls.count == 4 && anchoredSnapshot.calls.first(where: \.isPriorAnchor)?.expectedDeparture == instant.addingTimeInterval(-1800),
                "A unique explicit prior anchor retains its original event time for an active course")
        require(anchoredSnapshot.freshCalls(at: anchoredSnapshot.expiresAt).isEmpty,
                "A past anchor never extends aggregate validity")
        var orphaned = busEnvelope; orphaned["calls"] = [anchor]
        require(try parse(orphaned).calls.isEmpty, "A prior anchor without a future call cannot keep a completed course active")
        var unflagged = anchor; unflagged["isPriorAnchor"] = false
        anchored["calls"] = busRaw + [unflagged]
        require(try parse(anchored).calls.count == 3, "The larger prior window is exclusive to explicit anchors")
        for offset in [-7201.0, 30.0] {
            var invalidAnchor = anchor
            invalidAnchor["expectedArrival"] = iso.string(from: instant.addingTimeInterval(offset))
            invalidAnchor["expectedDeparture"] = iso.string(from: instant.addingTimeInterval(offset))
            anchored["calls"] = busRaw + [invalidAnchor]
            require(try parse(anchored).calls.count == 3, "An anchor outside the preceding two-hour window is rejected")
        }
        var secondAnchor = anchor; secondAnchor["id"] = "second-anchor"; secondAnchor["order"] = 1
        anchored["calls"] = busRaw + [anchor, secondAnchor]
        require(try parse(anchored).calls.allSatisfy { !$0.isPriorAnchor }, "Ambiguous multiple anchors are dropped")
        var transitAnchor = anchoredSnapshot.calls.first(where: \.isPriorAnchor)!
        transitAnchor.source = .transit
        require(!transitAnchor.isFreshRealtime(at: instant), "The aggregate prior-anchor allowance never changes Transit freshness")
        var old = busRaw[0]
        old["id"] = "history-origin"; old["order"] = 0
        old["expectedArrival"] = iso.string(from: instant.addingTimeInterval(-3600))
        old["expectedDeparture"] = iso.string(from: instant.addingTimeInterval(-3600))
        old["aimedArrival"] = nil; old["aimedDeparture"] = nil
        old["monitored"] = false; old["isPriorAnchor"] = nil
        var withHistory = busEnvelope; withHistory["history"] = [old]
        let historicalSnapshot = try parse(withHistory)
        require(historicalSnapshot.calls == bus.calls && historicalSnapshot.gtfsHistory.count == 1,
                "Separate history restores explicit past events without changing current forecasts")
        require(historicalSnapshot.gtfsHistory[0].expectedDeparture == instant.addingTimeInterval(-3600)
                && !historicalSnapshot.gtfsHistory[0].isFreshRealtime(at: instant),
                "A historical published forecast is never a fresh realtime or GPS observation")
        withHistory["history"] = [old, old]
        require(try parse(withHistory).gtfsHistory.count == 1, "Identical historical occurrence IDs are deduplicated")
        var conflictingOld = old
        conflictingOld["expectedArrival"] = iso.string(from: instant.addingTimeInterval(-3500))
        conflictingOld["expectedDeparture"] = conflictingOld["expectedArrival"]
        withHistory["history"] = [old, conflictingOld]
        require(try parse(withHistory).gtfsHistory.isEmpty, "Conflicting historical occurrence IDs cannot select an arbitrary past time")
        var liveCopy = busRaw[0]; liveCopy["monitored"] = false
        liveCopy["expectedArrival"] = iso.string(from: instant.addingTimeInterval(-60))
        liveCopy["expectedDeparture"] = liveCopy["expectedArrival"]
        liveCopy["aimedArrival"] = nil; liveCopy["aimedDeparture"] = nil
        withHistory["history"] = [liveCopy]
        require(try parse(withHistory).gtfsHistory.isEmpty, "A live occurrence cannot also appear as historical context")
        for (field, value) in [("monitored", true as Any), ("lineRef", "STIF:Line::C01372:" as Any),
                               ("journeyRef", "gtfs:IDFM:foreign" as Any), ("serviceDay", "2026-09-27" as Any),
                               ("isPriorAnchor", true as Any), ("order", -1 as Any)] {
            var invalid = old; invalid[field] = value; withHistory["history"] = [invalid]
            require(try parse(withHistory).gtfsHistory.isEmpty, "Invalid or unrelated historical \(field) is rejected")
        }
        for offset in [-21_601.0, 1.0] {
            var invalid = old
            invalid["expectedArrival"] = iso.string(from: instant.addingTimeInterval(offset))
            invalid["expectedDeparture"] = iso.string(from: instant.addingTimeInterval(offset))
            withHistory["history"] = [invalid]
            require(try parse(withHistory).gtfsHistory.isEmpty, "History contains only the preceding six hours")
        }
        var historyCache = IDFMGTFSHistoryCache()
        _ = historyCache.attaching(to: historicalSnapshot, routeId: "IDFM:C01680", at: instant)
        let restoredHistory = historyCache.attaching(to: bus, routeId: "IDFM:C01680", at: instant)
        require(restoredHistory.gtfsHistory.map(\.expectedDeparture) == historicalSnapshot.gtfsHistory.map(\.expectedDeparture)
                && restoredHistory.gtfsHistory[0].collectionFetchedAt == historicalSnapshot.gtfsHistory[0].collectionFetchedAt,
                "A later partial response retains the already-published past event and its original collection timestamp")
        require(restoredHistory.calls == bus.calls && restoredHistory.expiresAt == bus.expiresAt,
                "History retention never adds realtime calls or extends their expiry")
        let wrongRouteHistory = historyCache.attaching(to: bus, routeId: "IDFM:C01372", at: instant)
        require(wrongRouteHistory.gtfsHistory.isEmpty, "History never leaks into another route")
        var newer = historicalSnapshot.gtfsHistory[0]
        newer.expectedArrival = instant.addingTimeInterval(-3500); newer.expectedDeparture = newer.expectedArrival
        var revised = bus; revised.gtfsHistory = [newer]
        let revisedHistory = historyCache.attaching(to: revised, routeId: "IDFM:C01680", at: instant)
        require(revisedHistory.gtfsHistory[0].expectedDeparture == newer.expectedDeparture,
                "A newer explicit past event replaces the older version of the exact occurrence")
        var oneRoute = IDFMGTFSHistoryCache(maximumRoutes: 1)
        _ = oneRoute.attaching(to: historicalSnapshot, routeId: "IDFM:C01680", at: instant)
        let otherRoute = try parse(cases.first { $0["mode"] as? String == "metro" }!["envelope"] as! [String: Any],
                                   route: "IDFM:C01372")
        _ = oneRoute.attaching(to: otherRoute, routeId: "IDFM:C01372", at: instant.addingTimeInterval(1))
        require(oneRoute.attaching(to: bus, routeId: "IDFM:C01680", at: instant.addingTimeInterval(2)).gtfsHistory.isEmpty,
                "Bounded route history evicts the least recently used line")
        var previousDayHistory = historicalSnapshot
        previousDayHistory.gtfsHistory[0].serviceDay = "2026-09-27"
        var dayCache = IDFMGTFSHistoryCache()
        require(dayCache.attaching(to: previousDayHistory, routeId: "IDFM:C01680", at: instant).gtfsHistory.isEmpty,
                "A canonical code from another service day cannot supply today's missing past stops")
        var previouslyFresh = bus.calls[0]
        previouslyFresh.order = 0
        previouslyFresh.expectedArrival = instant.addingTimeInterval(-30)
        previouslyFresh.expectedDeparture = previouslyFresh.expectedArrival
        previouslyFresh.aimedArrival = nil; previouslyFresh.aimedDeparture = nil
        let originalFull = IDFMPrimSnapshot(calls: bus.calls + [previouslyFresh],
            fetchedAt: bus.fetchedAt, expiresAt: bus.expiresAt)
        var retainingLive = IDFMGTFSHistoryCache()
        _ = retainingLive.attaching(to: originalFull, routeId: "IDFM:C01680", at: instant)
        let droppedPast = retainingLive.attaching(to: bus, routeId: "IDFM:C01680", at: instant.addingTimeInterval(10))
        require(droppedPast.gtfsHistory.count == 1 && droppedPast.gtfsHistory[0].expectedDeparture == previouslyFresh.expectedDeparture
                && droppedPast.gtfsHistory[0].monitored == false && droppedPast.gtfsHistory[0].collectionFetchedAt == previouslyFresh.collectionFetchedAt,
                "A previously fresh stop removed by the next feed becomes display-only history without changing its original clock")
        var perRouteBound = IDFMGTFSHistoryCache(maximumPerRoute: 3)
        _ = perRouteBound.attaching(to: historicalSnapshot, routeId: "IDFM:C01680", at: instant)
        require(perRouteBound.attaching(to: bus, routeId: "IDFM:C01680", at: instant).gtfsHistory.isEmpty,
                "A route's historical retention is bounded even across repeated refreshes")
        var totalBound = IDFMGTFSHistoryCache(maximumCalls: 3)
        _ = totalBound.attaching(to: historicalSnapshot, routeId: "IDFM:C01680", at: instant)
        require(totalBound.attaching(to: bus, routeId: "IDFM:C01680", at: instant).gtfsHistory.isEmpty,
                "The total retained occurrence budget cannot grow beyond its configured limit")
        let alreadyExpired = retainingLive.attaching(to: bus, routeId: "IDFM:C01680", at: bus.expiresAt)
        require(alreadyExpired.expiresAt == bus.expiresAt && alreadyExpired.freshCalls(at: bus.expiresAt).isEmpty,
                "Remembered course history cannot revive an expired realtime response")
        var duplicated = busEnvelope; duplicated["calls"] = busRaw + busRaw
        require(try parse(duplicated).calls.count == 3, "Identical producer IDs are deduplicated")
        var conflict = busRaw[0]; conflict["expectedDeparture"] = iso.string(from: IDFMPrimParser.date(busRaw[0]["expectedDeparture"])!.addingTimeInterval(90))
        duplicated["calls"] = busRaw + [conflict]
        require(try parse(duplicated).calls.isEmpty, "Conflicting copies reject the course instead of picking an arbitrary ETA")

        for (field, value) in [("feedTimestamp", iso.string(from: instant.addingTimeInterval(1))),
                               ("feedTimestamp", iso.string(from: instant.addingTimeInterval(-121))),
                               ("fetchedAt", iso.string(from: instant.addingTimeInterval(2))),
                               ("expiresAt", iso.string(from: instant.addingTimeInterval(61))),
                               ("expiresAt", iso.string(from: instant))] {
            var invalid = busEnvelope; invalid[field] = value
            do { _ = try parse(invalid); preconditionFailure("Invalid GTFS freshness accepted: \(field)") } catch { checks += 1 }
        }
        var nearExpiry = busEnvelope
        nearExpiry["feedTimestamp"] = iso.string(from: instant.addingTimeInterval(-100))
        nearExpiry["expiresAt"] = iso.string(from: instant.addingTimeInterval(20))
        let bounded = try parse(nearExpiry)
        require(bounded.calls.allSatisfy { $0.realtimeFreshnessDate == instant && $0.realtimeValidUntil == instant.addingTimeInterval(20) },
                "Feed age can shorten the collection TTL without fabricating observation dates")
        require(bounded.calls.allSatisfy { $0.isFreshRealtime(at: instant.addingTimeInterval(19)) && !$0.isFreshRealtime(at: instant.addingTimeInterval(20)) },
                "Per-call freshness retains the 120-second feed ceiling through later merges")
        do { _ = try IDFMGTFSParser.snapshot(data: Data(repeating: 32, count: IDFMGTFSParser.maximumBytes + 1), routeId: "IDFM:C01680", now: instant)
            preconditionFailure("Oversized body accepted") } catch { checks += 1 }

        let clock = Clock(), transport = Transport(try data(busEnvelope))
        let client = IDFMGTFSService(now: { clock.now() }, loader: { try await transport.load($0) })
        let copies = try await withThrowingTaskGroup(of: IDFMPrimSnapshot.self) { group in
            for _ in 0..<8 { group.addTask { try await client.lineSnapshot(routeId: "IDFM:C01680") } }
            var result: [IDFMPrimSnapshot] = []; for try await value in group { result.append(value) }; return result
        }
        let sharedCount = await transport.requests.count
        require(copies.count == 8 && sharedCount == 1, "Eight screens share one bounded route request")
        let request = await transport.requests[0]
        require(request.httpMethod == "GET" && request.timeoutInterval == 8
                && request.url!.host == "bus-connect-idfm-api.vercel.app"
                && request.value(forHTTPHeaderField: "apikey") == nil && request.value(forHTTPHeaderField: "Authorization") == nil,
                "The client requests only the public route proxy without provider credentials")
        do { _ = try await client.lineSnapshot(routeId: "OISE:C01680"); preconditionFailure("Foreign route fetched") } catch { checks += 1 }
        require(await transport.requests.count == 1, "Other networks fail before network access")
        clock.advance(45)
        await transport.configure(status: 503, headers: ["Retry-After": "120"])
        let retained = try await client.lineSnapshot(routeId: "IDFM:C01680")
        require(retained.calls == bus.calls && retained.fetchedAt == bus.fetchedAt && retained.expiresAt == bus.expiresAt,
                "A refresh failure keeps only the original remaining collection validity")
        require(await transport.requests.count == 2, "Refresh starts at 45 seconds, before expiration")
        _ = try await client.lineSnapshot(routeId: "IDFM:C01680")
        require(await transport.requests.count == 2, "A route cooldown avoids retry storms while its old forecast is still fresh")
        await transport.configure(status: 200)
        _ = try await client.lineSnapshot(routeId: "IDFM:C01372")
        require(await transport.requests.count == 3, "A 503 on one route does not disable another route")
        clock.advance(15)
        do { _ = try await client.lineSnapshot(routeId: "IDFM:C01680"); preconditionFailure("Expired cache retained") }
        catch IDFMGTFSError.unavailable(503, _) { checks += 1 }
        let briefClock = Clock(), briefTransport = Transport(try data(nearExpiry))
        let briefClient = IDFMGTFSService(now: { briefClock.now() }, loader: { try await briefTransport.load($0) })
        let brief = try await briefClient.lineSnapshot(routeId: "IDFM:C01680")
        briefClock.advance(4)
        _ = try await briefClient.lineSnapshot(routeId: "IDFM:C01680")
        require(await briefTransport.requests.count == 1, "A shortened feed TTL still reuses cache with more than 15 seconds left")
        briefClock.advance(1)
        await briefTransport.configure(status: 503, headers: ["Retry-After": "30"])
        let briefRetained = try await briefClient.lineSnapshot(routeId: "IDFM:C01680")
        require(await briefTransport.requests.count == 2 && briefRetained.fetchedAt == brief.fetchedAt && briefRetained.expiresAt == brief.expiresAt,
                "An aged feed refreshes 15 seconds before expiry, retaining original bounds only on transient failure")
        briefClock.advance(15)
        do { _ = try await briefClient.lineSnapshot(routeId: "IDFM:C01680"); preconditionFailure("Shortened feed expiry extended") }
        catch IDFMGTFSError.unavailable(503, _) { checks += 1 }
        let quotaTransport = Transport(try data(busEnvelope)), quotaClock = Clock()
        await quotaTransport.configure(status: 429, headers: ["Retry-After": "30"])
        let quotaClient = IDFMGTFSService(now: { quotaClock.now() }, loader: { try await quotaTransport.load($0) })
        for route in ["IDFM:C01680", "IDFM:C01372"] {
            do { _ = try await quotaClient.lineSnapshot(routeId: route); preconditionFailure("Quota failure accepted") }
            catch IDFMGTFSError.unavailable(429, _) { checks += 1 }
        }
        require(await quotaTransport.requests.count == 1, "A genuine quota cooldown remains global")
        quotaClock.advance(31)
        do { _ = try await quotaClient.lineSnapshot(routeId: "IDFM:C01372") } catch { }
        require(await quotaTransport.requests.count == 2, "Quota retry resumes after the supplied delay")
        let pausedTransport = PausedTransport(try data(busEnvelope))
        let sharedClient = IDFMGTFSService(now: { instant }, loader: { await pausedTransport.load($0) })
        let firstConsumer = Task { try await sharedClient.lineSnapshot(routeId: "IDFM:C01680") }
        await pausedTransport.waitUntilStarted()
        let otherConsumer = Task { try await sharedClient.lineSnapshot(routeId: "IDFM:C01680") }
        firstConsumer.cancel()
        await pausedTransport.finish()
        do { _ = try await firstConsumer.value; preconditionFailure("Cancelled aggregate consumer received data") }
        catch is CancellationError { checks += 1 }
        let otherValue = try await otherConsumer.value
        let pausedCount = await pausedTransport.count
        require(otherValue.calls == bus.calls && pausedCount == 1,
                "Cancelling one consumer never aborts or duplicates the shared line request for another screen")
        _ = try await sharedClient.lineSnapshot(routeId: "IDFM:C01680")
        require(await pausedTransport.count == 1, "A cancelled original consumer does not erase a fresh shared result from cache")
        let cancelledCacheHit = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await sharedClient.lineSnapshot(routeId: "IDFM:C01680")
        }
        do { _ = try await cancelledCacheHit.value; preconditionFailure("Cancelled cache hit returned data") }
        catch is CancellationError { checks += 1 }
        print("IDFM GTFS: \(checks) regression checks passed")
    }
}

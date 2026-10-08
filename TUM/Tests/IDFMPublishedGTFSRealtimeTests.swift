import Foundation

private actor Requests {
    private(set) var routes: [String] = []
    private(set) var trips: [String] = []
    func line(_ route: String) { routes.append(route) }
    func trip(_ trip: String) { trips.append(trip) }
}

@main private enum PublishedIDFMRealtimeTests {
    static func main() async throws {
        var checks = 0
        func check(_ value: Bool, _ reason: String) { precondition(value, reason); checks += 1 }
        func iso(_ raw: String) -> Date { ISO8601DateFormatter().date(from: raw)! }
        func selected(_ day: String) -> Date {
            let values = day.split(separator: "-").map { Int($0)! }
            return Calendar.current.date(from: DateComponents(year: values[0], month: values[1], day: values[2], hour: 12))!
        }
        let now = iso("2026-10-07T12:00:00Z"), date = selected("2026-10-07")
        let route = "IDFM:C01680", trip = "IDFM:OPERATOR:trip-42"
        func call(stop: String = "1", sequence: Int = 0, minutes: Int = 0,
                  journey: String? = nil, day: String = "2026-10-07", at observed: Date? = nil,
                  expected: Date? = nil) -> IDFMPrimCall {
            let instant = observed ?? now
            return IDFMPrimCall(id: "\(journey ?? trip)|\(sequence)|\(stop)",
                journeyRef: "gtfs:" + (journey ?? trip), lineRef: "STIF:Line::C01680:",
                stopRef: "STIF:StopPoint:Q:\(stop):", stopName: "", destination: "",
                expectedDeparture: expected ?? now.addingTimeInterval(Double(minutes * 60)), monitored: true,
                isCancelled: false, order: sequence, source: .idfmGTFS,
                collectionFetchedAt: instant, collectionExpiresAt: instant.addingTimeInterval(60),
                feedTimestamp: instant.addingTimeInterval(-10), serviceDay: day)
        }
        func stop(_ id: String = "IDFM:1", sequence: Int = 0, clock: String = "14:00:00",
                  arrival: String? = nil) -> StopTimeEntry {
            StopTimeEntry(stopId: id, arrivalTime: arrival, departureTime: clock, stopSequence: sequence, stops: nil)
        }
        func envelope(_ calls: [IDFMPrimCall], at date: Date = now) -> IDFMPrimSnapshot {
            IDFMPrimSnapshot(calls: calls, fetchedAt: date, expiresAt: date.addingTimeInterval(60))
        }
        func map(_ calls: [IDFMPrimCall], stops: [StopTimeEntry]? = nil,
                 day: Date = date, at observed: Date = now, expectedTrip: String = trip,
                 skipped: [IDFMPrimSnapshot.GTFSSkippedStop] = []) -> TripRealtimeSnapshot? {
            var snapshot = envelope(calls, at: observed)
            snapshot.gtfsSkippedStops = skipped
            return IDFMPublishedGTFSRealtime.map(snapshot: snapshot, routeId: route,
                scheduledStopTimesByTripId: [expectedTrip: stops ?? [stop()]], serviceDate: day, at: observed)[expectedTrip]
        }
        func skip(stop id: String = "1", sequence: Int = 0, day: String = "2026-10-07", journey: String = "IDFM:OPERATOR:trip-42",
                  lineRef: String = "STIF:Line::C01680:") -> IDFMPrimSnapshot.GTFSSkippedStop {
            .init(id: "skip|\(id)|\(sequence)", journeyRef: "gtfs:" + journey, lineRef: lineRef,
                stopRef: "STIF:StopPoint:Q:\(id):", serviceDay: day, order: sequence,
                fetchedAt: now, feedTimestamp: now.addingTimeInterval(-10), expiresAt: now.addingTimeInterval(60))
        }

        let zero = map([call()])!
        check(zero.delayByStopSequence[0] == 0 && zero.delayByStopId["IDFM:1"] == 0, "Explicit on-time forecasts survive as zero without GPS")
        check(zero.tripDelayMinutes == nil && !zero.tripCanceled && zero.skippedByStopId.isEmpty,
              "A stop prediction is never propagated or promoted to cancellation")
        check(zero.observedAt == now.addingTimeInterval(-10) && zero.expiresAt == now.addingTimeInterval(60),
              "Original feed publication and validity are retained")
        check(zero.sourceName == IDFMPublishedGTFSRealtime.sourceName && zero.isFresh(at: now), "Consumers can identify this forecast source")
        check(!zero.isFresh(at: now.addingTimeInterval(60)), "The exact expiry removes its green realtime state")
        check(map([call(minutes: 3)])?.delayByStopSequence[0] == 3, "Delay compares forecast against published GTFS")
        check(map([call(minutes: -1)])?.delayByStopSequence[0] == -1, "An explicit early prediction is preserved")
        check(map([call()], stops: [stop(), stop("IDFM:2", sequence: 1)])?.delayByStopSequence[1] == nil,
              "Missing forecasts remain unknown instead of inheriting the trip delay")
        check(map([call()], expectedTrip: "other:" + trip) == nil, "Trip suffixes cannot identify a published course")
        check(map([call(day: "2026-10-06")]) == nil, "An identical trip on another service day cannot update today")
        check(map([call(stop: "01")]) == nil, "Leading zero stop IDs remain distinct")
        check(map([call(sequence: 1)]) == nil, "A contradictory sequence is not repaired using the stop name or ID")
        var missingSequence = call(); missingSequence.order = nil
        check(map([missingSequence]) == nil, "An unsequenced call cannot identify a repeated visit")
        var foreignLine = call(); foreignLine = IDFMPrimCall(id: foreignLine.id, journeyRef: foreignLine.journeyRef,
            lineRef: "STIF:Line::C999:", stopRef: foreignLine.stopRef, stopName: "", destination: "",
            expectedDeparture: now, monitored: true, order: 0, source: .idfmGTFS,
            collectionFetchedAt: now, collectionExpiresAt: now.addingTimeInterval(60), feedTimestamp: now, serviceDay: "2026-10-07")
        check(map([foreignLine]) == nil, "A different official route cannot supply this course")
        var otherSource = call(); otherSource.source = .transit
        check(map([otherSource]) == nil, "Uncorroborated Transit/PRIM identities do not enter the exact GTFS join")
        var cancelled = call(); cancelled.isCancelled = true
        check(map([cancelled]) == nil, "Synthetic aggregate cancellation is never promoted to a genuine disruption")
        var history = call(); history.monitored = false
        check(map([history]) == nil, "Historical layout rows do not count as fresh forecasts")
        let skippedOnly = map([], skipped: [skip()])!
        check(skippedOnly.skippedByStopSequence == [0: true] && skippedOnly.skippedByStopId == ["IDFM:1": true],
              "An explicit SKIPPED status joins the exact zero-based stop visit even without any predicted time")
        check(skippedOnly.delayByStopId.isEmpty && skippedOnly.delayByStopSequence.isEmpty && !skippedOnly.tripCanceled,
              "One skipped visit does not invent a delay or cancel the complete course")
        check(skippedOnly.observedAt == now.addingTimeInterval(-10) && skippedOnly.expiresAt == now.addingTimeInterval(60),
              "Stop suppression keeps source observation and expiry rather than borrowing display time")
        check(map([], skipped: []) == nil, "An absent forecast does not become an implicit skipped stop")
        check(map([], skipped: [skip(day: "2026-10-06")]) == nil
            && map([], skipped: [skip(journey: "IDFM:other")]) == nil
            && map([], skipped: [skip(lineRef: "STIF:Line::C999:")]) == nil,
              "Another day, trip or route cannot suppress this course")
        check(map([], skipped: [skip(stop: "01")]) == nil && map([], skipped: [skip(sequence: 1)]) == nil,
              "A skipped stop requires exact stop identity and exact visit sequence")
        check(map([call()], skipped: [skip()]) == nil,
              "Contradictory served/skipped records cannot arbitrarily choose a passenger status")
        let skippedLoop = map([], stops: [stop(), stop(sequence: 2, clock: "14:05:00")], skipped: [skip(sequence: 2)])!
        check(skippedLoop.skippedByStopSequence == [2: true] && skippedLoop.skippedByStopId.isEmpty,
              "A skipped return visit in a loop does not suppress the earlier stop occurrence")
        check(map([], at: now.addingTimeInterval(60), skipped: [skip()]) == nil,
              "An expired stop status cannot acquire freshness from a new empty collection")
        var duplicate = call(); duplicate.expectedDeparture = now.addingTimeInterval(120)
        check(map([call(), duplicate]) == nil, "Conflicting updates for one visit are rejected")
        check(map([call(), call()])?.delayByStopSequence[0] == 0, "Identical copies coalesce safely")
        let loop = map([call(), call(sequence: 2, minutes: 4)],
            stops: [stop(), stop(sequence: 2, clock: "14:03:00")])!
        check(loop.delayByStopSequence == [0: 0, 2: 1] && loop.delayByStopId.isEmpty,
              "A repeated physical stop keeps independent delays for each visit")
        let partialLoop = map([call(), call(sequence: 2, minutes: 4)], stops: [stop()])!
        check(partialLoop.delayByStopId.isEmpty, "A partial stop board does not erase known visit ambiguity")
        var arrivalOnly = call(); arrivalOnly.expectedDeparture = nil; arrivalOnly.expectedArrival = now
        let arrivalSnapshot = map([arrivalOnly], stops: [stop(clock: "14:10:00", arrival: "14:00:00")])!
        check(arrivalSnapshot.delayByStopSequence.isEmpty && arrivalSnapshot.arrivalDelayByStopSequence[0] == 0,
              "A forecast arrival cannot invent departure timing during a station dwell")
        check(arrivalSnapshot.arrivalOnlyDelayMinutes(stopId: "IDFM:1", stopSequence: 0, strictIdentifiers: true) == 0,
              "A favorite arrival consumes its separate on-time arrival prediction")
        check(zero.arrivalOnlyDelayMinutes(stopId: "IDFM:1", stopSequence: 0, strictIdentifiers: true) == nil,
              "An absent IDFM arrival cannot inherit a published departure delay")
        let legacySnapshot = TripRealtimeSnapshot(tripDelayMinutes: nil, delayByStopId: ["stop": 2], delayByStopSequence: [1: 2])
        check(legacySnapshot.arrivalOnlyDelayMinutes(stopId: "stop", stopSequence: 1) == 2 && legacySnapshot.isFresh(at: now),
              "Other feed adapters retain their existing single-event delay policy")
        var station = call(minutes: 12); station.expectedArrival = now.addingTimeInterval(60)
        let dwell = map([station], stops: [stop(clock: "14:10:00", arrival: "14:00:00")])!
        check(dwell.delayByStopSequence[0] == 2 && dwell.arrivalDelayByStopSequence[0] == 1,
              "Arrival and departure retain different official delays during a long station dwell")
        let terminal = StopTimeEntry(stopId: "IDFM:1", arrivalTime: "14:00:00", departureTime: nil, stopSequence: 0, stops: nil)
        check(map([arrivalOnly], stops: [terminal])?.delayByStopSequence[0] == 0, "An arrival-only terminal uses its matching GTFS event")
        let expired = envelope([call()])
        check(IDFMPublishedGTFSRealtime.map(snapshot: expired, routeId: route,
            scheduledStopTimesByTripId: [trip:[stop()]], serviceDate: date, at: now.addingTimeInterval(60)).isEmpty,
              "An expired response cannot generate a new snapshot")

        for (day, clock, event) in [("2026-10-07", "25:10:00", "2026-10-07T23:10:00Z"),
                                  ("2026-03-29", "03:15:00", "2026-03-29T01:15:00Z"),
                                  ("2026-10-25", "02:15:00", "2026-10-25T01:15:00Z")] {
            let at = iso(event), forecast = call(day: day, at: at, expected: at)
            check(map([forecast], stops: [stop(clock: clock)], day: selected(day), at: at)?.delayByStopSequence[0] == 0,
                  "Service-day elapsed clocks honor overnight/DST in either device timezone: \(day)")
        }

        // Recorded public forecasts cover the actual identity syntax used by
        // all five modes. Static clocks are controlled fixtures, not RT-derived
        // schedules in production.
        let fixtureURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/idfm-gtfs-five-modes-2026-09-28.json")
        let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as! [String: Any]
        let capturedAt = iso("2026-09-28T11:39:05Z"), capturedDay = selected("2026-09-28")
        let clock = DateFormatter(); clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = TimeZone(identifier: "Europe/Paris")!; clock.dateFormat = "HH:mm:ss"
        for sample in fixture["cases"] as! [[String: Any]] {
            let recordedRoute = sample["routeId"] as! String
            let body = try JSONSerialization.data(withJSONObject: sample["envelope"]!)
            let recorded = try IDFMGTFSParser.snapshot(data: body, routeId: recordedRoute, now: capturedAt)
            let recordedTrip = String(recorded.calls[0].journeyRef.dropFirst("gtfs:".count))
            let staticStops = recorded.calls.map { call -> StopTimeEntry in
                let stopID: String
                if call.stopRef.hasPrefix("STIF:StopPoint:Q:") {
                    stopID = "IDFM:" + call.stopRef.dropFirst("STIF:StopPoint:Q:".count).dropLast()
                } else {
                    stopID = "IDFM:monomodalStopPlace:" + call.stopRef.dropFirst("STIF:StopArea:SP:".count).dropLast()
                }
                return StopTimeEntry(stopId: stopID, arrivalTime: nil,
                    departureTime: clock.string(from: call.expectedDeparture!.addingTimeInterval(-120)),
                    stopSequence: call.order, stops: nil)
            }
            let mapped = IDFMPublishedGTFSRealtime.map(snapshot: recorded, routeId: recordedRoute,
                scheduledStopTimesByTripId: [recordedTrip: staticStops], serviceDate: capturedDay, at: capturedAt)
            check(mapped[recordedTrip]?.delayByStopSequence.count == 3
                && mapped[recordedTrip]?.delayByStopSequence.values.allSatisfy { $0 == 2 } == true,
                "Recorded \(sample["mode"]!) forecasts join their exact official trip and stops")
        }

        // Real N12 regression: at 01:53 on 8 October, its 25:37 GTFS
        // departure belongs to the 7 October service, not the civil 8 October.
        // Both inputs were captured independently from the public endpoints.
        let nightURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/idfm-published-n12-overnight-2026-10-08.json")
        let night = try JSONSerialization.jsonObject(with: Data(contentsOf: nightURL)) as! [String: Any]
        let nightRoute = night["routeId"] as! String, nightTrip = night["tripId"] as! String
        let nightNow = iso((night["provenance"] as! [String: Any])["capturedAt"] as! String)
        let nightData = try JSONSerialization.data(withJSONObject: night["envelope"]!)
        let nightSnapshot = try IDFMGTFSParser.snapshot(data: nightData, routeId: nightRoute, now: nightNow)
        let nightStops = (night["stopTimes"] as! [[String: Any]]).map { row in
            StopTimeEntry(stopId: row["stop_id"] as? String, arrivalTime: row["arrival_time"] as? String,
                departureTime: row["departure_time"] as? String, stopSequence: row["stop_sequence"] as? Int, stops: nil)
        }
        let nightMatch = IDFMPublishedGTFSRealtime.map(snapshot: nightSnapshot, routeId: nightRoute,
            scheduledStopTimesByTripId: [nightTrip: nightStops], serviceDate: selected("2026-10-07"), at: nightNow)[nightTrip]
        check(nightSnapshot.calls.count == 46 && nightMatch?.delayByStopSequence.count == 46,
              "Recorded N12: all 46 exact stop forecasts join the actual previous-day operating service")
        check(nightMatch?.delayByStopSequence[10] == 8 && nightMatch?.delayByStopSequence[11] == 8,
              "Recorded N12 delay is measured against raw 25-hour GTFS clocks, not civil-day modulo clocks")
        check(IDFMPublishedGTFSRealtime.map(snapshot: nightSnapshot, routeId: nightRoute,
            scheduledStopTimesByTripId: [nightTrip: nightStops], serviceDate: selected("2026-10-08"), at: nightNow).isEmpty,
              "N12 tomorrow's identical trip ID cannot inherit this night's realtime")
        check(IDFMPublishedGTFSRealtime.map(snapshot: nightSnapshot, routeId: nightRoute,
            scheduledStopTimesByTripId: [nightTrip: nightStops], serviceDate: selected("2026-10-07"),
            at: nightSnapshot.expiresAt).isEmpty, "Recorded N12 online status expires with the source response")

        let requests = Requests(), snapshot = envelope([call()])
        let adapter = IDFMPublishedGTFSRealtime(now: { now }, line: { id in
            await requests.line(id); return snapshot
        }, route: { _, id in await requests.trip(id); return route })
        let direct = await adapter.snapshots(networkId: "IDFM", routeId: route,
            scheduledStopTimesByTripId: [trip:[stop()]], serviceDate: date, serviceTimeZone: "Europe/Paris")
        check(direct[trip]?.delayByStopSequence[0] == 0, "The live adapter exposes the exact dated forecast")
        check(await requests.trips.isEmpty, "A known route avoids metadata requests")
        let discovered = await adapter.snapshots(networkId: "IDFM", scheduledStopTimesByTripId: [trip:[stop()]], serviceDate: date)
        let trips = await requests.trips
        check(discovered[trip] != nil && trips == [trip], "Route discovery uses the exact VPS trip ID")
        var statusOnlyResponse = envelope([])
        statusOnlyResponse.gtfsSkippedStops = [skip()]
        let statusSnapshot = statusOnlyResponse
        let statusAdapter = IDFMPublishedGTFSRealtime(now: { now }, line: { _ in statusSnapshot }, route: { _, _ in route })
        let boardStatus = await statusAdapter.snapshots(networkId: "IDFM",
            scheduledStopTimesByTripId: [trip: [stop()]], serviceDate: date, serviceTimeZone: "Europe/Paris")
        check(boardStatus[trip]?.isStopSkipped(stopId: "IDFM:1", stopSequence: 0, strictIdentifiers: true) == true,
              "The complete stop-board adapter returns a suppression even when the line has no forecast calls")
        check(boardStatus[trip]?.delayByStopSequence.isEmpty == true && boardStatus[trip]?.expiresAt == statusSnapshot.expiresAt,
              "Stop-board route discovery retains the status-only expiry without fabricating a forecast")
        for (network, day, zone) in [("other", Optional(date), Optional("Europe/Paris")),
                                    ("IDFM", nil, nil), ("IDFM", Optional(date), Optional("UTC"))] {
            let empty = await adapter.snapshots(networkId: network, routeId: route,
                scheduledStopTimesByTripId: [trip:[stop()]], serviceDate: day, serviceTimeZone: zone)
            check(empty.isEmpty, "Missing/foreign date or network cannot trigger speculative realtime")
        }
        let unavailable = IDFMPublishedGTFSRealtime(now: { now }, line: { _ in throw URLError(.timedOut) }, route: { _,_ in route })
        check(await unavailable.snapshots(networkId: "IDFM", routeId: route,
            scheduledStopTimesByTripId: [trip:[stop()]], serviceDate: date).isEmpty,
              "A realtime outage produces no substitute timetable or Cityway request")

        let storedTrip = "idfm-gtfs|2026-10-07|" + trip
        let storedStart = "idfm-stop|STIF:StopPoint:Q:1:|0"
        let storedEnd = "idfm-stop|STIF:StopPoint:Q:1:|2"
        check(IDFMPublishedGTFSIdentity.trip(storedTrip)?.tripId == trip
            && IDFMPublishedGTFSIdentity.trip(storedTrip)?.serviceDay == "2026-10-07",
              "An older native favorite carries a reversible official ID and its service day")
        check(IDFMPublishedGTFSIdentity.stop(storedStart) == .init(stopId: "IDFM:1", sequence: 0),
              "A wrapped stop preserves its exact zero-based GTFS sequence")
        check(IDFMPublishedGTFSIdentity.stop("idfm-stop|STIF:StopArea:SP:43169:|7") == .init(stopId: "IDFM:monomodalStopPlace:43169", sequence: 7),
              "Official station identities remain distinct from quays")
        for invalid in ["123456", "gtfs:" + trip, "idfm-gtfs|2026-02-30|" + trip, "idfm-gtfs|2026-10-07|" + trip + "|extra"] {
            check(IDFMPublishedGTFSIdentity.trip(invalid) == nil, "Unknown legacy trip identities are never guessed: \(invalid)")
        }
        for invalid in ["1234", "idfm-stop|STIF:StopPoint:Q:1:|01", "idfm-stop|STIF:StopPoint:Q:1:|-1", "idfm-stop|STIF:StopPoint:Q:1:|1000000"] {
            check(IDFMPublishedGTFSIdentity.stop(invalid) == nil, "Invalid or numeric legacy stop identity remains unresolved")
        }
        let loopRows = [stop(), stop("IDFM:2", sequence: 1, clock: "14:02:00"), stop(sequence: 2, clock: "14:05:00")]
        await GTFSAppDataService.shared.configure(trip: .init(tripId: trip, routeId: route, tripHeadsign: "EADO", tripDisplayHeadsign: "Aéroport Charles de Gaulle 2"), stops: loopRows)
        let favorite = FavoriteTrip(networkId: "IDFM", tripId: storedTrip, routeId: route,
            departureStopId: storedStart, arrivalStopId: storedEnd)
        let detail = await PublishedFavoriteHarness.fetchPublishedGTFSDetail(for: favorite, date: date,
            route: BusRoute(networkId: "IDFM", routeId: route))
        check(detail.headsign == "Aéroport Charles de Gaulle 2", "Existing favorites refresh their destination without exposing a mission code")
        check(detail.gtfsScheduleConfirmed == true && detail.resolvedTripId == trip,
              "The actual favorites hydrator uses a wrapped favorite's exact published course")
        check(detail.departureStopSequence == 0 && detail.arrivalStopSequence == 2
            && detail.departureTime == "14:00:00" && detail.arrivalTime == "14:05:00",
              "Saved visit sequences disambiguate a loop without guessing from old expected clocks")
        check(detail.resolvedDepartureStopId == "IDFM:1" && detail.resolvedArrivalStopId == "IDFM:1"
            && favorite.tripId == storedTrip && favorite.departureStopId == storedStart,
              "Only request identities unwrap; persisted favorites and alert preferences are unchanged")
        let hydratedCalls = await GTFSAppDataService.shared.calls
        check(hydratedCalls.filter { $0.hasPrefix("trip:") || $0.hasPrefix("service:") || $0.hasPrefix("stops:") }
            .allSatisfy { $0.hasSuffix(trip) }, "No wrapper or numeric Cityway identity reaches the VPS")
        await GTFSAppDataService.shared.configure(trip: .init(tripId: trip, routeId: route), stops: loopRows)
        let legacyFavorite = FavoriteTrip(networkId: "IDFM", tripId: "123456", routeId: route,
            departureStopId: "1", arrivalStopId: "2", scheduledDepartureTime: "14:00:00", scheduledArrivalTime: "14:05:00")
        let saved = await PublishedFavoriteHarness.fetchPublishedGTFSDetail(for: legacyFavorite, date: date, route: nil)
        check(saved.gtfsScheduleConfirmed == false && saved.departureTime == "14:00:00"
            && saved.arrivalTime == "14:05:00" && saved.scheduleNotice?.contains("ancien identifiant") == true,
              "Unmappable numeric favorites retain saved times with an explicit notice")
        check(await GTFSAppDataService.shared.calls.isEmpty, "Numeric legacy favorites never trigger an old static provider or a guessed VPS lookup")
        let wrongDay = await PublishedFavoriteHarness.fetchPublishedGTFSDetail(for: favorite, date: selected("2026-10-08"), route: nil)
        check(wrongDay.gtfsScheduleConfirmed == false && wrongDay.scheduleNotice == "Trajet enregistré pour le 2026-10-07.",
              "A dated native favorite cannot silently move to tomorrow's same trip ID")
        var seed = TimelineSnapshotHarness(currentTripId: trip, tripSourceSnapshot: (trip,"2026-10-07",dwell),
            selectedDate: date, now: now, realtimeStopDelaysBySequence: [0:2])
        check(seed.currentTripRealtimeSnapshot?.arrivalDelayByStopSequence[0] == 1
            && seed.currentTripRealtimeSnapshot?.expiresAt == dwell.expiresAt,
              "The generic timeline's actual snapshot seed preserves arrival and expiry")
        seed.now = now.addingTimeInterval(60)
        check(seed.currentTripRealtimeSnapshot == nil, "An expired snapshot seed cannot reappear as unbounded delay dictionaries")
        seed.now = now; seed.selectedDate = selected("2026-10-08")
        check(seed.currentTripRealtimeSnapshot == nil, "Changing day cannot transfer a current forecast to another service")
        seed.selectedOperatingDate = selected("2026-10-07")
        check(seed.currentTripRealtimeSnapshot != nil,
              "After midnight the displayed civil day can differ while the exact operating-day forecast stays bound")
        seed.selectedOperatingDate = selected("2026-10-08")
        check(seed.currentTripRealtimeSnapshot == nil, "Selecting the next operating-day occurrence cannot reuse its predecessor's realtime")
        seed.selectedOperatingDate = nil
        seed.selectedDate = date; seed.currentTripId = "IDFM:other"
        check(seed.currentTripRealtimeSnapshot == nil, "Changing trip cannot inherit another course's realtime seed")
        seed.currentTripId = trip
        seed.applyPublishedIDFMRealtime(dwell, tripId: trip, serviceDate: date)
        check(seed.realtimeDelay(for: stop()) == 2 && seed.stopOnlyDelayMinutes(stop()) == 2,
              "The actual timetable getters use the exact forecast without raising it to a GPS/time floor")
        seed.now = now.addingTimeInterval(60)
        check(seed.realtimeDelay(for: stop()) == nil && seed.stopOnlyDelayMinutes(stop()) == 0,
              "Both timetable delay getters expire while old dictionaries are still present")
        seed.now = now
        seed.applyPublishedIDFMRealtime(nil, tripId: trip, serviceDate: date)
        check(seed.realtimeStopDelaysBySequence.isEmpty && seed.realtimeStopDelaysByStopId.isEmpty
            && seed.currentTripRealtimeSnapshot == nil && seed.realtimeDelay(for: stop()) == nil,
              "A missing refresh clears IDFM forecasts instead of merging or retaining old delays")
        seed.applyPublishedIDFMRealtime(dwell, tripId: trip, serviceDate: date)
        let partial = map([call(stop: "2", sequence: 1, minutes: 3)], stops: [stop(), stop("IDFM:2", sequence: 1)])!
        seed.applyPublishedIDFMRealtime(partial, tripId: trip, serviceDate: date)
        check(seed.realtimeDelay(for: stop()) == nil && seed.stopOnlyDelayMinutes(stop()) == 0
            && seed.realtimeStopDelaysBySequence[0] == nil && seed.realtimeStopDelaysByStopId["IDFM:1"] == nil,
              "A partial refresh removes a previous visit's forecast rather than propagating another visit's delay")
        check(seed.realtimeDelay(for: stop("IDFM:2", sequence: 1)) == 3,
              "The newly published visit remains predicted after replacing the previous board")
        seed.applyPublishedIDFMRealtime(zero, tripId: trip, serviceDate: date)
        check(seed.realtimeDelay(for: stop()) == 0, "Official zero remains realtime after the exact replacement")
        seed.isCurrentTripManuallyDelayed = true; seed.currentTripDelay = 7
        seed.now = now.addingTimeInterval(60)
        check(seed.realtimeDelay(for: stop()) == 7 && seed.stopOnlyDelayMinutes(stop()) == 7,
              "Manual delays still override IDFM and remain effective when its forecast expires")
        seed.isCurrentTripManuallyDelayed = false
        seed.applyPublishedIDFMRealtime(zero, tripId: trip, serviceDate: date)
        check(seed.realtimeStopDelaysBySequence.isEmpty && seed.currentTripRealtimeSnapshot == nil,
              "An already expired refresh is cleared at publication time")
        seed.now = now; seed.applyPublishedIDFMRealtime(zero, tripId: trip, serviceDate: date)
        seed.selectedDate = selected("2026-10-08")
        check(seed.realtimeDelay(for: stop()) == nil && seed.stopOnlyDelayMinutes(stop()) == 0,
              "Direct timetable delay reads cannot leak a previous service day's prediction")
        var freshSeed = dwell; freshSeed.observedAt = Date().addingTimeInterval(-1); freshSeed.expiresAt = Date().addingTimeInterval(60)
        let cleaned = RouteMapSnapshotHarness.sanitizedRealtime(freshSeed, stops: [VehicleStopRow()])
        check(cleaned?.arrivalDelayByStopSequence == dwell.arrivalDelayByStopSequence
            && cleaned?.expiresAt == freshSeed.expiresAt && TripRealtimeDelaySanitizer.vehicleCalls == 0,
              "The map keeps exact IDFM forecasts without invoking a legacy interpolator")
        freshSeed.expiresAt = Date().addingTimeInterval(-1)
        check(RouteMapSnapshotHarness.sanitizedRealtime(freshSeed, stops: [VehicleStopRow()]) == nil,
              "The map discards expired IDFM metadata before display")
        print("IDFM published GTFS realtime: \(checks) checks passed")
    }
}

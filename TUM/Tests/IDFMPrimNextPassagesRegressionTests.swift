import Foundation

@main private struct Tests {
    static func main() throws {
        var checks = 0
        func require(_ condition: Bool, _ reason: String) { precondition(condition, reason); checks += 1 }
        let now = IDFMPrimParser.date("2026-09-27T13:17:15Z")!
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/prim-metro2-line-2026-09-27.json")
        let real = try IDFMPrimParser.snapshot(data: Data(contentsOf: fixture), now: now)
        let metro = IDFMPrimNextPassages.calls(snapshot: real, routeId: "IDFM:C01372", citywayStopCode: "IDFM:22118", at: now)
        require(metro.count == 3 && metro.allSatisfy { $0.aimedArrival == nil && $0.aimedDeparture == nil },
                "The real M2 expected-only data yields three next departures without a theoretical course match")
        require(metro.compactMap(\.expectedDeparture) == ["2026-09-27T13:21:50.128Z", "2026-09-27T13:23:52.461Z", "2026-09-27T13:27:50.128Z"].map { IDFMPrimParser.date($0)! },
                "Sort the exact future departures at the requested quay, excluding its already-passed fourth departure")
        require(metro.allSatisfy { $0.destination == "Porte Dauphine (Maréchal de Lattre de Tassigny)" && $0.directionRef == "Aller" },
                "Preserve the operator destination and opaque direction rather than guessing a Cityway direction number")
        let stopsURL = fixture.deletingLastPathComponent().appendingPathComponent("cityway-metro2-next-passage-stops.json")
        let realStops = try JSONSerialization.jsonObject(with: Data(contentsOf: stopsURL)) as! [[String: Any]]
        for stop in realStops {
            let code = stop["code"] as! String
            let passages = IDFMPrimNextPassages.calls(snapshot: real, routeId: "IDFM:C01372", citywayStopCode: code, at: now)
            require(!passages.isEmpty && passages.allSatisfy { $0.matchingStopRefs.contains(IDFMPrimIdentity.stopRef(citywayStopCode: code)!) },
                    "The actual Cityway M2 Nation/Jaures stop Code selects its exact PRIM platform, without the physical integer or stop-name matching")
        }
        require(IDFMPrimNextPassages.calls(snapshot: real, routeId: "IDFM:C01371", citywayStopCode: "IDFM:22118", at: now).isEmpty,
                "A different metro line never borrows predictions at the same stop")
        let oldAtQuay = real.calls.filter { ($0.expectedDeparture ?? .distantFuture) < now }
        require(!oldAtQuay.isEmpty, "The captured M2 sample retains the real old at-quay anomaly")
        for call in oldAtQuay {
            let code = "IDFM:" + call.stopRef.dropFirst("STIF:StopPoint:Q:".count).dropLast()
            require(!IDFMPrimNextPassages.calls(snapshot: real, routeId: "IDFM:C01372", citywayStopCode: code, at: now, limit: 100).contains { $0.id == call.id },
                    "A fresh group RecordedAt cannot revive an old passage, even when the raw API says metro at platform")
        }

        func make(_ id: String, expected: Double? = 60, recorded: Double? = -1,
                  stop: String = "STIF:StopPoint:Q:22118:", line: String = "STIF:Line::C01372:",
                  destination: String = "Terminus") -> IDFMPrimCall {
            IDFMPrimCall(id: id, journeyRef: "RATP-technical-counter", lineRef: line,
                         stopRef: stop, stopName: "Station", destination: destination,
                         sourceRecordedAt: recorded.map { now.addingTimeInterval($0) },
                         expectedDeparture: expected.map { now.addingTimeInterval($0) })
        }
        func result(_ values: [IDFMPrimCall], code: String? = "IDFM:22118", route: String = "IDFM:C01372",
                    fetched: Double = 0, expires: Double = 60, limit: Int = 3) -> [IDFMPrimCall] {
            IDFMPrimNextPassages.calls(snapshot: IDFMPrimSnapshot(calls: values, fetchedAt: now.addingTimeInterval(fetched),
                expiresAt: now.addingTimeInterval(expires)), routeId: route, citywayStopCode: code, at: now, limit: limit)
        }
        let first = make("first")
        require(IDFMPrimNextPassages.calls(snapshot: nil, routeId: "IDFM:C01372", citywayStopCode: "IDFM:22118", at: now).isEmpty,
                "A missing snapshot has no invented next departure")
        for code in [nil, "", "22118", "IDFM:monomodalStopPlace:", "IDFM:22118&stop=other"] as [String?] {
            require(result([first], code: code).isEmpty, "Require an exact official stop identity, not a display name or numeric Cityway id")
        }
        require(result([first], route: "2").isEmpty && result([first], route: "IDFM:C01371").isEmpty,
                "Display line numbers and other valid lines cannot select this prediction")
        require(result([make("other-quay", stop: "STIF:StopPoint:Q:22119:")]).isEmpty,
                "The opposite platform remains separate even with the same station label")
        var area = make("area", stop: "STIF:StopArea:SP:43169:")
        area.expectedQuayRef = "STIF:StopPoint:Q:22118:"
        require(result([area]).count == 1 && result([area], code: "IDFM:monomodalStopPlace:43169").count == 1,
                "Accept only the area or quay alias explicitly published by the call")
        area.aimedQuayRef = "STIF:StopPoint:Q:999:"
        require(result([area]).isEmpty, "A platform change does not silently overwrite the matching planned quay")
        require(result([first], expires: 0).isEmpty && result([first], fetched: 2).isEmpty
                && result([first], fetched: -121).isEmpty, "Enforce expiry and proxy collection freshness")
        require(result([make("stale", recorded: -121), make("future", recorded: 0.001), make("missing", recorded: nil)]).isEmpty,
                "Reject stale, future and absent source timestamps independently from the proxy")
        var unmonitored = first; unmonitored.monitored = false
        require(result([unmonitored]).isEmpty, "Unmonitored calls are not realtime predictions")
        var noExpected = make("no-expected", expected: nil)
        noExpected.aimedDeparture = now.addingTimeInterval(60)
        require(result([noExpected]).isEmpty, "Aimed time is never promoted to an expected next passage")
        var arrivalOnly = make("arrival", expected: nil)
        arrivalOnly.expectedArrival = now.addingTimeInterval(10)
        require(result([arrivalOnly]).first?.expectedArrival == arrivalOnly.expectedArrival,
                "An explicit expected arrival remains available when no departure estimate exists")
        require(result([make("past", expected: -0.001), make("now", expected: 0)]).map(\.id) == ["now"],
                "The boundary is now exactly; no past at-quay grace interval is introduced")
        var cancelled = first; cancelled.isCancelled = true
        require(result([cancelled]).first?.isCancelled == true, "Retain an explicit future cancellation so the UI can label it cancelled")
        cancelled.expectedDeparture = nil
        cancelled.aimedDeparture = now.addingTimeInterval(60)
        require(result([cancelled]).isEmpty, "Cancellation alone does not manufacture an expected countdown")
        require(result([first, first, first]).count == 1, "Identical copies of an id appear once")
        var newer = first; newer.sourceRecordedAt = now; newer.expectedDeparture = now.addingTimeInterval(90)
        require(result([first, newer]).first == newer, "Prefer the newest source observation for an identical id")
        newer.expectedDeparture = now.addingTimeInterval(-1)
        require(result([first, newer]).isEmpty, "A newer passed departure suppresses its older still-future copy")
        newer.expectedDeparture = now.addingTimeInterval(90)
        newer.monitored = false
        require(result([first, newer]).isEmpty, "A newer unmonitored copy cannot revive an older still-monitored prediction")
        var conflict = first; conflict.expectedDeparture = now.addingTimeInterval(90)
        require(result([first, conflict]).isEmpty, "Equal-age contradictory copies are ambiguous and discarded")
        let sort = [make("z", expected: 30, destination: "B"), make("b", expected: 30, destination: "A"),
                    make("a", expected: 30, destination: "A"), make("earlier", expected: 10)]
        require(result(sort).map(\.id) == ["earlier", "a", "b"], "Sort by expected time, untouched destination, then stable id before limiting")
        require(result(sort, limit: 1).count == 1 && result(sort, limit: 10).count == 4
                && result(sort, limit: 0).isEmpty && result(sort, limit: -1).isEmpty, "Respect positive limits and return nothing for nonpositive limits")
        let oppositeOpaqueDirections = ["Aller", "Retour"].enumerated().map { index, direction -> IDFMPrimCall in
            var call = make("direction\(index)"); call.directionRef = direction; return call
        }
        require(result(oppositeOpaqueDirections).count == 2, "DirectionRef never substitutes an arbitrary route or platform match")
        print("IDFM next passages: \(checks) regression checks passed")
    }
}

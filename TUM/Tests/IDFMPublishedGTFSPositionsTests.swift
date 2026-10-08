import Foundation
import CoreLocation

private typealias Engine = IDFMPublishedGTFSPositions
private let route = "IDFM:C00001"
private let now = ISO8601DateFormatter().date(from: "2026-10-07T10:05:00Z")!
private let day = "2026-10-07"
private func selected(_ raw: String = day) -> Date { Engine.serviceDate(raw)! }
private func stop(_ sequence: Int, _ id: String, _ clock: String, _ longitude: Double) -> StopTimeEntry {
    StopTimeEntry(stopId: id, arrivalTime: clock, departureTime: clock, stopSequence: sequence,
        stops: StopInfo(stopId: id, stopName: id, city: nil, stopDesc: nil, stopLat: 48.85, stopLon: longitude))
}
private let stops = [stop(0, "IDFM:001", "12:00:00", 2.3), stop(10, "IDFM:002", "12:10:00", 2.31)]
private func call(_ id: String, stop row: StopTimeEntry, day: String = day, reference: Date = now) -> IDFMPrimCall {
    let date = GTFSAppSource.dateFromGTFS(row.departureTime!, on: selected(day))!
    return IDFMPrimCall(id: "\(id)|\(row.stopSequence!)", journeyRef: "gtfs:\(id)", lineRef: "STIF:Line::C00001:",
        stopRef: IDFMPrimIdentity.stopRef(citywayStopCode: row.stopId)!, stopName: row.stopId!, destination: "Terminus",
        expectedArrival: date, expectedDeparture: date, monitored: true, order: row.stopSequence,
        source: .idfmGTFS, collectionFetchedAt: reference.addingTimeInterval(-5), collectionExpiresAt: reference.addingTimeInterval(55),
        feedTimestamp: reference.addingTimeInterval(-20), serviceDay: day, isPriorAnchor: date <= reference)
}
private func snapshot(_ calls: [IDFMPrimCall], at reference: Date = now) -> IDFMPrimSnapshot {
    IDFMPrimSnapshot(calls: calls, fetchedAt: reference.addingTimeInterval(-5), expiresAt: reference.addingTimeInterval(55))
}
private func course(_ rows: [StopTimeEntry] = stops) -> Engine.Course {
    let calls = rows.map { call("IDFM:trip", stop: $0) }
    return Engine.course(tripId: "IDFM:trip", serviceDate: selected(), stops: rows, calls: calls, snapshot: snapshot(calls))!
}
private actor Requests {
    var lineCount = 0, calendars: [String] = [], tripIDs: [String] = [], active = 0, peak = 0, manifests = 0
    func didLine() { lineCount += 1 }
    func didCalendar(_ date: Date) { calendars.append(GTFSAppSource.serviceDateString(on: date)) }
    func didTrip(_ id: String) async {
        tripIDs.append(id); active += 1; peak = max(active, peak)
        try? await Task.sleep(nanoseconds: 2_000_000)
        active -= 1
    }
    func version(changes: Bool) -> Engine.Manifest {
        manifests += 1
        return Engine.Manifest(version: changes && manifests > 1 ? "v2" : "v1", timezone: "Europe/Paris")
    }
    func counts() -> (Int, [String], [String], Int) { (lineCount, calendars, tripIDs, peak) }
}

@main private enum Tests {
    static var checks = 0
    static func check(_ condition: Bool, _ message: String) { checks += 1; precondition(condition, message) }
    static func main() async throws {
        let current = course()
        let progress = Engine.progress(course: current, manual: .init(), at: now)!
        check(progress.position.basis == .primForecast, "Forecast basis retained")
        check((0.49...0.53).contains(progress.position.fraction), "Current segment has advancing fractional progress")
        let vehicle = Engine.vehicle(progress: progress, shapes: [], tripId: current.tripId, routeId: route)!
        check(vehicle.isApproximate && vehicle.vehicleId == "approx_IDFM:trip", "Estimate is never GPS")
        check(vehicle.tripId == "IDFM:trip" && vehicle.stopSequence == 10 && vehicle.stopId == "IDFM:002", "Raw trip and next occurrence retained")
        check(vehicle.latitude == 48.85 && (2.304...2.306).contains(vehicle.longitude!), "Shape fallback interpolates the validated course")
        check(vehicle.timestamp == String(Int(now.addingTimeInterval(-20).timeIntervalSince1970)), "Feed age is never reset to device now")
        check(vehicle.gtfsServiceDay == "2026-10-07", "The position carries its verified operating day, separately from the reused trip ID")
        check(Engine.progress(course: current, manual: .init(), at: now.addingTimeInterval(60)) == nil, "Expired RT removes estimate")
        check(Engine.progress(course: current, manual: .init(cancelled: true), at: now) == nil, "Manual cancellation removes estimate")
        check(Engine.progress(course: current, manual: .init(delayMinutes: 10), at: now) == nil, "Manual late start does not create a future bus")
        check(Engine.progress(course: current, manual: .init(delayMinutes: -10), at: now) == nil, "Completed course never lingers at terminal")
        check(Engine.progress(course: current, manual: .init(delayMinutes: 0), at: now)?.position.fraction == 0.5, "Explicit zero manual delay overrides forecasts")
        check(Engine.progress(course: current, manual: .init(departureStopId: "IDFM:002"), at: now) == nil, "Exceptional origin clips earlier movement")
        check(Engine.progress(course: current, manual: .init(terminusStopId: "IDFM:001"), at: now) == nil, "Exceptional terminus clips later movement")
        check(Engine.progress(course: current, manual: .init(suppressed: [.init(stopId: "IDFM:002", sequence: 10)]), at: now) == nil, "Suppression removes exact occurrence")
        check(Engine.progress(course: current, manual: .init(suppressed: [.init(stopId: "002", sequence: 10)]), at: now) != nil, "No suffix suppression")
        let afterSkipped = stop(20, "IDFM:003", "12:20:00", 2.32)
        let throughRows = stops + [afterSkipped]
        let throughCalls = [call("IDFM:trip", stop: stops[0]), call("IDFM:trip", stop: afterSkipped)]
        var closureSnapshot = snapshot(throughCalls)
        closureSnapshot.gtfsSkippedStops = [.init(id: "closed-visit", journeyRef: "gtfs:IDFM:trip", lineRef: "STIF:Line::C00001:",
            stopRef: "STIF:StopPoint:Q:002:", serviceDay: day, order: 10,
            fetchedAt: now.addingTimeInterval(-5), feedTimestamp: now.addingTimeInterval(-20), expiresAt: now.addingTimeInterval(55))]
        let closureCourse = Engine.course(tripId: "IDFM:trip", serviceDate: selected(), stops: throughRows,
            calls: throughCalls, snapshot: closureSnapshot)!
        let closureProgress = Engine.progress(course: closureCourse, manual: .init(), at: now)!
        check(closureProgress.stops.compactMap(\.stopSequence) == [0, 20] && closureProgress.geometryStops.count == 3,
              "An explicitly skipped visit does not become an estimated vehicle stop; its shape geometry remains intact")
        check(closureProgress.geometryIndices == [0, 2], "Skipped visits preserve exact geometry occurrence offsets")
        check(Engine.progress(course: closureCourse, manual: .init(), at: now.addingTimeInterval(55)) == nil,
              "A stale closure cannot keep a forecast-backed vehicle position alive")
        let loop = course([stops[0], stops[1], stop(11, "IDFM:001", "12:20:00", 2.3)])
        check(Engine.progress(course: loop, manual: .init(terminusStopId: "IDFM:001"), at: now) == nil, "Ambiguous loop terminus cannot be guessed")
        let cleanLoop = Engine.progress(course: loop, manual: .init(suppressed: [.init(stopId: "IDFM:001", sequence: 11)]), at: now)
        check(cleanLoop?.stops.count == 2, "Repeated stop suppression keeps the earlier occurrence")
        check(cleanLoop?.geometryIndices == [0, 1] && cleanLoop?.geometryStops.count == 3, "Suppression retains full-course geometry and exact occurrence offsets")
        check(Engine.serviceDate("2026-02-30") == nil && Engine.serviceDate("2026-2-03") == nil, "Invalid service day rejected")

        var wrong = call("IDFM:trip", stop: stops[1]); wrong.order = 0
        check(Engine.course(tripId: "IDFM:trip", serviceDate: selected(), stops: stops, calls: [wrong], snapshot: snapshot([wrong])) == nil, "Exact sequence and stop reference both required")
        check(Engine.course(tripId: "IDFM:other", serviceDate: selected(), stops: stops, calls: current.snapshot.calls, snapshot: current.snapshot) == nil, "Exact course identity required")
        var conflict = current.snapshot.calls[0]; conflict.expectedDeparture = now
        check(Engine.course(tripId: "IDFM:trip", serviceDate: selected(), stops: stops, calls: current.snapshot.calls + [conflict], snapshot: current.snapshot) == nil, "Conflicting duplicate visit rejected")
        let futureRows = [stop(0, "IDFM:001", "12:10:00", 2.3), stop(10, "IDFM:002", "12:20:00", 2.31)]
        check(Engine.progress(course: course(futureRows), manual: .init(), at: now) == nil, "Forecasts before origin departure do not create position")

        let overnightNow = ISO8601DateFormatter().date(from: "2026-10-07T23:05:00Z")!
        let overnightStops = [stop(0, "IDFM:001", "25:00:00", 2.3), stop(1, "IDFM:002", "25:10:00", 2.31)]
        let overnightCalls = overnightStops.map { call("IDFM:night", stop: $0, reference: overnightNow) }
        let overnight = Engine.course(tripId: "IDFM:night", serviceDate: selected(), stops: overnightStops,
            calls: overnightCalls, snapshot: snapshot(overnightCalls, at: overnightNow))!
        check(Engine.progress(course: overnight, manual: .init(), at: overnightNow) != nil, "25-hour movement keeps producer service day across midnight")

        let ids = (0..<45).map { "IDFM:trip:\($0)" }
        let allCalls = ids.flatMap { id in stops.map { call(id, stop: $0) } }
        let requests = Requests()
        let loader = Engine(now: { now }, line: { _ in await requests.didLine(); return snapshot(allCalls) },
            manifest: { await requests.version(changes: false) },
            trip: { id in await requests.didTrip(id); return .init(routeId: route, stops: stops) },
            calendar: { _, date in await requests.didCalendar(date); return Set(ids) })
        async let first = loader.courses(routeId: route)
        async let second = loader.courses(routeId: route)
        let batches = try await [first, second]
        let counts = await requests.counts()
        check(batches.allSatisfy { $0.courses.count == 40 }, "Forty-trip shortlist cap")
        check(counts.0 == 1 && counts.1 == [day] && counts.2.count == 40, "Concurrent callers share one line and grouped calendar preparation")
        check(counts.3 <= 4 && counts.3 > 1, "Static lookups concurrency stays bounded at four")
        var dwell = call("IDFM:dwell", stop: stops[1])
        dwell.expectedArrival = now.addingTimeInterval(-60)
        dwell.expectedDeparture = now.addingTimeInterval(300)
        let dwellSnapshot = snapshot([dwell])
        let dwelling = Engine(now: { now }, line: { _ in dwellSnapshot },
            manifest: { .init(version: "v1", timezone: "Europe/Paris") },
            trip: { _ in .init(routeId: route, stops: stops) }, calendar: { _, _ in ["IDFM:dwell"] })
        check(try await dwelling.courses(routeId: route).courses.count == 1,
            "An arrived train with its only remaining departure still in the future stays shortlisted")
        let inactiveRequests = Requests()
        let inactive = Engine(now: { now }, line: { _ in snapshot(allCalls) },
            manifest: { await inactiveRequests.version(changes: false) },
            trip: { id in await inactiveRequests.didTrip(id); return .init(routeId: route, stops: stops) },
            calendar: { _, _ in [] })
        check(try await inactive.courses(routeId: route).courses.isEmpty, "Inactive service omitted")
        check(await inactiveRequests.counts().2.isEmpty, "Inactive courses never load static trip details")
        let changedRequests = Requests()
        let changed = Engine(now: { now }, line: { _ in snapshot(allCalls) },
            manifest: { await changedRequests.version(changes: true) },
            trip: { _ in .init(routeId: route, stops: stops) }, calendar: { _, _ in Set(ids) })
        do { _ = try await changed.courses(routeId: route, maxTrips: 1); preconditionFailure("Mixed version must throw") }
        catch GTFSAppDataError.inconsistentData { checks += 1 }
        print("IDFM published positions: \(checks) checks PASS")
    }
}

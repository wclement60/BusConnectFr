import Foundation
import CoreLocation

/// One bounded line of forecast-backed estimates. The static geometry and
/// service calendar come exclusively from the published GTFS snapshot.
actor IDFMPublishedGTFSPositions {
    static let shared = IDFMPublishedGTFSPositions()
    struct Manifest { let version: String; let timezone: String }
    struct Trip { let routeId: String; let stops: [StopTimeEntry] }
    struct Course {
        let tripId: String
        let serviceDate: Date
        let stops: [StopTimeEntry]
        let calls: [Int: IDFMPrimCall]
        let snapshot: IDFMPrimSnapshot
        var skippedStops: [IDFMPrimSnapshot.GTFSSkippedStop] = []
    }
    struct Batch { let version: String; let courses: [Course] }
    typealias LineLoader = @Sendable (String) async throws -> IDFMPrimSnapshot
    typealias ManifestLoader = @Sendable () async throws -> Manifest
    typealias TripLoader = @Sendable (String) async throws -> Trip?
    typealias CalendarLoader = @Sendable (String, Date) async throws -> Set<String>

    private let line: LineLoader
    private let manifest: ManifestLoader
    private let trip: TripLoader
    private let calendar: CalendarLoader
    private let clock: @Sendable () -> Date
    private var pending: [String: Task<Batch, Error>] = [:]

    init(now: @escaping @Sendable () -> Date = { Date() },
         line: @escaping LineLoader = { try await IDFMGTFSService.shared.lineSnapshot(routeId: $0) },
         manifest: @escaping ManifestLoader = {
             let value = try await GTFSAppDataService.shared.manifest(networkId: "IDFM")
             return Manifest(version: value.version, timezone: value.timezone)
         },
         trip: @escaping TripLoader = { id in
             guard let row = try await GTFSAppDataService.shared.lookupTrip(networkId: "IDFM", tripId: id) else { return nil }
             return Trip(routeId: row.routeId,
                 stops: try await GTFSAppDataService.shared.tripStopTimes(networkId: "IDFM", tripId: id))
         },
         calendar: @escaping CalendarLoader = { route, day in
             Set(try await GTFSAppDataService.shared.trips(networkId: "IDFM", routeId: route, directionId: nil, date: day).map(\.tripId))
         }) {
        self.clock = now; self.line = line; self.manifest = manifest; self.trip = trip; self.calendar = calendar
    }

    /// Static transport owns versioned caches; the line provider owns its short
    /// RT cache. Concurrent callers here also share one bounded preparation.
    func courses(routeId: String, maxTrips: Int = 40) async throws -> Batch {
        guard IDFMPrimIdentity.lineRef(routeId: routeId) != nil, maxTrips > 0, !Task.isCancelled else {
            return Batch(version: "", courses: [])
        }
        let limit = min(maxTrips, 40), key = "\(routeId)|\(limit)"
        if let existing = pending[key] { return try await existing.value }
        guard pending.count < 4 else { throw GTFSAppDataError.excessiveData }
        let line = self.line, manifest = self.manifest, trip = self.trip, calendar = self.calendar, clock = self.clock
        let task = Task<Batch, Error> {
            let initial = try await manifest()
            guard initial.timezone == "Europe/Paris" else { throw GTFSAppDataError.inconsistentData }
            let snapshot = try await line(routeId)
            let now = clock()
            guard snapshot.isFresh(at: now), let lineRef = IDFMPrimIdentity.lineRef(routeId: routeId) else {
                return Batch(version: initial.version, courses: [])
            }
            let groups = Dictionary(grouping: snapshot.freshCalls(at: now).filter {
                $0.source == .idfmGTFS && $0.lineRef == lineRef && $0.journeyRef.hasPrefix("gtfs:IDFM:")
            }, by: \.journeyRef)
            let shortlist = groups.compactMap { journey, calls -> (String, Date, [IDFMPrimCall], Date)? in
                let days = Set(calls.compactMap(\.serviceDay))
                guard days.count == 1, let day = days.first, let date = Self.serviceDate(day),
                      calls.allSatisfy({ $0.serviceDay == day && $0.isCancelled != true }),
                      let next = calls.flatMap({ [$0.expectedArrival, $0.expectedDeparture].compactMap { $0 } })
                        .filter({ $0 >= now }).min() else { return nil }
                let id = String(journey.dropFirst(5))
                guard IDFMPublishedGTFSIdentity.trip(id)?.tripId == id else { return nil }
                // Wrong/future operating days never fan out into calendar reads.
                guard let base = GTFSAppSource.dateFromGTFS("00:00:00", on: date),
                      base >= now.addingTimeInterval(-3 * 86_400), base <= now.addingTimeInterval(86_400) else { return nil }
                return (id, date, calls, next)
            }.sorted { $0.3 == $1.3 ? $0.0 < $1.0 : $0.3 < $1.3 }.prefix(limit)
            let byDay = Dictionary(grouping: shortlist) { GTFSAppSource.serviceDateString(on: $0.1) }
            guard byDay.count <= 4 else { throw GTFSAppDataError.excessiveData }
            var candidates: [(String, Date, [IDFMPrimCall])] = []
            // One route calendar per declared service day, never one per bus.
            for day in byDay.keys.sorted() {
                try Task.checkCancellation()
                let rows = byDay[day]!
                let active = try await calendar(routeId, rows[0].1)
                candidates += rows.filter { active.contains($0.0) }.map { ($0.0, $0.1, $0.2) }
            }
            var courses: [Course] = []
            for start in stride(from: 0, to: candidates.count, by: 4) {
                try Task.checkCancellation()
                let batch = Array(candidates[start..<min(start + 4, candidates.count)])
                let loaded = try await withThrowingTaskGroup(of: Course?.self) { group in
                    for (id, day, calls) in batch {
                        group.addTask {
                            guard let data = try await trip(id), data.routeId == routeId else { return nil }
                            return Self.course(tripId: id, serviceDate: day, stops: data.stops, calls: calls, snapshot: snapshot)
                        }
                    }
                    var result: [Course] = []
                    for try await item in group { if let item { result.append(item) } }
                    return result
                }
                courses += loaded
            }
            guard try await manifest().version == initial.version else { throw GTFSAppDataError.inconsistentData }
            return Batch(version: initial.version, courses: courses.sorted { $0.tripId < $1.tripId })
        }
        pending[key] = task
        defer { pending[key] = nil }
        let result = try await task.value
        try Task.checkCancellation()
        return result
    }

    static func serviceDate(_ raw: String) -> Date? {
        let parts = raw.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              let date = Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: 12)),
              GTFSAppSource.serviceDateString(on: date) == raw else { return nil }
        return date
    }

    static func course(tripId: String, serviceDate: Date, stops: [StopTimeEntry],
                       calls: [IDFMPrimCall], snapshot: IDFMPrimSnapshot) -> Course? {
        guard (2...1000).contains(stops.count), !calls.isEmpty,
              stops.allSatisfy({ $0.stopId != nil && $0.stopSequence.map { (0..<1_000_000).contains($0) } == true }),
              Set(stops.compactMap(\.stopSequence)).count == stops.count else { return nil }
        let ordered = stops.sorted { $0.stopSequence! < $1.stopSequence! }
        let bySequence = Dictionary(uniqueKeysWithValues: ordered.map { ($0.stopSequence!, $0) })
        let day = GTFSAppSource.serviceDateString(on: serviceDate)
        var accepted: [Int: IDFMPrimCall] = [:]
        for call in Set(calls) {
            guard call.journeyRef == "gtfs:\(tripId)", call.serviceDay == day, call.isCancelled != true,
                  let sequence = call.order, let stop = bySequence[sequence],
                  IDFMPrimIdentity.stopRef(citywayStopCode: stop.stopId) == call.stopRef,
                  accepted[sequence + 1] == nil else { return nil }
            for (raw, expected) in [(stop.arrivalTime, call.expectedArrival), (stop.departureTime, call.expectedDeparture)] {
                if let expected {
                    guard let raw, let aimed = GTFSAppSource.dateFromGTFS(raw, on: serviceDate),
                          abs(expected.timeIntervalSince(aimed)) <= 7200 else { return nil }
                }
            }
            accepted[sequence + 1] = call
        }
        let lines = Set(calls.map(\.lineRef))
        let skipped = snapshot.gtfsSkippedStops.filter { status in
            guard lines.count == 1, lines.contains(status.lineRef),
                  status.journeyRef == "gtfs:\(tripId)", status.serviceDay == day,
                  let stop = bySequence[status.order],
                  IDFMPrimIdentity.stopRef(citywayStopCode: stop.stopId) == status.stopRef,
                  !accepted.keys.contains(status.order + 1) else { return false }
            return true
        }
        return Course(tripId: tripId, serviceDate: serviceDate, stops: ordered, calls: accepted, snapshot: snapshot,
                      skippedStops: skipped)
    }

    struct Suppression { let stopId: String; let sequence: Int? }
    struct ManualChanges {
        var cancelled = false
        var delayMinutes: Int? = nil
        var suppressed: [Suppression] = []
        var departureStopId: String? = nil
        var terminusStopId: String? = nil
    }
    struct Progress {
        let stops: [StopTimeEntry]
        let geometryStops: [StopTimeEntry]
        let geometryIndices: [Int]
        let position: IDFMVehicleProgress.Position
        let observedAt: Date
        let serviceDay: String
    }

    static func progress(course: Course, manual: ManualChanges, at now: Date) -> Progress? {
        guard !manual.cancelled, course.snapshot.isFresh(at: now),
              !course.calls.isEmpty, course.calls.values.allSatisfy({ $0.isFreshRealtime(at: now) }),
              course.skippedStops.allSatisfy({ $0.isFresh(at: now) }),
              let observed = course.calls.values.compactMap(\.feedTimestamp).min() else { return nil }
        func endpoint(_ id: String?) -> Int? {
            guard let id else { return nil }
            let matches = course.stops.indices.filter { course.stops[$0].stopId == id }
            return matches.count == 1 ? matches[0] : nil
        }
        let start = endpoint(manual.departureStopId), end = endpoint(manual.terminusStopId)
        guard (manual.departureStopId == nil || start != nil), (manual.terminusStopId == nil || end != nil),
              (start ?? 0) <= (end ?? course.stops.count - 1) else { return nil }
        let retained = course.stops.enumerated().filter { index, stop in
            index >= (start ?? 0) && index <= (end ?? course.stops.count - 1)
                && !manual.suppressed.contains { $0.stopId == stop.stopId && ($0.sequence == nil || $0.sequence == stop.stopSequence) }
                && !course.skippedStops.contains { $0.order == stop.stopSequence
                    && $0.stopRef == IDFMPrimIdentity.stopRef(citywayStopCode: stop.stopId) }
        }
        let kept = retained.map(\.element)
        guard kept.count >= 2 else { return nil }
        var stops: [IDFMVehicleProgress.Stop] = []
        for stop in kept {
            guard let sequence = stop.stopSequence, let raw = stop.departureTime ?? stop.arrivalTime,
                  let departure = GTFSAppSource.dateFromGTFS(raw, on: course.serviceDate) else { return nil }
            let delta = Double(manual.delayMinutes ?? 0) * 60
            let arrival = stop.arrivalTime.flatMap { GTFSAppSource.dateFromGTFS($0, on: course.serviceDate) }
            stops.append(IDFMVehicleProgress.Stop(order: sequence + 1, arrival: arrival?.addingTimeInterval(delta),
                departure: departure.addingTimeInterval(delta), isCancelled: false))
        }
        let orders = Set(stops.map(\.order))
        let calls = course.calls.filter { orders.contains($0.key) }
        guard !calls.isEmpty else { return nil }
        let hasManualDelay = manual.delayMinutes != nil
        guard let position = IDFMVehicleProgress.resolve(stops: stops, calls: hasManualDelay ? [:] : calls,
            snapshot: hasManualDelay ? nil : course.snapshot, at: now,
            allowTimetableFallback: true, estimatedDwellDuration: hasManualDelay ? 0 : 12),
              hasManualDelay || position.basis == .primForecast else { return nil }
        return Progress(stops: kept, geometryStops: course.stops, geometryIndices: retained.map(\.offset),
            position: position, observedAt: observed, serviceDay: GTFSAppSource.serviceDateString(on: course.serviceDate))
    }

    static func vehicle(progress: Progress, shapes: [[CLLocationCoordinate2D]], tripId: String, routeId: String) -> ActiveVehiclePosition? {
        // Keep the original complete course for spatial matching: removing an
        // intermediate call must not snap a later visit onto an earlier loop.
        let coordinates: [CLLocationCoordinate2D?] = progress.geometryStops.map { stop in
            guard let lat = stop.stops?.stopLat, let lon = stop.stops?.stopLon else { return nil }
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
        guard let shape = IDFMEstimatedVehicleShape.resolve(shapes: shapes, stops: coordinates) else { return nil }
        let position = progress.position
        guard progress.stops.indices.contains(position.fromIndex), progress.stops.indices.contains(position.toIndex),
              progress.geometryIndices.count == progress.stops.count,
              let from = shape.matcher.stopOffsets[progress.geometryIndices[position.fromIndex]],
              let to = shape.matcher.stopOffsets[progress.geometryIndices[position.toIndex]],
              let sample = shape.matcher.sample(atOffset: from + (to - from) * position.fraction) else { return nil }
        let anchor = progress.stops[position.toIndex]
        return ActiveVehiclePosition(vehicleId: "approx_\(tripId)", vehicleLabel: nil, networkId: "IDFM", routeId: routeId,
            tripId: tripId, directionId: nil, stopId: anchor.stopId, stopSequence: anchor.stopSequence,
            currentStatus: position.fromIndex == position.toIndex ? "STOPPED_AT" : "IN_TRANSIT_TO",
            latitude: sample.coordinate.latitude, longitude: sample.coordinate.longitude, lat: nil, lon: nil,
            bearing: sample.bearing, speed: nil, timestamp: String(Int(progress.observedAt.timeIntervalSince1970)),
            isApproximate: true, gtfsServiceDay: progress.serviceDay)
    }
}

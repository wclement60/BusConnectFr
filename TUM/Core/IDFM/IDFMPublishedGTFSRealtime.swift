import Foundation

/// Reversible storage envelopes used by older IDFM favorites. The persisted
/// favorite stays untouched; only requests against the published GTFS unwrap it.
enum IDFMPublishedGTFSIdentity {
    struct Trip: Equatable { let tripId: String; let serviceDay: String? }
    struct Stop: Equatable { let stopId: String; let sequence: Int? }

    static func trip(_ raw: String) -> Trip? {
        let parts = raw.split(separator: "|", omittingEmptySubsequences: false)
        if parts.count == 3, parts[0] == "idfm-gtfs" {
            let day = String(parts[1]), id = String(parts[2])
            guard validDay(day), validTrip(id) else { return nil }
            return Trip(tripId: id, serviceDay: day)
        }
        return validTrip(raw) ? Trip(tripId: raw, serviceDay: nil) : nil
    }

    static func stop(_ raw: String) -> Stop? {
        let parts = raw.split(separator: "|", omittingEmptySubsequences: false)
        if parts.count == 3, parts[0] == "idfm-stop", let sequence = Int(parts[2]),
           (0..<1_000_000).contains(sequence), String(sequence) == parts[2] {
            let ref = String(parts[1])
            for (prefix, gtfsPrefix) in [("STIF:StopPoint:Q:", "IDFM:"),
                                       ("STIF:StopArea:SP:", "IDFM:monomodalStopPlace:")]
                where ref.hasPrefix(prefix) && ref.hasSuffix(":") {
                let id = gtfsPrefix + ref.dropFirst(prefix.count).dropLast()
                guard IDFMPrimIdentity.stopRef(citywayStopCode: id) == ref else { return nil }
                return Stop(stopId: id, sequence: sequence)
            }
            return nil
        }
        return IDFMPrimIdentity.stopRef(citywayStopCode: raw) == nil ? nil : Stop(stopId: raw, sequence: nil)
    }

    static func visit(in rows: [StopTimeEntry], stop: Stop) -> StopTimeEntry? {
        let matches = rows.filter { $0.stopId == stop.stopId && (stop.sequence == nil || $0.stopSequence == stop.sequence) }
        return matches.count == 1 ? matches.first : nil
    }

    private static func validTrip(_ value: String) -> Bool {
        value.hasPrefix("IDFM:") && value.count > 5 && value.utf8.count <= 512 && !value.contains("|")
            && !value.contains(where: { $0.isWhitespace || $0.isNewline || $0.asciiValue.map { $0 < 32 || $0 == 127 } == true })
    }

    private static func validDay(_ value: String) -> Bool {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0); formatter.dateFormat = "yyyy-MM-dd"; formatter.isLenient = false
        guard value.utf8.count == 10, let date = formatter.date(from: value) else { return false }
        return formatter.string(from: date) == value
    }
}

/// Forecasts are joined to the immutable GTFS course. This adapter never asks
/// Cityway for a timetable and never turns a forecast into a GPS observation.
actor IDFMPublishedGTFSRealtime {
    static let shared = IDFMPublishedGTFSRealtime()
    static let sourceName = "IDFM GTFS-RT"
    typealias LineLoader = @Sendable (String) async throws -> IDFMPrimSnapshot
    typealias RouteLoader = @Sendable (String, String) async throws -> String?

    private let loadLine: LineLoader
    private let loadRoute: RouteLoader
    private let now: @Sendable () -> Date

    init(now: @escaping @Sendable () -> Date = { Date() },
         line: @escaping LineLoader = { try await IDFMGTFSService.shared.lineSnapshot(routeId: $0) },
         route: @escaping RouteLoader = { network, trip in
             try await GTFSAppDataService.shared.lookupTrip(networkId: network, tripId: trip)?.routeId
         }) {
        self.now = now; loadLine = line; loadRoute = route
    }

    /// A route hint avoids a metadata lookup when the caller already owns the
    /// line. Multi-line favorites otherwise use exact, cached VPS trip metadata.
    func snapshots(networkId: String, routeId: String? = nil,
                   scheduledStopTimesByTripId: [String: [StopTimeEntry]],
                   serviceDate: Date?, serviceTimeZone: String? = nil) async -> [String: TripRealtimeSnapshot] {
        guard !Task.isCancelled, IDFMTransportSource.matches(networkId), let serviceDate,
              !scheduledStopTimesByTripId.isEmpty, scheduledStopTimesByTripId.count <= 512,
              serviceTimeZone == nil || serviceTimeZone == "Europe/Paris" else { return [:] }
        let scheduled = scheduledStopTimesByTripId.filter { Self.isTripID($0.key) && !$0.value.isEmpty }
        guard !scheduled.isEmpty else { return [:] }
        var byRoute: [String: Set<String>] = [:]
        if let routeId {
            guard IDFMPrimIdentity.lineRef(routeId: routeId) != nil else { return [:] }
            byRoute[routeId] = Set(scheduled.keys)
        } else {
            let trips = scheduled.keys.sorted(), loader = loadRoute
            for start in stride(from: 0, to: trips.count, by: 4) {
                guard !Task.isCancelled else { return [:] }
                let resolved = await withTaskGroup(of: (String, String?).self) { group in
                    for id in trips[start..<min(start + 4, trips.count)] {
                        group.addTask { (id, try? await loader(networkId, id)) }
                    }
                    var result: [(String, String?)] = []
                    for await entry in group { result.append(entry) }
                    return result
                }
                for (trip, route) in resolved {
                    guard let route, IDFMPrimIdentity.lineRef(routeId: route) != nil else { continue }
                    byRoute[route, default: []].insert(trip)
                }
            }
        }
        guard byRoute.count <= 64 else { return [:] }
        let routes = byRoute.keys.sorted(), loader = loadLine
        var result: [String: TripRealtimeSnapshot] = [:]
        for start in stride(from: 0, to: routes.count, by: 4) {
            guard !Task.isCancelled else { return [:] }
            let responses = await withTaskGroup(of: (String, IDFMPrimSnapshot?).self) { group in
                for route in routes[start..<min(start + 4, routes.count)] {
                    group.addTask { (route, try? await loader(route)) }
                }
                var responses: [(String, IDFMPrimSnapshot?)] = []
                for await response in group { responses.append(response) }
                return responses
            }
            for (route, snapshot) in responses {
                guard let snapshot else { continue }
                let scoped = scheduled.filter { byRoute[route]?.contains($0.key) == true }
                for (id, mapped) in Self.map(snapshot: snapshot, routeId: route,
                    scheduledStopTimesByTripId: scoped, serviceDate: serviceDate, at: now()) {
                    result[id] = mapped
                }
            }
        }
        guard !Task.isCancelled else { return [:] }
        return result.filter { $0.value.isFresh(at: now()) }
    }

    private static func isTripID(_ value: String) -> Bool {
        value.hasPrefix("IDFM:") && value.count > 5 && value.utf8.count <= 512
            && !value.contains(where: { $0.isWhitespace || $0.isNewline || $0.asciiValue.map { $0 < 32 || $0 == 127 } == true })
    }

    /// Exact raw trip + declared service day + official stop + visit sequence.
    /// No suffix/name/nearest-clock matching, no delay propagation to other stops.
    static func map(snapshot: IDFMPrimSnapshot, routeId: String,
                    scheduledStopTimesByTripId: [String: [StopTimeEntry]],
                    serviceDate: Date, at now: Date) -> [String: TripRealtimeSnapshot] {
        guard snapshot.isFresh(at: now), let lineRef = IDFMPrimIdentity.lineRef(routeId: routeId) else { return [:] }
        let day = GTFSAppSource.serviceDateString(on: serviceDate)
        let calls = snapshot.freshCalls(at: now).filter {
            $0.source == .idfmGTFS && $0.lineRef == lineRef && $0.serviceDay == day
                && $0.journeyRef.hasPrefix("gtfs:IDFM:") && $0.isCancelled != true
        }
        let byTrip = Dictionary(grouping: calls) { String($0.journeyRef.dropFirst("gtfs:".count)) }
        let skippedByTrip = Dictionary(grouping: snapshot.gtfsSkippedStops.filter {
            $0.lineRef == lineRef && $0.serviceDay == day && $0.journeyRef.hasPrefix("gtfs:IDFM:") && $0.isFresh(at: now)
        }) { String($0.journeyRef.dropFirst("gtfs:".count)) }
        var result: [String: TripRealtimeSnapshot] = [:]
        for (trip, stops) in scheduledStopTimesByTripId {
            guard isTripID(trip) else { continue }
            let tripCalls = byTrip[trip, default: []], tripSkips = skippedByTrip[trip, default: []]
            guard !tripCalls.isEmpty || !tripSkips.isEmpty else { continue }
            var byID: [String: Int] = [:], bySequence: [Int: Int] = [:]
            var arrivalByID: [String: Int] = [:], arrivalBySequence: [Int: Int] = [:]
            var skipByID: [String: Bool] = [:], skipBySequence: [Int: Bool] = [:]
            var accepted: [IDFMPrimCall] = []
            var acceptedSkips: [IDFMPrimSnapshot.GTFSSkippedStop] = []
            let refs = Dictionary(grouping: tripCalls, by: \.stopRef)
            let stopIDs = Dictionary(grouping: stops.compactMap(\.stopId), by: { $0 })
            let sequences = Dictionary(grouping: stops.compactMap(\.stopSequence), by: { $0 })
            for stop in stops {
                guard let id = stop.stopId, let sequence = stop.stopSequence, sequence >= 0,
                      sequences[sequence]?.count == 1,
                      let ref = IDFMPrimIdentity.stopRef(citywayStopCode: id) else { continue }
                let matched = Array(Set(refs[ref, default: []].filter { $0.order == sequence }))
                let skipped = Array(Set(tripSkips.filter { $0.stopRef == ref && $0.order == sequence }))
                // A contradictory source cannot simultaneously serve and skip
                // the same visit. The parser also applies this to raw records.
                if skipped.count == 1, matched.isEmpty, let status = skipped.first {
                    skipBySequence[sequence] = true
                    if stopIDs[id]?.count == 1,
                       Set(tripSkips.filter { $0.stopRef == ref }.map(\.order)).count == 1 {
                        skipByID[id] = true
                    }
                    acceptedSkips.append(status)
                    continue
                }
                guard skipped.isEmpty else { continue }
                guard matched.count == 1, let call = matched.first else { continue }
                // Compare like events. Arrival-only estimates must not become a
                // departure estimate at a station with a long scheduled dwell.
                let planned: String?, expected: Date?
                if let clock = stop.departureTime {
                    planned = clock; expected = call.expectedDeparture
                } else {
                    planned = stop.arrivalTime; expected = call.expectedArrival
                }
                func delay(clock: String?, event: Date?) -> Int? {
                    guard let clock, let event,
                          let aimed = GTFSAppSource.dateFromGTFS(clock, on: serviceDate, timeZone: "Europe/Paris"),
                          abs(event.timeIntervalSince(aimed)) <= 7200 else { return nil }
                    return IDFMPrimDisplay.delayMinutes(scheduled: aimed, expected: event)
                }
                let departureDelay = delay(clock: planned, event: expected)
                let arrivalDelay = delay(clock: stop.arrivalTime, event: call.expectedArrival)
                guard departureDelay != nil || arrivalDelay != nil else { continue }
                bySequence[sequence] = departureDelay
                arrivalBySequence[sequence] = arrivalDelay
                // Repeated visits remain separate even if only one is in this
                // display. An ID-only consumer cannot distinguish those visits.
                if stopIDs[id]?.count == 1, Set(refs[ref, default: []].compactMap(\.order)).count == 1 {
                    byID[id] = departureDelay
                    arrivalByID[id] = arrivalDelay
                }
                accepted.append(call)
            }
            guard !accepted.isEmpty || !acceptedSkips.isEmpty,
                  accepted.allSatisfy({ $0.feedTimestamp != nil && $0.realtimeValidUntil != nil }),
                  let observed = (accepted.compactMap(\.feedTimestamp) + acceptedSkips.map(\.feedTimestamp)).min(),
                  let expiry = (accepted.compactMap(\.realtimeValidUntil) + acceptedSkips.map(\.expiresAt)).min(), expiry > now else { continue }
            // Only explicit skipped visits enter these masks. The aggregate's
            // potentially synthetic trip cancellations remain excluded, and
            // missing predictions never become a disruption.
            result[trip] = TripRealtimeSnapshot(tripDelayMinutes: nil,
                delayByStopId: byID, delayByStopSequence: bySequence,
                skippedByStopId: skipByID, skippedByStopSequence: skipBySequence,
                observedAt: observed, sourceName: sourceName, expiresAt: expiry,
                arrivalDelayByStopId: arrivalByID, arrivalDelayByStopSequence: arrivalBySequence)
        }
        return result
    }
}

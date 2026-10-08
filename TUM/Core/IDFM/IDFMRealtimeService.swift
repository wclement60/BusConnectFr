import Foundation

#if !WIDGET_EXTENSION
/// The shared feed used by Bus Tracker is the primary IDFM source. Publish
/// usable forecasts immediately, with bounded PRIM/Transit fallback on a miss.
actor IDFMRealtimeService {
    static let shared = IDFMRealtimeService(gtfs: { try await IDFMGTFSService.shared.lineSnapshot(routeId: $0) })
    typealias PrimLoader = @Sendable (String) async throws -> IDFMPrimSnapshot
    typealias TransitLoader = @Sendable (String, [IDFMTransitStop]) async throws -> IDFMPrimSnapshot
    typealias IdentityLoader = @Sendable (String, [CitywayLineSchedule], Set<Int>) async -> Set<IDFMPrimSnapshot.OfficialJourneyIdentity>

    private let gtfs: PrimLoader?
    private let prim: PrimLoader
    private let transit: TransitLoader
    private let identities: IdentityLoader
    private let now: @Sendable () -> Date

    init(now: @escaping @Sendable () -> Date = { Date() },
         gtfs: PrimLoader? = nil,
         prim: @escaping PrimLoader = { try await IDFMPrimService.shared.lineSnapshot(routeId: $0) },
         transit: @escaping TransitLoader = { try await IDFMTransitService.shared.lineSnapshot(routeId: $0, stops: $1) },
         identities: @escaping IdentityLoader = { await IDFMTransitJourneyResolver.shared.identities(routeId: $0, schedules: $1, tripIDs: $2) }) {
        self.now = now
        self.gtfs = gtfs
        self.prim = prim
        self.transit = transit
        self.identities = identities
    }

    /// The whole line feed can load while Cityway resolves the selected course.
    /// Shared client caches coalesce this with the later display request.
    func preload(routeId: String) async {
        guard !Task.isCancelled, IDFMPrimIdentity.lineRef(routeId: routeId) != nil else { return }
        if let gtfs { _ = try? await gtfs(routeId) }
        else { _ = try? await prim(routeId) }
    }

    struct PreparedSnapshot {
        let snapshot: IDFMPrimSnapshot
        let matches: [IDFMPrimMatchedJourney]
        let nativeCourses: [IDFMGTFSNativeSchedule.NativeCourse]
    }

    /// Run on the service actor, away from SwiftUI. A prepared publication can
    /// be applied directly without reindexing every train on the main actor.
    private static func prepare(_ snapshot: IDFMPrimSnapshot, routeId: String,
                                schedules: [CitywayLineSchedule], at date: Date,
                                nativeCourses: [IDFMGTFSNativeSchedule.NativeCourse]? = nil) -> PreparedSnapshot {
        PreparedSnapshot(snapshot: snapshot,
            matches: IDFMPrimMatcher.matches(snapshot: snapshot, routeId: routeId, schedules: schedules, at: date),
            nativeCourses: nativeCourses ?? IDFMGTFSNativeSchedule.nativeCourses(
                snapshot: snapshot, routeId: routeId, metadata: schedules, at: date))
    }

    private enum Update {
        case aggregate(Result<IDFMPrimSnapshot, Error>)
        case identities(Set<IDFMPrimSnapshot.OfficialJourneyIdentity>)
        case primary(Result<IDFMPrimSnapshot, Error>)
        case secondary(Result<IDFMPrimSnapshot, Error>)
        case primaryDue, secondaryDue
    }

    /// Called on arrival, not after every provider has finished. Consumers still
    /// enforce their own view generation and service-day before publishing.
    func lineSnapshot(routeId: String, schedules: [CitywayLineSchedule],
                      preferredTripID: Int? = nil, preferredDirection: Int? = nil,
                      preferredTripIDs: Set<Int> = [],
                      allowNativeCourses: Bool = false,
                      onUpdate: (@Sendable (IDFMPrimSnapshot) async -> Void)? = nil,
                      onPreparedUpdate: (@Sendable (PreparedSnapshot) async -> Void)? = nil) async throws -> IDFMPrimSnapshot {
        try Task.checkCancellation()
        guard IDFMPrimIdentity.lineRef(routeId: routeId) != nil else { throw IDFMPrimError.invalidIdentity }
        let requestedTrips = preferredTripIDs.union(preferredTripID.map { [$0] } ?? [])
        let stops = Self.requestStops(schedules: schedules, preferredTripID: preferredTripID,
                                      preferredDirection: preferredDirection, at: now(), preferredTripIDs: preferredTripIDs)
        let gtfs = gtfs, prim = prim, transit = transit, identities = identities, clock = now
        return try await withThrowingTaskGroup(of: Update.self) { group in
            if let gtfs {
                group.addTask {
                    do { return .aggregate(.success(try await gtfs(routeId))) }
                    catch { return .aggregate(.failure(error)) }
                }
                if !allowNativeCourses {
                    group.addTask {
                        try await Task.sleep(nanoseconds: 1_250_000_000)
                        return .primaryDue
                    }
                }
            } else {
                group.addTask { .primaryDue }
            }
            var aggregate: PreparedSnapshot?
            var primary: IDFMPrimSnapshot?
            var secondary: IDFMPrimSnapshot?
            var latest: PreparedSnapshot?
            var lastError: Error = IDFMPrimError.unavailable(503)
            var primaryStarted = false, secondaryStarted = false, identityStarted = false
            var identityHedgeStarted = false
            func covered(_ prepared: PreparedSnapshot) -> Bool {
                let date = clock()
                guard prepared.snapshot.isFresh(at: date) else { return false }
                if allowNativeCourses, prepared.nativeCourses.contains(where: { course in
                    (preferredDirection == nil || course.schedule.direction == preferredDirection)
                        && (preferredTripID.map { $0 >= 0 || $0 == course.tripID } ?? true)
                        && course.match.callsByStopOrder.values.contains {
                            $0.isFreshRealtime(at: date) && ($0.expectedDeparture ?? $0.expectedArrival ?? .distantPast) >= date
                        }
                }) { return true }
                let courses = Set(prepared.matches.filter { match in
                    (preferredDirection == nil || match.direction == preferredDirection)
                        && match.callsByStopOrder.values.contains {
                            $0.isFreshRealtime(at: date)
                                && ($0.isCancelled == true || ($0.expectedDeparture ?? $0.expectedArrival ?? .distantPast) >= date)
                        }
                }.map(\.tripId))
                return !courses.isEmpty && (requestedTrips.isEmpty || requestedTrips.isSubset(of: courses))
            }
            while let event = try await group.next() {
                try Task.checkCancellation()
                var startPrimary = false, startSecondary = false, resolveAggregate = false, newData = false
                switch event {
                case .aggregate(let result):
                    switch result {
                    case .success(let snapshot):
                        aggregate = Self.prepare(snapshot, routeId: routeId, schedules: schedules, at: clock())
                        newData = true
                        resolveAggregate = true
                    case .failure(let error): lastError = error; startPrimary = true
                    }
                case .identities(let resolved):
                    if let previous = aggregate, !resolved.isEmpty {
                        var snapshot = previous.snapshot
                        snapshot.officialJourneyIdentities.formUnion(Self.gtfsIdentities(resolved))
                        aggregate = Self.prepare(snapshot, routeId: routeId, schedules: schedules, at: clock(),
                                                 nativeCourses: previous.nativeCourses)
                        newData = true
                    }
                    startPrimary = true
                case .primary(let result):
                    switch result {
                    case .success(let snapshot): primary = snapshot; newData = true
                    case .failure(let error): lastError = error
                    }
                    startSecondary = true
                case .secondary(let result):
                    switch result {
                    case .success(let snapshot): secondary = snapshot; newData = true
                    case .failure(let error): lastError = error
                    }
                case .primaryDue: startPrimary = true
                case .secondaryDue: startSecondary = true
                }
                if newData {
                    if primary == nil && secondary == nil {
                        latest = aggregate
                    } else {
                        var candidate = aggregate?.snapshot
                        for backup in [primary, secondary].compactMap({ $0 }) {
                            candidate = Self.merged(prim: candidate, transit: backup,
                                routeId: routeId, schedules: schedules, at: clock())
                        }
                        if let candidate {
                            latest = Self.prepare(candidate, routeId: routeId, schedules: schedules, at: clock(),
                                                  nativeCourses: aggregate?.nativeCourses ?? [])
                        }
                    }
                }
                if let latest, latest.snapshot.isFresh(at: clock()) {
                    if newData {
                        // Raw aggregate forecasts are available before the slow
                        // Cityway canonical-code resolver, including other branches.
                        await onPreparedUpdate?(latest)
                        try Task.checkCancellation()
                        await onUpdate?(latest.snapshot)
                        try Task.checkCancellation()
                    }
                    if covered(latest) {
                        group.cancelAll()
                        return latest.snapshot
                    }
                }
                if resolveAggregate && !identityStarted {
                    identityStarted = true
                    group.addTask {
                        let resolved = await identities(routeId, schedules, requestedTrips)
                        try Task.checkCancellation()
                        return .identities(resolved)
                    }
                    // Exact identity may resolve quickly from its cache. It may
                    // not hold all display updates behind an eight-second lookup.
                    if !identityHedgeStarted && !primaryStarted {
                        identityHedgeStarted = true
                        group.addTask {
                            try await Task.sleep(nanoseconds: 750_000_000)
                            return .primaryDue
                        }
                    }
                }
                if startPrimary && !primaryStarted {
                    primaryStarted = true
                    group.addTask {
                        do { return .primary(.success(try await prim(routeId))) }
                        catch { return .primary(.failure(error)) }
                    }
                    group.addTask {
                        try await Task.sleep(nanoseconds: 750_000_000)
                        return .secondaryDue
                    }
                }
                if startSecondary && !secondaryStarted && !stops.isEmpty {
                    secondaryStarted = true
                    group.addTask {
                        do {
                            async let resolved = identities(routeId, schedules, requestedTrips)
                            var snapshot = try await transit(routeId, stops)
                            snapshot.officialJourneyIdentities.formUnion(await resolved)
                            try Task.checkCancellation()
                            return .secondary(.success(snapshot))
                        } catch { return .secondary(.failure(error)) }
                    }
                }
            }
            try Task.checkCancellation()
            if let latest, latest.snapshot.isFresh(at: clock()) { return latest.snapshot }
            throw lastError
        }
    }

    static func gtfsIdentities(_ identities: Set<IDFMPrimSnapshot.OfficialJourneyIdentity>) -> Set<IDFMPrimSnapshot.OfficialJourneyIdentity> {
        Set(identities.compactMap { identity in
            guard identity.journeyRef.hasPrefix("transit:IDFM:") else { return nil }
            return IDFMPrimSnapshot.OfficialJourneyIdentity(routeId: identity.routeId, tripId: identity.tripId,
                direction: identity.direction, serviceDay: identity.serviceDay,
                journeyRef: "gtfs:" + identity.journeyRef.dropFirst("transit:".count))
        })
    }

    static func requestStops(schedules: [CitywayLineSchedule], preferredTripID: Int?,
                             preferredDirection: Int?, at now: Date, preferredTripIDs: Set<Int> = []) -> [IDFMTransitStop] {
        let ordered = schedules.sorted {
            let a = $0.direction == preferredDirection ? 0 : 1
            let b = $1.direction == preferredDirection ? 0 : 1
            return a == b ? $0.direction < $1.direction : a < b
        }
        var candidates: [CitywayScheduleStop] = []
        var targetStops: [[CitywayScheduleStop]] = []
        let targets = preferredTripIDs.union(preferredTripID.map { [$0] } ?? [])
        let orderedTargets = targets.sorted { lhs, rhs in
            if lhs == preferredTripID { return true }
            if rhs == preferredTripID { return false }
            return lhs < rhs
        }
        for preferredTripID in orderedTargets {
            for schedule in ordered where preferredDirection == nil || schedule.direction == preferredDirection {
                let served = schedule.stops.filter { schedule.cell(stop: $0, tripId: preferredTripID) != nil }
                targetStops.append(served.sorted {
                    let a = schedule.cell(stop: $0, tripId: preferredTripID)!.date.timeIntervalSince(now)
                    let b = schedule.cell(stop: $1, tripId: preferredTripID)!.date.timeIntervalSince(now)
                    // Next stops seed discovery. Keep completed stops after
                    // them so a long line cannot evict its current branch.
                    if (a >= 0) != (b >= 0) { return a >= 0 }
                    return abs(a) < abs(b)
                })
            }
        }
        // Large branch networks and a favourites batch share the 100-stop
        // budget. Give each requested course its next stops before filling in
        // the rest of the first course's branch.
        for index in 0..<(targetStops.map(\.count).max() ?? 0) {
            for stops in targetStops where index < stops.count { candidates.append(stops[index]) }
        }
        candidates += ordered.flatMap(\.stops)
        var seen = Set<String>()
        return Array(candidates.compactMap { stop -> IDFMTransitStop? in
            guard let ref = IDFMPrimIdentity.stopRef(citywayStopCode: stop.code), seen.insert(ref).inserted else { return nil }
            let result = IDFMTransitStop(ref: ref, latitude: stop.latitude, longitude: stop.longitude)
            return result.isValid ? result : nil
        }.prefix(100))
    }

    static func merged(prim: IDFMPrimSnapshot?, transit: IDFMPrimSnapshot, routeId: String,
                       schedules: [CitywayLineSchedule], at now: Date) -> IDFMPrimSnapshot {
        var historyByID: [String: IDFMPrimCall] = [:]
        for call in transit.gtfsHistory + (prim?.gtfsHistory ?? []) { historyByID[call.id] = call }
        let history = historyByID.values.sorted { $0.id < $1.id }
        func retainingHistory(_ snapshot: IDFMPrimSnapshot) -> IDFMPrimSnapshot {
            var result = snapshot; result.gtfsHistory = history; return result
        }
        guard let prim, prim.isFresh(at: now), !prim.freshCalls(at: now).isEmpty else { return retainingHistory(transit) }
        guard transit.isFresh(at: now), !transit.freshCalls(at: now).isEmpty else { return retainingHistory(prim) }
        let primaryMatches = IDFMPrimMatcher.matches(snapshot: prim, routeId: routeId, schedules: schedules, at: now)
        let owned = Set(primaryMatches.map { "\($0.direction)|\($0.tripId)" })
        // Check each secondary journey independently: two Transit copies with
        // different opaque IDs may collide with each other and disappear from
        // its final unique-match result, yet must still never displace PRIM.
        let overlappingJourneys: Set<String>
        if owned.isEmpty {
            overlappingJourneys = []
        } else {
            overlappingJourneys = Set(Dictionary(grouping: transit.calls, by: \.journeyRef).compactMap { journey, calls -> String? in
                let candidate = IDFMPrimSnapshot(calls: calls, fetchedAt: transit.fetchedAt, expiresAt: transit.expiresAt,
                    officialJourneyIdentities: transit.officialJourneyIdentities)
                let overlaps = IDFMPrimMatcher.matches(snapshot: candidate, routeId: routeId,
                    schedules: schedules, at: now).contains { owned.contains("\($0.direction)|\($0.tripId)") }
                return overlaps ? journey : nil
            })
        }
        let additional = transit.calls.filter { !overlappingJourneys.contains($0.journeyRef) }
        guard !additional.isEmpty else { return retainingHistory(prim) }
        // Every call retains its original provider's collection ceiling. The
        // container may outlive one provider without extending that provider.
        func bounded(_ calls: [IDFMPrimCall], by snapshot: IDFMPrimSnapshot) -> [IDFMPrimCall] {
            calls.map { original in
                var call = original
                call.collectionFetchedAt = min(call.collectionFetchedAt ?? snapshot.fetchedAt, snapshot.fetchedAt)
                call.collectionExpiresAt = min(call.collectionExpiresAt ?? snapshot.expiresAt, snapshot.expiresAt)
                return call
            }
        }
        return IDFMPrimSnapshot(calls: bounded(prim.calls, by: prim) + bounded(additional, by: transit),
            fetchedAt: max(prim.fetchedAt, transit.fetchedAt), expiresAt: max(prim.expiresAt, transit.expiresAt),
            resolvedStopRefs: prim.resolvedStopRefs.union(transit.resolvedStopRefs),
            officialJourneyIdentities: prim.officialJourneyIdentities.union(transit.officialJourneyIdentities),
            gtfsHistory: history)
    }
}
#endif

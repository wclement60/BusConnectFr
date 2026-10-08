import Foundation

/// Realtime course identity is established from the published Cityway grid before
/// it may update a saved trip. A stop's next bus is never used as a substitute.
struct FavoriteTripIDFMRealtimeBatch {
    let snapshot: IDFMPrimSnapshot
    let schedules: [Int: CitywayLineSchedule]
    let matches: [IDFMPrimMatchedJourney]

    func call(journeyID: Int, directionId: Int?, stopID: String, stopOrder: Int?,
              aimedDate: Date?, isArrival: Bool, at now: Date = Date()) -> IDFMPrimCall? {
        guard snapshot.isFresh(at: now), let physicalID = Int(stopID), let aimedDate else { return nil }
        let candidates = matches.filter {
            $0.tripId == journeyID && (directionId == nil || $0.direction == directionId! + 1)
        }
        guard candidates.count == 1, let match = candidates.first,
              let schedule = schedules[match.direction] else { return nil }
        let stops = schedule.stops.filter { stop in
            guard stop.id == physicalID, stopOrder == nil || stop.order == stopOrder,
                  let cell = schedule.cell(stop: stop, tripId: journeyID) else { return false }
            let published = isArrival ? cell.arrivalDate ?? cell.date : cell.date
            return abs(published.timeIntervalSince(aimedDate)) < 1
        }
        guard stops.count == 1, let stop = stops.first, let call = match.callsByStopOrder[stop.order],
              snapshot.freshCalls(at: now).contains(call) else { return nil }
        return call
    }
}

enum FavoriteTripIDFMRealtimeService {
    /// Native aggregate favorites have their own canonical identity and never
    /// need the Cityway timetable to identify a saved course.
    static func nativePredictions(routeId: String) async throws -> FavoriteTripIDFMRealtimeBatch {
        let snapshot = try await IDFMGTFSService.shared.lineSnapshot(routeId: routeId)
        try Task.checkCancellation()
        guard snapshot.isFresh() else { throw IDFMPrimError.expired }
        return FavoriteTripIDFMRealtimeBatch(snapshot: snapshot, schedules: [:], matches: [])
    }

    static func predictions(route: BusRoute, date: Date,
                            preferredTripIDs: Set<Int> = [],
                            onUpdate: (@Sendable (FavoriteTripIDFMRealtimeBatch) async -> Void)? = nil) async throws -> FavoriteTripIDFMRealtimeBatch {
        guard IDFMTransportSource.matches(route.networkId) else { throw IDFMPrimError.invalidIdentity }
        let bundle = try await CitywayLineScheduleService.shared.load(
            networkId: route.networkId, routeShortName: route.routeShortName ?? route.routeId,
            routeId: route.routeId, date: date
        )
        try Task.checkCancellation()
        let schedules = bundle.schedules
        let snapshot = try await IDFMRealtimeService.shared.lineSnapshot(routeId: route.routeId,
            schedules: Array(schedules.values), preferredTripIDs: preferredTripIDs, onUpdate: { snapshot in
                guard !Task.isCancelled, snapshot.isFresh(), let onUpdate else { return }
                await onUpdate(FavoriteTripIDFMRealtimeBatch(snapshot: snapshot, schedules: schedules,
                    matches: IDFMPrimMatcher.matches(snapshot: snapshot, routeId: route.routeId,
                                                    schedules: Array(schedules.values))))
            })
        try Task.checkCancellation()
        guard snapshot.isFresh() else { throw IDFMPrimError.expired }
        return FavoriteTripIDFMRealtimeBatch(snapshot: snapshot, schedules: schedules,
            matches: IDFMPrimMatcher.matches(snapshot: snapshot, routeId: route.routeId,
                                            schedules: Array(schedules.values)))
    }
}

enum FavoriteTripIDFMNativeRealtime {
    struct Segment {
        let departure: IDFMPrimCall?
        let arrival: IDFMPrimCall?
    }

    static func segment(snapshot: IDFMPrimSnapshot, routeId: String, favoriteID: String,
                        departureStopID: String, arrivalStopID: String,
                        serviceDate: Date, at now: Date) -> Segment? {
        guard snapshot.isFresh(at: now), let lineRef = IDFMPrimIdentity.lineRef(routeId: routeId),
              let identity = IDFMGTFSNativeSchedule.parseFavoriteID(favoriteID),
              identity.serviceDay == IDFMPrimSnapshot.OfficialJourneyIdentity.serviceDay(for: serviceDate),
              let boarding = IDFMGTFSNativeSchedule.parseFavoriteStopID(departureStopID),
              let alighting = IDFMGTFSNativeSchedule.parseFavoriteStopID(arrivalStopID),
              boarding.order < alighting.order else { return nil }
        let calls = Array(Set(snapshot.freshCalls(at: now).filter {
            $0.source == .idfmGTFS && $0.lineRef == lineRef && $0.journeyRef == identity.journeyRef
                && $0.serviceDay == identity.serviceDay && $0.isCancelled != true
        }))
        // A date-bound favorite may only follow its own still-active course.
        guard calls.contains(where: { !$0.isPriorAnchor && ($0.expectedDeparture ?? $0.expectedArrival ?? .distantPast) >= now }) else { return nil }
        func endpoint(_ saved: IDFMGTFSNativeSchedule.StoredStop) -> IDFMPrimCall? {
            let exact = calls.filter { $0.stopRef == saved.stopRef && $0.order == saved.order }
            return exact.count == 1 ? exact.first : nil
        }
        let departure = endpoint(boarding), arrival = endpoint(alighting)
        guard departure != nil || arrival != nil else { return nil }
        if let departure, let arrival,
           let start = departure.expectedDeparture ?? departure.expectedArrival,
           let end = arrival.expectedArrival ?? arrival.expectedDeparture, start > end { return nil }
        return Segment(departure: departure, arrival: arrival)
    }
}

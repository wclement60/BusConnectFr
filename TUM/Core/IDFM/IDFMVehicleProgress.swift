import Foundation

enum IDFMVehiclePositionBasis: Equatable {
    case primForecast, timetable

    var label: String {
        switch self {
        case .primForecast: return "Position estimée"
        case .timetable: return "Position théorique"
        }
    }
}

/// Temporal progress only. Geometry and vehicle icons belong to the map layer;
/// this estimate must never be presented as a measured GPS position.
enum IDFMVehicleProgress {
    struct Stop {
        let order: Int
        let arrival: Date?
        let departure: Date
        let isCancelled: Bool
    }

    struct Position {
        let fromIndex: Int
        let toIndex: Int
        let fraction: Double
        let basis: IDFMVehiclePositionBasis
    }

    /// Calls must already belong to the one uniquely matched scheduled course.
    /// Indices refer to the original course stop list, including repeated visits.
    /// The caller limits timetable fallback to today's selected course.
    static func resolve(stops: [Stop], calls: [Int: IDFMPrimCall], snapshot: IDFMPrimSnapshot?,
                        at now: Date, allowTimetableFallback: Bool = true,
                        estimatedDwellDuration: TimeInterval = 0) -> Position? {
        guard finite(now), !stops.isEmpty,
              stops.allSatisfy({ $0.order > 0 && !$0.isCancelled && finite($0.departure)
                  && ($0.arrival.map(finite) ?? true) }),
              Set(stops.map(\.order)).count == stops.count else { return nil }

        var fresh: [Int: IDFMPrimCall] = [:]
        if let snapshot, snapshot.isFresh(at: now) {
            // A cached match from another snapshot must not silently borrow the
            // current snapshot's expiry. Require the same delivered call value.
            let delivered = Set(snapshot.calls)
            for stop in stops {
                guard let call = calls[stop.order], delivered.contains(call),
                      call.isFreshRealtime(at: now) else { continue }
                if call.isCancelled == true { return nil }
                guard call.monitored != false,
                      call.expectedArrival != nil || call.expectedDeparture != nil
                        || call.actualArrival != nil || call.actualDeparture != nil
                        || call.vehicleAtStop == true else { continue }
                fresh[stop.order] = call
            }

        }

        let basis: IDFMVehiclePositionBasis
        let bounds: [Bounds?]
        if fresh.isEmpty {
            guard allowTimetableFallback else { return nil }
            basis = .timetable
            bounds = stops.map { Bounds(arrival: $0.arrival, departure: $0.departure) }
        } else {
            basis = .primForecast
            bounds = stops.map { stop in
                guard let call = fresh[stop.order] else { return nil }
                // Actual events are observations, so a future actual timestamp
                // invalidates that stop; it is never repaired with a forecast.
                for actual in [call.actualArrival, call.actualDeparture].compactMap({ $0 }) {
                    guard finite(actual), actual <= now else { return nil }
                }
                return Bounds(arrival: call.actualArrival ?? call.expectedArrival,
                              departure: call.actualDeparture ?? call.expectedDeparture)
            }
        }

        if !fresh.isEmpty {
            var previousEnd: Date?
            for index in stops.indices where fresh[stops[index].order] != nil {
                guard let value = bounds[index], value.isValid,
                      let start = value.arrival ?? value.departure,
                      let end = value.departure ?? value.arrival,
                      previousEnd.map({ $0 <= start }) ?? true else { return nil }
                previousEnd = end
            }
        }
        let displayBounds = estimatedDwellBounds(bounds, stops: stops, fresh: fresh,
                                                 duration: estimatedDwellDuration)
        var positions: [Position] = []
        for index in displayBounds.indices {
            guard let current = displayBounds[index], current.isValid else { continue }
            if let arrival = current.arrival, let departure = current.departure,
               arrival <= now, now < departure {
                positions.append(Position(fromIndex: index, toIndex: index, fraction: 0, basis: basis))
            }
            // Only adjacent visits of this course can define a segment. Never
            // jump over a stop whose forecast is missing or contradictory.
            guard index + 1 < displayBounds.count, let next = displayBounds[index + 1], next.isValid,
                  let departure = current.departure, let arrival = next.arrival ?? next.departure,
                  departure < arrival, departure <= now, now < arrival else { continue }
            let fraction = now.timeIntervalSince(departure) / arrival.timeIntervalSince(departure)
            guard fraction.isFinite, (0..<1).contains(fraction) else { continue }
            positions.append(Position(fromIndex: index, toIndex: index + 1, fraction: fraction, basis: basis))
        }
        // Contradictory timelines can locate a course in two intervals at once.
        // Neither an arbitrary first match nor a theoretical fallback is safe.
        if positions.count == 1 { return positions[0] }
        guard positions.isEmpty, !fresh.isEmpty, allowTimetableFallback else { return nil }
        return leadingApproach(stops: stops, calls: calls, fresh: fresh, bounds: bounds, at: now)
    }

    /// Some GTFS feeds publish one timestamp for both arrival and departure.
    /// For the map only, reserve a short part of a known incoming forecast leg
    /// for standing at the stop. Published dwell and actual events always win;
    /// the departure, timeline and upstream predictions are never rewritten.
    private static func estimatedDwellBounds(_ bounds: [Bounds?], stops: [Stop],
                                             fresh: [Int: IDFMPrimCall],
                                             duration: TimeInterval) -> [Bounds?] {
        guard duration.isFinite, duration > 0, !fresh.isEmpty, bounds.count >= 2 else { return bounds }
        var display = bounds
        for index in 1..<bounds.count {
            guard let call = fresh[stops[index].order],
                  call.actualArrival == nil, call.actualDeparture == nil,
                  let current = bounds[index], current.isValid,
                  let arrival = current.arrival, let departure = current.departure,
                  arrival == departure,
                  let previous = bounds[index - 1], previous.isValid,
                  let previousDeparture = previous.departure else { continue }
            let legDuration = arrival.timeIntervalSince(previousDeparture)
            guard legDuration.isFinite, legDuration >= 24 else { continue }
            let dwell = min(duration, 12, legDuration * 0.25)
            display[index] = Bounds(arrival: arrival.addingTimeInterval(-dwell), departure: departure)
        }
        return display
    }

    /// Next-passage feeds remove departed calls. The immediately preceding
    /// interstation interval can still be estimated from its published duration
    /// and the next matched arrival. This is display-only: no inferred event is
    /// returned to the timeline, nor is the estimate extended to earlier stops.
    private static func leadingApproach(stops: [Stop], calls: [Int: IDFMPrimCall],
                                        fresh: [Int: IDFMPrimCall], bounds: [Bounds?],
                                        at now: Date) -> Position? {
        guard let nextIndex = stops.indices.first(where: { fresh[stops[$0].order] != nil }),
              nextIndex > 0,
              // A discarded/stale/invalid earlier call is contradictory or
              // incomplete evidence, rather than a departed call being absent.
              stops[..<nextIndex].allSatisfy({ calls[$0.order] == nil }),
              let next = bounds[nextIndex], next.isValid,
              let arrival = next.arrival ?? next.departure, now < arrival else { return nil }

        // Do not repair malformed, reversed or overlapping forecast intervals
        // with a scheduled duration, even if the overlap is farther downstream.
        var previousEnd: Date?
        for index in stops.indices where fresh[stops[index].order] != nil {
            guard let value = bounds[index], value.isValid,
                  let start = value.arrival ?? value.departure,
                  let end = value.departure ?? value.arrival,
                  previousEnd.map({ $0 <= start }) ?? true else { return nil }
            previousEnd = end
        }

        let previousIndex = nextIndex - 1
        let scheduledArrival = next.arrival == nil
            ? stops[nextIndex].departure
            : (stops[nextIndex].arrival ?? stops[nextIndex].departure)
        let duration = scheduledArrival.timeIntervalSince(stops[previousIndex].departure)
        guard duration.isFinite, duration > 0 else { return nil }
        let departure = arrival.addingTimeInterval(-duration)
        guard finite(departure), departure <= now else { return nil }
        let fraction = now.timeIntervalSince(departure) / duration
        guard fraction.isFinite, (0..<1).contains(fraction) else { return nil }
        return Position(fromIndex: previousIndex, toIndex: nextIndex,
                        fraction: fraction, basis: .primForecast)
    }

    private struct Bounds {
        let arrival: Date?
        let departure: Date?

        var isValid: Bool {
            guard arrival != nil || departure != nil,
                  arrival.map(IDFMVehicleProgress.finite) ?? true,
                  departure.map(IDFMVehicleProgress.finite) ?? true else { return false }
            if let arrival, let departure { return arrival <= departure }
            return true
        }
    }

    private static func finite(_ date: Date) -> Bool { date.timeIntervalSince1970.isFinite }
}

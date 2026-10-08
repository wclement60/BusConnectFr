import CoreLocation
import Foundation

/// A display-only estimate from fresh matched forecasts on a validated shape,
/// never a GPS fix or a position based only on the timetable.
struct IDFMEstimatedVehiclePosition {
    let coordinate: CLLocationCoordinate2D
    let bearing: Double
    let basis: IDFMVehiclePositionBasis
    var shapeOffset: Double? = nil
}

/// IDFM courses may follow branches missing from the Cityway shape.
/// A complete published shape is preferred; otherwise only the verified stop
/// coordinates define a spatial approximation, with no change to event times.
enum IDFMEstimatedVehicleShape {
    struct Result {
        let matcher: TripShapeMatcher
        let isApproximate: Bool
    }

    static func resolve(shapes: [[CLLocationCoordinate2D]], stops: [CLLocationCoordinate2D?]) -> Result? {
        let coordinates = stops.compactMap { $0 }
        guard coordinates.count == stops.count, coordinates.count >= 2,
              coordinates.allSatisfy(validCoordinate) else { return nil }
        var best: TripShapeMatcher?
        for shape in shapes where shape.count >= 2 && shape.allSatisfy(validCoordinate) {
            guard let candidate = TripShapeMatcher(shape: shape, stops: stops),
                  coversCourse(candidate, coordinates: coordinates) else { continue }
            if best == nil || candidate.fitMeters < best!.fitMeters { best = candidate }
        }
        if let best { return Result(matcher: best, isApproximate: false) }
        guard let approximation = TripShapeMatcher(shape: coordinates, stops: stops),
              coversCourse(approximation, coordinates: coordinates) else { return nil }
        return Result(matcher: approximation, isApproximate: true)
    }

    private static func coversCourse(_ matcher: TripShapeMatcher, coordinates: [CLLocationCoordinate2D]) -> Bool {
        guard matcher.stopOffsets.count == coordinates.count else { return false }
        var previous: Double?
        for index in coordinates.indices {
            guard let offset = matcher.stopOffsets[index], offset.isFinite else { return false }
            if let previous {
                let before = coordinates[index - 1], current = coordinates[index]
                let distinct = before.latitude != current.latitude || before.longitude != current.longitude
                guard distinct ? offset > previous : offset >= previous else { return false }
            }
            previous = offset
        }
        return true
    }

    private static func validCoordinate(_ coordinate: CLLocationCoordinate2D) -> Bool {
        coordinate.latitude.isFinite && coordinate.longitude.isFinite
            && (-90...90).contains(coordinate.latitude) && (-180...180).contains(coordinate.longitude)
    }
}

struct IDFMEstimatedVehicleJourney {
    let id: String
    let stops: [IDFMVehicleProgress.Stop]
    let calls: [Int: IDFMPrimCall]
    let snapshot: IDFMPrimSnapshot?
    let matcher: TripShapeMatcher
    /// Selected day in the network's time zone. Rechecked even when MapKit
    /// resumes a retained plan before SwiftUI has refreshed after midnight.
    var serviceDay: DateInterval? = nil
    /// Changes only when the shape or its ordered stop offsets change.
    /// A glide must never reuse an offset measured against another shape.
    var geometryID: Int = 0

    private func forecastProgress(at date: Date) -> IDFMVehicleProgress.Position? {
        if let serviceDay, !(serviceDay.start <= date && date < serviceDay.end) { return nil }
        guard let progress = IDFMVehicleProgress.resolve(
                stops: stops, calls: calls, snapshot: snapshot, at: date,
                estimatedDwellDuration: 12
              ), progress.basis == .primForecast else { return nil }
        return progress
    }

    func timelineProgress(at date: Date) -> IDFMTimelineVehicleProgress.Sample? {
        guard let progress = forecastProgress(at: date) else { return nil }
        return IDFMTimelineVehicleProgress.resolve(position: progress, stopCount: stops.count)
    }

    func position(at date: Date) -> IDFMEstimatedVehiclePosition? {
        guard matcher.stopCount == stops.count, let progress = forecastProgress(at: date),
              matcher.stopOffsets.indices.contains(progress.fromIndex),
              matcher.stopOffsets.indices.contains(progress.toIndex),
              progress.toIndex >= progress.fromIndex,
              progress.fraction.isFinite, (0...1).contains(progress.fraction),
              let from = matcher.stopOffsets[progress.fromIndex],
              let to = matcher.stopOffsets[progress.toIndex],
              from.isFinite, to.isFinite,
              progress.fromIndex == progress.toIndex || to > from
        else { return nil }
        let offset = from + (to - from) * progress.fraction
        guard let sample = matcher.sample(atOffset: offset) else { return nil }

        return IDFMEstimatedVehiclePosition(coordinate: sample.coordinate,
                                            bearing: sample.bearing, basis: progress.basis,
                                            shapeOffset: offset)
    }
}

/// A short visual transition between two samples of one immutable course shape.
/// Freshness is checked against the actual clock, independently of animation.
/// Sampling curvilinear offsets preserves bends and repeated visits on loops.
struct IDFMEstimatedVehicleGlide {
    let fromOffset: Double
    let toOffset: Double
    let startedAt: TimeInterval
    let journey: IDFMEstimatedVehicleJourney

    static let duration: TimeInterval = 1.2

    func position(at date: Date, timestamp: TimeInterval) -> IDFMEstimatedVehiclePosition? {
        guard timestamp.isFinite, startedAt.isFinite, fromOffset.isFinite, toOffset.isFinite,
              let current = journey.position(at: date), current.basis == .primForecast,
              let first = journey.matcher.stopOffsets.first ?? nil,
              let last = journey.matcher.stopOffsets.last ?? nil,
              first <= min(fromOffset, toOffset), max(fromOffset, toOffset) <= last else { return nil }
        let fraction = min(1, max(0, (timestamp - startedAt) / Self.duration))
        let eased = fraction * fraction * (3 - 2 * fraction)
        let offset = fromOffset + (toOffset - fromOffset) * eased
        guard let sample = journey.matcher.sample(atOffset: offset) else { return nil }
        return IDFMEstimatedVehiclePosition(coordinate: sample.coordinate,
            bearing: sample.bearing, basis: .primForecast, shapeOffset: offset)
    }

    func isFinished(at timestamp: TimeInterval) -> Bool {
        guard timestamp.isFinite, startedAt.isFinite else { return true }
        return timestamp - startedAt >= Self.duration
    }
}

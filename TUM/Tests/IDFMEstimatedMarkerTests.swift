import Foundation
import CoreLocation
import MapKit
import QuartzCore

// The real route sampler and glide are compiled by the runner. Only the plan's
// progress source and platform clocks are stubbed so every frame is deterministic.
// EXTRACTED_BASIS
// EXTRACTED_POSITION
// EXTRACTED_ANNOTATION
// EXTRACTED_MOTION
// EXTRACTED_GLIDE

struct IDFMEstimatedVehicleJourney {
    let id: String
    let matcher: TripShapeMatcher
    var geometryID: Int = 1
    let sample: (Date) -> IDFMEstimatedVehiclePosition?
    func position(at date: Date) -> IDFMEstimatedVehiclePosition? { sample(date) }
}

private final class TimerStub {
    var invalidated = false
    func invalidate() { invalidated = true }
}

private struct CAFrameRateRange {
    let minimum: Float
    let maximum: Float
    let preferred: Float
}

private final class CADisplayLink: NSObject {
    var invalidated = false
    var timestamp: CFTimeInterval = 0
    var preferredFrameRateRange = CAFrameRateRange(minimum: 0, maximum: 0, preferred: 0)
    init(target: Any, selector: Selector) { super.init() }
    func invalidate() { invalidated = true }
    func add(to runLoop: RunLoop, forMode mode: RunLoop.Mode) {}
}

private final class UIApplication {
    enum State { case active, inactive }
    static let shared = UIApplication()
    var applicationState: State = .active
}

private final class MapStub {
    var window: NSObject? = NSObject()
    var annotations: [LineScheduleEstimatedVehicleAnnotation] = []
    var additions = 0
    var removals = 0
    func addAnnotation(_ annotation: LineScheduleEstimatedVehicleAnnotation) {
        annotations.append(annotation)
        additions += 1
    }
    func removeAnnotation(_ annotation: LineScheduleEstimatedVehicleAnnotation) {
        annotations.removeAll { $0 === annotation }
        removals += 1
    }
}

private final class CoordinatorHarness {
    private final class EstimatedVehicleClock: NSObject {
        @objc func frame(_ link: CADisplayLink) {}
    }
    var mapView: MapStub? = MapStub()
    var estimatedJourney: IDFMEstimatedVehicleJourney?
    var estimatedAnnotation: LineScheduleEstimatedVehicleAnnotation?
    var estimatedRouteType = 3
    var estimatedRefreshTimer: TimerStub? = TimerStub()
    var estimatedDisplayLink: CADisplayLink?
    var estimatedGlide: IDFMEstimatedVehicleGlide?
    var estimatedShapeOffset: Double?
    var estimatedLastFrame: CFTimeInterval?
    private let estimatedClock = EstimatedVehicleClock()
    var lastEstimatedTick: CFTimeInterval?
    var lifecycleRefreshes = 0
    var styleRefreshes = 0
    func refreshEstimatedVehicleLifecycle() { lifecycleRefreshes += 1 }
    func refreshEstimatedVehicleStyle(on map: MapStub) { styleRefreshes += 1 }
    func sample(at date: Date, timestamp: CFTimeInterval) {
        updateEstimatedVehicle(at: date, timestamp: timestamp)
    }
    func frame(at date: Date, timestamp: CFTimeInterval) {
        advanceEstimatedVehicleGlide(at: date, timestamp: timestamp)
    }
    func lifecycleFrame() {
        guard let link = estimatedDisplayLink else { preconditionFailure("Fixture requires an active glide") }
        tickEstimatedVehicleFrame(link)
    }
    func stop() { stopEstimatedVehicleAnimation() }
    // EXTRACTED_UPDATES
}

@main
private enum EstimatedMarkerTests {
    static func main() {
        var assertions = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            precondition(condition(), message)
            assertions += 1
        }
        let clockwise = IDFMEstimatedMarkerMotion.bearing(from: 359, to: 1, elapsed: 1.0 / 15)
        let counterclockwise = IDFMEstimatedMarkerMotion.bearing(from: 1, to: 359, elapsed: 1.0 / 15)
        check(clockwise > 359 && clockwise < 360, "359→1 takes the short clockwise turn")
        check(counterclockwise > 0 && counterclockwise < 1, "1→359 takes the short counterclockwise turn")
        check(IDFMEstimatedMarkerMotion.bearing(from: nil, to: -90, elapsed: 0) == 270, "initial heading normalizes")
        check(IDFMEstimatedMarkerMotion.bearing(from: 40, to: 90, elapsed: 0) == 40, "zero elapsed does not jump")
        check(IDFMEstimatedMarkerMotion.bearing(from: 40, to: .nan, elapsed: 1) == 40, "invalid bearing preserves heading")
        check(IDFMEstimatedMarkerMotion.positionInterval == 12 && IDFMEstimatedVehicleGlide.duration == 1.2,
              "The local display samples every twelve seconds and glides for only 1.2 seconds")
        for hasJourney in [false, true] {
            for visible in [false, true] {
                for active in [false, true] {
                    check(IDFMEstimatedMarkerMotion.shouldAnimate(hasJourney: hasJourney, isVisible: visible, isActive: active)
                          == (hasJourney && visible && active), "animation requires a visible active map with a journey")
                }
            }
        }

        let reference = Date(timeIntervalSince1970: 1_790_485_200)
        func date(_ second: Double) -> Date { reference.addingTimeInterval(second) }
        func coordinate(_ x: Double, _ y: Double) -> CLLocationCoordinate2D {
            .init(latitude: 48 + y / 111_132, longitude: 2 + x / (111_320 * cos(48 * .pi / 180)))
        }
        let a = coordinate(0, 0), corner = coordinate(100, 0), b = coordinate(100, 100)
        let matcher = TripShapeMatcher(shape: [a, corner, b], stops: [a, b])!
        func position(_ offset: Double, basis: IDFMVehiclePositionBasis = .primForecast,
                      includeOffset: Bool = true) -> IDFMEstimatedVehiclePosition {
            let sample = matcher.sample(atOffset: offset)!
            return .init(coordinate: sample.coordinate, bearing: sample.bearing, basis: basis,
                         shapeOffset: includeOffset ? offset : nil)
        }
        func close(_ coordinate: CLLocationCoordinate2D, _ offset: Double) -> Bool {
            let expected = matcher.sample(atOffset: offset)!.coordinate
            return CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
                .distance(from: CLLocation(latitude: expected.latitude, longitude: expected.longitude)) < 0.05
        }
        let first = IDFMEstimatedVehicleJourney(id: "journey-1", matcher: matcher) { moment in
            let second = moment.timeIntervalSince(reference)
            if second < 0 || second >= 48 { return nil }
            return position(second < 12 ? 0 : second < 24 ? 100 : 180)
        }
        func moving(_ plan: IDFMEstimatedVehicleJourney = first) -> CoordinatorHarness {
            let harness = CoordinatorHarness()
            harness.syncEstimatedJourney(plan, routeType: 2)
            harness.sample(at: date(0), timestamp: 0)
            harness.sample(at: date(12), timestamp: 12)
            precondition(harness.estimatedDisplayLink != nil)
            return harness
        }

        let coordinator = CoordinatorHarness()
        coordinator.syncEstimatedJourney(first, routeType: 2)
        check(coordinator.estimatedRouteType == 2 && coordinator.lifecycleRefreshes == 1, "mode and lifecycle update")
        coordinator.sample(at: date(0), timestamp: 0)
        let original = coordinator.estimatedAnnotation!
        check(coordinator.mapView!.additions == 1 && coordinator.estimatedDisplayLink == nil,
              "The first position creates one annotation without an idle display link")
        check(original.basisAccessibilityLabel.contains("prévisions de passage")
              && original.basisAccessibilityLabel.contains("sans localisation GPS"), "accessibility identifies a forecast without GPS")
        coordinator.sample(at: date(1), timestamp: 1)
        coordinator.sample(at: date(11.99), timestamp: 11.99)
        check(close(original.coordinate, 0) && coordinator.lastEstimatedTick == 0 && coordinator.estimatedDisplayLink == nil,
              "One-second validity checks do not move the marker before the twelve-second interval")
        coordinator.sample(at: date(12), timestamp: 12)
        let firstLink = coordinator.estimatedDisplayLink!
        check(coordinator.estimatedAnnotation === original && close(original.coordinate, 0),
              "A new target starts a transition while keeping the existing annotation and initial coordinate")
        check(firstLink.preferredFrameRateRange.preferred == 30 && coordinator.estimatedGlide?.startedAt == 12,
              "A short display loop starts only for actual movement")
        coordinator.frame(at: date(12.3), timestamp: 12.3)
        check(close(original.coordinate, 15.625), "The intermediate frame follows the sampled shape with eased progress")
        coordinator.frame(at: date(12.6), timestamp: 12.6)
        check(close(original.coordinate, 50), "The halfway frame reaches half the route distance")
        coordinator.frame(at: date(13.21), timestamp: 13.21)
        check(close(original.coordinate, 100) && firstLink.invalidated && coordinator.estimatedDisplayLink == nil
              && coordinator.estimatedGlide == nil && coordinator.estimatedLastFrame == nil,
              "Finishing the transition reaches the exact target and stops the display loop")
        check(abs(original.bearing - matcher.sample(atOffset: 100)!.bearing) < 0.001,
              "The final heading is the tangent of the target shape position")
        coordinator.sample(at: date(23.99), timestamp: 23.99)
        check(close(original.coordinate, 100) && coordinator.estimatedDisplayLink == nil,
              "No display link runs during the remainder of the twelve-second interval")
        coordinator.sample(at: date(24), timestamp: 24)
        coordinator.frame(at: date(25.21), timestamp: 25.21)
        check(close(original.coordinate, 180), "The next update advances along the next shape segment")

        let refresh = IDFMEstimatedVehicleJourney(id: "journey-1", matcher: matcher) { _ in position(190) }
        coordinator.syncEstimatedJourney(refresh, routeType: 2)
        coordinator.sample(at: date(26), timestamp: 26)
        check(coordinator.estimatedAnnotation === original && close(original.coordinate, 180)
              && coordinator.mapView!.removals == 0 && coordinator.estimatedDisplayLink == nil,
              "A same-course forecast refresh keeps annotation identity and the twelve-second cadence")
        coordinator.sample(at: date(36), timestamp: 36)
        coordinator.frame(at: date(37.21), timestamp: 37.21)
        check(close(original.coordinate, 190), "Fresh forecasts are adopted by the next short transition")
        coordinator.sample(at: date(48), timestamp: 48)
        check(coordinator.estimatedDisplayLink == nil && coordinator.estimatedGlide == nil,
              "An unchanged or dwelling position never starts a display link")

        let expiresDuringGlide = IDFMEstimatedVehicleJourney(id: "journey-1", matcher: matcher) { moment in
            moment >= date(12.5) ? nil : position(moment < date(12) ? 0 : 100)
        }
        let expired = moving(expiresDuringGlide)
        let expiredLink = expired.estimatedDisplayLink!
        expired.frame(at: date(12.5), timestamp: 12.5)
        check(expired.estimatedAnnotation == nil && expired.mapView!.annotations.isEmpty && expiredLink.invalidated
              && expired.estimatedGlide == nil && expired.lastEstimatedTick == nil,
              "Expiry during a transition removes the marker immediately and cancels its remaining frames")
        check(!expired.estimatedRefreshTimer!.invalidated, "A future or refreshed course can still become active on a validity tick")
        expired.frame(at: date(13), timestamp: 13)
        check(expired.estimatedAnnotation == nil, "A late animation callback cannot recreate an expired marker")

        let cancelled = moving()
        let cancelledLink = cancelled.estimatedDisplayLink!
        cancelled.syncEstimatedJourney(.init(id: "journey-1", matcher: matcher) { _ in nil }, routeType: 2)
        cancelled.frame(at: date(12.2), timestamp: 12.2)
        check(cancelled.estimatedAnnotation == nil && cancelledLink.invalidated,
              "The current refreshed plan cancels the old transition when that course is no longer usable")
        let theoretical = moving()
        let theoreticalLink = theoretical.estimatedDisplayLink!
        theoretical.syncEstimatedJourney(.init(id: "journey-1", matcher: matcher) { _ in position(100, basis: .timetable) }, routeType: 2)
        theoretical.sample(at: date(13), timestamp: 13)
        check(theoretical.estimatedAnnotation == nil && theoreticalLink.invalidated && theoretical.estimatedShapeOffset == nil,
              "The one-second validity check removes a marker that lost realtime even between target updates")
        theoretical.sample(at: date(14), timestamp: 14)
        check(theoretical.mapView!.annotations.isEmpty, "A timetable-only position cannot recreate the marker")

        let switched = moving()
        let oldLink = switched.estimatedDisplayLink!
        switched.syncEstimatedJourney(.init(id: "journey-2", matcher: matcher) { _ in position(60) }, routeType: 0)
        check(switched.estimatedAnnotation == nil && oldLink.invalidated && switched.estimatedShapeOffset == nil,
              "Switching courses removes the old annotation and its route-offset transition")
        switched.sample(at: date(12.3), timestamp: 12.3)
        check(switched.estimatedAnnotation?.journeyId == "journey-2" && switched.estimatedDisplayLink == nil,
              "The new course starts at its own exact position without cross-course interpolation")

        let changedShape = moving()
        let changedAnnotation = changedShape.estimatedAnnotation!
        let changedLink = changedShape.estimatedDisplayLink!
        changedShape.syncEstimatedJourney(.init(id: "journey-1", matcher: matcher, geometryID: 2) { _ in position(80) }, routeType: 2)
        check(changedShape.estimatedAnnotation === changedAnnotation && changedLink.invalidated
              && changedShape.estimatedShapeOffset == nil && changedShape.lastEstimatedTick == nil,
              "A geometry change cancels incompatible offsets while retaining the same annotation")
        changedShape.sample(at: date(12.2), timestamp: 12.2)
        check(close(changedAnnotation.coordinate, 80) && changedShape.estimatedDisplayLink == nil,
              "Changed geometry takes its own exact sample without interpolating offsets from the previous route")

        let hidden = moving()
        let hiddenLink = hidden.estimatedDisplayLink!, hiddenTimer = hidden.estimatedRefreshTimer!
        hidden.mapView!.window = nil
        hidden.lifecycleFrame()
        check(hiddenLink.invalidated && hiddenTimer.invalidated && hidden.estimatedAnnotation == nil
              && hidden.estimatedDisplayLink == nil && hidden.estimatedRefreshTimer == nil,
              "Hiding the map stops both clocks and clears its estimated marker")
        let inactive = moving()
        let inactiveLink = inactive.estimatedDisplayLink!
        UIApplication.shared.applicationState = .inactive
        inactive.lifecycleFrame()
        UIApplication.shared.applicationState = .active
        check(inactiveLink.invalidated && inactive.estimatedAnnotation == nil && inactive.estimatedRefreshTimer == nil,
              "Backgrounding cannot leave an estimated animation running")
        let stopped = moving()
        let stopLink = stopped.estimatedDisplayLink!, stopTimer = stopped.estimatedRefreshTimer!
        stopped.stop()
        check(stopLink.invalidated && stopTimer.invalidated && stopped.estimatedGlide == nil
              && stopped.estimatedShapeOffset == nil && stopped.lastEstimatedTick == nil && stopped.estimatedAnnotation == nil,
              "Dismantling cancels the glide, validity timer and all retained marker state")

        let withoutOffsets = CoordinatorHarness()
        withoutOffsets.syncEstimatedJourney(.init(id: "legacy-position", matcher: matcher) { moment in
            position(moment < date(12) ? 0 : 100, includeOffset: false)
        }, routeType: 2)
        withoutOffsets.sample(at: date(0), timestamp: 0)
        withoutOffsets.sample(at: date(12), timestamp: 12)
        check(close(withoutOffsets.estimatedAnnotation!.coordinate, 100) && withoutOffsets.estimatedDisplayLink == nil,
              "A position without a validated shape offset never invents a screen-space animation")
        print("IDFM estimated marker: \(assertions) assertions passed")
    }
}

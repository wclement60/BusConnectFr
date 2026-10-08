import CoreLocation
import Foundation

@main private struct IDFMEstimatedVehicleGeometryTests {
    static func main() {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            count += 1
            precondition(condition(), message)
        }
        func coordinate(_ x: Double, _ y: Double) -> CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: 48 + y / 111_132,
                                   longitude: 2 + x / (111_320 * cos(48 * .pi / 180)))
        }
        func near(_ value: CLLocationCoordinate2D, _ expected: CLLocationCoordinate2D) -> Bool {
            CLLocation(latitude: value.latitude, longitude: value.longitude)
                .distance(from: CLLocation(latitude: expected.latitude, longitude: expected.longitude)) < 0.1
        }
        func angle(_ value: Double, _ expected: Double) -> Bool {
            let delta = abs(value - expected).truncatingRemainder(dividingBy: 360)
            return min(delta, 360 - delta) < 0.1
        }
        func date(_ raw: String) -> Date { ISO8601DateFormatter().date(from: raw)! }
        func matchedForecast(_ stops: [IDFMVehicleProgress.Stop], observedAt: Date)
            -> (calls: [Int: IDFMPrimCall], snapshot: IDFMPrimSnapshot) {
            // Synthetic, already associated predictions isolate the geometry
            // tests from provider matching. Each observed timestamp is fresh.
            let calls = Dictionary(uniqueKeysWithValues: stops.map { stop in
                let call = IDFMPrimCall(id: "geometry-\(stop.order)", journeyRef: "geometry-course",
                    lineRef: "STIF:Line::C01742:", stopRef: "STIF:StopPoint:Q:\(stop.order):",
                    stopName: "Geometry stop \(stop.order)", destination: "Geometry terminus",
                    sourceRecordedAt: observedAt, aimedArrival: stop.arrival, aimedDeparture: stop.departure,
                    expectedArrival: stop.arrival, expectedDeparture: stop.departure, monitored: true)
                return (stop.order, call)
            })
            return (calls, IDFMPrimSnapshot(calls: Array(calls.values), fetchedAt: observedAt,
                                           expiresAt: observedAt.addingTimeInterval(120)))
        }
        let a = coordinate(0, 0), corner = coordinate(100, 0), b = coordinate(100, 100)
        let shape = TripShapeMatcher(shape: [a, corner, b], stops: [a, b])!
        check(near(shape.sample(atOffset: 50)!.coordinate, coordinate(50, 0)), "First leg remains on the actual shape")
        check(angle(shape.sample(atOffset: 50)!.bearing, 90), "Eastbound tangent has a 90-degree bearing")
        check(near(shape.sample(atOffset: 150)!.coordinate, coordinate(100, 50)), "Second leg follows the turn rather than the straight stop chord")
        check(angle(shape.sample(atOffset: 150)!.bearing, 0), "Northbound tangent updates after the corner")
        check(near(shape.sample(atOffset: 100)!.coordinate, corner), "Halfway follows curvilinear distance to the corner")
        check(angle(shape.sample(atOffset: 100)!.bearing, 45), "Twenty-metre local tangent smooths the exact corner")
        check(near(shape.sample(atOffset: -100)!.coordinate, a), "Negative finite offset clamps to the start")
        check(near(shape.sample(atOffset: 10_000)!.coordinate, b), "Offset beyond length clamps to the end")
        check(angle(shape.sample(atOffset: 10_000)!.bearing, 0), "Terminus retains the incoming direction")
        check(shape.sample(atOffset: .nan) == nil && shape.sample(atOffset: .infinity) == nil,
              "Invalid distances never produce an annotation")
        let complete = IDFMEstimatedVehicleShape.resolve(shapes: [[a,corner,b]], stops: [a,b])
        check(complete?.isApproximate == false && near(complete!.matcher.sample(atOffset: 100)!.coordinate, corner),
              "All IDFM courses prefer a complete curved published shape over straight stop interpolation")
        let branch = [a,corner,b,coordinate(0,100),coordinate(-1000,0)]
        let partialShape = Array(branch.prefix(4))
        check(TripShapeMatcher(shape:partialShape,stops:branch.map(Optional.some))?.stopOffsets.last! == nil,
              "Fixture retains a generally fitting published shape with one missing branch stop")
        let repaired = IDFMEstimatedVehicleShape.resolve(shapes:[partialShape],stops:branch.map(Optional.some))
        check(repaired?.isApproximate == true && repaired!.matcher.stopOffsets.allSatisfy { $0 != nil },
              "A missing branch uses only the complete ordered official stop coordinates")
        let fullAfterPartial = IDFMEstimatedVehicleShape.resolve(shapes:[partialShape,branch],stops:branch.map(Optional.some))
        check(fullAfterPartial?.isApproximate == false,
              "A complete candidate wins even when a partial candidate precedes it")
        let collapsed = IDFMEstimatedVehicleShape.resolve(shapes:[[a,corner]],stops:[a,corner,b])
        check(collapsed?.isApproximate == true,
              "Different stops projected to the same shape offset require a spatial fallback")
        check(IDFMEstimatedVehicleShape.resolve(shapes:[[a,corner,b]],stops:[a,nil,b]) == nil,
              "Missing official coordinates cannot produce a speculative stop-to-stop path")
        check(IDFMEstimatedVehicleShape.resolve(shapes:[],stops:[a,.init(latitude:.nan,longitude:2)]) == nil
              && IDFMEstimatedVehicleShape.resolve(shapes:[],stops:[a,.init(latitude:91,longitude:2)]) == nil,
              "Invalid official coordinates cannot produce a native vehicle path")

        let reversed = TripShapeMatcher(shape: [b, corner, a], stops: [a, b])!
        let reverseOffset = reversed.stopOffsets[0]! + (reversed.stopOffsets[1]! - reversed.stopOffsets[0]!) * 0.75
        check(near(reversed.sample(atOffset: reverseOffset)!.coordinate, coordinate(100, 50)), "Reversed API geometry is oriented in stop order")
        check(angle(reversed.sample(atOffset: reverseOffset)!.bearing, 0), "Reversed geometry retains the course's direction")
        let duplicated = TripShapeMatcher(shape: [a, a, corner, corner, b, b], stops: [a, b])!
        check(near(duplicated.sample(atOffset: 100)!.coordinate, corner), "Zero-length vertices do not break binary search")
        check(angle(duplicated.sample(atOffset: 0)!.bearing, 90), "Repeated first vertices still produce the outgoing bearing")

        let c = coordinate(0, 100), end = coordinate(-100, 0)
        let loopStops = [a, corner, b, c, a, end]
        let loop = TripShapeMatcher(shape: loopStops, stops: loopStops.map(Optional.some))!
        check(loop.stopOffsets[4]! > loop.stopOffsets[0]! + 350, "Repeated station has a distinct later curvilinear offset")
        let returning = loop.sample(atOffset: (loop.stopOffsets[3]! + loop.stopOffsets[4]!) / 2)!
        check(near(returning.coordinate, coordinate(0, 50)) && angle(returning.bearing, 180),
              "Second visit approaches the station along the return leg")
        let hairpin = TripShapeMatcher(shape: [a, corner, a, end], stops: [a, corner, a, end])!
        check(angle(hairpin.sample(atOffset: 100)!.bearing, 270), "Coincident tangent endpoints at a U-turn prefer the outgoing direction")
        check(TripShapeMatcher(shape: [], stops: [a, b]) == nil, "Missing shape has no straight-line fallback")
        check(TripShapeMatcher(shape: [a, a], stops: [a, b]) == nil, "A degenerate shape is rejected")

        let start = date("2026-09-27T23:59:00+02:00")
        let endTime = date("2026-09-28T00:01:00+02:00")
        let stops = [
            IDFMVehicleProgress.Stop(order: 2, arrival: nil, departure: start, isCancelled: false),
            IDFMVehicleProgress.Stop(order: 7, arrival: endTime, departure: endTime.addingTimeInterval(30), isCancelled: false),
        ]
        let initialForecast = matchedForecast(stops, observedAt: start.addingTimeInterval(29))
        let journey = IDFMEstimatedVehicleJourney(id: "synthetic-L", stops: stops,
            calls: initialForecast.calls, snapshot: initialForecast.snapshot, matcher: shape)
        let middle = journey.position(at: start.addingTimeInterval(60))!
        check(near(middle.coordinate, corner), "Midnight interpolation uses complete absolute dates")
        check(middle.basis == .primForecast, "Visible estimates always have a matched PRIM basis")
        check(journey.position(at: start.addingTimeInterval(-1)) == nil, "No estimate before service starts")
        check(journey.position(at: endTime.addingTimeInterval(31)) == nil, "No estimate after the final departure")
        let dwelling = journey.position(at: endTime.addingTimeInterval(10))!
        check(near(dwelling.coordinate, b), "Arrival/departure dwell remains fixed at the station")
        let theoryOnly = IDFMEstimatedVehicleJourney(id: "theory-only", stops: stops,
            calls: [:], snapshot: nil, matcher: shape)
        check(theoryOnly.position(at: start.addingTimeInterval(60)) == nil,
              "A running theoretical course alone never displays an IDFM vehicle")
        let unassociated = IDFMEstimatedVehicleJourney(id: "unassociated", stops: stops,
            calls: [:], snapshot: initialForecast.snapshot, matcher: shape)
        check(unassociated.position(at: start.addingTimeInterval(60)) == nil,
              "Fresh line forecasts without selected-course associations never display an IDFM vehicle")
        let undelivered = IDFMEstimatedVehicleJourney(id: "undelivered", stops: stops,
            calls: initialForecast.calls,
            snapshot: IDFMPrimSnapshot(calls: [], fetchedAt: start.addingTimeInterval(29),
                                      expiresAt: start.addingTimeInterval(149)), matcher: shape)
        check(undelivered.position(at: start.addingTimeInterval(60)) == nil,
              "An old match cannot borrow a new unrelated envelope to display a vehicle")
        let missingSnapshot = IDFMEstimatedVehicleJourney(id: "missing-snapshot", stops: stops,
            calls: initialForecast.calls, snapshot: nil, matcher: shape)
        check(missingSnapshot.position(at: start.addingTimeInterval(60)) == nil,
              "Associated calls without their valid source snapshot cannot display a vehicle")

        var paris = Calendar(identifier: .gregorian)
        paris.timeZone = TimeZone(identifier: "Europe/Paris")!
        let selectedDay = paris.dateInterval(of: .day, for: start)!
        let midnight = selectedDay.end
        var retainedPlan = journey
        retainedPlan.serviceDay = selectedDay
        check(retainedPlan.position(at: midnight.addingTimeInterval(-0.001)) != nil,
              "A selected-day plan remains visible immediately before Paris midnight")
        check(retainedPlan.position(at: midnight) == nil,
              "The selected-day upper bound is exclusive even while the course continues")
        check(retainedPlan.position(at: midnight.addingTimeInterval(10)) == nil,
              "MapKit resuming yesterday's retained plan cannot revive its annotation")
        check(journey.position(at: midnight.addingTimeInterval(10)) != nil,
              "Unbounded geometry still supports legitimate courses crossing midnight")
        var nextDayPlan = journey
        nextDayPlan.serviceDay = paris.dateInterval(of: .day, for: midnight)!
        check(nextDayPlan.position(at: midnight.addingTimeInterval(-0.001)) == nil,
              "The next selected day cannot display its plan before the lower bound")
        check(nextDayPlan.position(at: midnight) != nil,
              "The selected-day lower bound includes midnight for an active overnight course")
        check(nextDayPlan.position(at: midnight.addingTimeInterval(10)) != nil,
              "A rebuilt plan for the new Paris day can display its active overnight course")

        let autumnStart = date("2026-10-25T23:59:00+01:00")
        let autumnEnd = date("2026-10-26T00:01:00+01:00")
        let autumnDay = paris.dateInterval(of: .day, for: autumnStart)!
        let autumnStops = [
            IDFMVehicleProgress.Stop(order: 1, arrival: nil, departure: autumnStart, isCancelled: false),
            IDFMVehicleProgress.Stop(order: 2, arrival: autumnEnd, departure: autumnEnd, isCancelled: false),
        ]
        let autumnForecast = matchedForecast(autumnStops, observedAt: autumnStart.addingTimeInterval(29))
        let autumnPlan = IDFMEstimatedVehicleJourney(id: "autumn-midnight", stops: autumnStops,
            calls: autumnForecast.calls, snapshot: autumnForecast.snapshot, matcher: shape, serviceDay: autumnDay)
        check(autumnDay.duration == 25 * 3600, "Paris day bounds preserve the 25-hour autumn clock-change day")
        check(autumnPlan.position(at: autumnDay.end.addingTimeInterval(-1)) != nil,
              "A DST-day plan is not prematurely hidden by a fixed 24-hour cutoff")
        check(autumnPlan.position(at: autumnDay.end) == nil,
              "Even a DST-day retained plan expires exactly at the next Paris midnight")

        let observedAt = start.addingTimeInterval(59)
        var callA = IDFMPrimCall(id: "synthetic-a", journeyRef: "test-journey", lineRef: "STIF:Line::C01742:",
            stopRef: "STIF:StopPoint:Q:1:", stopName: "A", destination: "B")
        callA.sourceRecordedAt = observedAt
        callA.aimedDeparture = start
        callA.expectedDeparture = start.addingTimeInterval(20)
        var callB = IDFMPrimCall(id: "synthetic-b", journeyRef: "test-journey", lineRef: "STIF:Line::C01742:",
            stopRef: "STIF:StopPoint:Q:2:", stopName: "B", destination: "B")
        callB.sourceRecordedAt = observedAt
        callB.aimedArrival = endTime
        callB.expectedArrival = endTime.addingTimeInterval(20)
        callB.expectedDeparture = endTime.addingTimeInterval(50)
        let forecast = IDFMPrimSnapshot(calls: [callA, callB], fetchedAt: observedAt,
                                       expiresAt: start.addingTimeInterval(90))
        let predictedJourney = IDFMEstimatedVehicleJourney(id: "predicted", stops: stops,
            calls: [2: callA, 7: callB], snapshot: forecast, matcher: shape)
        let predicted = predictedJourney.position(at: start.addingTimeInterval(60))!
        check(predicted.basis == .primForecast, "Fresh matched calls retain the PRIM estimate label")
        check(near(predicted.coordinate, coordinate(200.0 / 3, 0)), "Actual forecast seconds, not rounded minute delays, determine geometry")
        let sharedFeedCalls = [2: callA, 7: callB].mapValues { input in
            var output = input
            output.source = .idfmGTFS
            output.sourceRecordedAt = nil
            output.feedTimestamp = observedAt.addingTimeInterval(-10)
            output.serviceDay = "2026-09-27"
            output.monitored = true
            output.collectionFetchedAt = observedAt
            output.collectionExpiresAt = observedAt.addingTimeInterval(60)
            return output
        }
        let sharedFeedJourney = IDFMEstimatedVehicleJourney(id: "shared-feed", stops: stops,
            calls: sharedFeedCalls, snapshot: IDFMPrimSnapshot(calls: Array(sharedFeedCalls.values),
                fetchedAt: observedAt, expiresAt: observedAt.addingTimeInterval(60)), matcher: shape)
        let sharedFeedPosition = sharedFeedJourney.position(at: start.addingTimeInterval(60))
        check(sharedFeedPosition?.basis == .primForecast
              && near(sharedFeedPosition!.coordinate, predicted.coordinate),
              "Shared GTFS forecasts display the same mode icon on the shape as matched PRIM forecasts")
        let sharedFeedLater = sharedFeedJourney.position(at: start.addingTimeInterval(100))
        check(sharedFeedLater != nil && near(sharedFeedLater!.coordinate, coordinate(100, 100.0 / 3))
              && angle(sharedFeedLater!.bearing, 0),
              "The shared-feed icon advances locally around the curve with its heading")
        check(sharedFeedJourney.position(at: observedAt.addingTimeInterval(60)) == nil,
              "A shared-feed icon disappears at collection expiry instead of continuing on the timetable")
        check(abs((sharedFeedPosition?.shapeOffset ?? -1) - 200.0 / 3) < 0.001,
              "A position retains its actual shape offset so a transition never reprojects a loop coordinate")
        let cornerGlide = IDFMEstimatedVehicleGlide(fromOffset: 50, toOffset: 150,
            startedAt: 100, journey: sharedFeedJourney)
        let glideStart = cornerGlide.position(at: start.addingTimeInterval(60), timestamp: 100)!
        check(near(glideStart.coordinate, coordinate(50,0)) && glideStart.shapeOffset == 50,
              "A transition begins at the previously displayed curvilinear offset")
        let glideQuarter = cornerGlide.position(at: start.addingTimeInterval(60.3), timestamp: 100.3)!
        check(near(glideQuarter.coordinate, coordinate(65.625,0)),
              "Ease-in follows the first actual shape segment instead of a straight chord to the target")
        let glideMiddle = cornerGlide.position(at: start.addingTimeInterval(60.6), timestamp: 100.6)!
        check(near(glideMiddle.coordinate, corner) && abs((glideMiddle.shapeOffset ?? -1) - 100) < 0.001,
              "A half-finished transition follows the real L-shaped corner")
        check(angle(glideMiddle.bearing,45) && glideMiddle.basis == .primForecast,
              "The animated heading comes from the local shape tangent with the forecast basis intact")
        let glideEnd = cornerGlide.position(at: start.addingTimeInterval(61.2), timestamp: 101.2)!
        check(near(glideEnd.coordinate, coordinate(100,50)) && glideEnd.shapeOffset == 150,
              "The transition finishes at the exact new sampled offset after 1.2 seconds")
        check(!cornerGlide.isFinished(at:101.19) && cornerGlide.isFinished(at:101.2),
              "The frame clock stops at the transition boundary instead of remaining continuously active")
        check(near(cornerGlide.position(at:start.addingTimeInterval(62),timestamp:102)!.coordinate,glideEnd.coordinate),
              "Delayed final frames remain clamped to the intended target")
        check(near(cornerGlide.position(at:start.addingTimeInterval(60),timestamp:99.99)!.coordinate,glideStart.coordinate),
              "A display-link timestamp just before scheduling is clamped to the starting point")
        let expiringGlide = IDFMEstimatedVehicleGlide(fromOffset:50,toOffset:150,
            startedAt:100,journey:sharedFeedJourney)
        check(expiringGlide.position(at:start.addingTimeInterval(118.5),timestamp:100) != nil
              && expiringGlide.position(at:start.addingTimeInterval(119),timestamp:100.5) == nil,
              "A fresh-to-expired transition disappears midway using actual time, never an interpolated event clock")
        let theoryGlide = IDFMEstimatedVehicleGlide(fromOffset:50,toOffset:150,startedAt:100,journey:theoryOnly)
        check(theoryGlide.position(at:start.addingTimeInterval(60),timestamp:100.6) == nil,
              "An animation cannot create a vehicle from theoretical hours")
        check(IDFMEstimatedVehicleGlide(fromOffset:-1,toOffset:150,startedAt:100,journey:sharedFeedJourney)
                .position(at:start.addingTimeInterval(60),timestamp:100.6) == nil
              && IDFMEstimatedVehicleGlide(fromOffset:50,toOffset:300,startedAt:100,journey:sharedFeedJourney)
                .position(at:start.addingTimeInterval(60),timestamp:100.6) == nil,
              "Offsets outside this exact course cannot be clamped into fabricated animation positions")
        check(cornerGlide.position(at:start.addingTimeInterval(60),timestamp:.nan) == nil
              && cornerGlide.isFinished(at:.nan),
              "An invalid frame clock cannot produce a coordinate or keep its animation active")
        let stationaryGlide = IDFMEstimatedVehicleGlide(fromOffset:100,toOffset:100,startedAt:100,journey:sharedFeedJourney)
        check(near(stationaryGlide.position(at:start.addingTimeInterval(60),timestamp:100.6)!.coordinate,corner),
              "An equal-offset transition stays precisely at its stop")
        let approximation = IDFMEstimatedVehicleShape.resolve(shapes:[],stops:[a,b])!
        let approximateJourney = IDFMEstimatedVehicleJourney(id:"native-approximation",stops:stops,
            calls:sharedFeedCalls,snapshot:sharedFeedJourney.snapshot,matcher:approximation.matcher)
        check(approximation.isApproximate && approximateJourney.position(at:start.addingTimeInterval(60)) != nil,
              "Fresh matched native events can animate along official stop segments when route geometry is unavailable")
        check(approximateJourney.position(at:observedAt.addingTimeInterval(60)) == nil,
              "Spatial approximation does not extend the source forecast expiry")
        let noPredictions = IDFMEstimatedVehicleJourney(id:"no-native-forecast",stops:stops,
            calls:[:],snapshot:nil,matcher:approximation.matcher)
        check(noPredictions.position(at:start.addingTimeInterval(60)) == nil,
              "A fallback path cannot display a vehicle without matched realtime events")
        var retainedForecastPlan = predictedJourney
        retainedForecastPlan.serviceDay = selectedDay
        check(retainedForecastPlan.position(at: midnight.addingTimeInterval(10)) == nil,
              "Still-fresh PRIM calls cannot revive a retained plan for a historical day")
        check(predictedJourney.position(at: start.addingTimeInterval(90)) == nil,
              "The vehicle disappears exactly when its PRIM envelope expires")
        check(predictedJourney.position(at: start.addingTimeInterval(91)) == nil,
              "Expired forecasts never fall back to a theoretical vehicle during animation")
        var sourceStaleCalls = initialForecast.calls
        for order in sourceStaleCalls.keys {
            sourceStaleCalls[order]?.sourceRecordedAt = start.addingTimeInterval(-61)
        }
        let sourceStale = IDFMEstimatedVehicleJourney(id: "source-stale", stops: stops,
            calls: sourceStaleCalls,
            snapshot: IDFMPrimSnapshot(calls: Array(sourceStaleCalls.values),
                                      fetchedAt: start.addingTimeInterval(59),
                                      expiresAt: start.addingTimeInterval(149)), matcher: shape)
        check(sourceStale.position(at: start.addingTimeInterval(60)) == nil,
              "Freshly downloaded stale source observations cannot sustain a vehicle")
        let leading = IDFMEstimatedVehicleJourney(id: "leading-approach", stops: stops,
            calls: [7: callB],
            snapshot: IDFMPrimSnapshot(calls: [callB], fetchedAt: observedAt,
                                      expiresAt: start.addingTimeInterval(90)), matcher: shape)
        let approaching = leading.position(at: start.addingTimeInterval(60))
        check(approaching?.basis == .primForecast && near(approaching!.coordinate, coordinate(200.0 / 3, 0)),
              "The leading approach retains its real upcoming PRIM forecast when departed calls disappear")
        callB.isCancelled = true
        let cancellation = IDFMPrimSnapshot(calls: [callA, callB], fetchedAt: observedAt,
                                           expiresAt: start.addingTimeInterval(90))
        let cancelledJourney = IDFMEstimatedVehicleJourney(id: "cancelled", stops: stops,
            calls: [2: callA, 7: callB], snapshot: cancellation, matcher: shape)
        check(cancelledJourney.position(at: start.addingTimeInterval(60)) == nil, "A fresh cancellation suppresses the estimated annotation")

        let missing = TripShapeMatcher(shape: [a, corner, b], stops: [a, nil, b])!
        let missingStops = [stops[0],
            IDFMVehicleProgress.Stop(order: 3, arrival: start.addingTimeInterval(60), departure: start.addingTimeInterval(60), isCancelled: false),
            stops[1]]
        let missingForecast = matchedForecast(missingStops, observedAt: start.addingTimeInterval(29))
        let unprojected = IDFMEstimatedVehicleJourney(id: "missing-offset", stops: missingStops,
            calls: missingForecast.calls, snapshot: missingForecast.snapshot, matcher: missing)
        check(unprojected.position(at: start.addingTimeInterval(30)) == nil, "Missing endpoint offset refuses invented coordinates")
        let mismatched = IDFMEstimatedVehicleJourney(id: "mismatched", stops: missingStops,
            calls: missingForecast.calls, snapshot: missingForecast.snapshot, matcher: shape)
        check(mismatched.position(at: start.addingTimeInterval(30)) == nil, "Shape indexes must match the current stop list")

        let loopTimes = loopStops.indices.map { index in
            IDFMVehicleProgress.Stop(order: index * 3 + 1, arrival: start.addingTimeInterval(Double(index * 60)),
                                     departure: start.addingTimeInterval(Double(index * 60)), isCancelled: false)
        }
        let loopForecast = matchedForecast(loopTimes, observedAt: start.addingTimeInterval(209))
        let loopJourney = IDFMEstimatedVehicleJourney(id: "loop", stops: loopTimes,
            calls: loopForecast.calls, snapshot: loopForecast.snapshot, matcher: loop)
        check(near(loopJourney.position(at: start.addingTimeInterval(210))!.coordinate, coordinate(0, 37.5)),
              "Journey indexes preserve the later occurrence of a loop station")
        let loopGlide = IDFMEstimatedVehicleGlide(fromOffset:350,toOffset:450,startedAt:0,journey:loopJourney)
        let repeatedVisit = loopGlide.position(at:start.addingTimeInterval(210),timestamp:0.6)!
        check(near(repeatedVisit.coordinate,a) && repeatedVisit.shapeOffset == 400,
              "Animating a repeated stop keeps the later loop occurrence rather than reprojecting onto the route origin")

        let zeroDwellStops = [0.0, 120, 240].enumerated().map { index, seconds in
            IDFMVehicleProgress.Stop(order: index + 1, arrival: start.addingTimeInterval(seconds),
                departure: start.addingTimeInterval(seconds), isCancelled: false)
        }
        let zeroDwellForecast = matchedForecast(zeroDwellStops, observedAt: start.addingTimeInterval(100))
        let zeroDwellMatcher = TripShapeMatcher(shape: [a,corner,b], stops: [a,corner,b])!
        let pausingJourney = IDFMEstimatedVehicleJourney(id: "zero-dwell", stops: zeroDwellStops,
            calls: zeroDwellForecast.calls, snapshot: zeroDwellForecast.snapshot, matcher: zeroDwellMatcher)
        check(near(pausingJourney.position(at: start.addingTimeInterval(107))!.coordinate,
                   coordinate(100 * 107.0 / 108, 0)),
              "The production map plan approaches a zero-dwell stop before its bounded visual pause")
        check(near(pausingJourney.position(at: start.addingTimeInterval(108))!.coordinate, corner)
              && near(pausingJourney.position(at: start.addingTimeInterval(119))!.coordinate, corner),
              "A zero-dwell API prediction keeps the displayed icon at the bus stop for twelve seconds")
        check(near(pausingJourney.position(at: start.addingTimeInterval(120))!.coordinate, corner)
              && near(pausingJourney.position(at: start.addingTimeInterval(132))!.coordinate,
                      coordinate(100,100.0 / 9)),
              "The displayed vehicle resumes along the outgoing geometry at the published departure")
        check(zeroDwellForecast.calls[2]?.expectedArrival == start.addingTimeInterval(120)
              && zeroDwellForecast.calls[2]?.expectedDeparture == start.addingTimeInterval(120),
              "Map-only pauses do not change expected times used by timetable badges")
        check(pausingJourney.position(at: start.addingTimeInterval(220)) == nil,
              "A visual stopping model cannot keep the icon alive after the forecast collection expires")

        let fixtures = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let shapeData = try! Data(contentsOf: fixtures.appendingPathComponent("cityway-rera-2026-09-27-direction2-shapes.json"))
        let shapeJSON = try! JSONSerialization.jsonObject(with: shapeData) as! [String: Any]
        let realShapes = (shapeJSON["polylines"] as! [[[Double]]]).map { line in
            line.map { CLLocationCoordinate2D(latitude: $0[1], longitude: $0[0]) }
        }
        let scheduleData = try! Data(contentsOf: fixtures.appendingPathComponent("cityway-rera-2026-09-27-direction2-sample.json"))
        let scheduleJSON = try! JSONSerialization.jsonObject(with: scheduleData) as! [String: Any]
        let rows = IDFMStopHours.normalized(scheduleJSON["stopHours"] as! [[String: Any]])
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "Europe/Paris")!
        format.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        var realStops: [IDFMVehicleProgress.Stop] = []
        var realCoordinates: [CLLocationCoordinate2D?] = []
        for row in rows {
            let hours = row["hours"] as! [[String: Any]]
            guard let hour = hours.first(where: { (($0["destination"] as? [String: Any])?["vehicleJourneyId"] as? Int) == 126665940 }) else { continue }
            let stop = row["stop"] as! [String: Any]
            realStops.append(IDFMVehicleProgress.Stop(order: row["order"] as! Int,
                arrival: (hour["arrivalDateTime"] as? String).flatMap { format.date(from: $0) },
                departure: format.date(from: hour["dateTime"] as! String)!, isCancelled: false))
            realCoordinates.append(CLLocationCoordinate2D(latitude: stop["latitude"] as! Double,
                                                          longitude: stop["longitude"] as! Double))
        }
        let realMatcher = TripShapeMatcher.best(shapes: realShapes, stops: realCoordinates)
        check(realMatcher != nil, "Actual RER A Cityway shape matches Cergy-le-Haut → Torcy course 126665940")
        check(realMatcher!.stopOffsets.allSatisfy { $0 != nil }, "Every actual stop has an ordered shape offset")
        check(realMatcher!.stopOffsets.compactMap { $0 }.sorted() == realMatcher!.stopOffsets.compactMap { $0 },
              "Actual RER A course offsets never reverse across stations")
        var realSamples = 0
        for index in 0..<(realStops.count - 1) {
            let departure = realStops[index].departure
            let arrival = realStops[index + 1].arrival ?? realStops[index + 1].departure
            guard arrival > departure else { continue }
            let sampleDate = departure.addingTimeInterval(arrival.timeIntervalSince(departure) / 2)
            // Real RER geometry with fresh synthetic forecasts at each sample;
            // this test verifies the curve and bearing, not a provider join.
            let realForecast = matchedForecast(realStops, observedAt: sampleDate.addingTimeInterval(-1))
            let realJourney = IDFMEstimatedVehicleJourney(id: "IDFM:C01742|126665940|20260927", stops: realStops,
                calls: realForecast.calls, snapshot: realForecast.snapshot, matcher: realMatcher!)
            if let sample = realJourney.position(at: sampleDate) {
                check(CLLocationCoordinate2DIsValid(sample.coordinate) && sample.bearing >= 0 && sample.bearing < 360,
                      "Actual course yields a finite position and oriented bearing")
                check(sample.basis == .primForecast, "Actual RER geometry displays only a forecast-based vehicle")
                realSamples += 1
            }
        }
        check(realSamples == realStops.count - 1, "Actual RER A course is estimable on every interstation segment")
        print("Actual RER A geometry: \(realStops.count) stops, \(realSamples) estimated segments, mean fit \(String(format: "%.1f", realMatcher!.fitMeters)) m")

        let densePoints = (0..<10_001).map { coordinate(Double($0), 0) }
        let dense = TripShapeMatcher(shape: densePoints, stops: [densePoints.first!, densePoints.last!])!
        var checksum = 0.0
        let began = Date()
        for i in 0..<100_000 {
            let sample = dense.sample(atOffset: Double(i % 10_000) + 0.5)!
            checksum += sample.coordinate.longitude + sample.bearing
        }
        let elapsed = Date().timeIntervalSince(began)
        check(checksum.isFinite && checksum > 0, "Dense-shape samples remain valid")
        print("IDFM estimated geometry passed: \(count) assertions; 100k samples / 10k vertices in \(String(format: "%.3f", elapsed)) s")
    }
}

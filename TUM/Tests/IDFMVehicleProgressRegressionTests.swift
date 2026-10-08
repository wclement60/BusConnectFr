import Foundation

@main private struct Tests {
    static func main() {
        var checks = 0
        func require(_ condition: Bool, _ reason: String) { precondition(condition, reason); checks += 1 }
        let zero = IDFMPrimParser.date("2026-09-27T21:58:00Z")! // 23:58 Paris, crossing midnight below.
        func time(_ seconds: Double) -> Date { zero.addingTimeInterval(seconds) }
        func stop(_ order: Int, _ arrival: Double?, _ departure: Double, cancelled: Bool = false) -> IDFMVehicleProgress.Stop {
            .init(order: order, arrival: arrival.map(time), departure: time(departure), isCancelled: cancelled)
        }
        let stops = [stop(1, -30, 0), stop(3, 120, 150), stop(8, 270, 270)]
        func call(_ order: Int, _ arrival: Double?, _ departure: Double?, recorded: Double = 40) -> IDFMPrimCall {
            IDFMPrimCall(id: "call\(order)", journeyRef: "one-matched-course", lineRef: "STIF:Line::C01742:",
                         stopRef: "STIF:StopArea:SP:\(order):", stopName: "Station", destination: "Terminus",
                         sourceRecordedAt: time(recorded), expectedArrival: arrival.map(time), expectedDeparture: departure.map(time))
        }
        func resolve(_ rows: [IDFMVehicleProgress.Stop] = stops, _ calls: [Int: IDFMPrimCall] = [:],
                     now: Double = 60, fetched: Double? = nil, expires: Double? = nil,
                     fallback: Bool = true, delivered: [IDFMPrimCall]? = nil,
                     dwell: TimeInterval = 0) -> IDFMVehicleProgress.Position? {
            let snapshot = calls.isEmpty ? nil : IDFMPrimSnapshot(calls: delivered ?? Array(calls.values),
                fetchedAt: time(fetched ?? now), expiresAt: time(expires ?? (now + 30)))
            return IDFMVehicleProgress.resolve(stops: rows, calls: calls, snapshot: snapshot, at: time(now),
                allowTimetableFallback: fallback, estimatedDwellDuration: dwell)
        }
        var value = resolve()
        require(value?.fromIndex == 0 && value?.toIndex == 1 && value?.fraction == 0.5 && value?.basis == .timetable,
                "No RT data interpolates only the adjacent course visits with an explicit theoretical basis")
        require(IDFMVehiclePositionBasis.timetable.label == "Position théorique"
                && IDFMVehiclePositionBasis.primForecast.label == "Position estimée", "The labels distinguish estimate and schedule from measured GPS")
        require(resolve(fallback: false) == nil, "The caller can prohibit timetable fallback")
        value = resolve(now: -15)
        require(value?.fromIndex == 0 && value?.toIndex == 0 && value?.fraction == 0, "The vehicle stays at the origin during its published dwell")
        value = resolve(now: 135)
        require(value?.fromIndex == 1 && value?.toIndex == 1, "Arrival to departure holds at the station across Paris midnight")
        value = resolve(now: 210)
        require(value?.fromIndex == 1 && value?.toIndex == 2 && value?.fraction == 0.5, "Absolute dates handle the trip continuing after midnight")
        require(resolve(now: -31) == nil && resolve(now: 270) == nil && resolve(now: 500) == nil,
                "No extrapolation before the first arrival or after the terminal arrival")
        require(resolve(now: 0)?.fraction == 0 && resolve(now: 120)?.fromIndex == 1
                && resolve(now: 150)?.toIndex == 2, "Exact arrival and departure boundaries select one interval")

        let delayed = [1: call(1, 0, 30), 3: call(3, 180, 210), 8: call(8, 330, 330)]
        value = resolve(stops, delayed, now: 90)
        require(value?.basis == .primForecast && abs((value?.fraction ?? -1) - 0.4) < 0.000001,
                "Fresh forecasts use their own delayed arrival/departure boundaries, not theoretical progress")
        let primPosition = value
        let transit = delayed.mapValues { input in
            var output = input
            output.source = .transit
            output.sourceRecordedAt = nil
            output.monitored = true
            output.collectionFetchedAt = time(60)
            output.collectionExpiresAt = time(120)
            return output
        }
        require(transit.values.allSatisfy { $0.sourceRecordedAt == nil && $0.isFreshRealtime(at: time(90)) },
                "Transit forecasts use their own collection freshness without inventing an observation date")
        value = resolve(stops, transit, now: 90, fetched: 60, expires: 120, fallback: false)
        require(value?.fromIndex == primPosition?.fromIndex && value?.toIndex == primPosition?.toIndex
                && value?.fraction == primPosition?.fraction && value?.basis == .primForecast,
                "Matched Transit forecasts move the estimated icon between the same adjacent stops as PRIM")
        let movingTransit = resolve(stops, transit, now: 110, fetched: 60, expires: 120, fallback: false)
        require((movingTransit?.fraction ?? -1) > (value?.fraction ?? -1) && movingTransit?.toIndex == 1,
                "A valid Transit collection continues advancing the icon locally without another fetch")
        var invertedTransit = transit
        invertedTransit[8]?.expectedArrival = time(150)
        invertedTransit[8]?.expectedDeparture = time(160)
        require(resolve(stops, invertedTransit, now: 90, fetched: 60, expires: 120, fallback: false) == nil,
                "A valid current segment cannot hide a downstream chronology inversion; retain timeline observations but suppress the icon")
        require(resolve(stops, transit, now: 120, fetched: 60, expires: 120, fallback: false) == nil,
                "Transit movement expires exactly 60 seconds after collection when timetable fallback is disabled")
        require(resolve(stops, transit, now: 120, fetched: 110, expires: 170, fallback: false) == nil,
                "A newer snapshot cannot extend the original Transit calls' collection expiry")
        let gtfs = delayed.mapValues { input in
            var output = input
            output.source = .idfmGTFS
            output.sourceRecordedAt = nil
            output.feedTimestamp = time(40)
            output.serviceDay = "2026-09-27"
            output.monitored = true
            output.collectionFetchedAt = time(60)
            output.collectionExpiresAt = time(120)
            return output
        }
        value = resolve(stops, gtfs, now: 90, fetched: 60, expires: 120, fallback: false)
        require(value?.fromIndex == primPosition?.fromIndex && value?.toIndex == primPosition?.toIndex
                && value?.fraction == primPosition?.fraction && value?.basis == .primForecast,
                "The shared IDFM GTFS feed moves one selected-course icon without inventing a GPS observation")
        let gtfsApproach = resolve(stops, [3: gtfs[3]!, 8: gtfs[8]!], now: 90,
                                  fetched: 60, expires: 120)
        require(gtfsApproach?.fromIndex == 0 && gtfsApproach?.toIndex == 1
                && gtfsApproach?.fraction == 0.25 && gtfsApproach?.basis == .primForecast,
                "An upcoming GTFS forecast still supports the bounded approach after departed calls disappear")
        require(resolve(stops, gtfs, now: 120, fetched: 60, expires: 120, fallback: false) == nil,
                "The icon disappears when the GTFS collection expires")
        var oldGTFS = gtfs
        for order in oldGTFS.keys { oldGTFS[order]?.feedTimestamp = time(-31) }
        require(resolve(stops, oldGTFS, now: 90, fetched: 60, expires: 120, fallback: false) == nil,
                "Collecting an old shared feed cannot refresh a vehicle position")
        var invertedGTFS = gtfs
        invertedGTFS[8]?.expectedArrival = time(150)
        invertedGTFS[8]?.expectedDeparture = time(160)
        require(resolve(stops, invertedGTFS, now: 90, fetched: 60, expires: 120, fallback: false) == nil,
                "The shared-feed path cannot produce an icon from contradictory course intervals")
        let passingStops = [stop(1, 0, 0), stop(3, 120, 120), stop(8, 240, 240)]
        let passingCalls = [1: call(1, 0, 0), 3: call(3, 120, 120), 8: call(8, 240, 240)]
        value = resolve(passingStops, passingCalls, now: 54, dwell: 12)
        require(value?.fromIndex == 0 && value?.toIndex == 1 && value?.fraction == 0.5,
                "The visual-only pause reserves twelve seconds from a known incoming forecast leg")
        value = resolve(passingStops, passingCalls, now: 108, dwell: 12)
        require(value?.fromIndex == 1 && value?.toIndex == 1 && value?.basis == .primForecast,
                "An arrival equal to departure receives a bounded visual pause before departure")
        require(resolve(passingStops, passingCalls, now: 119.999, dwell: 12)?.fromIndex == 1
                && resolve(passingStops, passingCalls, now: 119.999, dwell: 12)?.toIndex == 1,
                "The icon stays at the stop throughout the visual pause")
        value = resolve(passingStops, passingCalls, now: 120, dwell: 12)
        require(value?.fromIndex == 1 && value?.toIndex == 2 && value?.fraction == 0,
                "The icon resumes exactly at the published departure")
        require(resolve(passingStops, passingCalls, now: 132, dwell: 12)?.fraction == 1.0 / 9.0,
                "The icon advances again after its visual stop without another API call")
        require(passingCalls[3]?.expectedArrival == time(120) && passingCalls[3]?.expectedDeparture == time(120),
                "Visual dwell leaves both upstream timestamps unchanged for the timeline")
        value = resolve(passingStops, passingCalls, now: 60, dwell: 0)
        require(value?.fraction == 0.5 && resolve(passingStops, passingCalls, now: 60, dwell: .nan)?.fraction == 0.5,
                "The temporal API keeps its original interpolation unless a finite visual pause is requested")
        value = resolve([stop(1, 0, 0), stop(3, 24, 24)],
            [1:call(1,0,0,recorded:0),3:call(3,24,24,recorded:0)],now:18,dwell:12)
        require(value?.fromIndex == 1 && value?.toIndex == 1,
                "A short known incoming leg caps the visual pause to one quarter of the leg")
        value = resolve([stop(1, 0, 0), stop(3, 23, 23)],
            [1:call(1,0,0,recorded:0),3:call(3,23,23,recorded:0)],now:20,dwell:12)
        require(value?.fromIndex == 0 && value?.toIndex == 1,
                "Incoming legs shorter than twenty-four seconds retain the published interpolation")
        value = resolve(passingStops, [3:passingCalls[3]!,8:passingCalls[8]!],now:110,dwell:12)
        require(value?.fromIndex == 0 && value?.toIndex == 1,
                "A missing preceding forecast cannot manufacture a visual stop in the leading approach")
        require(resolve(passingStops, passingCalls,now:110,expires:110,fallback:false,dwell:12) == nil,
                "A pause never survives realtime expiry")
        require(resolve(passingStops,now:110,dwell:12)?.toIndex == 1
                && resolve(passingStops,now:110,dwell:12)?.fromIndex == 0,
                "Pure theoretical fallback does not gain an artificial visual pause")
        require(resolve(stops,delayed,now:90,dwell:12)?.fraction == primPosition?.fraction,
                "Published arrival and departure dwell is authoritative over the visual default")
        value = resolve(stops, delayed, now: 195)
        // RecordedAt40 is now155 seconds old, so this is an explicit theoretical fallback.
        require(value?.basis == .timetable, "An old upstream observation is not refreshed by a new proxy fetch time")
        let later = delayed.mapValues { input in var output = input; output.sourceRecordedAt = time(190); return output }
        value = resolve(stops, later, now: 195)
        require(value?.basis == .primForecast && value?.fromIndex == 1 && value?.toIndex == 1,
                "A fresh predicted dwell holds the vehicle at the proper station")
        require(resolve(stops, delayed, now: 90, expires: 90)?.basis == .timetable
                && resolve(stops, delayed, now: 90, expires: 90, fallback: false) == nil,
                "Expired PRIM data cannot move a vehicle; any allowed fallback remains labelled theoretical")
        require(resolve(stops, delayed, now: 90, fetched: 92)?.basis == .timetable,
                "Future proxy collections outside the existing allowance are not live")
        let future = delayed.mapValues { input in var output = input; output.sourceRecordedAt = time(90.01); return output }
        require(resolve(stops, future, now: 90)?.basis == .timetable, "Even a slightly future source observation is rejected")
        let missingDates = delayed.mapValues { input in var output = input; output.sourceRecordedAt = nil; return output }
        require(resolve(stops, missingDates, now: 90)?.basis == .timetable, "Missing source timestamps never inherit the fetch time")
        let notMonitored = delayed.mapValues { input in var output = input; output.monitored = false; return output }
        require(resolve(stops, notMonitored, now: 90)?.basis == .timetable, "Monitored=false cannot produce a realtime estimate")
        require(resolve(stops, delayed, now: 90, delivered: [])?.basis == .timetable,
                "Calls from an old cached match cannot borrow another snapshot's freshness")

        require(resolve([stop(1, -30, 0), stop(3, 120, 150, cancelled: true), stop(8, 270, 270)]) == nil,
                "A cancelled scheduled course does not receive a vehicle estimate")
        var cancelled = delayed
        cancelled[3]?.isCancelled = true
        require(resolve(stops, cancelled, now: 90) == nil, "A fresh cancelled call suppresses the estimate rather than falling back")
        cancelled[3]?.sourceRecordedAt = time(-31)
        require(resolve(stops, cancelled, now: 90) == nil,
                "A stale cancelled middle stop is unavailable, not permission to skip it using the other forecasts")
        let allCancelledStale = cancelled.mapValues { input in var output = input; output.sourceRecordedAt = time(-31); return output }
        require(resolve(stops, allCancelledStale, now: 90)?.basis == .timetable,
                "Expired cancellation data is not presented as current realtime information")

        require(resolve(stops, [1: delayed[1]!, 8: delayed[8]!], now: 90) == nil,
                "Never interpolate across a course stop whose forecast is missing")
        let nextPassages = [3: delayed[3]!, 8: delayed[8]!]
        value = resolve(stops, nextPassages, now: 90)
        require(value?.fromIndex == 0 && value?.toIndex == 1 && value?.basis == .primForecast
                && value?.fraction == 0.25,
                "Missing departed call retains an estimate on the immediately preceding leg, using its duration and next forecast")
        require(resolve(stops, nextPassages, now: 59) == nil,
                "A next forecast cannot extrapolate before the inferred departure of its preceding leg")
        require(resolve(stops, nextPassages, now: 60)?.fraction == 0,
                "The bounded approach begins at the preceding stop, not an earlier part of the course")
        require(resolve(stops, nextPassages, now: 90, fallback: false) == nil,
                "Disabling timetable assistance also disables an inferred approach duration")
        let freshPassages = nextPassages.mapValues { input in var output = input; output.sourceRecordedAt = time(175); return output }
        value = resolve(stops, freshPassages, now: 180)
        require(value?.fromIndex == 1 && value?.toIndex == 1,
                "The estimated approach transitions to the actual forecast dwell at arrival")
        value = resolve(stops, freshPassages, now: 195)
        require(value?.fromIndex == 1 && value?.toIndex == 1,
                "The marker waits at the station until its forecast departure")
        value = resolve(stops, freshPassages, now: 225)
        require(value?.fromIndex == 1 && value?.toIndex == 2 && value?.fraction == 0.125,
                "After dwell, adjacent real forecast boundaries resume normally")
        require(resolve(stops, nextPassages, now: 90, expires: 90)?.basis == .timetable,
                "The inferred approach loses its realtime basis immediately when its snapshot expires")
        let terminalOnly = [8: call(8, 330, 330, recorded: 325)]
        require(resolve(stops, terminalOnly, now: 330) == nil && resolve(stops, terminalOnly, now: 331) == nil,
                "A last-stop forecast is not extended beyond the final arrival")
        var stalePrevious = nextPassages
        stalePrevious[1] = call(1, 0, 30, recorded: -31)
        require(resolve(stops, stalePrevious, now: 90) == nil,
                "An explicitly stale preceding event is not treated as a missing departed event")
        var badDownstream = nextPassages
        badDownstream[8]?.expectedArrival = time(200)
        require(resolve(stops, badDownstream, now: 90) == nil,
                "Overlapping downstream forecasts cannot be repaired with an inferred approach")
        var noArrival = nextPassages
        noArrival[3]?.expectedArrival = nil
        value = resolve(stops, noArrival, now: 90)
        require(value?.fromIndex == 0 && value?.toIndex == 1 && value?.fraction == 0.2,
                "A departure-only prediction uses the matching scheduled departure duration")
        require(resolve([stop(1, -30, 150), stop(3, 120, 150), stop(8, 270, 270)], nextPassages, now: 90) == nil,
                "A negative scheduled leg duration cannot create an inferred position")
        var contradictory = delayed
        contradictory[3]?.expectedArrival = time(180)
        contradictory[3]?.expectedDeparture = time(170)
        require(resolve(stops, contradictory, now: 90) == nil,
                "A forecast arrival after departure invalidates adjacent intervals, with no theoretical repair")
        contradictory = delayed
        contradictory[3]?.expectedArrival = time(20)
        contradictory[3]?.expectedDeparture = time(20)
        contradictory = contradictory.mapValues { input in var output = input; output.sourceRecordedAt = time(0); return output }
        require(resolve(stops, contradictory, now: 25) == nil,
                "Reversed travel boundaries are not extrapolated")
        var actual = delayed
        actual[1]?.actualDeparture = time(45)
        value = resolve(stops, actual, now: 90)
        require(value?.basis == .primForecast && abs((value?.fraction ?? -1) - 1.0/3.0) < 0.000001,
                "A fresh measured departure, when supplied, takes precedence over the older prediction")
        actual[1]?.actualDeparture = time(91)
        require(resolve(stops, actual, now: 90) == nil, "A future actual event is invalid and never repaired with a prediction")
        var departureOnly = delayed
        departureOnly[3]?.expectedArrival = nil
        value = resolve(stops, departureOnly, now: 90)
        require(value?.basis == .primForecast && abs((value?.fraction ?? -1) - 1.0/3.0) < 0.000001,
                "Departure-only stop forecasts can bound an explicit estimate without manufacturing a dwell")
        let overlapping = [stop(1, -30, 0), stop(3, 120, 150), stop(8, 30, 90)]
        require(resolve(overlapping, now: 60) == nil, "Conflicting intervals that yield two positions are rejected")
        require(resolve([stop(1, nil, 0), stop(1, nil, 120)]) == nil, "Duplicate stop orders cannot identify repeated course visits")
        require(resolve([stop(1, nil, 0), .init(order: 2, arrival: nil, departure: Date(timeIntervalSince1970: .nan), isCancelled: false)]) == nil,
                "Non-finite timestamps cannot produce coordinates or fractions")
        require(resolve([]) == nil, "An empty course has no vehicle position")
        let metroNoMatch: [Int: IDFMPrimCall] = [:]
        require(resolve(stops, metroNoMatch)?.basis == .timetable,
                "A metro with expected-only passages but no uniquely matched course stays an explicit timetable estimate")

        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
        let realNow = IDFMPrimParser.date("2026-09-27T13:47:07.752Z")!
        let realSnapshot = try! IDFMPrimParser.snapshot(data: Data(contentsOf: fixtures.appendingPathComponent(
            "prim-rera-upac-marker-2026-09-27.json")), now: realNow)
        let grid = try! JSONSerialization.jsonObject(with: Data(contentsOf: fixtures.appendingPathComponent(
            "cityway-rera-2026-09-27-direction1-upac-sample.json"))) as! [String: Any]
        let normalized = IDFMStopHours.normalized(grid["stopHours"] as! [[String: Any]])
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "Europe/Paris")!
        format.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        var realStops: [IDFMVehicleProgress.Stop] = []
        var realGridStops: [CitywayScheduleStop] = []
        var cells: [Int: [Int: CitywayScheduleCell]] = [:]
        for row in normalized {
            let metadata = row["stop"] as! [String: Any]
            let order = row["order"] as! Int
            guard let hour = (row["hours"] as! [[String: Any]]).first else { continue }
            let departure = format.date(from: hour["dateTime"] as! String)!
            let arrival = (hour["arrivalDateTime"] as? String).flatMap { format.date(from: $0) }
            realStops.append(.init(order: order, arrival: arrival, departure: departure, isCancelled: false))
            realGridStops.append(.init(id: metadata["id"] as! Int, code: metadata["code"] as? String, order: order))
            cells[order] = [126416278: .init(date: departure, arrivalDate: arrival)]
        }
        let realSchedule = CitywayLineSchedule(direction: 1, stops: realGridStops,
            trips: [.init(id: 126416278)], cells: cells)
        let matches = IDFMPrimMatcher.matches(snapshot: realSnapshot, routeId: "IDFM:C01742",
                                             schedules: [realSchedule], at: realNow)
        require(matches.count == 1 && matches[0].callsByStopOrder.count == 6,
                "The captured UPAC RER A course has six exact remaining forecasts and no departed station")
        let villeIndex = realGridStops.firstIndex { $0.code == "IDFM:monomodalStopPlace:46647" }!
        let realPosition = IDFMVehicleProgress.resolve(stops: realStops, calls: matches[0].callsByStopOrder,
                                                     snapshot: realSnapshot, at: realNow)
        require(realPosition?.fromIndex == villeIndex - 1 && realPosition?.toIndex == villeIndex
                && realPosition?.basis == .primForecast && (realPosition?.fraction ?? 0) > 0.9,
                "Captured 15:47 RER A advances on Maisons-Laffitte → Achères Ville instead of losing its icon")
        let realDwell = IDFMVehicleProgress.resolve(stops: realStops, calls: matches[0].callsByStopOrder,
            snapshot: realSnapshot, at: IDFMPrimParser.date("2026-09-27T13:47:50Z")!)
        require(realDwell?.fromIndex == villeIndex && realDwell?.toIndex == villeIndex,
                "The captured RER A waits at Ville between its actual forecast arrival and departure")
        print("IDFM vehicle temporal progress: \(checks) regression checks passed")
    }
}

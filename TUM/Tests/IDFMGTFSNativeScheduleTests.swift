import Foundation

@main private enum NativeScheduleTests {
    static func main() throws {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ reason: String) {
            precondition(condition(), reason); checks += 1
        }
        let now = IDFMPrimParser.date("2026-09-28T12:03:43Z")!
        let route = "IDFM:C01680"
        func stop(_ id: Int, order: Int) -> CitywayScheduleStop {
            .init(id: id, logicalId: nil, code: "IDFM:\(id)", name: "Stop \(id)", locality: "City",
                  latitude: 48.8 + Double(id) / 100000, longitude: 2.3,
                  order: order, isFirst: order == 1, isLast: order == 3)
        }
        func layout(_ ids: [Int], direction: Int) -> CitywayLineSchedule {
            .init(direction: direction, directionName: "Direction \(direction)",
                  stops: ids.enumerated().map { stop($0.element, order: $0.offset + 1) }, trips: [], cells: [:])
        }
        let metadata = [layout([1,2,3], direction: 1), layout([3,2,1], direction: 2)]
        func call(_ id: Int, order: Int, offset: Double, journey: String = "gtfs:IDFM:operator:one") -> IDFMPrimCall {
            var value = IDFMPrimCall(id: "\(journey)|\(order)", journeyRef: journey, lineRef: "STIF:Line::C01680:",
                stopRef: "STIF:StopPoint:Q:\(id):", stopName: "", destination: "",
                expectedArrival: now.addingTimeInterval(offset), expectedDeparture: now.addingTimeInterval(offset),
                monitored: true, order: order, source: .idfmGTFS,
                collectionFetchedAt: now, collectionExpiresAt: now.addingTimeInterval(60),
                feedTimestamp: now.addingTimeInterval(-10), serviceDay: "2026-09-28")
            value.directionRef = "0"
            return value
        }
        let calls = [call(1, order: 0, offset: -30), call(2, order: 1, offset: 60), call(3, order: 2, offset: 180)]
        func snapshot(_ values: [IDFMPrimCall]) -> IDFMPrimSnapshot {
            .init(calls: values, fetchedAt: now, expiresAt: now.addingTimeInterval(60))
        }
        func courses(_ values: [IDFMPrimCall] = calls, layouts: [CitywayLineSchedule] = metadata) -> [IDFMGTFSNativeSchedule.NativeCourse] {
            IDFMGTFSNativeSchedule.nativeCourses(snapshot: snapshot(values), routeId: route, metadata: layouts, at: now)
        }
        let native = courses()
        check(native.count == 1 && native[0].tripID < 0, "The native producer gets a distinct local identity, never a Cityway course ID")
        let course = native[0]
        check(course.journeyRef == calls[0].journeyRef && course.serviceDay == "2026-09-28", "Original journey and service day survive")
        check(course.schedule.direction == 1 && course.match.direction == 1, "Exact ordered official stops determine direction")
        check(course.schedule.stops.map(\.id) == [1,2,3] && course.schedule.stops.map(\.order) == [1,2,3], "Native stop order preserves GTFS sequence including zero")
        check(course.schedule.trips.count == 1 && course.schedule.trips[0].idfmGTFSJourneyRef == calls[0].journeyRef, "A native schedule owns only its one original GTFS course")
        check(course.schedule.trips[0].idfmGTFSServiceDay == "2026-09-28", "The native trip retains its dated identity")
        check(course.match.callsByStopOrder[1]?.order == 0, "UI row key and raw persisted GTFS sequence are explicitly distinct")
        check(course.schedule.cell(stop: course.schedule.stops[0], tripId: course.tripID)?.hasScheduledTime == false,
              "Expected-only data is not presented as an invented theoretical timetable")
        check(course.schedule.cell(stop: course.schedule.stops[0], tripId: course.tripID)?.date == calls[0].expectedDeparture,
              "The native cell keeps the provider's own forecast")
        check(courses(Array(calls.reversed()))[0].tripID == course.tripID, "Response order cannot change a stable native identity")
        check(courses(calls + [calls[0]])[0].schedule.stops.count == 3, "Identical duplicate calls do not duplicate a visit")
        let aimed = calls.map { input -> IDFMPrimCall in var value = input; value.aimedDeparture = value.expectedDeparture?.addingTimeInterval(-60); value.aimedArrival = value.aimedDeparture; return value }
        let scheduled = courses(aimed)[0]
        check(scheduled.schedule.cell(stop: scheduled.schedule.stops[0], tripId: scheduled.tripID)?.hasScheduledTime == true,
              "A published aimed event permits a theoretical comparison")
        check(scheduled.schedule.cell(stop: scheduled.schedule.stops[0], tripId: scheduled.tripID)?.date == aimed[0].aimedDeparture,
              "An actual aimed time takes precedence over the expected display time")
        var arrivalOnly = aimed; for index in arrivalOnly.indices { arrivalOnly[index].aimedDeparture = nil }
        let distinctEvents = courses(arrivalOnly)[0]
        check(distinctEvents.schedule.cell(stop: distinctEvents.schedule.stops[0], tripId: distinctEvents.tripID)?.hasScheduledTime == false,
              "A scheduled arrival cannot invent the delay of an expected departure")
        check(courses([calls[0], calls[2]], layouts: [layout([1,3], direction:1), layout([1,3], direction:2)]).isEmpty,
              "A branch whose ordered stop refs fit both directions is rejected")
        check(courses([call(1,order:0,offset:0),call(99,order:1,offset:60)]).isEmpty,
              "Unknown official stops are not guessed by nearby coordinates or names")
        var duplicatedOrder = calls; duplicatedOrder[2].order = 1
        check(courses(duplicatedOrder).isEmpty, "Conflicting visits at one producer sequence are rejected")
        var missingOrder = calls; missingOrder[1].order = nil
        check(courses(missingOrder).isEmpty, "An unsequenced course cannot be ordered by forecast time")
        var inverted = calls; inverted[2].expectedArrival = now.addingTimeInterval(20); inverted[2].expectedDeparture = now.addingTimeInterval(20)
        check(courses(inverted).isEmpty, "Chronology inversions cannot create a native timeline or vehicle")
        var otherSource = calls; for i in otherSource.indices { otherSource[i].source = .transit }
        check(courses(otherSource).isEmpty, "The native adapter never promotes Transit or PRIM observations to GTFS courses")
        let expired = IDFMGTFSNativeSchedule.nativeCourses(snapshot:snapshot(calls),routeId:route,metadata:metadata,at:now.addingTimeInterval(60))
        check(expired.isEmpty, "Expired feed data cannot create native courses")
        let conflictingStop = CitywayScheduleStop(id: 999, logicalId:nil,code:"IDFM:2",name:"Conflicting",locality:nil,
            latitude:49,longitude:2.3,order:2,isFirst:false,isLast:false)
        let conflicts = [metadata[0], CitywayLineSchedule(direction:2,directionName:"",stops:[metadata[1].stops[0],conflictingStop,metadata[1].stops[2]],trips:[],cells:[:])]
        check(courses(layouts:conflicts).isEmpty, "Conflicting physical metadata for the same official reference is rejected")
        let collision = CitywayScheduleTrip(id:course.tripID,destination:"Existing",firstDate:now)
        let occupied = CitywayLineSchedule(direction:1,directionName:"",stops:metadata[0].stops,trips:[collision],cells:[:])
        check(courses(layouts:[occupied,metadata[1]]).isEmpty, "A local numeric collision cannot alias an existing course")
        let repeated = [call(1,order:0,offset:-30),call(2,order:1,offset:20),call(1,order:2,offset:60),call(3,order:3,offset:120)]
        let loop = courses(repeated,layouts:[layout([1,2,1,3],direction:1),layout([3,1,2,1],direction:2)])
        check(loop.count == 1 && loop[0].schedule.stops.map(\.id) == [1,2,1,3], "Repeated physical stops remain separate visits of their original native course")

        var past = call(1, order: 0, offset: -1800)
        past.monitored = false
        let liveRemainder = Array(calls.dropFirst())
        var historicalCourse = snapshot(liveRemainder)
        historicalCourse.gtfsHistory = [past]
        let completedLayout = IDFMGTFSNativeSchedule.nativeCourses(snapshot: historicalCourse,
            routeId: route, metadata: metadata, at: now)
        check(completedLayout.count == 1 && completedLayout[0].schedule.stops.map(\.id) == [1,2,3],
              "An explicit historical prefix completes the native course instead of starting at the next stop")
        let restored = completedLayout[0]
        check(restored.match.callsByStopOrder[1] == nil && restored.match.callsByStopOrder.count == 2
              && restored.layoutCallsByStopOrder[1]?.order == 0,
              "Historical layout keeps the original raw favorite sequence while realtime matches stay fresh-only")
        let pastCell = restored.schedule.cell(stop: restored.schedule.stops[0], tripId: restored.tripID)!
        check(pastCell.date == past.expectedDeparture && pastCell.realDate == nil && !pastCell.hasScheduledTime,
              "A published past prediction stays visible without a live marker or invented theoretical comparison")
        check(restored.tripID == course.tripID,
              "Restoring earlier stops never changes the canonical course's local identity")
        var historyOnly = snapshot([]); historyOnly.gtfsHistory = [past]
        check(IDFMGTFSNativeSchedule.nativeCourses(snapshot: historyOnly, routeId: route, metadata: metadata, at: now).isEmpty,
              "Historical rows alone cannot create an active vehicle course")
        var foreignPast = past; foreignPast.serviceDay = "2026-09-27"
        historicalCourse.gtfsHistory = [foreignPast]
        check(IDFMGTFSNativeSchedule.nativeCourses(snapshot: historicalCourse, routeId: route, metadata: metadata, at: now)[0].schedule.stops.count == 2,
              "The same canonical code on another service day cannot add a historical prefix")
        var unknownPast = call(999, order: 0, offset: -1800); unknownPast.monitored = false
        historicalCourse.gtfsHistory = [unknownPast]
        check(IDFMGTFSNativeSchedule.nativeCourses(snapshot: historicalCourse, routeId: route, metadata: metadata, at: now)[0].schedule.stops.count == 2,
              "Missing old stop metadata does not suppress genuine current forecasts")
        var conflictPast = past; conflictPast.order = 1
        historicalCourse.gtfsHistory = [conflictPast]
        check(IDFMGTFSNativeSchedule.nativeCourses(snapshot: historicalCourse, routeId: route, metadata: metadata, at: now)[0].schedule.stops.map(\.id) == [2,3],
              "The current explicit occurrence wins over an older historical copy at the same sequence")

        let stored = IDFMGTFSNativeSchedule.favoriteID(journeyRef:course.journeyRef,day:course.serviceDay)!
        let parsed = IDFMGTFSNativeSchedule.parseFavoriteID(stored)
        check(parsed?.journeyRef == course.journeyRef && parsed?.serviceDay == course.serviceDay, "Favorite identity roundtrips the exact producer course and day")
        check(IDFMGTFSNativeSchedule.parseFavoriteID("idfm-gtfs|2026-02-30|IDFM:bad") == nil
              && IDFMGTFSNativeSchedule.favoriteID(journeyRef:"gtfs:IDFM:bad|extra",day:course.serviceDay) == nil,
              "Invalid dates and delimiter-bearing course IDs are rejected")
        let stopID = IDFMGTFSNativeSchedule.favoriteStopID(stopRef:calls[0].stopRef,order:0)!
        let savedStop = IDFMGTFSNativeSchedule.parseFavoriteStopID(stopID)
        check(savedStop?.stopRef == calls[0].stopRef && savedStop?.order == 0, "Favorites retain raw sequence zero without confusing it with row order one")
        check(IDFMGTFSNativeSchedule.parseFavoriteStopID("idfm-stop|STIF:StopPoint:Q:1:|01") == nil
              && IDFMGTFSNativeSchedule.favoriteStopID(stopRef:calls[0].stopRef,order:-1) == nil,
              "Noncanonical and invalid favorite sequences are rejected")

        let fixtureURL = URL(fileURLWithPath:CommandLine.arguments[1])
        let fixtures = try JSONSerialization.jsonObject(with:Data(contentsOf:fixtureURL)) as! [[String:Any]]
        let historyURL = fixtureURL.deletingLastPathComponent().appendingPathComponent("idfm-native-history-five-modes-2026-09-28.json")
        let historicalFixtures = try JSONSerialization.jsonObject(with:Data(contentsOf:historyURL)) as! [[String:Any]]
        for fixture in fixtures + historicalFixtures {
            let envelope=try JSONSerialization.data(withJSONObject:fixture["envelope"]!)
            let route=fixture["routeId"] as! String
            let collected=IDFMPrimParser.date((fixture["envelope"] as! [String:Any])["fetchedAt"] as! String)!
            let source=try IDFMGTFSParser.snapshot(data:envelope,routeId:route,now:collected)
            let layouts=(fixture["metadata"] as! [[String:Any]]).map { raw -> CitywayLineSchedule in
                let stops=(raw["stops"] as! [[String:Any]]).map { value -> CitywayScheduleStop in
                    .init(id:value["id"] as! Int,logicalId:nil,code:value["code"] as? String,name:value["name"] as! String,
                        locality:value["locality"] as? String,latitude:value["latitude"] as! Double,longitude:value["longitude"] as! Double,
                        order:value["order"] as! Int,isFirst:value["isFirst"] as! Bool,isLast:value["isLast"] as! Bool)
                }
                return .init(direction:raw["direction"] as! Int,directionName:raw["directionName"] as! String,stops:stops,trips:[],cells:[:])
            }
            let result=IDFMGTFSNativeSchedule.nativeCourses(snapshot:source,routeId:route,metadata:layouts,at:collected)
            check(result.count == fixture["expectedNativeCount"] as! Int, "Captured \(fixture["mode"]!) courses build without a Cityway trip identity")
            check(result.allSatisfy { $0.schedule.stops.count == $0.layoutCallsByStopOrder.count && $0.tripID < 0 },
                  "Captured \(fixture["mode"]!) native cells keep each provider call and distinct course identity")
            if let expectedCounts = fixture["expectedStopCounts"] as? [String: Int] {
                check(result.allSatisfy { $0.schedule.stops.count == expectedCounts[$0.journeyRef] },
                      "Captured \(fixture["mode"]!) restores every explicit past and upcoming occurrence without manufacturing missing SNCF stops")
                check(result.allSatisfy { native in native.schedule.stops.allSatisfy { stop in
                    native.match.callsByStopOrder[stop.order] != nil
                        || native.schedule.cell(stop: stop, tripId: native.tripID)?.realDate == nil
                } }, "Captured \(fixture["mode"]!) history rows cannot carry a live realtime cell")
            }
        }
        print("IDFM native GTFS schedules: \(checks) checks passed")
    }
}

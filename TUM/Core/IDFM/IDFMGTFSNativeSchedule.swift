import Foundation

/// A producer course stays a producer course. Cityway supplies only exact stop
/// metadata and the direction layout, never a substitute timetable identity.
enum IDFMGTFSNativeSchedule {
    struct StoredIdentity: Hashable, Sendable {
        let journeyRef: String
        let serviceDay: String
    }

    struct StoredStop: Hashable, Sendable {
        let stopRef: String
        let order: Int
    }

    static func favoriteStopID(stopRef: String, order: Int) -> String? {
        guard IDFMPrimIdentity.isStopRef(stopRef), (0..<1_000_000).contains(order) else { return nil }
        return "idfm-stop|\(stopRef)|\(order)"
    }

    static func parseFavoriteStopID(_ raw: String) -> StoredStop? {
        let parts = raw.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "idfm-stop", let order = Int(parts[2]),
              String(order) == parts[2], favoriteStopID(stopRef: String(parts[1]), order: order) != nil else { return nil }
        return StoredStop(stopRef: String(parts[1]), order: order)
    }

    struct NativeCourse {
        let journeyRef: String
        let serviceDay: String
        let schedule: CitywayLineSchedule
        let match: IDFMPrimMatchedJourney
        let identity: IDFMPrimSnapshot.OfficialJourneyIdentity
        var layoutCallsByStopOrder: [Int: IDFMPrimCall] = [:]
        var tripID: Int { match.tripId }
    }

    static func favoriteID(journeyRef: String, day: String) -> String? {
        guard validJourney(journeyRef), validDay(day) else { return nil }
        return "idfm-gtfs|\(day)|\(journeyRef.dropFirst(5))"
    }

    static func parseFavoriteID(_ raw: String) -> StoredIdentity? {
        let parts = raw.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "idfm-gtfs" else { return nil }
        let day = String(parts[1]), journey = "gtfs:" + parts[2]
        guard validDay(day), validJourney(journey) else { return nil }
        return StoredIdentity(journeyRef: journey, serviceDay: day)
    }

    static func nativeCourses(snapshot: IDFMPrimSnapshot, routeId: String,
                              metadata: [CitywayLineSchedule], at now: Date) -> [NativeCourse] {
        guard let lineRef = IDFMPrimIdentity.lineRef(routeId: routeId), snapshot.isFresh(at: now) else { return [] }
        let layouts = metadata.filter { (1...2).contains($0.direction) && $0.stops.count >= 2 }
        let stopsByReference = Dictionary(grouping: layouts.flatMap(\.stops).compactMap { stop -> (String, CitywayScheduleStop)? in
            guard let reference = IDFMPrimIdentity.stopRef(citywayStopCode: stop.code) else { return nil }
            return (reference, stop)
        }, by: { $0.0 })
        // Shared layouts and physical metadata do not change for each train.
        // Index them once; a busy RER line may contain thousands of calls.
        let indexedLayouts = layouts.map { layout in
            (direction: layout.direction, references: layout.stops.compactMap {
                IDFMPrimIdentity.stopRef(citywayStopCode: $0.code)
            })
        }
        let unambiguousStops = stopsByReference.compactMapValues { entries -> CitywayScheduleStop? in
            guard let source = entries.first?.1, source.id > 0,
                  source.latitude.isFinite, source.longitude.isFinite,
                  (-90...90).contains(source.latitude), (-180...180).contains(source.longitude),
                  entries.allSatisfy({ $0.1.id == source.id && $0.1.latitude == source.latitude
                      && $0.1.longitude == source.longitude }) else { return nil }
            return source
        }
        let groups = Dictionary(grouping: snapshot.freshCalls(at: now).filter {
            $0.source == .idfmGTFS && $0.lineRef == lineRef && $0.serviceDay != nil
        }, by: { StoredIdentity(journeyRef: $0.journeyRef, serviceDay: $0.serviceDay!) })
        let historicalGroups = Dictionary(grouping: snapshot.gtfsHistory.filter {
            $0.source == .idfmGTFS && $0.monitored == false && $0.lineRef == lineRef && $0.serviceDay != nil
                && ($0.expectedDeparture ?? $0.expectedArrival ?? .distantFuture) <= now
                && ($0.expectedDeparture ?? $0.expectedArrival ?? .distantPast) >= now.addingTimeInterval(-21_600)
        }, by: { StoredIdentity(journeyRef: $0.journeyRef, serviceDay: $0.serviceDay!) })
        let validDays = Set(groups.keys.map(\.serviceDay)).filter(validDay)
        var candidates: [NativeCourse] = []
        for (key, copies) in groups {
            guard validJourney(key.journeyRef), validDays.contains(key.serviceDay) else { continue }
            let fresh = Array(Set(copies))
            guard fresh.contains(where: { ($0.expectedDeparture ?? $0.expectedArrival ?? .distantPast) >= now }) else { continue }
            let freshOrders = Set(fresh.compactMap(\.order))
            let historical = historicalGroups[key, default: []].filter { !freshOrders.contains($0.order ?? -1) }
            // Missing/incompatible old metadata must not hide genuine current
            // forecasts. Prefer the full known course, then its strict fresh part.
            for calls in historical.isEmpty ? [fresh] : [fresh + historical, fresh] {
                guard calls.count >= 2, calls.count <= 1000,
                      calls.allSatisfy({ $0.isCancelled != true
                          && $0.order.map({ (0..<1_000_000).contains($0) }) == true
                          && ($0.expectedDeparture != nil || $0.expectedArrival != nil) }),
                      Set(calls.compactMap(\.order)).count == calls.count else { continue }
                let ordered = calls.sorted { $0.order! < $1.order! }
                guard hasCoherentTimes(ordered) else { continue }
                let references = ordered.map(\.stopRef)
                guard Set(references).count >= 2,
                      ordered.contains(where: { ($0.expectedDeparture ?? $0.expectedArrival)! >= now }) else { continue }
                let directions = Set(indexedLayouts.filter {
                    isOrderedSubsequence(references, of: $0.references)
                }.map(\.direction))
                guard directions.count == 1, let direction = directions.first else { continue }

                var stops: [CitywayScheduleStop] = []
                var cells: [Int: [Int: CitywayScheduleCell]] = [:]
                var callsByOrder: [Int: IDFMPrimCall] = [:]
                var layoutCalls: [Int: IDFMPrimCall] = [:]
                let id = numericID(routeId: routeId, identity: key)
                var valid = true
                for call in ordered {
                    guard let source = unambiguousStops[call.stopRef],
                          let expected = call.expectedDeparture ?? call.expectedArrival else { valid = false; break }
                    // GTFS sequences may start at zero; timeline row keys are positive.
                    let order = call.order! + 1
                    // Compare like events: a published arrival is not the planned
                    // departure when the producer supplies departure predictions.
                    let aimed = call.expectedDeparture != nil ? call.aimedDeparture : call.aimedArrival
                    let date = aimed ?? expected
                    stops.append(CitywayScheduleStop(id: source.id, logicalId: source.logicalId, code: source.code,
                        name: source.name, locality: source.locality, latitude: source.latitude, longitude: source.longitude,
                        order: order, isFirst: call.id == ordered.first?.id, isLast: call.id == ordered.last?.id))
                    cells[order] = [id: CitywayScheduleCell(date: date, displayTime: CitywayLineScheduleService.clock(from: date),
                        isCanceled: false, isDisrupted: false,
                        realDate: call.isFreshRealtime(at: now) ? expected : nil,
                        arrivalDate: call.aimedArrival ?? call.expectedArrival, hasScheduledTime: aimed != nil)]
                    layoutCalls[order] = call
                    if call.isFreshRealtime(at: now) { callsByOrder[order] = call }
                }
                guard valid, stops.count == ordered.count, let first = stops.first,
                      let firstCell = cells[first.order]?[id] else { continue }
                let destination = ordered.last?.destination.trimmingCharacters(in: .whitespacesAndNewlines)
                var trip = CitywayScheduleTrip(id: id,
                    destination: destination?.isEmpty == false ? destination! : (stops.last?.name ?? ""), firstDate: firstCell.date)
                trip.idfmGTFSJourneyRef = key.journeyRef
                trip.idfmGTFSServiceDay = key.serviceDay
                let schedule = CitywayLineSchedule(direction: direction,
                    directionName: layouts.first(where: { $0.direction == direction })?.directionName ?? trip.destination,
                    stops: stops, trips: [trip], cells: cells)
                let match = IDFMPrimMatchedJourney(tripId: id, direction: direction,
                    journeyRef: key.journeyRef, callsByStopOrder: callsByOrder)
                let identity = IDFMPrimSnapshot.OfficialJourneyIdentity(routeId: routeId, tripId: id, direction: direction,
                    serviceDay: key.serviceDay, journeyRef: key.journeyRef)
                candidates.append(NativeCourse(journeyRef: key.journeyRef, serviceDay: key.serviceDay,
                    schedule: schedule, match: match, identity: identity, layoutCallsByStopOrder: layoutCalls))
                break
            }
        }
        let usedIDs = Set(metadata.flatMap(\.trips).map(\.id))
        let collisions = Set(Dictionary(grouping: candidates, by: \.tripID).filter { $0.value.count > 1 }.keys)
        return candidates.filter { !usedIDs.contains($0.tripID) && !collisions.contains($0.tripID) }
            .sorted {
                if $0.schedule.trips[0].firstDate != $1.schedule.trips[0].firstDate {
                    return $0.schedule.trips[0].firstDate < $1.schedule.trips[0].firstDate
                }
                return $0.journeyRef < $1.journeyRef
            }
    }

    private static func isOrderedSubsequence(_ references: [String], of layout: [String]) -> Bool {
        var next = 0
        for reference in layout where next < references.count {
            if reference == references[next] { next += 1 }
        }
        return next == references.count
    }

    private static func hasCoherentTimes(_ calls: [IDFMPrimCall]) -> Bool {
        var previous: Date?
        for call in calls {
            guard let start = call.expectedArrival ?? call.expectedDeparture,
                  let end = call.expectedDeparture ?? call.expectedArrival,
                  start.timeIntervalSince1970.isFinite, end.timeIntervalSince1970.isFinite,
                  start <= end, previous.map({ $0 <= start }) ?? true else { return false }
            previous = end
        }
        return true
    }

    private static func numericID(routeId: String, identity: StoredIdentity) -> Int {
        var value: UInt64 = 14_695_981_039_346_656_037
        for byte in "\(routeId)|\(identity.serviceDay)|\(identity.journeyRef)".utf8 {
            value = (value ^ UInt64(byte)) &* 1_099_511_628_211
        }
        return -max(1, Int(value & 0x3fff_ffff_ffff_ffff))
    }

    private static func validJourney(_ value: String) -> Bool {
        value.hasPrefix("gtfs:IDFM:") && value.count > 10 && value.utf8.count <= 1024
            && !value.contains(where: { $0.isWhitespace || $0.isNewline || $0 == "|" || $0.asciiValue.map({ $0 < 32 || $0 == 127 }) == true })
    }

    private static func validDay(_ value: String) -> Bool {
        guard value.utf8.count == 10 else { return false }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        guard let date = formatter.date(from: value) else { return false }
        return formatter.string(from: date) == value
    }
}

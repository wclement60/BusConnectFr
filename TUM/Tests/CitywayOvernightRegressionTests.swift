// Executed by run_cityway_overnight_tests.py. Models and overnight merging are
// extracted from production; fixtures keep full local dates, as Cityway does.
import Foundation
import CoreLocation

// EXTRACTED_MODELS

extension CitywayLineSchedule {
    // EXTRACTED_MERGE
}

private let localFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "Europe/Paris")!
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return formatter
}()

// Needed by the pre-fix implementation when checking that the regression fails.
private enum CitywayLineScheduleService {
    static func clock(from date: Date) -> String {
        String(localFormatter.string(from: date).suffix(5))
    }
}

private func date(_ text: String) -> Date { localFormatter.date(from: text)! }
private var checkCount = 0
private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    checkCount += 1
    precondition(condition(), message)
}

private func stop(_ order: Int, _ name: String) -> CitywayScheduleStop {
    CitywayScheduleStop(id: order * 10, logicalId: nil, code: nil, name: name,
                        locality: nil, latitude: 49.26, longitude: 2.47,
                        order: order, isFirst: order == 1, isLast: order == 3)
}

private let stops = [stop(1, "ROISSY PÔLE"), stop(2, "Valois"), stop(3, "Gare SNCF")]
private let saturday = date("2026-09-12 13:28")

private func cell(_ time: String, real: String? = nil,
                  canceled: Bool = false, disrupted: Bool = false) -> CitywayScheduleCell {
    CitywayScheduleCell(date: date(time), displayTime: String(time.suffix(5)),
                        isCanceled: canceled, isDisrupted: disrupted,
                        realDate: real.map(date))
}

private func schedule(_ entries: [(Int, [CitywayScheduleCell])],
                      omittingTripIds: Set<Int> = []) -> CitywayLineSchedule {
    let trips = entries.compactMap { id, hours -> CitywayScheduleTrip? in
        guard let first = hours.first, !omittingTripIds.contains(id) else { return nil }
        return CitywayScheduleTrip(id: id, destination: "Creil", firstDate: first.date)
    }
    var cells: [Int: [Int: CitywayScheduleCell]] = [:]
    for (id, hours) in entries {
        for (index, hour) in hours.enumerated() {
            cells[stops[index].scheduleCellKey, default: [:]][id] = hour
        }
    }
    return CitywayLineSchedule(direction: 2, directionName: "Creil", stops: stops,
                               trips: trips, cells: cells)
}

@main struct CitywayOvernightRegressionTests {
    static func main() {
        let fridayEarly = schedule([
            (125362925, [cell("2026-09-11 04:00"), cell("2026-09-11 04:45")]),
            (125362926, [cell("2026-09-11 04:45"), cell("2026-09-11 05:30")]),
        ])
        let saturdayEarly = schedule([
            (125362924, [cell("2026-09-12 04:00"), cell("2026-09-12 04:45")]),
            (125363101, [cell("2026-09-12 05:00"), cell("2026-09-12 05:45")]),
        ])
        do {
            let merged = saturdayEarly.mergingOvernight(from: fridayEarly, onto: saturday)
            require(merged == saturdayEarly, "KO2 630: Friday 04:00 and 04:45 cannot become Saturday departures")
            require(merged.trips.filter { CitywayLineScheduleService.clock(from: $0.firstDate) == "04:00" }.count == 1,
                    "Creil has one actual Saturday 04:00 departure, not two")
        }

        let midnightHours = [
            cell("2026-09-11 23:30", real: "2026-09-11 23:35", disrupted: true),
            cell("2026-09-12 00:09", real: "2026-09-12 00:14", canceled: true),
            cell("2026-09-12 00:15", real: "2026-09-12 00:20", disrupted: true),
        ]
        let overnight = schedule([(125363091, midnightHours)])
        do {
            let merged = saturdayEarly.mergingOvernight(from: overnight, onto: saturday)
            require(merged.trips.map(\.id) == [125363091, 125362924, 125363101],
                    "The previous evening's trip precedes Saturday's morning departures")
            require(merged.trips.first == overnight.trips.first, "The overnight trip retains Friday's departure date")
            for (index, stop) in stops.enumerated() {
                require(merged.cell(stop: stop, tripId: 125363091) == midnightHours[index],
                        "Every full date, display time, real date and disruption/cancellation flag is preserved")
            }
            let beforeMidnight = date("2026-09-11 23:00")
            let afterMidnight = date("2026-09-12 00:05")
            let preservedDates = stops.map { merged.cell(stop: $0, tripId: 125363091)!.date }
            require(preservedDates.allSatisfy { $0 > beforeMidnight }, "All stops remain future before the evening departure")
            require(preservedDates.map { $0 < afterMidnight } == [true, false, false],
                    "At 00:05, 00:09 and 00:15 are still future")
            require(preservedDates.allSatisfy { $0 < saturday }, "By Saturday afternoon the entire overnight trip is past")
            require(merged.mergingOvernight(from: overnight, onto: saturday) == merged,
                    "A repeated merge does not duplicate or shift the overnight trip")
            require(saturdayEarly.trips.count == 2 && overnight.trips.first!.firstDate == date("2026-09-11 23:30"),
                    "Merging leaves both input schedules unchanged")
        }
        do {
            let previous = schedule([(125362964, [cell("2026-09-12 00:30"), cell("2026-09-12 01:15")])])
            let merged = saturdayEarly.mergingOvernight(from: previous, onto: saturday)
            require(merged.trips.first == previous.trips.first,
                    "A genuine Saturday 00:30 departure published in Friday's schedule is included")
            require(merged.cell(stop: stops[1], tripId: 125362964) == previous.cell(stop: stops[1], tripId: 125362964),
                    "A trip starting after midnight keeps its actual Saturday dates")
        }
        do {
            let current = schedule([(125362965, [cell("2026-09-13 00:30"), cell("2026-09-13 01:15")])])
            let merged = current.mergingOvernight(from: overnight, onto: saturday)
            require(merged.trips.map(\.id) == [125363091, 125362965],
                    "Sunday 00:30 published in Saturday's timetable stays after the incoming overnight trip")
            require(merged.cell(stop: stops[0], tripId: 125362965)!.date == date("2026-09-13 00:30"),
                    "A following-day departure never gets moved back to Saturday")
        }
        do {
            let empty = schedule([])
            let merged = empty.mergingOvernight(from: overnight, onto: saturday)
            require(merged.trips == overnight.trips && merged.cells == overnight.cells,
                    "A day without regular trips still includes a genuine overnight arrival")
            require(empty.mergingOvernight(from: fridayEarly, onto: saturday) == empty,
                    "An empty Saturday stays empty when Friday only has old morning trips")
        }
        do {
            let previous = schedule([
                (91, [cell("2026-09-11 23:30"), cell("2026-09-12 00:09")]),
                (92, [cell("2026-09-11 04:00"), cell("2026-09-11 04:45")]),
            ], omittingTripIds: [91, 92])
            let merged = saturdayEarly.mergingOvernight(from: previous, onto: saturday)
            require(Set(merged.trips.map(\.id)) == [91, 125362924, 125363101],
                    "Cell-only trips are recovered only when they actually serve Saturday")
            require(merged.cell(stop: stops[0], tripId: 91) == previous.cell(stop: stops[0], tripId: 91),
                    "Recovering a missing trip header preserves its previous-evening cell")
            require(merged.cells.values.allSatisfy { $0[92] == nil }, "Old cell-only morning trips are not imported")
        }
        do {
            let previous = schedule([(100, [cell("2026-09-11 04:00")])])
            let current = schedule([(100, [cell("2026-09-12 04:00", real: "2026-09-12 04:03")])])
            require(current.mergingOvernight(from: previous, onto: saturday) == current,
                    "A reused journey ID cannot make yesterday's morning overwrite today's occurrence")
        }
        print("CitywayOvernightRegressionTests: \(checkCount) checks passed")
    }
}

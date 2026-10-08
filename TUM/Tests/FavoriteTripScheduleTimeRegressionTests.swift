import Foundation

private enum Schedule {
    // EXTRACTED_SCHEDULE_TIME
}

private let formatter: DateFormatter = {
    let result = DateFormatter()
    result.timeZone = TimeZone(identifier: "Europe/Paris")!
    result.locale = Locale(identifier: "en_US_POSIX")
    result.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return result
}()
private func date(_ text: String) -> Date { formatter.date(from: text)! }
private func clock(stop: String, selected: String, first: String? = nil) -> String {
    Schedule.favoriteScheduleTime(for: date(stop), selectedDate: date(selected), tripFirstDate: first.map(date))
}

@main
struct FavoriteTripScheduleTimeRegressionTests {
    static func main() {
        var count = 0
        func check(_ actual: String, _ expected: String) {
            count += 1
            precondition(actual == expected, "Expected \(expected), got \(actual)")
        }
        check(clock(stop: "2026-09-25 08:15:30", selected: "2026-09-25 12:00:00"), "08:15:30")
        check(clock(stop: "2026-09-26 01:15:00", selected: "2026-09-25 12:00:00", first: "2026-09-25 23:30:00"), "25:15:00")
        check(clock(stop: "2026-09-26 00:30:00", selected: "2026-09-25 12:00:00", first: "2026-09-26 00:30:00"), "24:30:00")
        check(clock(stop: "2026-09-27 01:15:00", selected: "2026-09-25 12:00:00"), "49:15:00")
        // Merged Friday evening service shown in Saturday's timetable.
        check(clock(stop: "2026-09-26 00:09:00", selected: "2026-09-26 12:00:00", first: "2026-09-25 23:30:00"), "24:09:00")
        check(clock(stop: "2026-09-25 23:30:00", selected: "2026-09-26 12:00:00", first: "2026-09-25 23:30:00"), "23:30:00")
        // Spring's missing hour must not turn 27:15 into 26:15.
        check(clock(stop: "2026-03-29 03:15:00", selected: "2026-03-28 12:00:00", first: "2026-03-28 23:30:00"), "27:15:00")
        check(clock(stop: "2026-03-30 01:15:00", selected: "2026-03-29 12:00:00"), "25:15:00")
        // Autumn's repeated hour must not turn 27:15 into 28:15.
        check(clock(stop: "2026-10-25 03:15:00", selected: "2026-10-24 12:00:00", first: "2026-10-24 23:30:00"), "27:15:00")
        check(clock(stop: "2026-10-26 01:15:00", selected: "2026-10-25 12:00:00"), "25:15:00")
        print("FavoriteTripScheduleTimeRegressionTests: \(count) checks passed")
    }
}

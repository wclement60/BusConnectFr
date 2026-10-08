import Foundation

// MARK: - Modeles JSON (bucket bus-data)

struct BusNetworkManifest: Decodable, Sendable {
    let networkId: String
    let networkName: String?
    let generatedAt: String
    let gtfsHash: String?
    let panDatasetId: String?
    let routeCount: Int?
    let stopCount: Int?
    let tripCount: Int?
    let scheduleEncoding: String?
}

struct BusRoutesIndexFile: Decodable, Sendable {
    let networkId: String
    let generatedAt: String
    let routes: [BusRouteIndexEntry]
}

struct BusRouteIndexEntry: Decodable, Sendable {
    let routeId: String
    let routeShortName: String?
    let routeLongName: String?
    let routeColor: String?
    let routeTextColor: String?
    let routeType: Int
}

struct BusStopScheduleFile: Decodable, Sendable {
    let networkId: String
    let stopId: String
    let generatedAt: String
    let departures: [BusScheduleDeparture]
}

struct BusTripStopTimesFile: Decodable, Sendable {
    let networkId: String
    let tripId: String
    let routeId: String?
    let stopTimes: [BusTripStopTimeRow]
}

struct BusTripStopTimeRow: Decodable, Sendable {
    let stopId: String
    let stopName: String?
    let stopSequence: Int
    let arrivalTime: String?
    let departureTime: String?
}

struct BusServiceCalendar: Decodable, Sendable, Hashable {
    let start: String
    let end: String
    /// 0 = dimanche … 6 = samedi (aligne StopScheduleView / GTFS).
    let dow: [Int]
    let added: [String]
    let removed: [String]

    func runs(on date: Date) -> Bool {
        let compact = BusScheduleFormatting.yyyyMMdd(date)
        if removed.contains(compact) { return false }
        if added.contains(compact) { return true }
        guard compact >= start, compact <= end else { return false }
        let weekday = Calendar.current.component(.weekday, from: date) - 1
        return dow.contains(weekday)
    }
}

struct BusScheduleDeparture: Decodable, Sendable, Hashable {
    let tripId: String
    let routeId: String
    let routeShortName: String?
    let routeColor: String?
    let routeTextColor: String?
    let tripHeadsign: String?
    let departureTime: String
    let stopSequence: Int?
    let routeType: Int
    let calendar: BusServiceCalendar
}

enum BusScheduleFormatting {
    static func yyyyMMdd(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyyMMdd"
        return f.string(from: date)
    }

    static func encodedId(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return Data(trimmed.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func encodedStopId(_ stopId: String) -> String {
        encodedId(stopId)
    }

    static func encodedTripId(_ tripId: String) -> String {
        encodedId(tripId)
    }

    static func departureSeconds(_ time: String) -> Int {
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return 0 }
        return parts[0] * 3600 + parts[1] * 60 + (parts.count > 2 ? parts[2] : 0)
    }

    static func startTimeSeconds(_ startTime: String) -> Int {
        departureSeconds(startTime)
    }
}

struct BusSchedulePage {
    let rows: [BusScheduleDeparture]
    let hasMore: Bool
}

struct BusScheduleResolvedRow {
    let departure: BusScheduleDeparture
    let stopId: String
}

struct BusScheduleStopTimeInfo {
    let time: String?
    let stopSequence: Int?
}

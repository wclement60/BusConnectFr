import Foundation
import CoreLocation
import SwiftUI

// MARK: - Search stop (arrêts groupés par nom/proximité)

struct ItinerarySearchStop: Identifiable, Hashable {
    let stopId: String
    let stopName: String
    let stopLat: Double
    let stopLon: Double
    let city: String?
    let networkId: String?
    var stopIds: [String]

    var id: String { stopIds.sorted().joined(separator: "|") }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: stopLat, longitude: stopLon)
    }

    var subtitle: String {
        if let city, !city.isEmpty { return city }
        return stopIds.count > 1 ? "\(stopIds.count) quais" : ""
    }
}

// MARK: - Result models

enum ItineraryKind: String, Hashable {
    case direct
    case transfer
    case transfer2
}

struct ItineraryIntermediateStop: Hashable {
    let name: String
    let city: String?
    let time: String?
}

struct ItineraryTransferStop: Hashable {
    let id: String?
    let name: String
    let city: String?
}

struct ItinerarySegment: Identifiable, Hashable {
    var id: String {
        if let sourceVersion, let tripId, let serviceDate {
            return "\(networkId ?? "")|\(sourceVersion)|\(serviceDate)|\(tripId)|\(fromSequence ?? -1)|\(toSequence ?? -1)"
        }
        return "\(routeName)-\(departureTime)-\(arrivalTime)"
    }
    let routeId: String?
    /// Course GTFS exacte (pour shape_id / stop_times).
    let tripId: String?
    let routeName: String
    let routeColor: String?
    let routeTextColor: String?
    let departureTime: String
    let arrivalTime: String
    let duration: Int?
    let headsign: String?

    var networkId: String? = nil
    var sourceVersion: String? = nil
    var serviceDate: String? = nil
    var fromStopId: String? = nil
    var toStopId: String? = nil
    var fromSequence: Int? = nil
    var toSequence: Int? = nil

    var badgeColor: Color {
        (Color(hex: routeColor ?? "") ?? .blue).darken(by: 0.16)
    }

    var badgeTextColor: Color {
        badgeColor.readableTextColor
    }
}

struct ItineraryResult: Identifiable, Hashable {
    let kind: ItineraryKind
    let departureTime: String
    let arrivalTime: String
    let duration: Int
    let routeId: String?
    let routeName: String?
    let routeColor: String?
    let routeTextColor: String?
    let headsign: String?
    let segments: [ItinerarySegment]
    let transferStop: ItineraryTransferStop?
    let transferStops: [ItineraryTransferStop]
    let waitTime: Int?
    let waitTimes: [Int]
    let intermediateStops: [ItineraryIntermediateStop]
    var departureDate: Date? = nil
    var arrivalDate: Date? = nil

    var id: String {
        if segments.first?.sourceVersion != nil { return segments.map(\.id).joined(separator: "→") }
        switch kind {
        case .direct:
            return "d-\(routeName ?? "")-\(departureTime)-\(arrivalTime)"
        case .transfer:
            let s = segments.map(\.routeName).joined(separator: "-")
            return "t1-\(s)-\(departureTime)-\(arrivalTime)"
        case .transfer2:
            let s = segments.map(\.routeName).joined(separator: "-")
            return "t2-\(s)-\(departureTime)-\(arrivalTime)"
        }
    }

    var transferCount: Int {
        switch kind {
        case .direct: return 0
        case .transfer: return 1
        case .transfer2: return 2
        }
    }
}

enum ItineraryResultFilter: String, CaseIterable, Identifiable {
    /// Par défaut : directs en premier, puis correspondances (le plus lisible).
    case recommended
    case direct
    case oneTransfer
    case twoTransfers

    var id: String { rawValue }

    var label: String {
        switch self {
        case .recommended: return "Tous"
        case .direct: return "Direct"
        case .oneTransfer: return "1 corresp."
        case .twoTransfers: return "2 corresp."
        }
    }

    var icon: String {
        switch self {
        case .recommended: return "list.bullet"
        case .direct: return "arrow.right"
        case .oneTransfer: return "arrow.triangle.swap"
        case .twoTransfers: return "arrow.triangle.branch"
        }
    }

    func label(count: Int) -> String {
        count > 0 ? "\(label) (\(count))" : label
    }
}

struct ItineraryMapSegment: Identifiable {
    let id: String
    let routeName: String
    let color: Color
    let coordinates: [CLLocationCoordinate2D]
    let stopAnnotations: [ItineraryMapStopAnnotation]
}

struct ItineraryMapStopAnnotation: Identifiable {
    enum Role {
        case origin, destination, transfer, intermediate
    }

    let id: String
    let name: String
    let city: String?
    let coordinate: CLLocationCoordinate2D
    let role: Role
    /// Ligne quittée à la correspondance.
    let fromRouteName: String?
    let fromRouteColor: Color?
    /// Ligne empruntée après la correspondance.
    let toRouteName: String?
    let toRouteColor: Color?
    /// Heure de descente (fin du 1er tronçon).
    let alightTime: String?
    /// Heure de reprise (départ du tronçon suivant).
    let boardTime: String?

    init(
        id: String,
        name: String,
        city: String?,
        coordinate: CLLocationCoordinate2D,
        role: Role,
        fromRouteName: String? = nil,
        fromRouteColor: Color? = nil,
        toRouteName: String? = nil,
        toRouteColor: Color? = nil,
        alightTime: String? = nil,
        boardTime: String? = nil
    ) {
        self.id = id
        self.name = name
        self.city = city
        self.coordinate = coordinate
        self.role = role
        self.fromRouteName = fromRouteName
        self.fromRouteColor = fromRouteColor
        self.toRouteName = toRouteName
        self.toRouteColor = toRouteColor
        self.alightTime = alightTime
        self.boardTime = boardTime
    }

    var transferSubtitle: String? {
        guard role == .transfer else { return city }
        let incoming = fromRouteName ?? "?"
        let outgoing = toRouteName ?? "?"
        var parts: [String] = []
        if let alightTime {
            parts.append("Descente \(ItineraryFormatting.formatTime(alightTime))")
        }
        if let boardTime {
            parts.append("Reprise \(ItineraryFormatting.formatTime(boardTime))")
        }
        let timing = parts.joined(separator: " · ")
        if timing.isEmpty {
            return "Correspondance · \(incoming) → \(outgoing)"
        }
        return "\(timing) · \(incoming) → \(outgoing)"
    }

    var transferCalloutTitle: String {
        "Descendre · \(name)"
    }
}

// MARK: - Formatting helpers

enum ItineraryFormatting {
    static func formatTime(_ time: String?) -> String {
        guard let time else { return "--:--" }
        let parts = time.split(separator: ":")
        guard parts.count >= 2, let hours = Int(parts[0]), let minutes = Int(parts[1]), hours >= 0, (0...59).contains(minutes) else { return "--:--" }
        return String(format: "%02d:%02d", hours % 24, minutes)
    }

    static func formatDuration(_ minutes: Int?) -> String {
        guard let minutes, minutes >= 1 else { return "1 min" }
        if minutes < 60 { return "\(minutes) min" }
        let h = minutes / 60
        let m = minutes % 60
        if m > 0 { return "\(h)h\(String(format: "%02d", m))" }
        return "\(h)h"
    }

    static func minutesBetween(departure: String, arrival: String) -> Int {
        guard let dep = parseGTFSTime(departure), let arr = parseGTFSTime(arrival) else { return 1 }
        return max(1, Int(arr.timeIntervalSince(dep) / 60))
    }

    static func parseGTFSTime(_ raw: String) -> Date? {
        let parts = raw.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }
        var hour = parts[0]
        let minute = parts[1]
        let second = parts.count > 2 ? parts[2] : 0
        var dayOffset = 0
        while hour >= 24 {
            hour -= 24
            dayOffset += 1
        }
        var comps = DateComponents()
        comps.year = 1970
        comps.month = 1
        comps.day = 1 + dayOffset
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        return Calendar.current.date(from: comps)
    }

    static func qualityScore(for result: ItineraryResult) -> Double {
        var score = Double(result.duration)
        switch result.kind {
        case .transfer:
            score += 10
            if let wait = result.waitTime {
                if wait > 10 { score += Double(wait - 10) * 0.5 }
                if wait > 30 { score += Double(wait - 30) }
            }
        case .transfer2:
            score += 25
            let totalWait = result.waitTimes.reduce(0, +)
            if totalWait > 15 { score += Double(totalWait - 15) * 0.8 }
            if totalWait > 45 { score += Double(totalWait - 45) * 1.5 }
        case .direct:
            break
        }
        return score
    }

    static func filterResults(
        direct: [ItineraryResult],
        transfer: [ItineraryResult],
        transfer2: [ItineraryResult],
        filter: ItineraryResultFilter
    ) -> [ItineraryResult] {
        let combined: [ItineraryResult]
        switch filter {
        case .direct:
            combined = direct
        case .oneTransfer:
            combined = transfer
        case .twoTransfers:
            combined = transfer2
        case .recommended:
            combined = recommendedResults(direct: direct, transfer: transfer, transfer2: transfer2)
            return combined
        }
        return combined
            .sorted(by: chronologicalOrder)
            .prefix(30)
            .map { $0 }
    }

    private static func chronologicalOrder(_ lhs: ItineraryResult, _ rhs: ItineraryResult) -> Bool {
        if let left = lhs.departureDate, let right = rhs.departureDate, left != right { return left < right }
        return lhs.departureTime.localizedStandardCompare(rhs.departureTime) == .orderedAscending
    }

    /// Directs d'abord (triés par heure), puis 1 corresp., puis 2 corresp.
    static func recommendedResults(
        direct: [ItineraryResult],
        transfer: [ItineraryResult],
        transfer2: [ItineraryResult]
    ) -> [ItineraryResult] {
        func sorted(_ list: [ItineraryResult]) -> [ItineraryResult] {
            list.sorted(by: chronologicalOrder)
        }
        let d = sorted(direct).prefix(20)
        let t = sorted(transfer).prefix(12)
        let t2 = sorted(transfer2).prefix(8)
        return Array(d) + Array(t) + Array(t2)
    }
}


/// Rules used after the immutable timetable query, with service-day scoped
/// manual records. Exact stop visits remain distinct on circular routes.
enum ItineraryManualRules {
    struct StopSuppression {
        let tripId: String
        let stopId: String
        let sequence: Int?
    }

    static func rejectsLeg(tripId: String, fromStopId: String, fromSequence: Int,
                           toStopId: String, toSequence: Int, cancelledTripIds: Set<String>,
                           suppressions: [StopSuppression]) -> Bool {
        cancelledTripIds.contains(tripId) || suppressions.contains { item in
            item.tripId == tripId && ((item.stopId == fromStopId && (item.sequence == nil || item.sequence == fromSequence))
                || (item.stopId == toStopId && (item.sequence == nil || item.sequence == toSequence)))
        }
    }

    static func permitsConnection(arrival: Date, departure: Date, minimumSeconds: Int) -> Bool {
        minimumSeconds >= 0 && departure.timeIntervalSince(arrival) >= Double(minimumSeconds)
    }
}

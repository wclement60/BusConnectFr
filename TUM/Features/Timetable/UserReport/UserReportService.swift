import Foundation

// MARK: - Models

enum ReportType: String, CaseIterable, Codable {
    case delay       = "delay"
    case cancelled   = "cancelled"
    case notArrived  = "not_arrived"
    case crowded     = "crowded"
    case early       = "early"
    case onTime      = "on_time"

    var label: String {
        switch self {
        case .delay:      return "En retard"
        case .cancelled:  return "Annulé"
        case .notArrived: return "Non passé"
        case .crowded:    return "Bondé"
        case .early:      return "En avance"
        case .onTime:     return "À l'heure"
        }
    }

    var iconSystemName: String {
        switch self {
        case .delay:      return "clock.badge.exclamationmark"
        case .cancelled:  return "xmark.circle"
        case .notArrived: return "questionmark.circle"
        case .crowded:    return "person.3"
        case .early:      return "bolt"
        case .onTime:     return "checkmark.circle"
        }
    }

    var needsMinutes: Bool { self == .delay || self == .early }
}

struct TripStopReportSummary: Identifiable, Hashable {
    var id: String { "\(stopId)-\(stopSequence)" }
    let stopId: String
    let stopSequence: Int
    let delayReportsCount: Int
    let cancelledReportsCount: Int
    let notArrivedReportsCount: Int
    let crowdedReportsCount: Int
    let earlyReportsCount: Int
    let onTimeReportsCount: Int
    let avgDelayMinutes: Double?
    let totalReports: Int
    let mostCommonReportType: ReportType?
    let reports: [TripStopReportDetail]

    static func stopKey(stopId: String, stopSequence: Int) -> String {
        "\(stopId)-\(stopSequence)"
    }

    var primaryDetailText: String? {
        if let first = reports.first {
            return first.detailText
        }
        guard let type = mostCommonReportType else { return nil }
        switch type {
        case .delay:
            if let avg = avgDelayMinutes {
                return "Retard +\(Int(avg.rounded())) min"
            }
            return type.label
        default:
            return type.label
        }
    }
}

struct TripStopReportDetail: Hashable {
    let reportType: ReportType
    let delayMinutes: Int?

    var detailText: String {
        switch reportType {
        case .delay:
            return "retard de \(delayMinutes ?? 0) min"
        case .cancelled:
            return "Bus supprimé"
        case .notArrived:
            return "Bus absent"
        case .crowded:
            return "affluence voyageurs"
        case .early:
            return "avance de \(delayMinutes ?? 0) min"
        case .onTime:
            return "à l'heure"
        }
    }
}

private struct UserReportPayload: Encodable {
    let networkId: String
    let tripId: String
    let stopId: String
    let stopSequence: Int
    let routeId: String
    let reportType: String
    let delayMinutes: Int?
    let description: String?
    let reportDate: String
    let userId: String

    enum CodingKeys: String, CodingKey {
        case networkId    = "network_id"
        case tripId       = "trip_id"
        case stopId       = "stop_id"
        case stopSequence = "stop_sequence"
        case routeId      = "route_id"
        case reportType   = "report_type"
        case delayMinutes = "delay_minutes"
        case description
        case reportDate   = "report_date"
        case userId       = "user_id"
    }
}

private struct ExistingUserReportRow: Decodable {
    let id: String
}

private struct RawUserReportRow: Decodable {
    let stopId: String
    let stopSequence: Int
    let reportType: String
    let delayMinutes: Int?
}

// MARK: - Service

enum UserReportService {
    /// Soumet ou met à jour un signalement (select + update/insert, comme bus-connect).
    static func submit(
        networkId: String,
        tripId: String,
        stopId: String,
        stopSequence: Int,
        routeId: String,
        reportType: ReportType,
        delayMinutes: Int?,
        userId: String
    ) async throws {
        let today = reportDateString()
        let payload = UserReportPayload(
            networkId: networkId,
            tripId: tripId,
            stopId: stopId,
            stopSequence: stopSequence,
            routeId: routeId,
            reportType: reportType.rawValue,
            delayMinutes: reportType.needsMinutes ? delayMinutes : nil,
            description: nil,
            reportDate: today,
            userId: userId
        )

        let existingId = try? await fetchExistingReportId(
            networkId: networkId,
            tripId: tripId,
            stopId: stopId,
            reportDate: today,
            userId: userId
        )

        if let existingId {
            try await SupabaseService.shared.update(
                from: "user_reports",
                query: ["id": "eq.\(existingId)"],
                values: payload
            )
            print("✅ UserReportService: signalement mis à jour (\(existingId))")
        } else {
            try await SupabaseService.shared.insert(into: "user_reports", values: payload)
            print("✅ UserReportService: signalement créé")
        }
    }

    /// Résumé des signalements par arrêt — requête directe (RPC cassé côté serveur).
    static func fetchTripReportsSummary(
        networkId: String,
        tripId: String,
        reportDate: String? = nil
    ) async -> [TripStopReportSummary] {
        let date = reportDate ?? reportDateString()
        do {
            let rows: [RawUserReportRow] = try await SupabaseService.shared.fetch(
                from: "user_reports",
                query: [
                    "network_id": "eq.\(networkId)",
                    "trip_id": "eq.\(tripId)",
                    "report_date": "eq.\(date)"
                ],
                select: "stop_id,stop_sequence,report_type,delay_minutes"
            )
            let summaries = aggregateReports(rows)
            print("✅ UserReportService: \(summaries.count) arrêt(s) avec signalements pour \(tripId) (\(date))")
            return summaries
        } catch {
            print("❌ UserReportService: lecture signalements échouée —", error.localizedDescription)
            return []
        }
    }

    private static func reportDateString(from date: Date = Date()) -> String {
        DateFormatter.shortDate.string(from: date)
    }

    private static func fetchExistingReportId(
        networkId: String,
        tripId: String,
        stopId: String,
        reportDate: String,
        userId: String
    ) async throws -> String? {
        let rows: [ExistingUserReportRow] = try await SupabaseService.shared.fetch(
            from: "user_reports",
            query: [
                "network_id": "eq.\(networkId)",
                "trip_id": "eq.\(tripId)",
                "stop_id": "eq.\(stopId)",
                "report_date": "eq.\(reportDate)",
                "user_id": "eq.\(userId)"
            ],
            select: "id",
            limit: 1
        )
        return rows.first?.id
    }

    private static func aggregateReports(_ rows: [RawUserReportRow]) -> [TripStopReportSummary] {
        struct Group {
            var stopId: String
            var stopSequence: Int
            var reports: [TripStopReportDetail] = []
            var delayMinutes: [Int] = []
            var counts: [ReportType: Int] = [:]
        }

        var groups: [String: Group] = [:]
        for row in rows {
            let key = TripStopReportSummary.stopKey(stopId: row.stopId, stopSequence: row.stopSequence)
            let type = ReportType(rawValue: row.reportType) ?? .delay
            if groups[key] == nil {
                groups[key] = Group(stopId: row.stopId, stopSequence: row.stopSequence)
            }
            groups[key]?.reports.append(TripStopReportDetail(reportType: type, delayMinutes: row.delayMinutes))
            groups[key]?.counts[type, default: 0] += 1
            if type == .delay, let mins = row.delayMinutes {
                groups[key]?.delayMinutes.append(mins)
            }
        }

        return groups.values.map { group in
            let total = group.reports.count
            let mostCommon = group.counts.max(by: { $0.value < $1.value })?.key
            let avgDelay: Double? = group.delayMinutes.isEmpty
                ? nil
                : Double(group.delayMinutes.reduce(0, +)) / Double(group.delayMinutes.count)

            return TripStopReportSummary(
                stopId: group.stopId,
                stopSequence: group.stopSequence,
                delayReportsCount: group.counts[.delay] ?? 0,
                cancelledReportsCount: group.counts[.cancelled] ?? 0,
                notArrivedReportsCount: group.counts[.notArrived] ?? 0,
                crowdedReportsCount: group.counts[.crowded] ?? 0,
                earlyReportsCount: group.counts[.early] ?? 0,
                onTimeReportsCount: group.counts[.onTime] ?? 0,
                avgDelayMinutes: avgDelay,
                totalReports: total,
                mostCommonReportType: mostCommon,
                reports: group.reports
            )
        }
        .sorted { $0.stopSequence < $1.stopSequence }
    }
}

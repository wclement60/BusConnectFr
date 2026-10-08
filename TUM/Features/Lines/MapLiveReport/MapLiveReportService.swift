import Foundation
import CoreLocation
import SwiftUI
import UIKit

// MARK: - Types

enum MapLiveReportType: String, CaseIterable, Codable, Identifiable {
    case general
    case delay
    case early
    case crowding
    case help

    var id: String { rawValue }

    /// Tous les signalements restent affichés sur la ligne pendant 2 h.
    /// `isGlobal` conserve sa sémantique historique côté persistance.
    var isGlobal: Bool { self == .crowding || self == .help }

    var needsMinutes: Bool { self == .delay || self == .early }
    var needsCrowdingLevel: Bool { self == .crowding }
    var allowsNote: Bool { self == .general || self == .help }

    var label: String {
        switch self {
        case .general: return "Signalement"
        case .delay: return "Bus en retard"
        case .early: return "Bus en avance"
        case .crowding: return "Affluence voyageurs"
        case .help: return "Besoin d'aide"
        }
    }

    var shortLabel: String {
        switch self {
        case .general: return "Signalement"
        case .delay: return "En retard"
        case .early: return "En avance"
        case .crowding: return "Affluence"
        case .help: return "Aide"
        }
    }

    var subtitle: String {
        switch self {
        case .general: return "Visible 2 h, toute la ligne"
        case .delay: return "Visible 2 h, toute la ligne"
        case .early: return "Visible 2 h, toute la ligne"
        case .crowding: return "Visible 2 h, toute la ligne"
        case .help: return "Visible 2 h, toute la ligne"
        }
    }

    var iconSystemName: String {
        switch self {
        case .general: return "flag.fill"
        case .delay: return "clock.badge.exclamationmark"
        case .early: return "clock.badge.checkmark"
        case .crowding: return "person.3.fill"
        case .help: return "hand.raised.fill"
        }
    }

    var tint: Color {
        switch self {
        case .general: return Color.orange
        case .delay: return Color(red: 0.89, green: 0.22, blue: 0.21)
        case .early: return Color(red: 0.13, green: 0.59, blue: 0.95)
        case .crowding: return Color(red: 0.56, green: 0.27, blue: 0.88)
        case .help: return Color(red: 0.92, green: 0.28, blue: 0.55)
        }
    }
}

enum MapLiveCrowdingLevel: String, CaseIterable, Identifiable {
    case low
    case medium
    case high

    var id: String { rawValue }

    var label: String {
        switch self {
        case .low: return "Fluide"
        case .medium: return "Chargé"
        case .high: return "Bondé"
        }
    }

    var iconSystemName: String {
        switch self {
        case .low: return "person"
        case .medium: return "person.2.fill"
        case .high: return "person.3.fill"
        }
    }
}

enum MapLiveReportProximity {
    /// Quai, abri, GPS un peu décalé : on est « à l’arrêt ».
    static let stopRadiusMeters: CLLocationDistance = 150
    /// Sur un vrai tracé (shape / GeoJSON).
    static let shapeRadiusMeters: CLLocationDistance = 120
    /// Sans shape : couloir min/max le long des segments arrêt-à-arrêt (la droite n’est pas la route).
    static let approximateCorridorMinMeters: CLLocationDistance = 180
    static let approximateCorridorMaxMeters: CLLocationDistance = 550

    enum Status: Equatable {
        case unknown
        case near
        case far
    }

    static func status(
        coordinate: CLLocationCoordinate2D?,
        horizontalAccuracy: CLLocationAccuracy? = nil,
        stopCoordinates: [CLLocationCoordinate2D],
        polylines: [[CLLocationCoordinate2D]],
        polylineIsApproximate: Bool
    ) -> Status {
        guard let coordinate, CLLocationCoordinate2DIsValid(coordinate) else { return .unknown }

        var coords: [CLLocationCoordinate2D] = []
        coords.reserveCapacity(stopCoordinates.count + 64)
        for stop in stopCoordinates where CLLocationCoordinate2DIsValid(stop) {
            coords.append(stop)
        }
        for line in polylines {
            for point in line where CLLocationCoordinate2DIsValid(point) {
                coords.append(point)
            }
        }
        guard !coords.isEmpty else { return .unknown }

        let accuracyPad = accuracyPadding(horizontalAccuracy)
        let stopRadius = stopRadiusMeters + accuracyPad
        let bboxPadMeters = polylineIsApproximate
            ? approximateCorridorMaxMeters + accuracyPad
            : max(stopRadius, shapeRadiusMeters + accuracyPad)

        if let box = boundingBox(coords) {
            let pad = bboxPadMeters / 111_000.0
            if coordinate.latitude < box.minLat - pad
                || coordinate.latitude > box.maxLat + pad
                || coordinate.longitude < box.minLon - pad
                || coordinate.longitude > box.maxLon + pad {
                return .far
            }
        }

        let origin = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        for stop in stopCoordinates where CLLocationCoordinate2DIsValid(stop) {
            let distance = origin.distance(
                from: CLLocation(latitude: stop.latitude, longitude: stop.longitude)
            )
            if distance <= stopRadius { return .near }
        }

        for line in polylines {
            guard line.count >= 2 else { continue }
            var previous = line[0]
            for idx in 1..<line.count {
                let next = line[idx]
                let radius = polylineRadius(
                    from: previous,
                    to: next,
                    isApproximate: polylineIsApproximate,
                    accuracyPad: accuracyPad
                )
                if distanceMeters(from: coordinate, toSegmentFrom: previous, to: next) <= radius {
                    return .near
                }
                previous = next
            }
        }
        return .far
    }

    private static func accuracyPadding(_ accuracy: CLLocationAccuracy?) -> CLLocationDistance {
        guard let accuracy, accuracy > 0, accuracy < 250 else { return 0 }
        return min(accuracy, 80)
    }

    private static func polylineRadius(
        from a: CLLocationCoordinate2D,
        to b: CLLocationCoordinate2D,
        isApproximate: Bool,
        accuracyPad: CLLocationDistance
    ) -> CLLocationDistance {
        if !isApproximate {
            return shapeRadiusMeters + accuracyPad
        }
        let hop = CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
        let corridor = min(
            approximateCorridorMaxMeters,
            max(approximateCorridorMinMeters, hop * 0.15)
        )
        return corridor + accuracyPad
    }

    private static func boundingBox(
        _ coords: [CLLocationCoordinate2D]
    ) -> (minLat: Double, maxLat: Double, minLon: Double, maxLon: Double)? {
        guard let first = coords.first else { return nil }
        var minLat = first.latitude
        var maxLat = first.latitude
        var minLon = first.longitude
        var maxLon = first.longitude
        for coord in coords.dropFirst() {
            minLat = min(minLat, coord.latitude)
            maxLat = max(maxLat, coord.latitude)
            minLon = min(minLon, coord.longitude)
            maxLon = max(maxLon, coord.longitude)
        }
        return (minLat, maxLat, minLon, maxLon)
    }

    private static func distanceMeters(
        from point: CLLocationCoordinate2D,
        toSegmentFrom a: CLLocationCoordinate2D,
        to b: CLLocationCoordinate2D
    ) -> CLLocationDistance {
        guard CLLocationCoordinate2DIsValid(a), CLLocationCoordinate2DIsValid(b) else {
            return .greatestFiniteMagnitude
        }
        let lat0 = point.latitude * .pi / 180
        let metersPerLat = 110_540.0
        let metersPerLon = 111_320.0 * cos(lat0)
        func xy(_ coord: CLLocationCoordinate2D) -> (x: Double, y: Double) {
            (
                (coord.longitude - point.longitude) * metersPerLon,
                (coord.latitude - point.latitude) * metersPerLat
            )
        }
        let aXY = xy(a)
        let bXY = xy(b)
        let vx = bXY.x - aXY.x
        let vy = bXY.y - aXY.y
        let lengthSq = vx * vx + vy * vy
        if lengthSq < 1 {
            return hypot(aXY.x, aXY.y)
        }
        let t = max(0, min(1, (-aXY.x * vx - aXY.y * vy) / lengthSq))
        return hypot(aXY.x + t * vx, aXY.y + t * vy)
    }
}

struct MapLiveReportBan: Identifiable, Equatable, Decodable {
    let id: String
    let userId: String
    let reason: String
    let durationKind: String?
    let durationValue: Int?
    let expiresAt: Date?
    let isActive: Bool
    let bannedAt: Date?

    var isCurrentlyActive: Bool {
        guard isActive else { return false }
        if let expiresAt { return expiresAt > Date() }
        return true
    }

    var durationLabel: String {
        if durationKind == "lifetime" || expiresAt == nil {
            return "à vie"
        }
        if let expiresAt {
            let remaining = expiresAt.timeIntervalSinceNow
            if remaining <= 0 { return "terminée" }
            if remaining < 3600 {
                let minutes = max(1, Int((remaining / 60).rounded()))
                return "encore \(minutes) min"
            }
            if remaining < 86_400 {
                let hours = max(1, Int((remaining / 3600).rounded()))
                return hours == 1 ? "encore 1 heure" : "encore \(hours) heures"
            }
            let days = max(1, Int((remaining / 86_400).rounded(.up)))
            return days == 1 ? "encore 1 jour" : "encore \(days) jours"
        }
        if durationKind == "hours", let durationValue {
            return durationValue == 1 ? "1 heure" : "\(durationValue) heures"
        }
        if durationKind == "days", let durationValue {
            return durationValue == 1 ? "1 jour" : "\(durationValue) jours"
        }
        return "durée limitée"
    }

    var blockedMessage: String {
        let motif = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let motifLine = motif.isEmpty ? "" : "\nMotif : \(motif)"
        return "Votre accès aux signalements est restreint (\(durationLabel)).\(motifLine)"
    }

    static func fromRealtime(_ record: [String: Any]) -> MapLiveReportBan? {
        func string(_ key: String) -> String? {
            if let value = record[key] as? String { return value }
            return nil
        }
        func bool(_ key: String) -> Bool? {
            if let value = record[key] as? Bool { return value }
            if let value = record[key] as? NSNumber { return value.boolValue }
            if let value = record[key] as? String {
                return value == "true" || value == "t" || value == "1"
            }
            return nil
        }
        func int(_ key: String) -> Int? {
            if let value = record[key] as? Int { return value }
            if let value = record[key] as? NSNumber { return value.intValue }
            if let value = record[key] as? String { return Int(value) }
            return nil
        }
        func date(_ key: String) -> Date? {
            guard let text = string(key) else { return nil }
            return SupabaseDateParser.parse(text)
        }
        guard let id = string("id"), let userId = string("user_id") else { return nil }
        return MapLiveReportBan(
            id: id,
            userId: userId,
            reason: string("reason") ?? "",
            durationKind: string("duration_kind"),
            durationValue: int("duration_value"),
            expiresAt: date("expires_at"),
            isActive: bool("is_active") ?? true,
            bannedAt: date("banned_at")
        )
    }
}

struct MapLiveReportTripSnapshot {
    var departureName: String?
    var departureTime: String?
    var arrivalName: String?
    var arrivalTime: String?
    var stops: [MapLiveReportNearbyStop]

    func nearest(to coordinate: CLLocationCoordinate2D) -> (name: String, meters: Int)? {
        guard CLLocationCoordinate2DIsValid(coordinate), !stops.isEmpty else { return nil }
        let from = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        var best: (MapLiveReportNearbyStop, CLLocationDistance)?
        for stop in stops {
            let distance = from.distance(from: stop.location)
            if best == nil || distance < best!.1 {
                best = (stop, distance)
            }
        }
        guard let best else { return nil }
        return (best.0.name, Int(best.1.rounded()))
    }
}

struct MapLiveReportNearbyStop: Hashable {
    let name: String
    let latitude: Double
    let longitude: Double

    var location: CLLocation {
        CLLocation(latitude: latitude, longitude: longitude)
    }
}

struct MapLiveReport: Identifiable, Hashable {
    let id: String
    let userId: String
    let networkId: String
    let routeId: String
    let tripId: String?
    let citywayVjId: Int?
    let directionId: Int?
    let reportType: MapLiveReportType
    let isGlobal: Bool
    let delayMinutes: Int?
    let crowdingLevel: MapLiveCrowdingLevel?
    let note: String?
    let latitude: Double
    let longitude: Double
    let authorFirstName: String?
    let authorLastName: String?
    let authorAvatarUrl: String?
    let lineShortName: String?
    let tripHeadsign: String?
    let departureStopName: String?
    let departureTime: String?
    let arrivalStopName: String?
    let arrivalTime: String?
    let nearbyStopName: String?
    let nearbyStopDistanceM: Int?
    let expiresAt: Date
    let createdAt: Date
    let updatedAt: Date

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var isActive: Bool { expiresAt > Date() }

    var remainingTime: TimeInterval { max(0, expiresAt.timeIntervalSinceNow) }

    var publicDisplayName: String {
        let first = authorFirstName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lastInitial = authorLastName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .first
            .map { String($0).uppercased() }
        if !first.isEmpty, let lastInitial {
            return "\(first) \(lastInitial)."
        }
        if !first.isEmpty { return first }
        return "Usager"
    }

    var initials: String {
        let f = authorFirstName?.first.map(String.init) ?? ""
        let l = authorLastName?.first.map(String.init) ?? ""
        let value = (f + l).uppercased()
        return value.isEmpty ? "?" : value
    }

    var avatarURL: URL? {
        Self.resolveAvatarURL(authorAvatarUrl)
    }

    var detailHeadline: String {
        switch reportType {
        case .delay:
            if let delayMinutes, delayMinutes > 0 {
                return "Bus en retard de \(delayMinutes) min"
            }
            return reportType.label
        case .early:
            if let delayMinutes, delayMinutes > 0 {
                return "Bus en avance de \(delayMinutes) min"
            }
            return reportType.label
        case .crowding:
            if let crowdingLevel {
                return "Affluence : \(crowdingLevel.label.lowercased())"
            }
            return reportType.label
        case .general, .help:
            return reportType.label
        }
    }

    var tripSpanText: String? {
        let departure = departureStopName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let arrival = arrivalStopName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !departure.isEmpty, !arrival.isEmpty {
            return "\(departure) → \(arrival)"
        }
        if let tripHeadsign, !tripHeadsign.isEmpty { return tripHeadsign }
        if !arrival.isEmpty { return arrival }
        return nil
    }

    var nearbyStopText: String? {
        guard let nearbyStopName, !nearbyStopName.isEmpty else { return nil }
        guard let nearbyStopDistanceM else { return nearbyStopName }
        return "\(nearbyStopName) · \(MapLiveReportFormatting.distance(nearbyStopDistanceM))"
    }

    /// La destination est le libellé le plus utile pour distinguer les deux
    /// sens. L’identifiant de direction sert de repli pour les anciens envois.
    var directionText: String? {
        if let tripHeadsign = tripHeadsign?.trimmingCharacters(in: .whitespacesAndNewlines), !tripHeadsign.isEmpty {
            return tripHeadsign
        }
        guard let directionId else { return nil }
        return "Direction \(directionId)"
    }

    func isVisible(tripAliases: [String], citywayTripId: Int?) -> Bool {
        guard isActive else { return false }
        if isGlobal { return true }
        if let citywayTripId, citywayVjId == citywayTripId { return true }
        guard let tripId, !tripId.isEmpty else { return false }
        return tripAliases.contains { SupabaseService.tripIdsMatch($0, tripId) }
    }

    static func resolveAvatarURL(_ raw: String?) -> URL? {
        guard let raw, !raw.isEmpty else { return nil }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            return URL(string: raw)
        }
        return URL(string: Config.supabaseURL + "/storage/v1/object/public/user-avatars/\(raw)")
    }
}

private struct MapLiveReportRow: Decodable {
    let id: String
    let userId: String
    let networkId: String
    let routeId: String
    let tripId: String?
    let citywayVjId: Int?
    let directionId: Int?
    let reportType: String
    let isGlobal: Bool
    let delayMinutes: Int?
    let crowdingLevel: String?
    let note: String?
    let latitude: Double
    let longitude: Double
    let authorFirstName: String?
    let authorLastName: String?
    let authorAvatarUrl: String?
    let lineShortName: String?
    let tripHeadsign: String?
    let departureStopName: String?
    let departureTime: String?
    let arrivalStopName: String?
    let arrivalTime: String?
    let nearbyStopName: String?
    let nearbyStopDistanceM: Int?
    let expiresAt: Date
    let createdAt: Date
    let updatedAt: Date

    func asModel() -> MapLiveReport {
        MapLiveReport(
            id: id,
            userId: userId,
            networkId: networkId,
            routeId: routeId,
            tripId: tripId,
            citywayVjId: citywayVjId,
            directionId: directionId,
            reportType: MapLiveReportType(rawValue: reportType) ?? .general,
            isGlobal: isGlobal,
            delayMinutes: delayMinutes,
            crowdingLevel: crowdingLevel.flatMap(MapLiveCrowdingLevel.init(rawValue:)),
            note: note,
            latitude: latitude,
            longitude: longitude,
            authorFirstName: authorFirstName,
            authorLastName: authorLastName,
            authorAvatarUrl: authorAvatarUrl,
            lineShortName: lineShortName,
            tripHeadsign: tripHeadsign,
            departureStopName: departureStopName,
            departureTime: departureTime,
            arrivalStopName: arrivalStopName,
            arrivalTime: arrivalTime,
            nearbyStopName: nearbyStopName,
            nearbyStopDistanceM: nearbyStopDistanceM,
            expiresAt: expiresAt,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}

private struct MapLiveReportPayload: Encodable {
    let userId: String
    let networkId: String
    let routeId: String
    let tripId: String?
    let citywayVjId: Int?
    let directionId: Int?
    let reportType: String
    let isGlobal: Bool
    let delayMinutes: Int?
    let crowdingLevel: String?
    let note: String?
    let latitude: Double
    let longitude: Double
    let authorFirstName: String?
    let authorLastName: String?
    let authorAvatarUrl: String?
    let lineShortName: String?
    let tripHeadsign: String?
    let departureStopName: String?
    let departureTime: String?
    let arrivalStopName: String?
    let arrivalTime: String?
    let nearbyStopName: String?
    let nearbyStopDistanceM: Int?
    let expiresAt: String
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case networkId = "network_id"
        case routeId = "route_id"
        case tripId = "trip_id"
        case citywayVjId = "cityway_vj_id"
        case directionId = "direction_id"
        case reportType = "report_type"
        case isGlobal = "is_global"
        case delayMinutes = "delay_minutes"
        case crowdingLevel = "crowding_level"
        case note
        case latitude
        case longitude
        case authorFirstName = "author_first_name"
        case authorLastName = "author_last_name"
        case authorAvatarUrl = "author_avatar_url"
        case lineShortName = "line_short_name"
        case tripHeadsign = "trip_headsign"
        case departureStopName = "departure_stop_name"
        case departureTime = "departure_time"
        case arrivalStopName = "arrival_stop_name"
        case arrivalTime = "arrival_time"
        case nearbyStopName = "nearby_stop_name"
        case nearbyStopDistanceM = "nearby_stop_distance_m"
        case expiresAt = "expires_at"
        case updatedAt = "updated_at"
    }
}

private struct ExistingMapLiveReportRow: Decodable {
    let id: String
}

enum MapLiveReportService {
    static let lifetime: TimeInterval = 2 * 60 * 60

    static func fetchActive(networkId: String, routeId: String) async -> [MapLiveReport] {
        let now = isoNow()
        do {
            let rows: [MapLiveReportRow] = try await SupabaseService.shared.fetch(
                from: "map_live_reports",
                query: [
                    "network_id": "eq.\(networkId)",
                    "route_id": "eq.\(routeId)",
                    "expires_at": "gt.\(now)"
                ],
                order: "created_at.desc",
                limit: 200
            )
            return rows.map { $0.asModel() }.filter(\.isActive)
        } catch {
            print("❌ MapLiveReportService: lecture échouée —", error.localizedDescription)
            return []
        }
    }

    static func fetchActiveBan(userId: String) async -> MapLiveReportBan? {
        do {
            let rows: [MapLiveReportBan] = try await SupabaseService.shared.fetch(
                from: "map_live_report_bans",
                query: [
                    "user_id": "eq.\(userId)",
                    "is_active": "eq.true"
                ],
                order: "created_at.desc",
                limit: 5
            )
            return rows.first(where: \.isCurrentlyActive)
        } catch {
            print("❌ MapLiveReportService: ban —", error.localizedDescription)
            return nil
        }
    }

    static func submit(
        userId: String,
        networkId: String,
        routeId: String,
        tripId: String?,
        citywayVjId: Int?,
        directionId: Int?,
        reportType: MapLiveReportType,
        delayMinutes: Int?,
        crowdingLevel: MapLiveCrowdingLevel?,
        note: String?,
        coordinate: CLLocationCoordinate2D,
        authorFirstName: String?,
        authorLastName: String?,
        authorAvatarUrl: String?,
        lineShortName: String?,
        tripHeadsign: String?,
        tripSnapshot: MapLiveReportTripSnapshot
    ) async throws {
        let trimmedNote = note?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let noteValue = (trimmedNote?.isEmpty == false) ? String(trimmedNote!.prefix(280)) : nil
        let expires = Date().addingTimeInterval(lifetime)
        let nearby = tripSnapshot.nearest(to: coordinate)
        // Même un signalement global garde son contexte de course, afin que
        // l’autre sens puisse afficher la direction et les horaires prévus.
        let payload = MapLiveReportPayload(
            userId: userId,
            networkId: networkId,
            routeId: routeId,
            tripId: tripId,
            citywayVjId: citywayVjId,
            directionId: directionId,
            reportType: reportType.rawValue,
            isGlobal: reportType.isGlobal,
            delayMinutes: reportType.needsMinutes ? delayMinutes : nil,
            crowdingLevel: reportType.needsCrowdingLevel ? crowdingLevel?.rawValue : nil,
            note: reportType.allowsNote ? noteValue : nil,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            authorFirstName: authorFirstName,
            authorLastName: authorLastName,
            authorAvatarUrl: authorAvatarUrl,
            lineShortName: lineShortName,
            tripHeadsign: tripHeadsign,
            departureStopName: tripSnapshot.departureName,
            departureTime: tripSnapshot.departureTime,
            arrivalStopName: tripSnapshot.arrivalName,
            arrivalTime: tripSnapshot.arrivalTime,
            nearbyStopName: nearby?.name,
            nearbyStopDistanceM: nearby?.meters,
            expiresAt: isoString(expires),
            updatedAt: isoNow()
        )

        let existingId = try? await fetchExistingId(
            userId: userId,
            networkId: networkId,
            routeId: routeId,
            tripId: reportType.isGlobal ? nil : tripId,
            reportType: reportType
        )

        if let existingId {
            try await SupabaseService.shared.update(
                from: "map_live_reports",
                query: ["id": "eq.\(existingId)"],
                values: payload
            )
        } else {
            try await SupabaseService.shared.insert(into: "map_live_reports", values: payload)
        }
    }

    static func delete(id: String) async throws {
        try await SupabaseService.shared.delete(from: "map_live_reports", query: ["id": "eq.\(id)"])
    }

    static func report(fromRealtime record: [String: Any]) -> MapLiveReport? {
        guard JSONSerialization.isValidJSONObject(record),
              let data = try? JSONSerialization.data(withJSONObject: record)
        else { return nil }
        do {
            return try JSONDecoder.supabase.decode(MapLiveReportRow.self, from: data).asModel()
        } catch {
            print("❌ MapLiveReportService: decode realtime —", error.localizedDescription)
            return nil
        }
    }

    private static func fetchExistingId(
        userId: String,
        networkId: String,
        routeId: String,
        tripId: String?,
        reportType: MapLiveReportType
    ) async throws -> String? {
        var query: [String: String] = [
            "user_id": "eq.\(userId)",
            "network_id": "eq.\(networkId)",
            "route_id": "eq.\(routeId)",
            "report_type": "eq.\(reportType.rawValue)",
            "expires_at": "gt.\(isoNow())"
        ]
        if reportType.isGlobal {
            query["is_global"] = "eq.true"
        } else if let tripId, !tripId.isEmpty {
            query["trip_id"] = "eq.\(tripId)"
            query["is_global"] = "eq.false"
        }
        let rows: [ExistingMapLiveReportRow] = try await SupabaseService.shared.fetch(
            from: "map_live_reports",
            query: query,
            select: "id",
            limit: 1
        )
        return rows.first?.id
    }

    private static func isoNow() -> String { isoString(Date()) }

    private static func isoString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

@MainActor
final class MapLiveReportStore: ObservableObject {
    @Published private(set) var reports: [MapLiveReport] = []
    @Published private(set) var arrivalEffectIds: Set<String> = []

    private var pollTask: Task<Void, Never>?
    private var realtimeClient: SupabaseRealtimeClient?
    private var becomeActiveObserver: NSObjectProtocol?
    private var networkId = ""
    private var routeId = ""
    private var hasCompletedInitialLoad = false

    func start(networkId: String, routeId: String) {
        if self.networkId != networkId || self.routeId != routeId {
            reports = []
            arrivalEffectIds = []
            hasCompletedInitialLoad = false
        }
        self.networkId = networkId
        self.routeId = routeId
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            await self?.reload()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !Task.isCancelled else { return }
                await self?.reload()
            }
        }
        startRealtime()
        observeForeground()
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        realtimeClient?.disconnect()
        realtimeClient = nil
        if let becomeActiveObserver {
            NotificationCenter.default.removeObserver(becomeActiveObserver)
            self.becomeActiveObserver = nil
        }
    }

    func reload() async {
        let networkId = networkId
        let routeId = routeId
        guard !networkId.isEmpty, !routeId.isEmpty else { return }
        let previousIds = Set(reports.map(\.id))
        let skipArrival = !hasCompletedInitialLoad
        let rows = await MapLiveReportService.fetchActive(networkId: networkId, routeId: routeId)
        guard !Task.isCancelled else { return }
        reports = rows
        hasCompletedInitialLoad = true
        let currentIds = Set(rows.map(\.id))
        if !skipArrival {
            let now = Date()
            for row in rows where !previousIds.contains(row.id) && now.timeIntervalSince(row.createdAt) < 25 {
                arrivalEffectIds.insert(row.id)
            }
        }
        arrivalEffectIds.formIntersection(currentIds)
    }

    /// La requête est déjà limitée au réseau et à la ligne : un signalement
    /// reste visible quelle que soit la course ou la direction consultée.
    func visibleReports() -> [MapLiveReport] {
        reports.filter(\.isActive)
    }

    func upsert(_ report: MapLiveReport) {
        guard report.networkId == networkId, report.routeId == routeId else { return }
        if report.isActive {
            let isNew = !reports.contains(where: { $0.id == report.id })
            if let idx = reports.firstIndex(where: { $0.id == report.id }) {
                reports[idx] = report
            } else {
                reports.insert(report, at: 0)
            }
            if isNew {
                arrivalEffectIds.insert(report.id)
            }
        } else {
            removeLocally(id: report.id)
        }
    }

    func consumeArrivalEffect(id: String) {
        arrivalEffectIds.remove(id)
    }

    func removeLocally(id: String) {
        reports.removeAll { $0.id == id }
        arrivalEffectIds.remove(id)
    }

    private func startRealtime() {
        realtimeClient?.disconnect()
        let client = SupabaseRealtimeClient(
            table: "map_live_reports",
            events: ["*"]
        ) { [weak self] change in
            Task { @MainActor [weak self] in
                self?.applyRealtime(change)
            }
        }
        realtimeClient = client
        client.connect()
    }

    private func observeForeground() {
        guard becomeActiveObserver == nil else { return }
        becomeActiveObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.startRealtime()
                await self?.reload()
            }
        }
    }

    private func applyRealtime(_ change: SupabaseRealtimeClient.ChangeEvent) {
        switch change.kind {
        case .insert, .update:
            if let report = MapLiveReportService.report(fromRealtime: change.record) {
                upsert(report)
            } else {
                Task { await reload() }
            }
        case .delete:
            if let id = change.record["id"] as? String {
                removeLocally(id: id)
            }
        }
    }
}

@MainActor
final class MapLiveReportBanStore: ObservableObject {
    @Published private(set) var ban: MapLiveReportBan?
    @Published private(set) var isLoaded = false
    /// Incrémenté seulement quand une restriction arrive en live (pas au 1er chargement).
    @Published private(set) var restrictionAppliedToken = 0

    private var userId = ""
    private var realtimeClient: SupabaseRealtimeClient?
    private var becomeActiveObserver: NSObjectProtocol?
    private var expiryTask: Task<Void, Never>?

    var isRestricted: Bool { ban?.isCurrentlyActive == true }

    func start(userId: String) {
        if self.userId != userId {
            ban = nil
            isLoaded = false
        }
        self.userId = userId
        Task { await reload() }
        startRealtime()
        if realtimeClient == nil {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard let self, self.userId == userId else { return }
                self.startRealtime()
            }
        }
        observeForeground()
    }

    func stop() {
        realtimeClient?.disconnect()
        realtimeClient = nil
        expiryTask?.cancel()
        expiryTask = nil
        if let becomeActiveObserver {
            NotificationCenter.default.removeObserver(becomeActiveObserver)
            self.becomeActiveObserver = nil
        }
        userId = ""
        ban = nil
        isLoaded = false
    }

    func markLoggedOut() {
        stop()
        isLoaded = true
    }

    func reload() async {
        let userId = userId
        guard !userId.isEmpty else {
            ban = nil
            isLoaded = true
            return
        }
        let wasLoaded = isLoaded
        let wasRestricted = ban?.isCurrentlyActive == true
        let next = await MapLiveReportService.fetchActiveBan(userId: userId)
        ban = next?.isCurrentlyActive == true ? next : nil
        isLoaded = true
        scheduleExpiry(ban)
        if wasLoaded, !wasRestricted, ban?.isCurrentlyActive == true {
            restrictionAppliedToken += 1
        }
    }

    private func applyRealtime(_ change: SupabaseRealtimeClient.ChangeEvent) {
        let recordUserId = change.record["user_id"] as? String
        if let recordUserId, recordUserId != userId { return }

        var handled = false
        switch change.kind {
        case .insert, .update:
            if let parsed = MapLiveReportBan.fromRealtime(change.record), parsed.userId == userId {
                handled = true
                let wasLoaded = isLoaded
                let wasRestricted = ban?.isCurrentlyActive == true
                if parsed.isCurrentlyActive {
                    ban = parsed
                    isLoaded = true
                    scheduleExpiry(parsed)
                    if wasLoaded, !wasRestricted {
                        restrictionAppliedToken += 1
                    }
                } else if ban?.id == parsed.id {
                    ban = nil
                    isLoaded = true
                    scheduleExpiry(nil)
                }
            }
        case .delete:
            handled = true
            let deletedId = change.record["id"] as? String
            if deletedId == nil || deletedId == ban?.id || recordUserId == userId {
                ban = nil
                isLoaded = true
                scheduleExpiry(nil)
            }
        }
        if !handled {
            Task { await reload() }
        }
    }

    private func scheduleExpiry(_ ban: MapLiveReportBan?) {
        expiryTask?.cancel()
        guard let expiresAt = ban?.expiresAt else { return }
        let delay = expiresAt.timeIntervalSinceNow
        guard delay > 0 else {
            Task { await reload() }
            return
        }
        expiryTask = Task { [weak self] in
            let ns = UInt64(min(delay, 7 * 24 * 3600) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled else { return }
            await self?.reload()
        }
    }

    private func startRealtime() {
        realtimeClient?.disconnect()
        realtimeClient = nil
        let userId = userId
        guard !userId.isEmpty else { return }
        Task { [weak self] in
            let jwt = await SupabaseService.shared.userJwt
            await self?.attachRealtime(userId: userId, jwt: jwt)
        }
    }

    private func attachRealtime(userId: String, jwt: String?) {
        guard self.userId == userId, let jwt, !jwt.isEmpty else { return }
        realtimeClient?.disconnect()
        let client = SupabaseRealtimeClient(
            table: "map_live_report_bans",
            events: ["*"],
            accessToken: jwt,
            filter: "user_id=eq.\(userId)"
        ) { [weak self] change in
            Task { @MainActor [weak self] in
                self?.applyRealtime(change)
            }
        }
        realtimeClient = client
        client.connect()
    }

    private func observeForeground() {
        guard becomeActiveObserver == nil else { return }
        becomeActiveObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.startRealtime()
                await self?.reload()
            }
        }
    }
}

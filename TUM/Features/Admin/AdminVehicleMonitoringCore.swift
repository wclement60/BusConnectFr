import Foundation
import CoreLocation

// MARK: - Modèles (VehicleMonitoring.js / vehicleTracking.js)

enum AdminMonitoringTab: String, CaseIterable, Identifiable {
    case active
    case daily
    case stats
    case config

    var id: String { rawValue }

    var title: String {
        switch self {
        case .active: return "Actifs"
        case .daily: return "Surveillance"
        case .stats: return "Stats"
        case .config: return "Monitoring"
        }
    }

    var systemImage: String {
        switch self {
        case .active: return "bus.fill"
        case .daily: return "gauge.with.dots.needle.67percent"
        case .stats: return "clock.fill"
        case .config: return "eye.fill"
        }
    }
}

struct AdminMonitoredVehicle: Identifiable, Decodable, Hashable {
    let vehicleId: String
    let vehicleLabel: String?
    let tripId: String?
    let routeId: String?
    let latitude: Double?
    let longitude: Double?
    let bearing: Double?
    let lastUpdate: Date?
    let firstSeenAt: Date?
    let minutesSinceUpdate: Int?

    var id: String { vehicleId }

    var isInCirculation: Bool { (minutesSinceUpdate ?? 999) < 3 }

    /// Dernière position connue (RPC ou dérivée de `minutesSinceUpdate`).
    var lastUpdateDate: Date? {
        if let lastUpdate { return lastUpdate }
        guard let minutes = minutesSinceUpdate else { return nil }
        return Date().addingTimeInterval(-Double(minutes) * 60)
    }

    var displayLabel: String {
        let label = vehicleLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let label, !label.isEmpty { return label }
        return vehicleId
    }
}

struct AdminMonitoredVehicleRow: Identifiable, Hashable {
    let vehicle: AdminMonitoredVehicle
    var brand: String?
    var model: String?
    var vehicleType: String?
    var routeShortName: String?
    var routeColor: String?

    var id: String { vehicle.id }

    var brandModelLabel: String? {
        let parts = [brand, model].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

struct AdminVehicleDayHistoryResult {
    let trips: [AdminVehicleTripHistoryRow]
}

struct AdminMonitoringConfigRow: Decodable {
    let networkId: String
    let dailySurveillanceEnabled: Bool
}

struct AdminPunctualityStats: Decodable {
    let totalTrips: Int?
    let completedTrips: Int?
    let totalStops: Int?
    let stopsOnTime: Int?
    let stopsLate: Int?
    let stopsEarly: Int?
    let tripsWithData: Int?
    let tripsOnTime: Int?
    let tripsLate: Int?
    let tripsEarly: Int?
    let tripsOnTimePct: Double?
    let tripsLatePct: Double?
    let averageDelaySeconds: Int?
    let onTimePercentage: Double?

    init(
        totalTrips: Int?,
        completedTrips: Int?,
        totalStops: Int? = nil,
        stopsOnTime: Int? = nil,
        stopsLate: Int? = nil,
        stopsEarly: Int? = nil,
        tripsWithData: Int?,
        tripsOnTime: Int?,
        tripsLate: Int?,
        tripsEarly: Int?,
        tripsOnTimePct: Double?,
        tripsLatePct: Double?,
        averageDelaySeconds: Int?,
        onTimePercentage: Double?
    ) {
        self.totalTrips = totalTrips
        self.completedTrips = completedTrips
        self.totalStops = totalStops
        self.stopsOnTime = stopsOnTime
        self.stopsLate = stopsLate
        self.stopsEarly = stopsEarly
        self.tripsWithData = tripsWithData
        self.tripsOnTime = tripsOnTime
        self.tripsLate = tripsLate
        self.tripsEarly = tripsEarly
        self.tripsOnTimePct = tripsOnTimePct
        self.tripsLatePct = tripsLatePct
        self.averageDelaySeconds = averageDelaySeconds
        self.onTimePercentage = onTimePercentage
    }

    /// Score React : % de courses non en retard (à l'heure + en avance).
    var punctualityScore: Double {
        guard let tripsWithData, tripsWithData > 0 else { return 0 }
        let onTime = Double((tripsOnTime ?? 0) + (tripsEarly ?? 0))
        return (onTime / Double(tripsWithData)) * 100
    }

    var activeTrips: Int {
        max(0, (totalTrips ?? 0) - (completedTrips ?? 0))
    }

    var onTimePctDisplay: Double {
        if let tripsOnTimePct { return tripsOnTimePct }
        guard let tripsWithData, tripsWithData > 0 else { return 0 }
        return Double(tripsOnTime ?? 0) / Double(tripsWithData) * 100
    }

    var latePctDisplay: Double {
        if let tripsLatePct { return tripsLatePct }
        guard let tripsWithData, tripsWithData > 0 else { return 0 }
        return Double(tripsLate ?? 0) / Double(tripsWithData) * 100
    }
}

struct AdminDailyTripMonitoring: Identifiable, Decodable, Hashable {
    let tripId: String
    let routeId: String?
    let routeShortName: String?
    let routeColor: String?
    let tripHeadsign: String?
    let departureTime: String?
    let arrivalTime: String?
    let onTimeStops: Int?
    let lateStops: Int?
    let earlyStops: Int?
    let avgDelayMinutes: Double?

    var id: String { tripId }

    var lineLabel: String {
        routeShortName ?? routeId ?? tripId
    }

    var delayLabel: String? {
        guard let avgDelayMinutes else { return nil }
        let minutes = Int(avgDelayMinutes.rounded())
        if minutes == 0 { return "À l'heure" }
        if minutes > 0 { return "+\(minutes) min" }
        return "\(minutes) min"
    }
}

// MARK: - Surveillance journalière (VehicleDailyMonitoring.js)

struct AdminDailyMonitoringTrip: Identifiable, Hashable {
    let tripId: String
    let routeId: String?
    let routeShortName: String?
    let routeColor: String?
    let tripHeadsign: String?
    let departureTime: String?
    let arrivalTime: String?
    let avgDelayMinutes: Int?
    let isActive: Bool

    var id: String { tripId }

    var lineLabel: String {
        routeShortName ?? routeId ?? tripId
    }

    var delayBadgeText: String? {
        guard let avgDelayMinutes else { return nil }
        if avgDelayMinutes == 0 { return "✓ À l'heure" }
        return avgDelayMinutes > 0 ? "+\(avgDelayMinutes)min moy" : "\(avgDelayMinutes)min moy"
    }

    var departureHour: String {
        departureTime?.split(separator: ":").first.map(String.init) ?? "00"
    }
}

struct AdminDailyMonitoringStats: Hashable {
    let totalTrips: Int
    let activeTrips: Int
    let avgDelayMinutes: Int
}

struct AdminDailyMonitoringBundle: Hashable {
    let stats: AdminDailyMonitoringStats
    let activeTrips: [AdminDailyMonitoringTrip]
    let upcomingTrips: [AdminDailyMonitoringTrip]
    let pastTrips: [AdminDailyMonitoringTrip]
}

struct AdminTripMonitoringStopDetail: Identifiable, Hashable {
    let stopSequence: Int
    let stopId: String
    let stopName: String
    let scheduledTime: String?
    let actualTime: String?
    let delayMinutes: Int?
    let hasRealtime: Bool

    var id: String { "\(stopSequence)-\(stopId)" }
}

struct AdminVehiclePositionHistoryRow: Identifiable, Decodable {
    let id: Int64
    let vehicleId: String?
    let tripId: String?
    let routeId: String?
    let latitude: Double?
    let longitude: Double?
    let bearing: Double?
    let speed: Double?
    let timestamp: Date?
    let stopId: String?
    let currentStatus: String?
}

struct AdminVehicleTripDetailRequest: Identifiable, Hashable {
    let id: String
    let networkId: String
    let vehicleId: String
    let tripId: String
    let routeId: String?
    let routeShortName: String?
    let routeColor: String?
    let tripHeadsign: String?
    let tripStartedAt: Date?
    let tripEndedAt: Date?
    let isPastTrip: Bool

    init(
        networkId: String,
        vehicleId: String,
        tripId: String,
        routeId: String?,
        routeShortName: String?,
        routeColor: String?,
        tripHeadsign: String?,
        tripStartedAt: Date?,
        tripEndedAt: Date?,
        isPastTrip: Bool
    ) {
        self.id = "\(networkId)|\(vehicleId)|\(tripId)"
        self.networkId = networkId
        self.vehicleId = vehicleId
        self.tripId = tripId
        self.routeId = routeId
        self.routeShortName = routeShortName
        self.routeColor = routeColor
        self.tripHeadsign = tripHeadsign
        self.tripStartedAt = tripStartedAt
        self.tripEndedAt = tripEndedAt
        self.isPastTrip = isPastTrip
    }
}

struct AdminTripMapStop: Identifiable {
    /// Identifiant unique dans la course (séquence GTFS).
    let id: String
    /// stop_id GTFS — peut se répéter si la course repasse au même arrêt.
    let gtfsStopId: String
    let name: String
    let sequence: Int
    let coordinate: CLLocationCoordinate2D
    let scheduledTime: String?
    let actualTime: String?
    let delayMinutes: Int?
    let hasRealtime: Bool

    init(
        gtfsStopId: String,
        name: String,
        sequence: Int,
        coordinate: CLLocationCoordinate2D,
        scheduledTime: String?,
        actualTime: String? = nil,
        delayMinutes: Int? = nil,
        hasRealtime: Bool = false
    ) {
        self.id = "seq-\(sequence)"
        self.gtfsStopId = gtfsStopId
        self.name = name
        self.sequence = sequence
        self.coordinate = coordinate
        self.scheduledTime = scheduledTime
        self.actualTime = actualTime
        self.delayMinutes = delayMinutes
        self.hasRealtime = hasRealtime
    }
}

struct AdminTripPathPoint: Identifiable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    let timestamp: Date?
    let timeLabel: String
}

struct AdminVehicleTripMapData {
    let headsign: String?
    let routeShortName: String?
    let routeColor: String
    let plannedShape: [CLLocationCoordinate2D]
    let rawPath: [CLLocationCoordinate2D]
    let matchedSegments: [[CLLocationCoordinate2D]]
    let pathPoints: [AdminTripPathPoint]
    let stops: [AdminTripMapStop]
    let isPastTrip: Bool
}

struct AdminVehicleTripHistoryRow: Identifiable, Decodable, Hashable {
    let id: Int64
    let vehicleId: String?
    let tripId: String?
    let routeId: String?
    let routeShortName: String?
    let routeColor: String?
    let tripHeadsign: String?
    let startedAt: Date?
    let endedAt: Date?
    let durationMinutes: Int?
    let status: String?

    var lineLabel: String { routeShortName ?? routeId ?? tripId ?? "—" }

    var statusLabel: String {
        switch status?.lowercased() {
        case "active": return "En cours"
        case "completed": return "Terminée"
        case "interrupted": return "Interrompue"
        default: return status ?? "—"
        }
    }
}

// MARK: - API

enum AdminVehicleMonitoringAPI {
    private struct VehicleDetailsRow: Decodable {
        let vehicleId: String
        let brand: String?
        let model: String?
        let vehicleType: String?
    }

    private struct RouteRow: Decodable {
        let routeId: String
        let routeShortName: String?
        let routeColor: String?
    }

    private static func fetchRouteRows(networkId: String, routeIds: [String]) async -> [String: RouteRow] {
        guard !routeIds.isEmpty else { return [:] }
        do {
            let rows: [RouteRow]
            if try await GTFSAppSource.resolve(networkId: networkId) {
                let ids = Set(routeIds)
                rows = try await GTFSAppDataService.shared.routes(networkId: networkId)
                    .filter { ids.contains($0.routeId) }
                    .map { RouteRow(routeId: $0.routeId, routeShortName: $0.routeShortName, routeColor: $0.routeColor) }
            } else {
                rows = try await SupabaseService.shared.fetch(
                    from: "routes",
                    query: ["network_id": "eq.\(networkId)", "route_id": "in.(\(routeIds.joined(separator: ",")))"],
                    select: "route_id,route_short_name,route_color"
                )
            }
            return Dictionary(rows.map { ($0.routeId, $0) }, uniquingKeysWith: { first, _ in first })
        } catch { return [:] }
    }

    private struct MonitoringConfigUpsert: Encodable {
        let network_id: String
        let daily_surveillance_enabled: Bool
        let updated_at: String
    }

    private struct MonitoringConfigPatch: Encodable {
        let daily_surveillance_enabled: Bool
        let updated_at: String
    }

    private struct PositionHistoryInsert: Encodable {
        let vehicle_id: String
        let network_id: String
        let trip_id: String?
        let route_id: String?
        let latitude: Double
        let longitude: Double
        let bearing: Double?
        let speed: Double?
        let stop_id: String?
        let stop_sequence: Int?
        let current_status: String?
        let timestamp: String
        let vehicle_label: String?
    }

    private struct CourseTraceInsert: Encodable {
        let network_id: String
        let trip_id: String
        let route_id: String?
        let vehicle_id: String
        let longitude: Double
        let latitude: Double
        let timestamp: String
        let vehicle_label: String?
    }

    private static func resolvedVehicleId(from pos: ActiveVehiclePosition) -> String? {
        if let id = pos.vehicleId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty { return id }
        if let label = pos.vehicleLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty { return label }
        return nil
    }

    private static func parsePositionDate(from raw: String?) -> Date? {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let ts = Double(trimmed) {
            let date = ts < 10_000_000_000
                ? Date(timeIntervalSince1970: ts)
                : Date(timeIntervalSince1970: ts / 1000.0)
            return date
        }
        return ISO8601DateFormatter().date(from: trimmed)
            ?? ISO8601DateFormatter().date(from: trimmed.replacingOccurrences(of: " ", with: "T"))
    }

    private static func isoTimestamp(from raw: String?) -> String {
        ISO8601DateFormatter().string(from: parsePositionDate(from: raw) ?? Date())
    }

    private static func positionInsert(from pos: ActiveVehiclePosition, networkId: String) -> PositionHistoryInsert? {
        guard let vehicleId = resolvedVehicleId(from: pos), let coord = pos.coordinate else { return nil }
        return PositionHistoryInsert(
            vehicle_id: vehicleId,
            network_id: networkId,
            trip_id: pos.tripId,
            route_id: pos.routeId,
            latitude: coord.latitude,
            longitude: coord.longitude,
            bearing: pos.bearing,
            speed: pos.speed,
            stop_id: pos.stopId,
            stop_sequence: pos.stopSequence,
            current_status: pos.currentStatus,
            timestamp: isoTimestamp(from: pos.timestamp),
            vehicle_label: pos.vehicleLabel ?? vehicleId
        )
    }

    private static func courseTraceInsert(from item: PositionHistoryInsert, networkId: String) -> CourseTraceInsert? {
        guard let tripId = item.trip_id, !tripId.isEmpty else { return nil }
        return CourseTraceInsert(
            network_id: networkId,
            trip_id: tripId,
            route_id: item.route_id,
            vehicle_id: item.vehicle_id,
            longitude: item.longitude,
            latitude: item.latitude,
            timestamp: item.timestamp,
            vehicle_label: item.vehicle_label
        )
    }

    static func fetchMonitoredVehicles(networkId: String, minutesAgo: Int = 1440) async throws -> [AdminMonitoredVehicle] {
        try await SupabaseService.shared.rpc(
            "get_active_vehicles_by_network",
            params: [
                "p_network_id": networkId,
                "p_minutes_ago": minutesAgo
            ]
        )
    }

    /// Capture les positions RT et les enregistre en base (comme `recordVehiclePositions` dans React).
    @discardableResult
    static func recordVehiclePositions(networkId: String) async -> Int {
        let positions = await VehicleRealtimeService.fetchVehiclePositions(networkId: networkId)
        guard !positions.isEmpty else { return 0 }

        let items = positions.compactMap { positionInsert(from: $0, networkId: networkId) }
        guard !items.isEmpty else { return 0 }

        do {
            try await SupabaseService.shared.insert(into: "vehicle_positions_history", values: items)
            let trace = items.compactMap { courseTraceInsert(from: $0, networkId: networkId) }
            if !trace.isEmpty {
                try? await SupabaseService.shared.insert(into: "vehicle_course_trace", values: trace)
            }
            await updateTripTracking(networkId: networkId, positions: positions)
            return items.count
        } catch {
            return 0
        }
    }

    private struct TripTrackingExisting: Decodable {
        let id: Int64
        let positionsRecorded: Int?
    }

    private struct TripTrackingInsert: Encodable {
        let vehicle_id: String
        let network_id: String
        let trip_id: String
        let route_id: String
        let started_at: String
        let updated_at: String
        let status: String
        let positions_recorded: Int
    }

    private struct TripTrackingPatch: Encodable {
        let positions_recorded: Int
        let updated_at: String
    }

    private static func updateTripTracking(networkId: String, positions: [ActiveVehiclePosition]) async {
        let now = ISO8601DateFormatter().string(from: Date())
        for pos in positions {
            guard let vehicleId = resolvedVehicleId(from: pos),
                  let tripId = pos.tripId?.trimmingCharacters(in: .whitespacesAndNewlines), !tripId.isEmpty,
                  let routeId = pos.routeId?.trimmingCharacters(in: .whitespacesAndNewlines), !routeId.isEmpty else { continue }

            let existing: [TripTrackingExisting] = (try? await SupabaseService.shared.fetch(
                from: "vehicle_trip_tracking",
                query: [
                    "vehicle_id": "eq.\(vehicleId)",
                    "network_id": "eq.\(networkId)",
                    "trip_id": "eq.\(tripId)",
                    "status": "eq.active"
                ],
                select: "id,positions_recorded",
                order: "started_at.desc",
                limit: 1
            )) ?? []

            if let row = existing.first {
                let count = (row.positionsRecorded ?? 0) + 1
                try? await SupabaseService.shared.update(
                    from: "vehicle_trip_tracking",
                    query: ["id": "eq.\(row.id)"],
                    values: TripTrackingPatch(positions_recorded: count, updated_at: now)
                )
            } else {
                try? await SupabaseService.shared.insert(
                    into: "vehicle_trip_tracking",
                    values: TripTrackingInsert(
                        vehicle_id: vehicleId,
                        network_id: networkId,
                        trip_id: tripId,
                        route_id: routeId,
                        started_at: now,
                        updated_at: now,
                        status: "active",
                        positions_recorded: 1
                    )
                )
            }
        }
    }

    /// Charge véhicules : capture RT → RPC historique, avec repli sur positions live si la base est vide.
    static func loadActiveVehicles(networkId: String, minutesAgo: Int = 1440) async throws -> [AdminMonitoredVehicle] {
        _ = await recordVehiclePositions(networkId: networkId)

        var fromHistory = try await fetchMonitoredVehicles(networkId: networkId, minutesAgo: minutesAgo)
        if fromHistory.isEmpty {
            let live = await VehicleRealtimeService.fetchVehiclePositions(networkId: networkId)
            fromHistory = monitoredVehiclesFromRealtime(live)
        }
        return fromHistory
    }

    static func monitoredVehiclesFromRealtime(_ positions: [ActiveVehiclePosition]) -> [AdminMonitoredVehicle] {
        positions.compactMap { pos in
            guard let vehicleId = resolvedVehicleId(from: pos), pos.coordinate != nil else { return nil }
            let coord = pos.coordinate!
            let lastUpdate = parsePositionDate(from: pos.timestamp) ?? Date()
            let minutes = max(0, Int(Date().timeIntervalSince(lastUpdate) / 60))
            return AdminMonitoredVehicle(
                vehicleId: vehicleId,
                vehicleLabel: pos.vehicleLabel,
                tripId: pos.tripId,
                routeId: pos.routeId,
                latitude: coord.latitude,
                longitude: coord.longitude,
                bearing: pos.bearing,
                lastUpdate: lastUpdate,
                firstSeenAt: lastUpdate,
                minutesSinceUpdate: minutes
            )
        }
    }

    static func enrichVehicles(_ vehicles: [AdminMonitoredVehicle], networkId: String) async -> [AdminMonitoredVehicleRow] {
        guard !vehicles.isEmpty else { return [] }

        let details: [VehicleDetailsRow] = (try? await SupabaseService.shared.fetch(
            from: "vehicle_details",
            query: ["network_id": "eq.\(networkId)"],
            select: "vehicle_id,brand,model,vehicle_type"
        )) ?? []

        let detailsById = Dictionary(uniqueKeysWithValues: details.map { ($0.vehicleId, $0) })

        let routeIds = Array(Set(vehicles.compactMap(\.routeId).filter { !$0.isEmpty }))
        let routesById = await fetchRouteRows(networkId: networkId, routeIds: routeIds)

        return vehicles.map { vehicle in
            let detail = detailsById[vehicle.vehicleId]
            let route = vehicle.routeId.flatMap { routesById[$0] }
            return AdminMonitoredVehicleRow(
                vehicle: vehicle,
                brand: detail?.brand,
                model: detail?.model,
                vehicleType: detail?.vehicleType,
                routeShortName: route?.routeShortName ?? vehicle.routeId,
                routeColor: route?.routeColor ?? "3B82F6"
            )
        }
    }

    static func loadMonitoringConfig() async -> [String: Bool] {
        let rows: [AdminMonitoringConfigRow] = (try? await SupabaseService.shared.fetch(
            from: "monitoring_network_config",
            select: "network_id,daily_surveillance_enabled"
        )) ?? []
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.networkId, $0.dailySurveillanceEnabled) })
    }

    static func setMonitoringEnabled(networkId: String, enabled: Bool) async throws {
        let now = ISO8601DateFormatter().string(from: Date())
        let existing: [AdminMonitoringConfigRow] = (try? await SupabaseService.shared.fetch(
            from: "monitoring_network_config",
            query: ["network_id": "eq.\(networkId)"],
            select: "network_id,daily_surveillance_enabled"
        )) ?? []

        if existing.isEmpty {
            try await SupabaseService.shared.insert(
                into: "monitoring_network_config",
                values: MonitoringConfigUpsert(
                    network_id: networkId,
                    daily_surveillance_enabled: enabled,
                    updated_at: now
                )
            )
        } else {
            try await SupabaseService.shared.update(
                from: "monitoring_network_config",
                query: ["network_id": "eq.\(networkId)"],
                values: MonitoringConfigPatch(
                    daily_surveillance_enabled: enabled,
                    updated_at: now
                )
            )
        }
    }

    /// Stats de ponctualité — RPC puis repli agrégation client (comme React).
    static func fetchPunctualityStats(networkId: String, date: Date = Date()) async -> AdminPunctualityStats? {
        // RPC get_network_punctuality_stats cassée côté Postgres (bigint vs integer, col. 4).
        // Agrégation client depuis get_daily_trips_monitoring — même logique que React.
        return await punctualityStatsFromDailyMonitoring(
            networkId: networkId,
            startDate: date,
            endDate: date
        )
    }

    private struct TripTrackingStatusRow: Decodable {
        let status: String?
    }

    private static func punctualityStatsFromDailyMonitoring(
        networkId: String,
        startDate: Date,
        endDate: Date
    ) async -> AdminPunctualityStats? {
        let dayStart = "\(dayString(startDate))T00:00:00"
        let dayEnd = "\(dayString(endDate))T23:59:59"

        let trackingRows: [TripTrackingStatusRow] = (try? await SupabaseService.shared.fetch(
            from: "vehicle_trip_tracking",
            query: [
                "network_id": "eq.\(networkId)",
                "and": "(started_at.gte.\(dayStart),started_at.lte.\(dayEnd))"
            ],
            select: "status"
        )) ?? []

        let totalTrips = trackingRows.count
        let completedTrips = trackingRows.filter { $0.status == "completed" }.count

        var stopsOnTime = 0
        var stopsLate = 0
        var stopsEarly = 0
        var delaySum = 0.0
        var totalRealtimeStops = 0
        var tripsOnTime = 0
        var tripsLate = 0
        var tripsEarly = 0

        let calendar = Calendar.current
        var current = calendar.startOfDay(for: startDate)
        let end = calendar.startOfDay(for: endDate)

        while current <= end {
            let trips = (try? await fetchDailyTrips(networkId: networkId, date: current)) ?? []
            for trip in trips {
                let on = trip.onTimeStops ?? 0
                let late = trip.lateStops ?? 0
                let early = trip.earlyStops ?? 0
                let stopCount = on + late + early
                guard stopCount > 0 else { continue }

                stopsOnTime += on
                stopsLate += late
                stopsEarly += early
                delaySum += (trip.avgDelayMinutes ?? 0) * Double(stopCount)
                totalRealtimeStops += stopCount

                if let avg = trip.avgDelayMinutes {
                    if avg >= -1 && avg <= 2 {
                        tripsOnTime += 1
                    } else if avg > 2 {
                        tripsLate += 1
                    } else if avg < -1 {
                        tripsEarly += 1
                    }
                }
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: current) else { break }
            current = next
        }

        guard totalTrips > 0 || totalRealtimeStops > 0 else { return nil }

        let avgDelaySec = totalRealtimeStops > 0
            ? Int((delaySum / Double(totalRealtimeStops) * 60).rounded())
            : 0
        let onTimePct = totalRealtimeStops > 0
            ? (Double(stopsOnTime) / Double(totalRealtimeStops) * 10_000).rounded() / 100
            : 0
        let tripsWithData = tripsOnTime + tripsLate + tripsEarly
        let tripsOnTimePct = tripsWithData > 0
            ? (Double(tripsOnTime) / Double(tripsWithData) * 10_000).rounded() / 100
            : 0
        let tripsLatePct = tripsWithData > 0
            ? (Double(tripsLate) / Double(tripsWithData) * 10_000).rounded() / 100
            : 0

        return AdminPunctualityStats(
            totalTrips: totalTrips,
            completedTrips: completedTrips,
            totalStops: totalRealtimeStops,
            stopsOnTime: stopsOnTime,
            stopsLate: stopsLate,
            stopsEarly: stopsEarly,
            tripsWithData: tripsWithData,
            tripsOnTime: tripsOnTime,
            tripsLate: tripsLate,
            tripsEarly: tripsEarly,
            tripsOnTimePct: tripsOnTimePct,
            tripsLatePct: tripsLatePct,
            averageDelaySeconds: avgDelaySec,
            onTimePercentage: onTimePct
        )
    }

    static func fetchDailyTrips(networkId: String, date: Date) async throws -> [AdminDailyTripMonitoring] {
        if try await GTFSAppSource.resolve(networkId: networkId) {
            let bundle = try await loadPublishedDailyMonitoring(networkId: networkId, date: date)
            let trips = bundle.activeTrips + bundle.upcomingTrips + bundle.pastTrips
            let manifest = try await GTFSAppDataService.shared.manifest(networkId: networkId)
            let starts = trips.compactMap { $0.departureTime.flatMap { GTFSAppSource.dateFromGTFS($0, on: date, timeZone: manifest.timezone) } }
            let ends = trips.compactMap { $0.arrivalTime.flatMap { GTFSAppSource.dateFromGTFS($0, on: date, timeZone: manifest.timezone) } }
            guard let first = starts.min(), let last = ends.max() else { return [] }
            let observations = try await fetchPublishedObservations(networkId: networkId, tripId: nil,
                from: first.addingTimeInterval(-10_800), to: last.addingTimeInterval(10_800))
            let grouped = Dictionary(grouping: observations, by: \.tripId)
            var result: [AdminDailyTripMonitoring] = []
            // Only observed courses need their stop_times; total scheduled trips remain in the bundle.
            for trip in trips where grouped[trip.tripId] != nil {
                try Task.checkCancellation()
                let details = try await publishedStopMonitoringDetails(networkId: networkId, tripId: trip.tripId,
                    date: date, observations: grouped[trip.tripId])
                let delays = details.compactMap(\.delayMinutes)
                let average = delays.isEmpty ? nil : Double(delays.reduce(0, +)) / Double(delays.count)
                result.append(AdminDailyTripMonitoring(tripId: trip.tripId, routeId: trip.routeId,
                    routeShortName: trip.routeShortName, routeColor: trip.routeColor, tripHeadsign: trip.tripHeadsign,
                    departureTime: trip.departureTime, arrivalTime: trip.arrivalTime,
                    onTimeStops: delays.filter { abs($0) <= 2 }.count,
                    lateStops: delays.filter { $0 > 2 }.count, earlyStops: delays.filter { $0 < -2 }.count,
                    avgDelayMinutes: average))
            }
            return result
        }
        return try await SupabaseService.shared.rpc(
            "get_daily_trips_monitoring",
            params: [
                "p_network_id": networkId,
                "p_date": dayString(date)
            ]
        )
    }

    /// Surveillance journalière — même logique que `VehicleDailyMonitoring.js`.
    static func loadDailyMonitoring(networkId: String, date: Date) async throws -> AdminDailyMonitoringBundle {
        if try await GTFSAppSource.resolve(networkId: networkId) {
            return try await loadPublishedDailyMonitoring(networkId: networkId, date: date)
        }
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        let isToday = calendar.isDateInToday(dayStart)
        let dateStr = dayString(dayStart)
        let dayOfWeek = calendar.component(.weekday, from: dayStart) - 1

        if !isToday {
            let snapshot: [MonitoringSnapshotRow] = (try? await SupabaseService.shared.rpc(
                "get_monitoring_snapshot_for_date",
                params: ["p_network_id": networkId, "p_date": dateStr]
            )) ?? []

            if !snapshot.isEmpty {
                let past = snapshot
                    .map { $0.asTrip(isActive: false) }
                    .filter { ($0.departureTime ?? "") < "23:59:59" }
                    .sorted { ($0.departureTime ?? "") > ($1.departureTime ?? "") }
                return AdminDailyMonitoringBundle(
                    stats: AdminDailyMonitoringStats(totalTrips: past.count, activeTrips: 0, avgDelayMinutes: 0),
                    activeTrips: [],
                    upcomingTrips: [],
                    pastTrips: past
                )
            }
        }

        let tripIdRows: [TripIdRow] = (try? await SupabaseService.shared.rpc(
            "get_trips_for_date",
            params: [
                "p_network_id": networkId,
                "p_date": dateStr,
                "p_day_of_week": dayOfWeek
            ]
        )) ?? []

        var tripIds = Array(Set(tripIdRows.map(\.tripId))).filter { !$0.isEmpty }
        if tripIds.isEmpty {
            tripIds = await fallbackTripIds(networkId: networkId)
        }

        guard !tripIds.isEmpty else {
            return AdminDailyMonitoringBundle(
                stats: AdminDailyMonitoringStats(totalTrips: 0, activeTrips: 0, avgDelayMinutes: 0),
                activeTrips: [],
                upcomingTrips: [],
                pastTrips: []
            )
        }

        var activeTripIds = Set<String>()
        var delayByTrip: [String: Int] = [:]

        if isToday {
            // Comme React VehicleDailyMonitoring.js : positions RT live uniquement (pas l'historique 24h).
            async let rtPositions = VehicleRealtimeService.fetchVehiclePositions(networkId: networkId)
            async let rtSnapshots = VehicleRealtimeService.fetchAllTripSnapshots(networkId: networkId)

            for v in await rtPositions {
                if let tid = v.tripId?.trimmingCharacters(in: .whitespacesAndNewlines), !tid.isEmpty {
                    activeTripIds.insert(tid)
                }
            }
            for (tid, snap) in await rtSnapshots {
                if let avg = averageDelayMinutes(from: snap) {
                    delayByTrip[tid] = avg
                }
            }
        }

        let metaByTrip = await fetchTripMetaBatch(networkId: networkId, tripIds: tripIds)
        let endpoints = await fetchTripEndpointsBatch(networkId: networkId, tripIds: tripIds)
        let referenceMinutes = gtfsReferenceMinutes(isToday: isToday)

        var enriched: [AdminDailyMonitoringTrip] = []
        enriched.reserveCapacity(tripIds.count)
        for tripId in tripIds {
            let meta = metaByTrip[tripId]
            let endpoint = endpoints[tripId]
            let rtActive = isToday && activeTripIds.contains(tripId)
            let scheduleFinished = isTripScheduleFinished(
                arrival: endpoint?.arrival,
                referenceMinutes: referenceMinutes
            )
            enriched.append(AdminDailyMonitoringTrip(
                tripId: tripId,
                routeId: meta?.routeId,
                routeShortName: meta?.routeShortName,
                routeColor: meta?.routeColor,
                tripHeadsign: meta?.tripHeadsign,
                departureTime: endpoint?.departure,
                arrivalTime: endpoint?.arrival,
                avgDelayMinutes: isToday ? delayByTrip[tripId] : nil,
                isActive: rtActive && !scheduleFinished
            ))
        }

        let referenceTime = gtfsReferenceTime(isToday: isToday)
        let active = enriched.filter(\.isActive)
        let upcoming = enriched
            .filter { !$0.isActive && ($0.departureTime ?? "") >= referenceTime }
            .sorted { ($0.departureTime ?? "") < ($1.departureTime ?? "") }
        let past = enriched
            .filter { !$0.isActive && ($0.departureTime ?? "") < referenceTime }
            .sorted { ($0.departureTime ?? "") > ($1.departureTime ?? "") }

        let avgActiveDelay: Int = {
            let withDelay = active.compactMap(\.avgDelayMinutes)
            guard !withDelay.isEmpty else { return 0 }
            return Int(round(Double(withDelay.reduce(0, +)) / Double(withDelay.count)))
        }()

        return AdminDailyMonitoringBundle(
            stats: AdminDailyMonitoringStats(
                totalTrips: enriched.count,
                activeTrips: active.count,
                avgDelayMinutes: avgActiveDelay
            ),
            activeTrips: active,
            upcomingTrips: upcoming,
            pastTrips: past
        )
    }

    private static func loadPublishedDailyMonitoring(networkId: String, date: Date, now: Date = Date()) async throws -> AdminDailyMonitoringBundle {
        let service = GTFSAppDataService.shared
        let manifest = try await service.manifest(networkId: networkId)
        let routes = try await service.routes(networkId: networkId)
        // Four independent route pages at a time; never fetch every trip's stop_times to build this list.
        var trips: [AvailableTrip] = []
        for batch in routes.chunked(into: 4) {
            try Task.checkCancellation()
            let loaded = try await withThrowingTaskGroup(of: [AvailableTrip].self) { group in
                for route in batch {
                    group.addTask { try await service.trips(networkId: networkId, routeId: route.routeId, directionId: nil, date: date) }
                }
                var result: [AvailableTrip] = []
                for try await page in group { result += page }
                return result
            }
            trips += loaded
        }
        let byRoute = Dictionary(routes.map { ($0.routeId, $0) }, uniquingKeysWith: { first, _ in first })
        var activeIds = Set<String>()
        var delays: [String: Int] = [:]
        // GTFS 25:xx belongs to the selected service day even after midnight.
        let hasCurrentService = trips.contains { trip in
            guard let first = trip.firstDepartureTime.flatMap({ GTFSAppSource.dateFromGTFS($0, on: date, timeZone: manifest.timezone) }),
                  let last = trip.lastArrivalTime.flatMap({ GTFSAppSource.dateFromGTFS($0, on: date, timeZone: manifest.timezone) }) else { return false }
            return first <= now && last.addingTimeInterval(1_200) >= now
        }
        if hasCurrentService {
            async let positions = VehicleRealtimeService.fetchVehiclePositions(networkId: networkId, strictIdentifiers: true)
            async let snapshots = VehicleRealtimeService.fetchAllTripSnapshots(networkId: networkId, serviceDate: date, strictIdentifiers: true)
            for position in await positions {
                if let id = position.tripId, !id.isEmpty { activeIds.insert(id) }
            }
            for (id, snapshot) in await snapshots { delays[id] = averageDelayMinutes(from: snapshot) }
        }
        let enriched = trips.map { trip -> AdminDailyMonitoringTrip in
            let route = trip.routeId.flatMap { byRoute[$0] }
            let first = trip.firstDepartureTime.flatMap { GTFSAppSource.dateFromGTFS($0, on: date, timeZone: manifest.timezone) }
            let last = trip.lastArrivalTime.flatMap { GTFSAppSource.dateFromGTFS($0, on: date, timeZone: manifest.timezone) }
            let withinService = first.map { $0 <= now } == true && last.map { $0.addingTimeInterval(1_200) >= now } == true
            return AdminDailyMonitoringTrip(tripId: trip.tripId, routeId: trip.routeId,
                routeShortName: route?.routeShortName, routeColor: route?.routeColor, tripHeadsign: trip.tripHeadsign,
                departureTime: trip.firstDepartureTime, arrivalTime: trip.lastArrivalTime,
                avgDelayMinutes: withinService ? delays[trip.tripId] : nil, isActive: withinService && activeIds.contains(trip.tripId))
        }
        func departure(_ trip: AdminDailyMonitoringTrip) -> Date {
            trip.departureTime.flatMap { GTFSAppSource.dateFromGTFS($0, on: date, timeZone: manifest.timezone) } ?? .distantPast
        }
        let active = enriched.filter(\.isActive).sorted { departure($0) < departure($1) }
        let upcoming = enriched.filter { !$0.isActive && departure($0) >= now }.sorted { departure($0) < departure($1) }
        let past = enriched.filter { !$0.isActive && departure($0) < now }.sorted { departure($0) > departure($1) }
        let values = active.compactMap(\.avgDelayMinutes)
        let average = values.isEmpty ? 0 : Int((Double(values.reduce(0, +)) / Double(values.count)).rounded())
        guard try await service.manifest(networkId: networkId).version == manifest.version else { throw GTFSAppDataError.unavailableVersion }
        return AdminDailyMonitoringBundle(stats: .init(totalTrips: enriched.count, activeTrips: active.count, avgDelayMinutes: average),
            activeTrips: active, upcomingTrips: upcoming, pastTrips: past)
    }

    static func fetchTripMonitoringDetails(
        trip: AdminDailyMonitoringTrip,
        networkId: String,
        date: Date
    ) async -> [AdminTripMonitoringStopDetail] {
        let dayStart = Calendar.current.startOfDay(for: date)
        let isToday = Calendar.current.isDateInToday(dayStart)
        let dateStr = dayString(dayStart)

        struct StopTimeRow: Decodable {
            let stopSequence: Int
            let stopId: String?
            let arrivalTime: String?
            let departureTime: String?
            let stops: StopEmbed?
            struct StopEmbed: Decodable {
                let stopName: String?
            }
        }

        let stopRows: [StopTimeRow]
        let isPublished: Bool
        do {
            isPublished = try await GTFSAppSource.resolve(networkId: networkId)
            if isPublished {
                stopRows = try await GTFSAppDataService.shared.tripStopTimes(networkId: networkId, tripId: trip.tripId).compactMap {
                    guard let sequence = $0.stopSequence else { return nil }
                    return StopTimeRow(stopSequence: sequence, stopId: $0.stopId, arrivalTime: $0.arrivalTime,
                        departureTime: $0.departureTime, stops: .init(stopName: $0.stops?.stopName))
                }
            } else {
                stopRows = try await SupabaseService.shared.fetch(
                    from: "stop_times",
                    query: [
                        "network_id": "eq.\(networkId)",
                        "trip_id": "eq.\(pgFilterValue(trip.tripId))"
                    ],
                    select: "stop_sequence,stop_id,arrival_time,departure_time,stops(stop_name)",
                    order: "stop_sequence"
                )
            }
        } catch { return [] }

        if isToday {
            let scheduled = stopRows.map { row in
                AdminTripMonitoringStopDetail(
                    stopSequence: row.stopSequence,
                    stopId: row.stopId ?? "seq-\(row.stopSequence)",
                    stopName: row.stops?.stopName ?? row.stopId ?? "Arrêt",
                    scheduledTime: row.departureTime ?? row.arrivalTime,
                    actualTime: nil,
                    delayMinutes: nil,
                    hasRealtime: false
                )
            }
            guard let routeId = trip.routeId else { return scheduled }

            let snapshot: TripRealtimeSnapshot?
            if isPublished {
                let scheduled = try? await GTFSAppDataService.shared.tripStopTimes(networkId: networkId, tripId: trip.tripId)
                snapshot = await VehicleRealtimeService.fetchAllTripSnapshots(networkId: networkId,
                    scheduledStopTimesByTripId: [trip.tripId: scheduled ?? []], serviceDate: date, strictIdentifiers: true)[trip.tripId]
            } else {
                snapshot = await VehicleRealtimeService.fetchTripRealtime(
                networkId: networkId,
                routeId: routeId,
                tripId: trip.tripId,
                scheduledStopTimes: []
            )
            }

            guard let snapshot else { return scheduled }
            return stopRows.map { row in
                let stopId = row.stopId ?? "seq-\(row.stopSequence)"
                let scheduled = row.departureTime ?? row.arrivalTime
                let visits = stopRows.filter { $0.stopId == row.stopId }.count
                let delay = snapshot.delayByStopSequence[row.stopSequence]
                    ?? (visits == 1 ? snapshot.delayByStopId[stopId] : nil)
                let actual = delay.flatMap { applyDelayMinutes($0, to: scheduled) }
                return AdminTripMonitoringStopDetail(
                    stopSequence: row.stopSequence,
                    stopId: stopId,
                    stopName: row.stops?.stopName ?? stopId,
                    scheduledTime: scheduled,
                    actualTime: actual,
                    delayMinutes: delay,
                    hasRealtime: delay != nil
                )
            }
        }

        if isPublished {
            return (try? await publishedStopMonitoringDetails(networkId: networkId, tripId: trip.tripId, date: date)) ?? []
        }

        struct MonitoringDetailRow: Decodable {
            let stopSequence: Int
            let stopId: String?
            let stopName: String?
            let scheduledTime: String?
            let actualTime: String?
            let delayMinutes: Int?
            let hasRealtime: Bool?
        }

        if let rows: [MonitoringDetailRow] = try? await SupabaseService.shared.rpc(
            "get_trip_monitoring_details",
            params: [
                "p_trip_id": trip.tripId,
                "p_network_id": networkId,
                "p_date": dateStr
            ]
        ), !rows.isEmpty {
            return rows.map { row in
                AdminTripMonitoringStopDetail(
                    stopSequence: row.stopSequence,
                    stopId: row.stopId ?? "seq-\(row.stopSequence)",
                    stopName: row.stopName ?? row.stopId ?? "Arrêt",
                    scheduledTime: row.scheduledTime,
                    actualTime: row.actualTime,
                    delayMinutes: row.delayMinutes,
                    hasRealtime: row.hasRealtime ?? false
                )
            }
        }

        return stopRows.map { row in
            AdminTripMonitoringStopDetail(
                stopSequence: row.stopSequence,
                stopId: row.stopId ?? "seq-\(row.stopSequence)",
                stopName: row.stops?.stopName ?? row.stopId ?? "Arrêt",
                scheduledTime: row.departureTime ?? row.arrivalTime,
                actualTime: nil,
                delayMinutes: nil,
                hasRealtime: false
            )
        }
    }

    /// Recover a service day from a recorded trip start and its raw first time.
    /// This also handles a 25:xx trip observed on the following civil day.
    private static func publishedServiceDate(firstDeparture: String, observedStart: Date, timezone: String) -> Date? {
        guard let seconds = GTFSAppSource.secondsFromGTFS(firstDeparture), let zone = TimeZone(identifier: timezone) else { return nil }
        var feedCalendar = Calendar(identifier: .gregorian)
        feedCalendar.timeZone = zone
        let approximate = observedStart.addingTimeInterval(-Double(seconds))
        var candidates: [Date] = []
        for offset in -1...1 {
            guard let day = feedCalendar.date(byAdding: .day, value: offset, to: approximate) else { continue }
            var civil = feedCalendar.dateComponents([.year, .month, .day], from: day)
            civil.hour = 12
            guard let selected = Calendar.current.date(from: civil),
                  let departure = GTFSAppSource.dateFromGTFS(firstDeparture, on: selected, timeZone: timezone),
                  abs(departure.timeIntervalSince(observedStart)) <= 10_800 else { continue }
            candidates.append(selected)
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    private struct PublishedObservation: Decodable {
        let tripId: String
        let stopId: String?
        let stopSequence: Int?
        let timestamp: Date
        let currentStatus: String?
    }

    private static func fetchPublishedObservations(networkId: String, tripId: String?, from: Date, to: Date) async throws -> [PublishedObservation] {
        var query = ["network_id": "eq.\(networkId)",
            "and": "(timestamp.gte.\(isoString(from)),timestamp.lte.\(isoString(to)))", "trip_id": "not.is.null"]
        if let tripId { query["trip_id"] = "eq.\(pgFilterValue(tripId))" }
        var result: [PublishedObservation] = []
        for offset in stride(from: 0, to: 100_000, by: 1_000) {
            try Task.checkCancellation()
            let page: [PublishedObservation] = try await SupabaseService.shared.fetch(from: "vehicle_positions_history",
                query: query, select: "trip_id,stop_id,stop_sequence,timestamp,current_status",
                order: "timestamp,id", limit: 1_000, offset: offset)
            result += page
            if page.count < 1_000 { return result }
        }
        throw GTFSAppDataError.inconsistentData
    }

    private static func publishedStopMonitoringDetails(networkId: String, tripId: String, date: Date,
        observations supplied: [PublishedObservation]? = nil) async throws -> [AdminTripMonitoringStopDetail] {
        let manifest = try await GTFSAppDataService.shared.manifest(networkId: networkId)
        let stops = try await GTFSAppDataService.shared.tripStopTimes(networkId: networkId, tripId: tripId)
        let times = stops.compactMap { ($0.departureTime ?? $0.arrivalTime).flatMap {
            GTFSAppSource.dateFromGTFS($0, on: date, timeZone: manifest.timezone)
        } }
        let observations: [PublishedObservation]
        if let supplied { observations = supplied }
        else if let first = times.min(), let last = times.max() {
            observations = try await fetchPublishedObservations(networkId: networkId, tripId: tripId,
                from: first.addingTimeInterval(-10_800), to: last.addingTimeInterval(10_800))
        } else { observations = [] }
        return matchPublishedObservations(stops: stops, observations: observations, tripId: tripId, date: date, timezone: manifest.timezone)
    }

    /// A position naming the next stop is not an arrival. A sequence identifies a
    /// visit; an unsequenced repeated stop or an observation >3h away remains unknown.
    private static func matchPublishedObservations(stops: [StopTimeEntry], observations: [PublishedObservation],
        tripId: String, date: Date, timezone: String) -> [AdminTripMonitoringStopDetail] {
        let counts = Dictionary(grouping: stops, by: \.stopId).mapValues(\.count)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: timezone)
        formatter.dateFormat = "HH:mm:ss"
        return stops.compactMap { stop -> AdminTripMonitoringStopDetail? in
            guard let sequence = stop.stopSequence, let stopId = stop.stopId else { return nil }
            let raw = stop.departureTime ?? stop.arrivalTime
            let scheduled = raw.flatMap { GTFSAppSource.dateFromGTFS($0, on: date, timeZone: timezone) }
            let observed = observations.filter { observation in
                guard observation.tripId == tripId,
                      let scheduled, abs(observation.timestamp.timeIntervalSince(scheduled)) <= 10_800 else { return false }
                if let status = observation.currentStatus, status != "STOPPED_AT", status != "1" { return false }
                if let observedSequence = observation.stopSequence {
                    return observedSequence == sequence && (observation.stopId == nil || observation.stopId == stop.stopId)
                }
                return counts[stop.stopId] == 1 && observation.stopId == stop.stopId
            }.max { $0.timestamp < $1.timestamp }
            let delay = observed.flatMap { row in scheduled.map { Int((row.timestamp.timeIntervalSince($0) / 60).rounded()) } }
            return AdminTripMonitoringStopDetail(stopSequence: sequence, stopId: stopId,
                stopName: stop.stops?.stopName ?? stopId, scheduledTime: raw,
                actualTime: observed.map { formatter.string(from: $0.timestamp) }, delayMinutes: delay, hasRealtime: observed != nil)
        }
    }

    static func dailyDateOptions() -> [Date] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return (0...7).compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
    }

    static func dailyDateLabel(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Aujourd'hui" }
        if calendar.isDateInYesterday(date) { return "Hier" }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    static func formatGTFSTimeShort(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "—" }
        let parts = raw.split(separator: ":")
        guard parts.count >= 2 else { return raw }
        return "\(parts[0]):\(parts[1])"
    }

    private struct TripIdRow: Decodable { let tripId: String }

    private struct MonitoringSnapshotRow: Decodable {
        let tripId: String
        let routeId: String?
        let routeShortName: String?
        let routeColor: String?
        let tripHeadsign: String?
        let departureTime: String?
        let arrivalTime: String?
        let avgDelayMinutes: Double?
        let isActive: Bool?

        func asTrip(isActive: Bool) -> AdminDailyMonitoringTrip {
            AdminDailyMonitoringTrip(
                tripId: tripId,
                routeId: routeId,
                routeShortName: routeShortName,
                routeColor: routeColor,
                tripHeadsign: tripHeadsign,
                departureTime: departureTime,
                arrivalTime: arrivalTime,
                avgDelayMinutes: avgDelayMinutes.map { Int($0.rounded()) },
                isActive: isActive
            )
        }
    }

    private struct TripMetaRow: Decodable {
        let tripId: String
        let routeId: String?
        let tripHeadsign: String?
        let routes: RouteEmbed?
        struct RouteEmbed: Decodable {
            let routeShortName: String?
            let routeColor: String?
        }

        var routeShortName: String? { routes?.routeShortName }
        var routeColor: String? { routes?.routeColor }
    }

    private struct StopTimeEndpointRow: Decodable {
        let tripId: String
        let stopSequence: Int
        let departureTime: String?
        let arrivalTime: String?
    }

    private struct TripEndpoints {
        let departure: String?
        let arrival: String?
    }

    private static func fallbackTripIds(networkId: String) async -> [String] {
        struct Row: Decodable { let tripId: String }
        let rows: [Row] = (try? await SupabaseService.shared.fetch(
            from: "trips",
            query: ["network_id": "eq.\(networkId)"],
            select: "trip_id",
            limit: 500
        )) ?? []
        return rows.map(\.tripId)
    }

    private static func fetchTripMetaBatch(networkId: String, tripIds: [String]) async -> [String: TripMetaRow] {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                let routes = try await GTFSAppDataService.shared.routes(networkId: networkId)
                let byId = Dictionary(routes.map { ($0.routeId, $0) }, uniquingKeysWith: { first, _ in first })
                var result: [String: TripMetaRow] = [:]
                for id in Set(tripIds) {
                    try Task.checkCancellation()
                    guard let trip = try await GTFSAppDataService.shared.lookupTrip(networkId: networkId, tripId: id) else { continue }
                    let route = byId[trip.routeId]
                    result[id] = TripMetaRow(tripId: id, routeId: trip.routeId, tripHeadsign: trip.tripHeadsign,
                        routes: .init(routeShortName: route?.routeShortName, routeColor: route?.routeColor))
                }
                return result
            }
        } catch { return [:] }
        var result: [String: TripMetaRow] = [:]
        for chunk in tripIds.chunked(into: 80) {
            let filter = chunk.map { "trip_id.eq.\(pgFilterValue($0))" }.joined(separator: ",")
            let rows: [TripMetaRow] = (try? await SupabaseService.shared.fetch(
                from: "trips",
                query: [
                    "network_id": "eq.\(networkId)",
                    "or": "(\(filter))"
                ],
                select: "trip_id,route_id,trip_headsign,routes(route_short_name,route_color)"
            )) ?? []
            for row in rows { result[row.tripId] = row }
        }
        return result
    }

    private static func fetchTripEndpointsBatch(networkId: String, tripIds: [String]) async -> [String: TripEndpoints] {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                var result: [String: TripEndpoints] = [:]
                for id in Set(tripIds) {
                    try Task.checkCancellation()
                    let rows = try await GTFSAppDataService.shared.tripStopTimes(networkId: networkId, tripId: id)
                    result[id] = TripEndpoints(departure: rows.first?.departureTime ?? rows.first?.arrivalTime,
                        arrival: rows.last?.arrivalTime ?? rows.last?.departureTime)
                }
                return result
            }
        } catch { return [:] }
        var grouped: [String: [StopTimeEndpointRow]] = [:]
        for chunk in tripIds.chunked(into: 40) {
            let filter = chunk.map { "trip_id.eq.\(pgFilterValue($0))" }.joined(separator: ",")
            let rows: [StopTimeEndpointRow] = (try? await SupabaseService.shared.fetch(
                from: "stop_times",
                query: [
                    "network_id": "eq.\(networkId)",
                    "or": "(\(filter))"
                ],
                select: "trip_id,stop_sequence,departure_time,arrival_time",
                order: "stop_sequence"
            )) ?? []
            for row in rows {
                grouped[row.tripId, default: []].append(row)
            }
        }

        var endpoints: [String: TripEndpoints] = [:]
        for (tripId, rows) in grouped {
            let sorted = rows.sorted { $0.stopSequence < $1.stopSequence }
            guard let first = sorted.first, let last = sorted.last else { continue }
            endpoints[tripId] = TripEndpoints(
                departure: first.departureTime ?? first.arrivalTime,
                arrival: last.arrivalTime ?? last.departureTime
            )
        }
        return endpoints
    }

    private static func gtfsReferenceTime(isToday: Bool) -> String {
        guard isToday else { return "23:59:59" }
        let now = Date()
        let cal = Calendar.current
        return String(format: "%02d:%02d:00", cal.component(.hour, from: now), cal.component(.minute, from: now))
    }

    private static func gtfsReferenceMinutes(isToday: Bool) -> Int {
        guard isToday else { return 24 * 60 - 1 }
        let cal = Calendar.current
        return cal.component(.hour, from: Date()) * 60 + cal.component(.minute, from: Date())
    }

    private static func gtfsTimeToMinutes(_ time: String?) -> Int? {
        guard let time, !time.isEmpty else { return nil }
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }
        return parts[0] * 60 + parts[1]
    }

    /// Course terminée si l'arrivée théorique est dépassée (marge pour retards légers).
    private static func isTripScheduleFinished(arrival: String?, referenceMinutes: Int, graceMinutes: Int = 20) -> Bool {
        guard let arrivalMin = gtfsTimeToMinutes(arrival) else { return false }
        return arrivalMin + graceMinutes < referenceMinutes
    }

    private static func averageDelayMinutes(from snapshot: TripRealtimeSnapshot) -> Int? {
        if !snapshot.delayByStopId.isEmpty {
            let values = snapshot.delayByStopId.values
            return Int(round(Double(values.reduce(0, +)) / Double(values.count)))
        }
        return snapshot.tripDelayMinutes
    }

    static func applyDelayMinutes(_ delay: Int, to scheduled: String?) -> String? {
        guard let scheduled else { return nil }
        let parts = scheduled.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }
        let seconds = parts.count > 2 ? parts[2] : 0
        var totalMinutes = (parts[0] % 24) * 60 + parts[1] + delay
        while totalMinutes < 0 { totalMinutes += 24 * 60 }
        let h = (totalMinutes / 60) % 24
        let m = totalMinutes % 60
        return String(format: "%02d:%02d:%02d", h, m, seconds)
    }

    /// Horaires réels par arrêt pour la carte course admin (VehicleTripDetails.js).
    static func enrichTripMapStops(
        _ stops: [AdminTripMapStop],
        request: AdminVehicleTripDetailRequest
    ) async -> [AdminTripMapStop] {
        guard !stops.isEmpty else { return stops }
        do {
            if try await GTFSAppSource.resolve(networkId: request.networkId) {
                let scheduled = try await GTFSAppDataService.shared.tripStopTimes(networkId: request.networkId, tripId: request.tripId)
                let manifest = try await GTFSAppDataService.shared.manifest(networkId: request.networkId)
                guard let first = scheduled.first?.departureTime ?? scheduled.first?.arrivalTime,
                      let date = publishedServiceDate(firstDeparture: first, observedStart: request.tripStartedAt ?? Date(), timezone: manifest.timezone),
                      try await GTFSAppDataService.shared.tripRunsOnDate(networkId: request.networkId, tripId: request.tripId, date: date) else { return stops }
                let details = try await publishedStopMonitoringDetails(networkId: request.networkId, tripId: request.tripId, date: date)
                var bySequence = Dictionary(details.map { ($0.stopSequence, $0.delayMinutes) }, uniquingKeysWith: { first, _ in first })
                if !request.isPastTrip {
                    if let snapshot = await VehicleRealtimeService.fetchAllTripSnapshots(networkId: request.networkId,
                        scheduledStopTimesByTripId: [request.tripId: scheduled], serviceDate: date, strictIdentifiers: true)[request.tripId] {
                        let counts = Dictionary(grouping: stops, by: \.gtfsStopId).mapValues(\.count)
                        for stop in stops {
                            if let delay = snapshot.delayByStopSequence[stop.sequence]
                                ?? (counts[stop.gtfsStopId] == 1 ? snapshot.delayByStopId[stop.gtfsStopId] : nil) {
                                bySequence[stop.sequence] = delay
                            }
                        }
                    }
                }
                return stops.map { applyRealtimeToTripMapStop($0, delay: bySequence[$0.sequence] ?? nil) }
            }
        } catch { return stops }


        var delayByStopId: [String: Int] = [:]
        var delayBySequence: [Int: Int] = [:]

        if !request.isPastTrip, let routeId = request.routeId {
            if let snapshot = await VehicleRealtimeService.fetchTripRealtime(
                networkId: request.networkId,
                routeId: routeId,
                tripId: request.tripId,
                scheduledStopTimes: []
            ) {
                delayByStopId = snapshot.delayByStopId
                delayBySequence = snapshot.delayByStopSequence
            }
        }

        let since = request.tripStartedAt ?? Calendar.current.startOfDay(for: Date())
        let historical = await fetchTripStopDelaysFromHistory(
            networkId: request.networkId,
            tripId: request.tripId,
            stops: stops,
            since: since
        )
        for (sequence, delay) in historical where delayBySequence[sequence] == nil {
            delayBySequence[sequence] = delay
        }

        if delayByStopId.isEmpty, delayBySequence.isEmpty, let started = request.tripStartedAt {
            if let monitored = await fetchTripMapStopsFromMonitoring(
                tripId: request.tripId,
                networkId: request.networkId,
                date: started,
                stops: stops
            ) {
                return monitored
            }
        }

        return stops.map { stop in
            applyRealtimeToTripMapStop(
                stop,
                delay: delayByStopId[stop.gtfsStopId] ?? delayBySequence[stop.sequence]
            )
        }
    }

    private static func applyRealtimeToTripMapStop(_ stop: AdminTripMapStop, delay: Int?) -> AdminTripMapStop {
        guard let delay else { return stop }
        return AdminTripMapStop(
            gtfsStopId: stop.gtfsStopId,
            name: stop.name,
            sequence: stop.sequence,
            coordinate: stop.coordinate,
            scheduledTime: stop.scheduledTime,
            actualTime: applyDelayMinutes(delay, to: stop.scheduledTime),
            delayMinutes: delay,
            hasRealtime: true
        )
    }

    private static func fetchTripStopDelaysFromHistory(
        networkId: String,
        tripId: String,
        stops: [AdminTripMapStop],
        since: Date
    ) async -> [Int: Int] {
        struct HistRow: Decodable {
            let stopId: String?
            let timestamp: Date?
        }

        let rows: [HistRow] = (try? await SupabaseService.shared.fetch(
            from: "vehicle_positions_history",
            query: [
                "network_id": "eq.\(networkId)",
                "trip_id": "eq.\(pgFilterValue(tripId))",
                "stop_id": "not.is.null",
                "timestamp": "gte.\(isoString(since))"
            ],
            select: "stop_id,timestamp",
            order: "timestamp"
        )) ?? []

        let scheduledBySequence = Dictionary(
            uniqueKeysWithValues: stops.compactMap { stop -> (Int, String)? in
                guard let scheduled = stop.scheduledTime else { return nil }
                return (stop.sequence, scheduled)
            }
        )

        var sequencesByStopId: [String: [Int]] = [:]
        for stop in stops {
            sequencesByStopId[stop.gtfsStopId, default: []].append(stop.sequence)
        }
        var nextOccurrenceByStopId: [String: Int] = [:]

        var delays: [Int: Int] = [:]
        for row in rows {
            guard let stopId = row.stopId,
                  let timestamp = row.timestamp,
                  let sequences = sequencesByStopId[stopId], !sequences.isEmpty else { continue }

            let occurrence = nextOccurrenceByStopId[stopId, default: 0]
            guard occurrence < sequences.count else { continue }
            nextOccurrenceByStopId[stopId] = occurrence + 1

            let sequence = sequences[occurrence]
            guard let scheduled = scheduledBySequence[sequence],
                  let delay = delayMinutesBetween(scheduled: scheduled, actual: timestamp) else { continue }
            delays[sequence] = delay
        }
        return delays
    }

    private static func fetchTripMapStopsFromMonitoring(
        tripId: String,
        networkId: String,
        date: Date,
        stops: [AdminTripMapStop]
    ) async -> [AdminTripMapStop]? {
        struct MonitoringDetailRow: Decodable {
            let stopSequence: Int
            let stopId: String?
            let delayMinutes: Int?
            let hasRealtime: Bool?
            let scheduledTime: String?
            let actualTime: String?
        }

        guard let rows: [MonitoringDetailRow] = try? await SupabaseService.shared.rpc(
            "get_trip_monitoring_details",
            params: [
                "p_trip_id": tripId,
                "p_network_id": networkId,
                "p_date": dayString(date)
            ]
        ), !rows.isEmpty else { return nil }

        let bySequence = Dictionary(uniqueKeysWithValues: rows.map { ($0.stopSequence, $0) })

        return stops.map { stop in
            guard let row = bySequence[stop.sequence],
                  row.hasRealtime == true,
                  let delay = row.delayMinutes else { return stop }
            return AdminTripMapStop(
                gtfsStopId: stop.gtfsStopId,
                name: stop.name,
                sequence: stop.sequence,
                coordinate: stop.coordinate,
                scheduledTime: row.scheduledTime ?? stop.scheduledTime,
                actualTime: row.actualTime ?? applyDelayMinutes(delay, to: stop.scheduledTime),
                delayMinutes: delay,
                hasRealtime: true
            )
        }
    }

    private static func delayMinutesBetween(scheduled: String, actual: Date) -> Int? {
        guard let theoreticalSec = gtfsTimeToSeconds(scheduled) else { return nil }
        let calendar = Calendar.current
        let comps = calendar.dateComponents([.hour, .minute, .second], from: actual)
        let actualSec = (comps.hour ?? 0) * 3600 + (comps.minute ?? 0) * 60 + (comps.second ?? 0)
        var diff = actualSec - theoreticalSec
        if diff > 12 * 3600 { diff -= 24 * 3600 }
        if diff < -12 * 3600 { diff += 24 * 3600 }
        return Int((Double(diff) / 60.0).rounded())
    }

    private static func gtfsTimeToSeconds(_ hhmmss: String) -> Int? {
        let parts = hhmmss.split(separator: ":")
        guard parts.count >= 2,
              let hours = Int(parts[0]),
              let minutes = Int(parts[1]) else { return nil }
        let seconds = parts.count >= 3 ? (Int(parts[2]) ?? 0) : 0
        return hours * 3600 + minutes * 60 + seconds
    }

    static func fetchPositionHistory(vehicleId: String, networkId: String, start: Date) async throws -> [AdminVehiclePositionHistoryRow] {
        try await SupabaseService.shared.rpc(
            "get_vehicle_position_history",
            params: [
                "p_vehicle_id": vehicleId,
                "p_network_id": networkId,
                "p_start_time": isoString(start),
                "p_limit": 500
            ]
        )
    }

    static func fetchTripHistory(vehicleId: String, networkId: String, start: Date, end: Date) async throws -> [AdminVehicleTripHistoryRow] {
        try await SupabaseService.shared.rpc(
            "get_vehicle_trips_history",
            params: [
                "p_vehicle_id": vehicleId,
                "p_network_id": networkId,
                "p_start_date": dayString(start),
                "p_end_date": dayString(end),
                "p_limit": 100
            ]
        )
    }

    private struct PositionHistoryRESTRow: Decodable {
        let id: Int64
        let vehicleId: String?
        let vehicleLabel: String?
        let tripId: String?
        let routeId: String?
        let latitude: Double?
        let longitude: Double?
        let bearing: Double?
        let speed: Double?
        let timestamp: Date?
        let stopId: String?
        let currentStatus: String?
    }

    private struct TripTrackingRESTRow: Decodable {
        let id: Int64
        let vehicleId: String?
        let tripId: String?
        let routeId: String?
        let startedAt: Date?
        let endedAt: Date?
        let status: String?
    }

    private struct CourseTraceRESTRow: Decodable {
        let latitude: Double
        let longitude: Double
        let timestamp: Date?
    }

    private static func pgFilterValue(_ value: String) -> String {
        if value.contains(where: { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) {
            return "\"\(value.replacingOccurrences(of: "\"", with: "\\\""))\""
        }
        return value
    }

    private static func orFilter(clauses: [String]) -> String {
        "(\(clauses.joined(separator: ",")))"
    }

    private static func mapPositionRow(_ row: PositionHistoryRESTRow) -> AdminVehiclePositionHistoryRow {
        AdminVehiclePositionHistoryRow(
            id: row.id,
            vehicleId: row.vehicleId,
            tripId: row.tripId,
            routeId: row.routeId,
            latitude: row.latitude,
            longitude: row.longitude,
            bearing: row.bearing,
            speed: row.speed,
            timestamp: row.timestamp,
            stopId: row.stopId,
            currentStatus: row.currentStatus
        )
    }

    private static func idsMatch(_ a: String, _ b: String) -> Bool {
        let x = a.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let y = b.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return !x.isEmpty && x == y
    }

    private static func rowMatchesCandidates(
        vehicleId: String?,
        vehicleLabel: String?,
        tripId: String?,
        candidateIds: [String],
        activeTripId: String?
    ) -> Bool {
        for candidate in candidateIds {
            if let vehicleId, idsMatch(vehicleId, candidate) { return true }
            if let vehicleLabel, idsMatch(vehicleLabel, candidate) { return true }
        }
        if let activeTripId, let tripId, !activeTripId.isEmpty, tripId == activeTripId { return true }
        return false
    }

    private static func fetchPositionsViaREST(
        networkId: String,
        candidateIds: [String],
        start: Date,
        tripId: String? = nil,
        limit: Int = 500
    ) async -> [AdminVehiclePositionHistoryRow] {
        var query: [String: String] = [
            "network_id": "eq.\(networkId)",
            "timestamp": "gte.\(isoString(start))"
        ]

        if let tripId, !tripId.isEmpty {
            query["trip_id"] = "eq.\(pgFilterValue(tripId))"
        } else if !candidateIds.isEmpty {
            var clauses: [String] = []
            for id in candidateIds {
                let v = pgFilterValue(id)
                clauses.append("vehicle_id.eq.\(v)")
                clauses.append("vehicle_label.eq.\(v)")
            }
            query["or"] = orFilter(clauses: clauses)
        } else {
            return []
        }

        do {
            let rows: [PositionHistoryRESTRow] = try await SupabaseService.shared.fetch(
                from: "vehicle_positions_history",
                query: query,
                select: "id,vehicle_id,vehicle_label,trip_id,route_id,latitude,longitude,bearing,speed,timestamp,stop_id,current_status",
                order: "timestamp.desc",
                limit: limit
            )
            return rows.map(mapPositionRow)
        } catch {
            return []
        }
    }

    private static func fetchTripsViaREST(
        networkId: String,
        candidateIds: [String],
        start: Date
    ) async -> [AdminVehicleTripHistoryRow] {
        guard !candidateIds.isEmpty else { return [] }

        var clauses: [String] = []
        for id in candidateIds {
            clauses.append("vehicle_id.eq.\(pgFilterValue(id))")
        }

        let startIso = isoString(start)

        do {
            let rows: [TripTrackingRESTRow] = try await SupabaseService.shared.fetch(
                from: "vehicle_trip_tracking",
                query: [
                    "network_id": "eq.\(networkId)",
                    "started_at": "gte.\(startIso)",
                    "or": orFilter(clauses: clauses)
                ],
                select: "id,vehicle_id,trip_id,route_id,started_at,ended_at,status",
                order: "started_at.desc",
                limit: 100
            )
            guard !rows.isEmpty else { return [] }
            return await enrichTripTrackingRows(rows, networkId: networkId)
        } catch {
            return []
        }
    }

    private static func enrichTripTrackingRows(
        _ rows: [TripTrackingRESTRow],
        networkId: String
    ) async -> [AdminVehicleTripHistoryRow] {

        let routeIds = Array(Set(rows.compactMap(\.routeId).filter { !$0.isEmpty }))
        let routesById = await fetchRouteRows(networkId: networkId, routeIds: routeIds)

        let tripIds = Array(Set(rows.compactMap(\.tripId).filter { !$0.isEmpty }))
        let metadata = await fetchTripMetaBatch(networkId: networkId, tripIds: tripIds)
        let headsigns = metadata.compactMapValues(\.tripHeadsign)

        let now = Date()
        return rows.map { row in
            let route = row.routeId.flatMap { routesById[$0] }
            let duration: Int? = {
                guard let start = row.startedAt, let end = row.endedAt else { return nil }
                return max(1, Int(end.timeIntervalSince(start) / 60))
            }()
            return AdminVehicleTripHistoryRow(
                id: row.id,
                vehicleId: row.vehicleId,
                tripId: row.tripId,
                routeId: row.routeId,
                routeShortName: route?.routeShortName ?? row.routeId,
                routeColor: route?.routeColor,
                tripHeadsign: row.tripId.flatMap { headsigns[$0] },
                startedAt: row.startedAt,
                endedAt: row.endedAt,
                durationMinutes: duration,
                status: row.status ?? (row.endedAt.map { now.timeIntervalSince($0) < 600 ? "active" : "completed" } ?? "active")
            )
        }
    }

    private static func rpcPositionHistory(
        vehicleId: String,
        networkId: String,
        start: Date
    ) async -> [AdminVehiclePositionHistoryRow] {
        let params: [String: Any] = [
            "p_vehicle_id": vehicleId,
            "p_network_id": networkId,
            "p_start_time": isoString(start),
            "p_limit": 500
        ]
        do {
            let rows: [AdminVehiclePositionHistoryRow] = try await SupabaseService.shared.rpc(
                "get_vehicle_position_history",
                params: params
            )
            return rows
        } catch {
            return []
        }
    }

    private static func rpcTripHistory(
        vehicleId: String,
        networkId: String,
        start: Date,
        end: Date
    ) async -> [AdminVehicleTripHistoryRow] {
        do {
            let rows: [AdminVehicleTripHistoryRow] = try await SupabaseService.shared.rpc(
                "get_vehicle_trips_history",
                params: [
                    "p_vehicle_id": vehicleId,
                    "p_network_id": networkId,
                    "p_start_date": dayString(start),
                    "p_end_date": dayString(end),
                    "p_limit": 100
                ]
            )
            return rows
        } catch {
            return []
        }
    }

    private static let rollingWindowMinutes = 1440

    private static func rollingHistoryStart() -> Date {
        Date().addingTimeInterval(-Double(rollingWindowMinutes) * 60)
    }

    /// Charge positions pour une fenêtre temporelle (RPC → REST → scan réseau).
    private static func loadPositions(
        networkId: String,
        candidateIds: [String],
        activeTripId: String?,
        start: Date
    ) async -> [AdminVehiclePositionHistoryRow] {

        for id in candidateIds {
            let rows = await rpcPositionHistory(vehicleId: id, networkId: networkId, start: start)
            if !rows.isEmpty { return rows }
        }

        var positions = await fetchPositionsViaREST(
            networkId: networkId,
            candidateIds: candidateIds,
            start: start
        )
        if !positions.isEmpty { return positions }

        if let activeTripId, !activeTripId.isEmpty {
            positions = await fetchPositionsViaREST(
                networkId: networkId,
                candidateIds: [],
                start: start,
                tripId: activeTripId
            )
            if !positions.isEmpty { return positions }
        }

        do {
            let rawRows: [PositionHistoryRESTRow] = try await SupabaseService.shared.fetch(
                from: "vehicle_positions_history",
                query: [
                    "network_id": "eq.\(networkId)",
                    "timestamp": "gte.\(isoString(start))"
                ],
                select: "id,vehicle_id,vehicle_label,trip_id,route_id,latitude,longitude,bearing,speed,timestamp,stop_id,current_status",
                order: "timestamp.desc",
                limit: 2000
            )

            positions = rawRows.filter { row in
                rowMatchesCandidates(
                    vehicleId: row.vehicleId,
                    vehicleLabel: row.vehicleLabel,
                    tripId: row.tripId,
                    candidateIds: candidateIds,
                    activeTripId: activeTripId
                )
            }.map(mapPositionRow)
        } catch {
            return []
        }

        return positions
    }

    private static func loadTrips(
        networkId: String,
        candidateIds: [String],
        start: Date,
        end: Date
    ) async -> [AdminVehicleTripHistoryRow] {

        for id in candidateIds {
            let rows = await rpcTripHistory(vehicleId: id, networkId: networkId, start: start, end: end)
            if !rows.isEmpty { return rows }
        }

        return await fetchTripsViaREST(networkId: networkId, candidateIds: candidateIds, start: start)
    }

    /// Historique : jour calendaire (comme React) puis repli 24 h glissantes (comme onglet Actifs).
    static func fetchVehicleDayHistory(
        vehicle: AdminMonitoredVehicleRow,
        networkId: String
    ) async -> AdminVehicleDayHistoryResult {
        let startOfDay = Calendar.current.startOfDay(for: Date())
        let end = Date()
        let candidateIds = candidateVehicleIds(for: vehicle)
        let activeTripId = vehicle.vehicle.tripId?.trimmingCharacters(in: .whitespacesAndNewlines)

        var positions = await loadPositions(
            networkId: networkId,
            candidateIds: candidateIds,
            activeTripId: activeTripId,
            start: startOfDay
        )

        if positions.isEmpty {
            positions = await loadPositions(
                networkId: networkId,
                candidateIds: candidateIds,
                activeTripId: activeTripId,
                start: rollingHistoryStart()
            )
        }

        positions.sort { ($0.timestamp ?? .distantPast) > ($1.timestamp ?? .distantPast) }

        var trips = await loadTrips(
            networkId: networkId,
            candidateIds: candidateIds,
            start: startOfDay,
            end: end
        )

        if trips.isEmpty, !positions.isEmpty {
            let tripStart = positions.compactMap(\.timestamp).min() ?? startOfDay
            trips = await loadTrips(
                networkId: networkId,
                candidateIds: candidateIds,
                start: tripStart,
                end: end
            )
        }

        if trips.isEmpty, !positions.isEmpty {
            trips = await deriveTripsFromPositions(positions, networkId: networkId)
        }


        return AdminVehicleDayHistoryResult(trips: trips)
    }

    static func makeTripDetailRequest(
        vehicle: AdminMonitoredVehicleRow,
        trip: AdminVehicleTripHistoryRow? = nil,
        networkId: String
    ) -> AdminVehicleTripDetailRequest? {
        let vehicleId = trip?.vehicleId
            ?? vehicle.vehicle.vehicleId
        let tripId = trip?.tripId
            ?? vehicle.vehicle.tripId
        guard let tripId, !tripId.isEmpty, !vehicleId.isEmpty else { return nil }

        let isPast = trip.map { ($0.status?.lowercased() ?? "") != "active" } ?? false
        return AdminVehicleTripDetailRequest(
            networkId: networkId,
            vehicleId: vehicleId,
            tripId: tripId,
            routeId: trip?.routeId ?? vehicle.vehicle.routeId,
            routeShortName: trip?.routeShortName ?? vehicle.routeShortName,
            routeColor: trip?.routeColor ?? vehicle.routeColor,
            tripHeadsign: trip?.tripHeadsign,
            tripStartedAt: trip?.startedAt,
            tripEndedAt: trip?.endedAt,
            isPastTrip: isPast
        )
    }

    static func loadTripMapData(for request: AdminVehicleTripDetailRequest) async -> AdminVehicleTripMapData? {
        struct TripDetailRow: Decodable {
            let tripHeadsign: String?
            let shapeId: String?
            let routes: RouteEmbed?
            struct RouteEmbed: Decodable {
                let routeShortName: String?
                let routeColor: String?
            }
        }

        struct StopTimeRow: Decodable {
            let stopSequence: Int
            let stopId: String?
            let arrivalTime: String?
            let departureTime: String?
            let stops: StopEmbed?
            struct StopEmbed: Decodable {
                let stopName: String?
                let stopLat: Double?
                let stopLon: Double?
            }
        }

        struct ShapeRow: Decodable {
            let shapePtLat: Double
            let shapePtLon: Double
            let shapePtSequence: Int
        }

        let tripDetail: TripDetailRow?
        var plannedShape: [CLLocationCoordinate2D] = []
        let stopRows: [StopTimeRow]
        do {
            if try await GTFSAppSource.resolve(networkId: request.networkId) {
                guard let trip = try await GTFSAppDataService.shared.lookupTrip(networkId: request.networkId, tripId: request.tripId) else { return nil }
                let route = try await GTFSAppDataService.shared.routes(networkId: request.networkId).first { $0.routeId == trip.routeId }
                tripDetail = TripDetailRow(tripHeadsign: trip.tripHeadsign, shapeId: trip.shapeId,
                    routes: .init(routeShortName: route?.routeShortName, routeColor: route?.routeColor))
                plannedShape = try await GTFSAppDataService.shared.tripShapes(networkId: request.networkId, tripId: request.tripId).first ?? []
                stopRows = try await GTFSAppDataService.shared.tripStopTimes(networkId: request.networkId, tripId: request.tripId).compactMap {
                    guard let sequence = $0.stopSequence else { return nil }
                    return StopTimeRow(stopSequence: sequence, stopId: $0.stopId, arrivalTime: $0.arrivalTime, departureTime: $0.departureTime,
                        stops: .init(stopName: $0.stops?.stopName, stopLat: $0.stops?.stopLat, stopLon: $0.stops?.stopLon))
                }
            } else {
                let tripRows: [TripDetailRow] = (try? await SupabaseService.shared.fetch(
                    from: "trips",
                    query: [
                        "trip_id": "eq.\(request.tripId)",
                        "network_id": "eq.\(request.networkId)"
                    ],
                    select: "trip_headsign,shape_id,routes(route_short_name,route_color)",
                    limit: 1
                )) ?? []

                tripDetail = tripRows.first

                if let shapeId = tripDetail?.shapeId, !shapeId.isEmpty {
                    let shapeRows: [ShapeRow] = (try? await SupabaseService.shared.fetch(
                        from: "shapes",
                        query: [
                            "shape_id": "eq.\(shapeId)",
                            "network_id": "eq.\(request.networkId)"
                        ],
                        select: "shape_pt_lat,shape_pt_lon,shape_pt_sequence",
                        order: "shape_pt_sequence"
                    )) ?? []
                    plannedShape = shapeRows.map { CLLocationCoordinate2D(latitude: $0.shapePtLat, longitude: $0.shapePtLon) }
                }

                stopRows = (try? await SupabaseService.shared.fetch(
                    from: "stop_times",
                    query: [
                        "trip_id": "eq.\(request.tripId)",
                        "network_id": "eq.\(request.networkId)"
                    ],
                    select: "stop_sequence,stop_id,arrival_time,departure_time,stops(stop_name,stop_lat,stop_lon)",
                    order: "stop_sequence"
                )) ?? []
            }
        } catch { return nil }
        let routeShortName = request.routeShortName ?? tripDetail?.routes?.routeShortName ?? request.routeId
        let routeColor = (request.routeColor ?? tripDetail?.routes?.routeColor ?? "3B82F6").replacingOccurrences(of: "#", with: "")
        let headsign = request.tripHeadsign ?? tripDetail?.tripHeadsign

        let baseStops: [AdminTripMapStop] = stopRows.compactMap { row in
            guard let lat = row.stops?.stopLat, let lon = row.stops?.stopLon else { return nil }
            let gtfsStopId = row.stopId ?? "seq-\(row.stopSequence)"
            return AdminTripMapStop(
                gtfsStopId: gtfsStopId,
                name: row.stops?.stopName ?? gtfsStopId,
                sequence: row.stopSequence,
                coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                scheduledTime: row.departureTime ?? row.arrivalTime
            )
        }
        let stops = await enrichTripMapStops(baseStops, request: request)

        if plannedShape.isEmpty, stops.count >= 2 {
            plannedShape = stops.map(\.coordinate)
        }

        let traceRows = await fetchCourseTraceRows(for: request)
        let actualPath = traceRows.map {
            CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
        }

        let shapeForDelay = plannedShape.count >= 2 ? plannedShape : nil
        let pathPoints: [AdminTripPathPoint] = traceRows.enumerated().map { index, row in
            let coordinate = CLLocationCoordinate2D(latitude: row.latitude, longitude: row.longitude)
            let delayMinutes = shapeForDelay.flatMap {
                AdminTripRouteBuilder.computeDelayMinutesAtPoint(
                    coordinate: coordinate,
                    timestamp: row.timestamp,
                    stops: stops,
                    shape: $0
                )
            }
            return AdminTripPathPoint(
                id: "pt-\(index)",
                coordinate: coordinate,
                timestamp: row.timestamp,
                timeLabel: pathPointTimeLabel(row.timestamp, delayMinutes: delayMinutes)
            )
        }

        guard !actualPath.isEmpty || !plannedShape.isEmpty || !stops.isEmpty else { return nil }

        var matchedSegments = await AdminTripRouteBuilder.buildMatchedSegments(
            pathPoints: pathPoints,
            shape: plannedShape
        )
        if matchedSegments.isEmpty, actualPath.count >= 2 {
            matchedSegments = [actualPath]
        } else if matchedSegments.isEmpty, plannedShape.count >= 2 {
            matchedSegments = [plannedShape]
        }


        return AdminVehicleTripMapData(
            headsign: headsign,
            routeShortName: routeShortName,
            routeColor: routeColor,
            plannedShape: plannedShape,
            rawPath: actualPath,
            matchedSegments: matchedSegments,
            pathPoints: pathPoints,
            stops: stops,
            isPastTrip: request.isPastTrip
        )
    }

    private static func fetchCourseTraceRows(for request: AdminVehicleTripDetailRequest) async -> [CourseTraceRESTRow] {
        let rollingStart = rollingHistoryStart()
        let starts: [Date] = [
            request.tripStartedAt.map { $0.addingTimeInterval(-5 * 60) },
            Calendar.current.startOfDay(for: Date()),
            rollingStart
        ].compactMap { $0 }

        for start in starts {
            if let rows = await fetchCourseTraceRows(for: request, start: start, end: request.tripEndedAt), !rows.isEmpty {
                return rows
            }
        }

        let candidateIds = candidateVehicleIds(for: request)
        for start in starts {
            let positions = await fetchPositionsViaREST(
                networkId: request.networkId,
                candidateIds: candidateIds,
                start: start,
                tripId: request.tripId,
                limit: 2000
            )
            if !positions.isEmpty {
                let rows = positions
                    .sorted { ($0.timestamp ?? .distantPast) < ($1.timestamp ?? .distantPast) }
                    .compactMap { pos -> CourseTraceRESTRow? in
                        guard let latitude = pos.latitude, let longitude = pos.longitude else { return nil }
                        return CourseTraceRESTRow(
                            latitude: latitude,
                            longitude: longitude,
                            timestamp: pos.timestamp
                        )
                    }
                if !rows.isEmpty {
                    return rows
                }
            }
        }

        return []
    }

    private static func candidateVehicleIds(for request: AdminVehicleTripDetailRequest) -> [String] {
        var ids: [String] = []
        func add(_ raw: String?) {
            guard let raw else { return }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if !ids.contains(where: { idsMatch($0, trimmed) }) {
                ids.append(trimmed)
            }
        }
        add(request.vehicleId)
        return ids
    }

    private static func fetchCourseTraceRows(
        for request: AdminVehicleTripDetailRequest,
        start: Date,
        end: Date?
    ) async -> [CourseTraceRESTRow]? {
        var queries: [[String: String]] = []

        var byTrip: [String: String] = [
            "network_id": "eq.\(request.networkId)",
            "trip_id": "eq.\(pgFilterValue(request.tripId))",
            "timestamp": "gte.\(isoString(start))"
        ]
        if let end {
            byTrip["and"] = "(timestamp.gte.\(isoString(start)),timestamp.lte.\(isoString(end.addingTimeInterval(5 * 60))))"
            byTrip.removeValue(forKey: "timestamp")
        }
        queries.append(byTrip)

        var byVehicle: [String: String] = [
            "network_id": "eq.\(request.networkId)",
            "trip_id": "eq.\(pgFilterValue(request.tripId))",
            "vehicle_id": "eq.\(pgFilterValue(request.vehicleId))"
        ]
        if let end {
            byVehicle["and"] = "(timestamp.gte.\(isoString(start)),timestamp.lte.\(isoString(end.addingTimeInterval(5 * 60))))"
        } else {
            byVehicle["timestamp"] = "gte.\(isoString(start))"
        }
        queries.append(byVehicle)

        for query in queries {
            if let rows: [CourseTraceRESTRow] = try? await SupabaseService.shared.fetch(
                from: "vehicle_course_trace",
                query: query,
                select: "latitude,longitude,timestamp",
                order: "timestamp"
            ), !rows.isEmpty {
                return rows
            }
        }

        var posQuery: [String: String] = [
            "network_id": "eq.\(request.networkId)",
            "trip_id": "eq.\(pgFilterValue(request.tripId))"
        ]
        if let end {
            posQuery["and"] = "(timestamp.gte.\(isoString(start)),timestamp.lte.\(isoString(end.addingTimeInterval(5 * 60))))"
        } else {
            posQuery["timestamp"] = "gte.\(isoString(start))"
        }
        posQuery["or"] = orFilter(clauses: candidateVehicleIds(for: request).flatMap { id in
            let v = pgFilterValue(id)
            return ["vehicle_id.eq.\(v)", "vehicle_label.eq.\(v)"]
        })

        if !posQuery["or", default: ""].isEmpty {
            if let rows: [CourseTraceRESTRow] = try? await SupabaseService.shared.fetch(
                from: "vehicle_positions_history",
                query: posQuery,
                select: "latitude,longitude,timestamp",
                order: "timestamp"
            ), !rows.isEmpty {
                return rows
            }
        }

        return nil
    }

    /// Libellé carte : `HH:MM` ou `HH:MM (+2)` / `HH:MM (−1)` / `HH:MM (±0)` (VehicleTripDetails.js).
    static func pathPointTimeLabel(_ date: Date?, delayMinutes: Int? = nil) -> String {
        guard let date else { return "" }
        let base = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        guard let delayMinutes else { return base }
        if delayMinutes == 0 { return "\(base) (±0)" }
        let sign = delayMinutes > 0 ? "+" : "−"
        return "\(base) (\(sign)\(abs(delayMinutes)))"
    }

    static func pathPointDetailLabel(_ date: Date?) -> String {
        guard let date else { return "—" }
        return date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
    }

    /// Affichage destination course : « vers Gare » (sans libellé « Direction »).
    static func tripDestinationLabel(_ headsign: String?) -> String {
        guard var raw = headsign?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return "Course"
        }

        let lowered = raw.lowercased()
        for prefix in ["direction : ", "direction: ", "direction ", "dir. ", "dir ", "sens "] {
            if lowered.hasPrefix(prefix) {
                raw = String(raw.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }

        if raw.lowercased().hasPrefix("vers ") { return raw }
        return "vers \(raw)"
    }

    private static func candidateVehicleIds(for row: AdminMonitoredVehicleRow) -> [String] {
        var ids: [String] = []
        func add(_ raw: String?) {
            guard let raw else { return }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if !ids.contains(where: { idsMatch($0, trimmed) }) {
                ids.append(trimmed)
            }
        }
        // Comme React : vehicle_id en premier
        add(row.vehicle.vehicleId)
        add(row.vehicle.vehicleLabel)
        add(row.vehicle.displayLabel)
        return ids
    }

    private static func deriveTripsFromPositions(
        _ positions: [AdminVehiclePositionHistoryRow],
        networkId: String
    ) async -> [AdminVehicleTripHistoryRow] {
        let withTrip = positions.filter { tripId in
            guard let id = tripId.tripId, !id.isEmpty else { return false }
            return true
        }
        let grouped = Dictionary(grouping: withTrip) { $0.tripId! }

        var routeIdSet = Set<String>()
        for points in grouped.values {
            if let rid = points.first?.routeId, !rid.isEmpty {
                routeIdSet.insert(rid)
            }
        }
        let routeIds = Array(routeIdSet)
        let routesById = await fetchRouteRows(networkId: networkId, routeIds: routeIds)

        let now = Date()
        var derived: [AdminVehicleTripHistoryRow] = []
        derived.reserveCapacity(grouped.count)

        for (index, entry) in grouped.enumerated() {
            let tripId = entry.key
            let points = entry.value.sorted {
                ($0.timestamp ?? .distantPast) < ($1.timestamp ?? .distantPast)
            }
            guard let started = points.first?.timestamp else { continue }
            let ended = points.last?.timestamp
            let duration: Int? = {
                guard let ended else { return nil }
                return max(1, Int(ended.timeIntervalSince(started) / 60))
            }()
            let routeId = points.first?.routeId
            let route = routeId.flatMap { routesById[$0] }
            let isActive = ended.map { now.timeIntervalSince($0) < 180 } ?? false

            derived.append(AdminVehicleTripHistoryRow(
                id: Int64(-1 - index),
                vehicleId: points.first?.vehicleId,
                tripId: tripId,
                routeId: routeId,
                routeShortName: route?.routeShortName ?? routeId,
                routeColor: route?.routeColor,
                tripHeadsign: nil,
                startedAt: started,
                endedAt: ended,
                durationMinutes: duration,
                status: isActive ? "active" : "completed"
            ))
        }

        return derived.sorted { ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) }
    }

    static func dayString(_ date: Date) -> String {
        let cal = Calendar.current
        let y = cal.component(.year, from: date)
        let m = cal.component(.month, from: date)
        let d = cal.component(.day, from: date)
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    private static func isoString(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    static func formatMinutesAgo(_ minutes: Int?) -> String {
        guard let minutes else { return "—" }
        if minutes < 1 { return "À l'instant" }
        if minutes == 1 { return "1 minute" }
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        return hours == 1 ? "1 h" : "\(hours) h"
    }

    static func formatDelay(seconds: Int?) -> String {
        guard let seconds else { return "—" }
        let absSeconds = abs(seconds)
        let minutes = absSeconds / 60
        let secs = absSeconds % 60
        let sign = seconds < 0 ? "−" : "+"
        if secs == 0 { return "\(sign)\(minutes) min" }
        return "\(sign)\(minutes) min \(secs)s"
    }

    static func formatTime(_ date: Date?) -> String {
        guard let date else { return "—" }
        return date.formatted(.dateTime.hour().minute())
    }

    /// Libellé de section : « Aujourd'hui (3) », « Hier (1) », « mercredi 20 mai (2) ».
    static func tripDaySectionLabel(_ date: Date, count: Int) -> String {
        let cal = Calendar.current
        let day = cal.startOfDay(for: date)
        let title: String
        if cal.isDateInToday(day) {
            title = "Aujourd'hui"
        } else if cal.isDateInYesterday(day) {
            title = "Hier"
        } else {
            title = day.formatted(.dateTime.weekday(.wide).day().month(.wide))
        }
        return "\(title) · \(count) course\(count > 1 ? "s" : "")"
    }

    /// Date + heure contextualisée (aujourd'hui = heure seule, sinon jour + heure).
    static func formatTripDateTime(_ date: Date?) -> String {
        guard let date else { return "—" }
        let cal = Calendar.current
        let time = date.formatted(.dateTime.hour().minute())
        if cal.isDateInToday(date) { return time }
        if cal.isDateInYesterday(date) { return "Hier · \(time)" }
        let day = date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        return "\(day) · \(time)"
    }

    /// Plage horaire d'une course, avec changement de jour si fin après minuit.
    static func formatTripTimeRange(
        start: Date?,
        end: Date?,
        durationMinutes: Int?,
        isActive: Bool
    ) -> String {
        guard let start else { return "—" }

        var parts = ["Début \(formatTripDateTime(start))"]

        if let end, !isActive {
            let sameDay = Calendar.current.isDate(start, inSameDayAs: end)
            let endLabel = sameDay
                ? end.formatted(.dateTime.hour().minute())
                : formatTripDateTime(end)
            parts.append("→ fin \(endLabel)")
        }

        if let durationMinutes {
            parts.append("· \(durationMinutes) min")
        }

        return parts.joined(separator: " ")
    }

    static func groupTripsByDay(
        _ trips: [AdminVehicleTripHistoryRow]
    ) -> [(day: Date, label: String, trips: [AdminVehicleTripHistoryRow])] {
        let cal = Calendar.current
        var grouped: [Date: [AdminVehicleTripHistoryRow]] = [:]

        for trip in trips {
            let key = cal.startOfDay(for: trip.startedAt ?? .distantPast)
            grouped[key, default: []].append(trip)
        }

        return grouped.keys.sorted(by: >).map { day in
            let dayTrips = grouped[day]!
                .sorted { ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) }
            return (
                day: day,
                label: tripDaySectionLabel(day, count: dayTrips.count),
                trips: dayTrips
            )
        }
    }
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0, !isEmpty else { return isEmpty ? [] : [self] }
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}

enum AdminVehicleMonitoringError: LocalizedError {
    case noNetwork

    var errorDescription: String? {
        switch self {
        case .noNetwork: return "Sélectionnez un réseau."
        }
    }
}

import Foundation

// MARK: - Modèles

struct AdminStopOption: Identifiable, Hashable {
    let stopId: String
    let stopName: String

    var id: String { stopId }
}

enum ExceptionalTripReasons {
    static let all = [
        "Travaux",
        "Événement",
        "Manifestation",
        "Accident",
        "Intempéries",
        "Maintenance",
        "Autre",
    ]
}

struct ExceptionalTerminusItem: Decodable, Identifiable {
    let id: String
    let tripId: String
    let tripHeadsign: String?
    let routeShortName: String?
    let exceptionalTerminusStopId: String
    let exceptionalTerminusName: String?
    let originalTerminusStopId: String
    let originalTerminusName: String?
    let reason: String?
    let createdAt: Date?
}

struct ExceptionalDepartureItem: Decodable, Identifiable {
    let id: String
    let tripId: String
    let tripHeadsign: String?
    let routeShortName: String?
    let exceptionalDepartureStopId: String
    let exceptionalDepartureName: String?
    let originalDepartureStopId: String
    let originalDepartureName: String?
    let reason: String?
    let createdAt: Date?
}

// MARK: - Payloads

private struct ExceptionalTerminusInsert: Encodable {
    let networkId: String
    let tripId: String
    let originalTerminusStopId: String
    let exceptionalTerminusStopId: String
    let effectiveDate: String
    let reason: String
    let createdBy: String?

    enum CodingKeys: String, CodingKey {
        case reason
        case networkId = "network_id"
        case tripId = "trip_id"
        case originalTerminusStopId = "original_terminus_stop_id"
        case exceptionalTerminusStopId = "exceptional_terminus_stop_id"
        case effectiveDate = "effective_date"
        case createdBy = "created_by"
    }
}

private struct ExceptionalTerminusUpdate: Encodable {
    let exceptionalTerminusStopId: String
    let reason: String
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case reason
        case exceptionalTerminusStopId = "exceptional_terminus_stop_id"
        case updatedAt = "updated_at"
    }
}

private struct ExceptionalDepartureInsert: Encodable {
    let networkId: String
    let tripId: String
    let originalDepartureStopId: String
    let exceptionalDepartureStopId: String
    let effectiveDate: String
    let reason: String
    let createdBy: String?

    enum CodingKeys: String, CodingKey {
        case reason
        case networkId = "network_id"
        case tripId = "trip_id"
        case originalDepartureStopId = "original_departure_stop_id"
        case exceptionalDepartureStopId = "exceptional_departure_stop_id"
        case effectiveDate = "effective_date"
        case createdBy = "created_by"
    }
}

private struct ExceptionalDepartureUpdate: Encodable {
    let exceptionalDepartureStopId: String
    let reason: String
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case reason
        case exceptionalDepartureStopId = "exceptional_departure_stop_id"
        case updatedAt = "updated_at"
    }
}

private struct ExceptionalActivePatch: Encodable {
    let isActive: Bool

    enum CodingKeys: String, CodingKey {
        case isActive = "is_active"
    }
}

private struct ExistingExceptionalIdRow: Decodable {
    let id: String
}

private struct RouteTripIdRow: Decodable {
    let tripId: String
}

private struct RouteStopTimeRow: Decodable {
    let stopId: String
    let stops: Nested?

    struct Nested: Decodable {
        let stopName: String?
    }
}

// MARK: - API partagée

enum AdminExceptionalTripsAPI {
    static func loadStopsForRoute(
        networkId: String,
        routeId: String,
        directionId: Int,
        search: String = ""
    ) async throws -> [AdminStopOption] {
        if try await GTFSAppSource.resolve(networkId: networkId) {
            let rows = try await GTFSAppDataService.shared.routeStops(networkId: networkId, routeId: routeId)
            var seen = Set<String>()
            return rows.compactMap { row in
                guard let id = row.stopId, seen.insert(id).inserted else { return nil }
                let name = row.stops?.stopName ?? id
                guard search.isEmpty || name.localizedCaseInsensitiveContains(search) else { return nil }
                return AdminStopOption(stopId: id, stopName: name)
            }.sorted { $0.stopName.localizedStandardCompare($1.stopName) == .orderedAscending }
        }
        let trips: [RouteTripIdRow] = try await SupabaseService.shared.fetch(
            from: "trips",
            query: [
                "network_id": "eq.\(networkId)",
                "route_id": "eq.\(routeId)",
                "direction_id": "eq.\(directionId)",
            ],
            select: "trip_id"
        )
        guard !trips.isEmpty else { return [] }

        let tripFilter = trips.map(\.tripId).joined(separator: ",")
        let rows: [RouteStopTimeRow] = try await SupabaseService.shared.fetch(
            from: "stop_times",
            query: [
                "network_id": "eq.\(networkId)",
                "trip_id": "in.(\(tripFilter))",
            ],
            select: "stop_id,stops(stop_name)"
        )

        var seen = Set<String>()
        var stops: [AdminStopOption] = []
        for row in rows {
            guard seen.insert(row.stopId).inserted else { continue }
            let name = row.stops?.stopName ?? row.stopId
            if !search.isEmpty,
               !name.localizedCaseInsensitiveContains(search) {
                continue
            }
            stops.append(AdminStopOption(stopId: row.stopId, stopName: name))
        }
        return stops.sorted { $0.stopName.localizedCompare($1.stopName) == .orderedAscending }
    }

    static func originalTerminusStop(networkId: String, tripId: String) async throws -> AdminTripStopRow? {
        let stops = try await AdminTripsAPI.loadStopsForTrip(networkId: networkId, tripId: tripId)
        return stops.max { ($0.stopSequence ?? 0) < ($1.stopSequence ?? 0) }
    }

    static func originalDepartureStop(networkId: String, tripId: String) async throws -> AdminTripStopRow? {
        let stops = try await AdminTripsAPI.loadStopsForTrip(networkId: networkId, tripId: tripId)
        return stops.min { ($0.stopSequence ?? 0) < ($1.stopSequence ?? 0) }
    }
}

// MARK: - Terminus exceptionnels

enum AdminExceptionalTerminusAPI {
    static func loadList(networkId: String, date: Date) async throws -> [ExceptionalTerminusItem] {
        if try await GTFSAppSource.resolve(networkId: networkId) {
            let rows: [ExceptionalTerminusItem] = try await SupabaseService.shared.fetch(from: "exceptional_terminus",
                query: ["network_id": "eq.\(networkId)", "effective_date": "eq.\(GTFSAppSource.serviceDateString(on: date))", "is_active": "eq.true"],
                select: "id,trip_id,exceptional_terminus_stop_id,original_terminus_stop_id,reason,created_at")
            let source = GTFSAppDataService.shared
            let stops = Dictionary(uniqueKeysWithValues: try await source.stops(networkId: networkId).map { ($0.stopId, $0.stopName ?? $0.stopId) })
            let routes = Dictionary(uniqueKeysWithValues: try await source.routes(networkId: networkId).map { ($0.routeId, $0) })
            var result: [ExceptionalTerminusItem] = []
            for row in rows {
                let trip = try await source.lookupTrip(networkId: networkId, tripId: row.tripId)
                result.append(ExceptionalTerminusItem(id: row.id, tripId: row.tripId, tripHeadsign: trip?.tripHeadsign,
                    routeShortName: trip.flatMap { routes[$0.routeId]?.routeShortName },
                    exceptionalTerminusStopId: row.exceptionalTerminusStopId, exceptionalTerminusName: stops[row.exceptionalTerminusStopId],
                    originalTerminusStopId: row.originalTerminusStopId, originalTerminusName: stops[row.originalTerminusStopId], reason: row.reason, createdAt: row.createdAt))
            }
            return result
        }
        let dateStr = DateFormatter.shortDate.string(from: date)
        return try await SupabaseService.shared.rpc(
            "get_exceptional_terminus_by_network_date",
            params: [
                "p_network_id": networkId,
                "p_date": dateStr,
            ]
        )
    }

    static func existingId(networkId: String, tripId: String, date: Date) async throws -> String? {
        let dateStr = DateFormatter.shortDate.string(from: date)
        let rows: [ExistingExceptionalIdRow] = try await SupabaseService.shared.fetch(
            from: "exceptional_terminus",
            query: [
                "network_id": "eq.\(networkId)",
                "trip_id": "eq.\(tripId)",
                "effective_date": "eq.\(dateStr)",
                "is_active": "eq.true",
            ],
            select: "id",
            limit: 1
        )
        return rows.first?.id
    }

    static func create(
        networkId: String,
        tripId: String,
        originalStopId: String,
        exceptionalStopId: String,
        date: Date,
        reason: String,
        createdBy: String?
    ) async throws {
        let dateStr = DateFormatter.shortDate.string(from: date)
        try await SupabaseService.shared.insert(
            into: "exceptional_terminus",
            values: ExceptionalTerminusInsert(
                networkId: networkId,
                tripId: tripId,
                originalTerminusStopId: originalStopId,
                exceptionalTerminusStopId: exceptionalStopId,
                effectiveDate: dateStr,
                reason: reason,
                createdBy: createdBy
            )
        )
    }

    static func update(id: String, exceptionalStopId: String, reason: String) async throws {
        try await SupabaseService.shared.update(
            from: "exceptional_terminus",
            query: ["id": "eq.\(id)"],
            values: ExceptionalTerminusUpdate(
                exceptionalTerminusStopId: exceptionalStopId,
                reason: reason,
                updatedAt: ISO8601DateFormatter().string(from: Date())
            )
        )
    }

    static func deactivate(id: String) async throws {
        try await SupabaseService.shared.update(
            from: "exceptional_terminus",
            query: ["id": "eq.\(id)"],
            values: ExceptionalActivePatch(isActive: false)
        )
    }
}

// MARK: - Départs exceptionnels

enum AdminExceptionalDepartureAPI {
    static func loadList(networkId: String, date: Date) async throws -> [ExceptionalDepartureItem] {
        if try await GTFSAppSource.resolve(networkId: networkId) {
            let rows: [ExceptionalDepartureItem] = try await SupabaseService.shared.fetch(from: "exceptional_departures",
                query: ["network_id": "eq.\(networkId)", "effective_date": "eq.\(GTFSAppSource.serviceDateString(on: date))", "is_active": "eq.true"],
                select: "id,trip_id,exceptional_departure_stop_id,original_departure_stop_id,reason,created_at")
            let source = GTFSAppDataService.shared
            let stops = Dictionary(uniqueKeysWithValues: try await source.stops(networkId: networkId).map { ($0.stopId, $0.stopName ?? $0.stopId) })
            let routes = Dictionary(uniqueKeysWithValues: try await source.routes(networkId: networkId).map { ($0.routeId, $0) })
            var result: [ExceptionalDepartureItem] = []
            for row in rows {
                let trip = try await source.lookupTrip(networkId: networkId, tripId: row.tripId)
                result.append(ExceptionalDepartureItem(id: row.id, tripId: row.tripId, tripHeadsign: trip?.tripHeadsign,
                    routeShortName: trip.flatMap { routes[$0.routeId]?.routeShortName },
                    exceptionalDepartureStopId: row.exceptionalDepartureStopId, exceptionalDepartureName: stops[row.exceptionalDepartureStopId],
                    originalDepartureStopId: row.originalDepartureStopId, originalDepartureName: stops[row.originalDepartureStopId], reason: row.reason, createdAt: row.createdAt))
            }
            return result
        }
        let dateStr = DateFormatter.shortDate.string(from: date)
        return try await SupabaseService.shared.rpc(
            "get_exceptional_departures_by_network_date",
            params: [
                "p_network_id": networkId,
                "p_date": dateStr,
            ]
        )
    }

    static func existingId(networkId: String, tripId: String, date: Date) async throws -> String? {
        let dateStr = DateFormatter.shortDate.string(from: date)
        let rows: [ExistingExceptionalIdRow] = try await SupabaseService.shared.fetch(
            from: "exceptional_departures",
            query: [
                "network_id": "eq.\(networkId)",
                "trip_id": "eq.\(tripId)",
                "effective_date": "eq.\(dateStr)",
                "is_active": "eq.true",
            ],
            select: "id",
            limit: 1
        )
        return rows.first?.id
    }

    static func create(
        networkId: String,
        tripId: String,
        originalStopId: String,
        exceptionalStopId: String,
        date: Date,
        reason: String,
        createdBy: String?
    ) async throws {
        let dateStr = DateFormatter.shortDate.string(from: date)
        try await SupabaseService.shared.insert(
            into: "exceptional_departures",
            values: ExceptionalDepartureInsert(
                networkId: networkId,
                tripId: tripId,
                originalDepartureStopId: originalStopId,
                exceptionalDepartureStopId: exceptionalStopId,
                effectiveDate: dateStr,
                reason: reason,
                createdBy: createdBy
            )
        )
    }

    static func update(id: String, exceptionalStopId: String, reason: String) async throws {
        try await SupabaseService.shared.update(
            from: "exceptional_departures",
            query: ["id": "eq.\(id)"],
            values: ExceptionalDepartureUpdate(
                exceptionalDepartureStopId: exceptionalStopId,
                reason: reason,
                updatedAt: ISO8601DateFormatter().string(from: Date())
            )
        )
    }

    static func deactivate(id: String) async throws {
        try await SupabaseService.shared.update(
            from: "exceptional_departures",
            query: ["id": "eq.\(id)"],
            values: ExceptionalActivePatch(isActive: false)
        )
    }
}

import Foundation

// MARK: - Modèles

struct StopCityStatsSummary: Decodable {
    let totalStops: Int?
    let stopsWithCity: Int?
    let stopsWithoutCity: Int?
}

struct StopCityStats: Decodable {
    let summary: StopCityStatsSummary?
}

struct StopWithCity: Decodable, Identifiable {
    let stopId: String
    let stopName: String?
    let stopLat: Double?
    let stopLon: Double?
    let city: String?

    var id: String { stopId }
}

struct StopCityRemainingCount: Decodable {
    let remainingCount: Int?
}

struct StopCityBatchResult: Decodable {
    let updatedCount: Int?
    let message: String?
}

struct StopCityResetResult: Decodable {
    let success: Bool?
    let message: String?
}

struct StopCityRegenerateResult: Decodable {
    let success: Bool?
    let newCity: String?
    let error: String?
}

private struct StopCityUpdate: Encodable {
    let city: String
}

// MARK: - API

enum AdminStopCitiesAPI {
    static let pageSize = 50

    static func loadStats(networkId: String) async throws -> StopCityStats {
        if try await GTFSAppSource.resolve(networkId: networkId) {
            let count = try await GTFSAppDataService.shared.stops(networkId: networkId).count
            return StopCityStats(summary: StopCityStatsSummary(totalStops: count, stopsWithCity: 0, stopsWithoutCity: count))
        }
        return try await SupabaseService.shared.rpcOne(
            "get_stop_cities_stats",
            params: ["target_network_id": networkId]
        )
    }

    static func loadRemainingCount(networkId: String) async throws -> Int {
        if try await GTFSAppSource.resolve(networkId: networkId) { return try await GTFSAppDataService.shared.stops(networkId: networkId).count }
        let result: StopCityRemainingCount = try await SupabaseService.shared.rpcOne(
            "get_remaining_stops_count",
            params: ["target_network_id": networkId]
        )
        return result.remainingCount ?? 0
    }

    static func loadStops(
        networkId: String,
        page: Int
    ) async throws -> (stops: [StopWithCity], total: Int) {
        let offset = max(0, page - 1) * pageSize
        if try await GTFSAppSource.resolve(networkId: networkId) {
            let stops = try await GTFSAppDataService.shared.stops(networkId: networkId).sorted { ($0.stopName ?? "").localizedStandardCompare($1.stopName ?? "") == .orderedAscending }
            let rows = stops.dropFirst(offset).prefix(pageSize).map { StopWithCity(stopId: $0.stopId, stopName: $0.stopName, stopLat: $0.stopLat, stopLon: $0.stopLon, city: nil) }
            return (rows, stops.count)
        }
        let (stops, total): ([StopWithCity], Int) = try await SupabaseService.shared.fetchWithTotalCount(
            from: "stops",
            query: ["network_id": "eq.\(networkId)"],
            select: "stop_id,stop_name,stop_lat,stop_lon,city",
            order: "stop_name.asc",
            offset: offset,
            limit: pageSize
        )
        return (stops, total)
    }

    static func generateCitiesBatch(networkId: String, batchSize: Int = 500) async throws -> StopCityBatchResult {
        if try await GTFSAppSource.resolve(networkId: networkId) { throw GTFSAppDataError.importedDataReadOnly }

        return try await SupabaseService.shared.rpcOne(
            "generate_stop_cities_batch",
            params: [
                "target_network_id": networkId,
                "batch_size": batchSize,
            ]
        )
    }

    static func resetCities(networkId: String) async throws -> StopCityResetResult {
        if try await GTFSAppSource.resolve(networkId: networkId) { throw GTFSAppDataError.importedDataReadOnly }

        return try await SupabaseService.shared.rpcOne(
            "reset_stop_cities",
            params: ["target_network_id": networkId]
        )
    }

    static func updateStopCity(networkId: String, stopId: String, city: String) async throws {
        if try await GTFSAppSource.resolve(networkId: networkId) { throw GTFSAppDataError.importedDataReadOnly }

        try await SupabaseService.shared.update(
            from: "stops",
            query: [
                "stop_id": "eq.\(stopId)",
                "network_id": "eq.\(networkId)",
            ],
            values: StopCityUpdate(city: city)
        )
    }

    static func regenerateStopCity(networkId: String, stopId: String) async throws -> StopCityRegenerateResult {
        if try await GTFSAppSource.resolve(networkId: networkId) { throw GTFSAppDataError.importedDataReadOnly }

        return try await SupabaseService.shared.rpcOne(
            "regenerate_stop_city",
            params: [
                "p_stop_id": stopId,
                "p_network_id": networkId,
            ]
        )
    }
}

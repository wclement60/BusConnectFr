import Foundation

// MARK: - Modèles

struct RouteStopItem: Identifiable, Hashable {
    let stopId: String
    let stopName: String

    var id: String { stopId }
}

struct SpecialTripStopTimeRow: Decodable {
    let tripId: String
    let stopId: String
    let departureTime: String
    let stopSequence: Int?
    let stopName: String?

    enum CodingKeys: String, CodingKey {
        case tripId = "trip_id"
        case stopId = "stop_id"
        case departureTime = "departure_time"
        case stopSequence = "stop_sequence"
        case stopName = "stop_name"
        case nestedStop = "stops"
    }

    enum NestedKeys: String, CodingKey {
        case stopName = "stop_name"
    }

    init(tripId: String, stopId: String, departureTime: String, stopSequence: Int?, stopName: String?) {
        self.tripId = tripId; self.stopId = stopId; self.departureTime = departureTime
        self.stopSequence = stopSequence; self.stopName = stopName
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tripId = try c.decode(String.self, forKey: .tripId)
        stopId = try c.decode(String.self, forKey: .stopId)
        departureTime = try c.decode(String.self, forKey: .departureTime)
        stopSequence = try c.decodeIfPresent(Int.self, forKey: .stopSequence)
        if let nested = try? c.nestedContainer(keyedBy: NestedKeys.self, forKey: .nestedStop) {
            stopName = try nested.decodeIfPresent(String.self, forKey: .stopName)
        } else {
            stopName = try c.decodeIfPresent(String.self, forKey: .stopName)
        }
    }
}

struct SpecialTripRecord: Identifiable {
    let tripId: String
    let tripHeadsign: String?
    let tripShortName: String?
    let shapeId: String?
    let stopTimes: [SpecialTripStopTimeRow]

    var id: String { tripId }
}

struct SpecialScheduleData {
    let schedules: [SpecialTripRecord]
    let stops: [RouteStopItem]
}

struct AdminRpcSuccessResponse: Decodable {
    let success: Bool?
    let error: String?
    let tripId: String?
    let message: String?
}

private struct TripDetailRow: Decodable {
    let tripId: String
    let tripHeadsign: String?
    let tripShortName: String?
    let shapeId: String?
}

private struct ShapeIdRow: Decodable {
    let shapeId: String?
}

private struct SpecialTripStopPayload: Encodable {
    let stopId: String
    let stopSequence: Int
    let arrivalTime: String
    let departureTime: String

    enum CodingKeys: String, CodingKey {
        case stopId = "stop_id"
        case stopSequence = "stop_sequence"
        case arrivalTime = "arrival_time"
        case departureTime = "departure_time"
    }
}

// MARK: - API

enum AdminSpecialScheduleAPI {
    static func loadStops(
        networkId: String,
        routeId: String,
        directionId: Int
    ) async throws -> [RouteStopItem] {
        let options = try await AdminExceptionalTripsAPI.loadStopsForRoute(
            networkId: networkId,
            routeId: routeId,
            directionId: directionId
        )
        return options.map { RouteStopItem(stopId: $0.stopId, stopName: $0.stopName) }
    }

    static func loadShapeIds(
        networkId: String,
        routeId: String,
        directionId: Int
    ) async throws -> [String] {
        if try await GTFSAppSource.resolve(networkId: networkId) {
            let map = try await GTFSAppDataService.shared.networkMapData(networkId: networkId)
            return map.routeShapes.first { $0.routeId == routeId }?.shapeIds ?? []
        }
        let rows: [ShapeIdRow] = try await SupabaseService.shared.fetch(
            from: "trips",
            query: [
                "network_id": "eq.\(networkId)",
                "route_id": "eq.\(routeId)",
                "direction_id": "eq.\(directionId)",
            ],
            select: "shape_id"
        )
        var seen = Set<String>()
        return rows.compactMap(\.shapeId).filter { seen.insert($0).inserted }
    }

    static func loadSchedules(
        networkId: String,
        routeId: String,
        directionId: Int,
        date: Date
    ) async throws -> SpecialScheduleData {
        let trips = try await AdminTripsAPI.loadAvailableTrips(
            networkId: networkId,
            routeId: routeId,
            directionId: directionId,
            date: date
        )
        guard !trips.isEmpty else {
            return SpecialScheduleData(schedules: [], stops: [])
        }

        if try await GTFSAppSource.resolve(networkId: networkId) {
            guard trips.count <= 2000 else { throw GTFSAppDataError.excessiveData }
            var schedules: [SpecialTripRecord] = []
            for trip in trips {
                try Task.checkCancellation()
                let detail = try await GTFSAppDataService.shared.lookupTrip(networkId: networkId, tripId: trip.tripId)
                let rows = try await GTFSAppDataService.shared.tripStopTimes(networkId: networkId, tripId: trip.tripId)
                let times = rows.compactMap { row -> SpecialTripStopTimeRow? in
                    guard let id = row.stopId, let time = row.departureTime ?? row.arrivalTime else { return nil }
                    return SpecialTripStopTimeRow(tripId: trip.tripId, stopId: id, departureTime: time, stopSequence: row.stopSequence, stopName: row.stops?.stopName)
                }
                schedules.append(SpecialTripRecord(tripId: trip.tripId, tripHeadsign: detail?.tripHeadsign, tripShortName: detail?.tripShortName, shapeId: detail?.shapeId, stopTimes: times))
            }
            var seen = Set<String>()
            let stops = schedules.flatMap(\.stopTimes).filter { seen.insert($0.stopId).inserted }.map { RouteStopItem(stopId: $0.stopId, stopName: $0.stopName ?? $0.stopId) }
            return SpecialScheduleData(schedules: schedules, stops: stops)
        }
        let tripFilter = trips.map(\.tripId).joined(separator: ",")
        async let detailsTask: [TripDetailRow] = SupabaseService.shared.fetch(
            from: "trips",
            query: [
                "network_id": "eq.\(networkId)",
                "trip_id": "in.(\(tripFilter))",
            ],
            select: "trip_id,trip_headsign,trip_short_name,shape_id"
        )
        async let stopTimesTask: [SpecialTripStopTimeRow] = SupabaseService.shared.fetch(
            from: "stop_times",
            query: [
                "network_id": "eq.\(networkId)",
                "trip_id": "in.(\(tripFilter))",
            ],
            select: "trip_id,stop_id,departure_time,stop_sequence,stops(stop_name)",
            order: "stop_sequence.asc"
        )

        let details = try await detailsTask
        let stopTimeRows = try await stopTimesTask
        let detailByTrip = Dictionary(uniqueKeysWithValues: details.map { ($0.tripId, $0) })
        let timesByTrip = Dictionary(grouping: stopTimeRows, by: \.tripId)

        let schedules: [SpecialTripRecord] = trips.map { trip in
            let detail = detailByTrip[trip.tripId]
            let times = timesByTrip[trip.tripId] ?? []
            return SpecialTripRecord(
                tripId: trip.tripId,
                tripHeadsign: detail?.tripHeadsign ?? trip.tripHeadsign,
                tripShortName: detail?.tripShortName,
                shapeId: detail?.shapeId,
                stopTimes: times.sorted { ($0.stopSequence ?? 0) < ($1.stopSequence ?? 0) }
            )
        }.sorted {
            let a = $0.stopTimes.first?.departureTime ?? "99:99"
            let b = $1.stopTimes.first?.departureTime ?? "99:99"
            return a.localizedCompare(b) == .orderedAscending
        }

        var stopMap: [String: (name: String, minSequence: Int)] = [:]
        for schedule in schedules {
            for st in schedule.stopTimes {
                let seq = st.stopSequence ?? Int.max
                let name = st.stopName ?? st.stopId
                if let existing = stopMap[st.stopId] {
                    if seq < existing.minSequence {
                        stopMap[st.stopId] = (name, seq)
                    }
                } else {
                    stopMap[st.stopId] = (name, seq)
                }
            }
        }

        let stops = stopMap
            .map { RouteStopItem(stopId: $0.key, stopName: $0.value.name) }
            .sorted {
                let seqA = stopMap[$0.stopId]?.minSequence ?? Int.max
                let seqB = stopMap[$1.stopId]?.minSequence ?? Int.max
                return seqA < seqB
            }

        return SpecialScheduleData(schedules: schedules, stops: stops)
    }

    static func createSpecialTrip(
        networkId: String,
        routeId: String,
        directionId: Int,
        headsign: String,
        date: Date,
        shapeId: String,
        shortName: String,
        stopTimes: [(stopId: String, time: String)]
    ) async throws -> AdminRpcSuccessResponse {
        if try await GTFSAppSource.resolve(networkId: networkId) { throw GTFSAppDataError.importedDataReadOnly }

        let dateStr = DateFormatter.shortDate.string(from: date)
        let payload = stopTimes.enumerated().map { index, item in
            SpecialTripStopPayload(
                stopId: item.stopId,
                stopSequence: index + 1,
                arrivalTime: normalizeTime(item.time),
                departureTime: normalizeTime(item.time)
            )
        }
        let encoded = try JSONEncoder().encode(payload)
        let json = try JSONSerialization.jsonObject(with: encoded)
        return try await SupabaseService.shared.rpcOne(
            "create_special_trip",
            params: [
                "p_network_id": networkId,
                "p_route_id": routeId,
                "p_direction_id": directionId,
                "p_trip_headsign": headsign,
                "p_date": dateStr,
                "p_stop_times": json,
                "p_shape_id": shapeId,
                "p_trip_short_name": shortName,
            ]
        )
    }

    static func updateSpecialTrip(
        networkId: String,
        tripId: String,
        headsign: String,
        shapeId: String,
        shortName: String,
        stopTimes: [(stopId: String, time: String)]
    ) async throws -> AdminRpcSuccessResponse {
        if try await GTFSAppSource.resolve(networkId: networkId) { throw GTFSAppDataError.importedDataReadOnly }

        let payload = stopTimes.enumerated().map { index, item in
            SpecialTripStopPayload(
                stopId: item.stopId,
                stopSequence: index + 1,
                arrivalTime: normalizeTime(item.time),
                departureTime: normalizeTime(item.time)
            )
        }
        let encoded = try JSONEncoder().encode(payload)
        let json = try JSONSerialization.jsonObject(with: encoded)
        return try await SupabaseService.shared.rpcOne(
            "update_special_trip",
            params: [
                "p_trip_id": tripId,
                "p_network_id": networkId,
                "p_shape_id": shapeId,
                "p_trip_short_name": shortName,
                "p_stop_times": json,
                "p_trip_headsign": headsign,
            ]
        )
    }

    static func deleteSpecialTrip(networkId: String, tripId: String) async throws -> AdminRpcSuccessResponse {
        if try await GTFSAppSource.resolve(networkId: networkId) { throw GTFSAppDataError.importedDataReadOnly }

        return try await SupabaseService.shared.rpcOne(
            "delete_special_trip",
            params: [
                "p_trip_id": tripId,
                "p_network_id": networkId,
            ]
        )
    }

    private static func normalizeTime(_ time: String) -> String {
        let trimmed = time.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(separator: ":").map(String.init)
        guard parts.count >= 2,
              let hour = Int(parts[0]),
              let minute = Int(parts[1]) else {
            return trimmed
        }
        return String(format: "%02d:%02d:00", hour, minute)
    }
}

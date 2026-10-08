import Foundation

/// Mapping optionnel VJourneyId ↔ trip_id / StopPointId ↔ stop_id.
///
/// - `schedule_source = cityway` : horaires + shapes via API Cityway (rare).
/// - `cityway_vj_trip_map` : binding Server R exact même si les horaires restent
///   GTFS (`schedule_source = gtfs`) — c’est le cas TOHM / réseaux HUB.
enum CitywayScheduleMapStore {
    private struct VjTripRow: Decodable {
        let tripId: String
        let routeId: String?
        let directionId: Int?
        let vJourneyId: Int?
    }

    private struct StopMapRow: Decodable {
        let stopId: String
        let citywayStopId: Int
        let citywayLogicalId: Int?
    }

    private struct AgencySourceRow: Decodable {
        let scheduleSource: String?
    }

    private static var sourceCache: [String: Bool] = [:]
    private static var vjToTripCache: [String: String] = [:]
    private static var tripToVjCache: [String: Int] = [:]
    private static var stopIdByCitywayId: [String: [Int: String]] = [:]
    /// Inverse du mapping d'arrêts. Les favoris persistés utilisent des `stop_id`
    /// GTFS alors que l'API Cityway attend des `StopPointId` entiers.
    private static var citywayStopIdByStopId: [String: [String: [Int]]] = [:]

    /// `true` si les **horaires** viennent de Cityway (pas seulement Server R).
    static func usesCitywaySchedule(networkId: String) async -> Bool {
        // The retained agency settings must not override a timetable migration,
        // including a Cityway preference cached before this network was activated.
        if GTFSAppSource.isEnabled(networkId: networkId) { return false }
        if IDFMTransportSource.matches(networkId) { return true }
        let key = SupabaseService.normalizedNetworkId(networkId)
        if let cached = sourceCache[key] { return cached }
        do {
            let rows: [AgencySourceRow] = try await SupabaseService.shared.fetch(
                from: "agency",
                query: ["network_id": "eq.\(key)"],
                select: "schedule_source"
            )
            let isCityway = (rows.first?.scheduleSource ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() == "cityway"
            sourceCache[key] = isCityway
        } catch {
            sourceCache[key] = false
        }
        return sourceCache[key] ?? false
    }

    static func preloadStopMap(networkId: String) async {
        if IDFMTransportSource.matches(networkId) { return }
        let net = SupabaseService.normalizedNetworkId(networkId)
        if stopIdByCitywayId[net] != nil { return }
        do {
            let rows: [StopMapRow] = try await SupabaseService.shared.fetch(
                from: "cityway_stop_map",
                query: ["network_id": "eq.\(net)"],
                select: "stop_id,cityway_stop_id,cityway_logical_id",
                limit: 5000
            )
            var map: [Int: String] = [:]
            var reverse: [String: [Int]] = [:]
            for row in rows {
                map[row.citywayStopId] = row.stopId
                if let logicalId = row.citywayLogicalId {
                    map[logicalId] = row.stopId
                }
                // Un même stop GTFS peut avoir plusieurs points Cityway
                // (quais/points d'arrêt). Il faut tous les conserver : selon la
                // course, un seul de ces points est réellement desservi.
                reverse[row.stopId, default: []].append(row.citywayStopId)
            }
            stopIdByCitywayId[net] = map
            citywayStopIdByStopId[net] = reverse
        } catch {
            if stopIdByCitywayId[net] == nil {
                stopIdByCitywayId[net] = [:]
                citywayStopIdByStopId[net] = [:]
            }
        }
    }

    static func cachedStopId(networkId: String, citywayStopId: Int) -> String? {
        if IDFMTransportSource.matches(networkId) { return String(citywayStopId) }
        let net = SupabaseService.normalizedNetworkId(networkId)
        return stopIdByCitywayId[net]?[citywayStopId]
    }

    static func cachedCitywayStopId(networkId: String, stopId: String) -> Int? {
        if IDFMTransportSource.matches(networkId) { return Int(stopId) }
        let net = SupabaseService.normalizedNetworkId(networkId)
        return citywayStopIdByStopId[net]?[stopId]?.first
    }

    static func cachedCitywayStopIds(networkId: String, stopId: String) -> [Int] {
        if IDFMTransportSource.matches(networkId) { return Int(stopId).map { [$0] } ?? [] }
        let net = SupabaseService.normalizedNetworkId(networkId)
        return citywayStopIdByStopId[net]?[stopId] ?? []
    }

    static func stopId(networkId: String, citywayStopId: Int) async -> String? {
        await preloadStopMap(networkId: networkId)
        return cachedStopId(networkId: networkId, citywayStopId: citywayStopId)
    }

    /// `VJourneyId` Server R → `trip_id` GTFS (table `cityway_vj_trip_map`).
    /// Utilisé dès que la map est remplie — **sans** exiger `schedule_source = cityway`
    /// (TOHM = horaires GTFS + binding Server R via offre HUB).
    static func tripId(
        networkId: String,
        vJourneyId: Int,
        date: Date = Date()
    ) async -> String? {
        if IDFMTransportSource.matches(networkId) { return String(vJourneyId) }
        let net = SupabaseService.normalizedNetworkId(networkId)
        let day = dayKey(date)
        let cacheKey = "\(net)|\(day)|\(vJourneyId)"
        if let cached = vjToTripCache[cacheKey] { return cached }

        do {
            let rows: [VjTripRow] = try await SupabaseService.shared.fetch(
                from: "cityway_vj_trip_map",
                query: [
                    "network_id": "eq.\(net)",
                    "service_date": "eq.\(day)",
                    "v_journey_id": "eq.\(vJourneyId)",
                ],
                select: "trip_id,route_id,direction_id,v_journey_id",
                limit: 1
            )
            guard let tripId = rows.first?.tripId, !tripId.isEmpty else { return nil }
            vjToTripCache[cacheKey] = tripId
            tripToVjCache["\(net)|\(day)|\(tripId)"] = vJourneyId
            return tripId
        } catch {
            return nil
        }
    }

    /// Inverse : `trip_id` GTFS → `VJourneyId` du jour (si map présente).
    static func vJourneyId(
        networkId: String,
        tripId: String,
        date: Date = Date()
    ) async -> Int? {
        // A saved journey is only a candidate; callers validate it in the dated API grid.
        if IDFMTransportSource.matches(networkId) { return Int(tripId) }
        let net = SupabaseService.normalizedNetworkId(networkId)
        let day = dayKey(date)
        let cacheKey = "\(net)|\(day)|\(tripId)"
        if let cached = tripToVjCache[cacheKey] { return cached }

        do {
            let rows: [VjTripRow] = try await SupabaseService.shared.fetch(
                from: "cityway_vj_trip_map",
                query: [
                    "network_id": "eq.\(net)",
                    "service_date": "eq.\(day)",
                    "trip_id": "eq.\(tripId)",
                ],
                select: "trip_id,route_id,direction_id,v_journey_id",
                limit: 1
            )
            guard let vj = rows.first?.vJourneyId else { return nil }
            tripToVjCache[cacheKey] = vj
            vjToTripCache["\(net)|\(day)|\(vj)"] = tripId
            return vj
        } catch {
            return nil
        }
    }

    static func clearCaches() {
        sourceCache.removeAll()
        vjToTripCache.removeAll()
        tripToVjCache.removeAll()
        stopIdByCitywayId.removeAll()
        citywayStopIdByStopId.removeAll()
    }

    private static func dayKey(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: date)
    }
}

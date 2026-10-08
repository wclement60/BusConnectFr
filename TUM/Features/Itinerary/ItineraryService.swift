import Foundation
import CoreLocation
import SwiftUI

// MARK: - Itinerary service (aligné bus-connect Itineraries.js)

enum ItineraryService {
    private static let api = SupabaseService.shared
    private static let stopTimesBatchSize = 12
    private static var stopSearchCache: [String: [ItinerarySearchStop]] = [:]
    private static var routeShapeCache: [String: [[CLLocationCoordinate2D]]] = [:]
    private static var tripShapeCache: [String: [[CLLocationCoordinate2D]]] = [:]
    private static var tripIdByRouteHeadsignCache: [String: String] = [:]
    private static var routeIdCache: [String: String] = [:]
    private static var transferStopCache: [String: ItinerarySearchStop] = [:]
    private static var routingStopIdsCache: [String: [String]] = [:]

    /// Requête URLSession annulée (nouvelle recherche, tâche Swift annulée) — pas une vraie erreur.
    static func isRequestCancelled(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }

    // MARK: - Stop search

    /// Recherche d'arrêts insensible aux accents/à la casse.
    /// Stratégie :
    ///   1. RPC `search_stops_new` (unaccent côté serveur)  → idéal
    ///   2. Si la RPC échoue, fallback PostgREST ILIKE avec la requête originale
    ///      ET sa version sans accents : on combine via `or=(...)` et c'est PostgREST
    ///      qui gère le OR. Comme ça l'utilisateur trouve "Hôpital" même s'il tape
    ///      "hopital", sans dépendre de l'extension unaccent côté serveur.
    static func searchStops(networkId: String, query: String) async -> [ItinerarySearchStop] {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) { return try await publishedSearchStops(networkId: networkId, query: query) }
        } catch { return [] }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        let cacheKey = "\(networkId)|\(trimmed.lowercased().folding(options: .diacriticInsensitive, locale: nil))"
        if let cached = stopSearchCache[cacheKey] { return cached }

        // 1) Nouvelle voie : RPC unaccent côté serveur.
        do {
            let rows: [ItineraryStopSearchRow] = try await api.rpc(
                "search_stops_new",
                params: [
                    "p_network_id": networkId,
                    "p_query": trimmed,
                    "p_limit": 30,
                ]
            )
            // Si la RPC retourne au moins une ligne, on s'en sert.
            if !rows.isEmpty {
                let grouped = groupNearbyStops(rows)
                stopSearchCache[cacheKey] = grouped
                return grouped
            }
            // Aucune ligne : on tente quand même le fallback ILIKE car
            // unaccent peut ne pas être encore installé / la fonction peut
            // venir d'être déployée.
        } catch {
            print("⚠️ search_stops_new failed, falling back to ILIKE:", error)
        }

        // 2) Fallback robuste : ILIKE avec la requête + sa version sans accents.
        let folded = trimmed.folding(options: .diacriticInsensitive, locale: nil)
        let patternsToTry: [String]
        if folded.lowercased() != trimmed.lowercased(),
           let p1 = makePostgrestIlikePattern(trimmed),
           let p2 = makePostgrestIlikePattern(folded) {
            patternsToTry = [p1, p2]
        } else if let p = makePostgrestIlikePattern(trimmed) {
            patternsToTry = [p]
        } else {
            return []
        }

        // PostgREST : combiner plusieurs patterns en OR via le paramètre `or`.
        // ex: or=(stop_name.ilike.*hopital*,stop_name.ilike.*hôpital*)
        let orValue = patternsToTry
            .map { "stop_name.ilike.\($0)" }
            .joined(separator: ",")
        do {
            let rows: [ItineraryStopSearchRow] = try await api.fetch(
                from: "stops",
                query: [
                    "network_id": "eq.\(networkId)",
                    "or": "(\(orValue))",
                ],
                select: "stop_id,stop_name,stop_lat,stop_lon,city,network_id",
                order: "stop_name",
                limit: 30
            )
            let grouped = groupNearbyStops(rows)
            if !grouped.isEmpty {
                stopSearchCache[cacheKey] = grouped
            }
            return grouped
        } catch {
            print("⚠️ stops ILIKE fallback failed:", error)
            return []
        }
    }

    /// Regroupement intelligent :
    ///   1. Même nom + coordonnées proches (≈ 100 m) → 1 seule entrée (cas legacy).
    ///   2. Variantes du même arrêt ("X", "X quai de départ", "X quai d'arrivée",
    ///      "X quai A/B", "X (Direction Y)" …) fusionnées en 1 seule entrée si
    ///      les coordonnées sont à ≈ 200 m. Ce qui fait que l'utilisateur ne voit
    ///      qu'« Hôpital » au lieu de 3 variantes et la recherche tape sur tous
    ///      les `stop_ids` du groupe → bien plus de résultats trouvés.
    private static func groupNearbyStops(_ stops: [ItineraryStopSearchRow]) -> [ItinerarySearchStop] {
        var grouped: [ItinerarySearchStop] = []

        for stop in stops {
            let normalized = normalizeStopGroupingKey(stop.stopName)

            // Cherche un groupe existant : même nom normalisé + même ville + proche en distance
            if let idx = grouped.firstIndex(where: { existing in
                let existingNorm = normalizeStopGroupingKey(existing.stopName)
                guard existingNorm == normalized else { return false }
                let sameCity = (existing.city ?? "").localizedCaseInsensitiveCompare(stop.city ?? "") == .orderedSame
                let close = abs(existing.stopLat - stop.stopLat) < 0.0025
                    && abs(existing.stopLon - stop.stopLon) < 0.0025
                return sameCity && close
            }) {
                if !grouped[idx].stopIds.contains(stop.stopId) {
                    grouped[idx].stopIds.append(stop.stopId)
                }
                // Préfère le nom le plus court / le plus "canonique" (sans "quai…").
                if stop.stopName.count < grouped[idx].stopName.count {
                    grouped[idx] = ItinerarySearchStop(
                        stopId: grouped[idx].stopId,
                        stopName: stop.stopName,
                        stopLat: grouped[idx].stopLat,
                        stopLon: grouped[idx].stopLon,
                        city: grouped[idx].city,
                        networkId: grouped[idx].networkId,
                        stopIds: grouped[idx].stopIds
                    )
                }
            } else {
                grouped.append(ItinerarySearchStop(
                    stopId: stop.stopId,
                    stopName: stop.stopName,
                    stopLat: stop.stopLat,
                    stopLon: stop.stopLon,
                    city: stop.city,
                    networkId: stop.networkId,
                    stopIds: [stop.stopId]
                ))
            }
        }
        return grouped
    }

    /// Clé de regroupement : on retire accents, casse, et suffixes "quai…"
    /// pour fusionner toutes les variantes d'un même arrêt.
    private static func normalizeStopGroupingKey(_ raw: String) -> String {
        var s = raw
            .folding(options: .diacriticInsensitive, locale: nil)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Retire les parenthèses : "Hopital (Quai A)" → "Hopital "
        while let open = s.firstIndex(of: "("), let close = s.firstIndex(of: ")"), open < close {
            s.removeSubrange(open...close)
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Liste des suffixes typiques GTFS (quai de départ, quai d'arrivée, quai A/B/1/2, etc.)
        let suffixes: [String] = [
            " quai de depart", " quai de départ",
            " quai d arrivee", " quai d'arrivee", " quai d'arrivée", " quai darrivee",
            " quai depart", " quai départ",
            " quai arrivee", " quai arrivée",
            " quai a", " quai b", " quai c", " quai d", " quai e", " quai f",
            " quai 1", " quai 2", " quai 3", " quai 4", " quai 5", " quai 6",
            " direction depart", " direction arrivee",
            " sens 1", " sens 2",
            " aller", " retour",
        ]
        var changed = true
        while changed {
            changed = false
            for suffix in suffixes where s.hasSuffix(suffix) {
                s = String(s.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                changed = true
            }
        }
        // Retire la ponctuation/whitespace résiduelle.
        s = s.replacingOccurrences(of: "  ", with: " ")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Unified RPC (find_itineraries_new + find_2t_itineraries_new)

    /// Nouvelle voie : appel parallèle de 2 RPCs
    ///   - `find_itineraries_new`     : direct + 1 correspondance (rapide, prioritaire)
    ///   - `find_2t_itineraries_new`  : 2 correspondances (plus lourd, en fail-soft)
    ///
    /// On ne fait plus de fetch en chaîne côté client (stop_times → trips → calendar),
    /// et si la 2-corresp. timeout sur les gros réseaux, on garde quand même tous
    /// les directs et 1-corresp.
    /// Phase 1 : directs + 1 correspondance (affichage rapide).
    static func fetchDirectAndTransferItineraries(
        networkId: String,
        origin: ItinerarySearchStop,
        destination: ItinerarySearchStop,
        date: Date,
        time: Date
    ) async -> (direct: [ItineraryResult], transfer: [ItineraryResult]) {
        let ids = await resolveRoutingStopIds(networkId: networkId, origin: origin, destination: destination)
        return await fetchDirectAndTransferItineraries(
            networkId: networkId,
            originIds: ids.origin,
            destinationIds: ids.destination,
            date: date,
            time: time
        )
    }

    static func fetchDirectAndTransferItineraries(
        networkId: String,
        originIds: [String],
        destinationIds: [String],
        date: Date,
        time: Date
    ) async -> (direct: [ItineraryResult], transfer: [ItineraryResult]) {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                let result = try await publishedItineraries(networkId: networkId, originIds: originIds, destinationIds: destinationIds, date: date, time: time)
                return (result.filter { $0.kind == .direct }, result.filter { $0.kind == .transfer })
            }
        } catch { return ([], []) }
        let dateStr = DateFormatter.shortDate.string(from: date)
        let rpcTime = reactRpcTime(from: time)
        let dayOfWeek = Calendar.current.component(.weekday, from: date) - 1
        return await fetchDirectAndTransfer(
            networkId: networkId,
            originIds: originIds,
            destIds: destinationIds,
            date: dateStr,
            time: rpcTime,
            dayOfWeek: dayOfWeek
        )
    }

    /// Phase 2 : 2 correspondances (optionnel, plus lent).
    static func fetchTransfer2Itineraries(
        networkId: String,
        origin: ItinerarySearchStop,
        destination: ItinerarySearchStop,
        date: Date,
        time: Date
    ) async -> [ItineraryResult] {
        let ids = await resolveRoutingStopIds(networkId: networkId, origin: origin, destination: destination)
        return await fetchTransfer2Itineraries(
            networkId: networkId,
            originIds: ids.origin,
            destinationIds: ids.destination,
            date: date,
            time: time
        )
    }

    static func fetchTransfer2Itineraries(
        networkId: String,
        originIds: [String],
        destinationIds: [String],
        date: Date,
        time: Date
    ) async -> [ItineraryResult] {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                return try await publishedItineraries(networkId: networkId, originIds: originIds, destinationIds: destinationIds, date: date, time: time).filter { $0.kind == .transfer2 }
            }
        } catch { return [] }
        let dateStr = DateFormatter.shortDate.string(from: date)
        let rpcTime = reactRpcTime(from: time)
        let dayOfWeek = Calendar.current.component(.weekday, from: date) - 1
        return await fetchTransfer2(
            networkId: networkId,
            originIds: originIds,
            destIds: destinationIds,
            date: dateStr,
            time: rpcTime,
            dayOfWeek: dayOfWeek
        )
    }

    /// Expansion départ + arrivée en parallèle (une fois par recherche).
    static func resolveRoutingStopIds(
        networkId: String,
        origin: ItinerarySearchStop,
        destination: ItinerarySearchStop
    ) async -> (origin: [String], destination: [String]) {
        async let originIds = expandStopIdsForRouting(networkId: networkId, stop: origin)
        async let destIds = expandStopIdsForRouting(networkId: networkId, stop: destination)
        return (await originIds, await destIds)
    }

    private static func routingStopIdsCacheKey(networkId: String, stop: ItinerarySearchStop) -> String {
        "\(networkId)|\(stop.stopName)|\(stop.city ?? "")"
    }

    /// Tous les `stop_id` partageant le même nom (+ ville) : quais éloignés inclus.
    static func expandStopIdsForRouting(networkId: String, stop: ItinerarySearchStop) async -> [String] {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) { return try await publishedRoutingStops(networkId: networkId, stop: stop) }
        } catch { return [] }

        let cacheKey = routingStopIdsCacheKey(networkId: networkId, stop: stop)
        if let cached = routingStopIdsCache[cacheKey] { return cached }

        var ids = Set(stop.stopIds + [stop.stopId])
        do {
            var query: [String: String] = [
                "network_id": "eq.\(networkId)",
                "stop_name": "eq.\(stop.stopName)",
            ]
            if let city = stop.city, !city.isEmpty {
                query["city"] = "eq.\(city)"
            }
            let rows: [ItineraryStopSearchRow] = try await api.fetch(
                from: "stops",
                query: query,
                select: "stop_id,stop_name,stop_lat,stop_lon,city,network_id",
                limit: 40
            )
            for row in rows { ids.insert(row.stopId) }
        } catch {
            if isRequestCancelled(error) { return Array(ids) }
            print("⚠️ expandStopIdsForRouting:", error)
        }
        let resolved = Array(ids)
        routingStopIdsCache[cacheKey] = resolved
        return resolved
    }

    private static func fetchDirectAndTransfer(
        networkId: String,
        originIds: [String],
        destIds: [String],
        date: String,
        time: String,
        dayOfWeek: Int
    ) async -> (direct: [ItineraryResult], transfer: [ItineraryResult]) {
        do {
            let rows: [UnifiedItineraryRow] = try await api.rpc(
                "find_itineraries_new",
                params: [
                    "p_network_id": networkId,
                    "p_origin_stop_ids": originIds,
                    "p_destination_stop_ids": destIds,
                    "p_date": date,
                    "p_time": time,
                    "p_day_of_week": String(dayOfWeek),
                    "p_max_results": 20,
                ]
            )
            var direct: [ItineraryResult] = []
            var transfer: [ItineraryResult] = []
            var seen = Set<String>()
            for row in rows {
                guard let result = mapUnifiedRow(row) else { continue }
                guard seen.insert(result.id).inserted else { continue }
                switch result.kind {
                case .direct: direct.append(result)
                case .transfer: transfer.append(result)
                default: break
                }
            }
            return (direct, transfer)
        } catch {
            if isRequestCancelled(error) { return ([], []) }
            print("⚠️ find_itineraries_new error:", error)
            return ([], [])
        }
    }

    private static func fetchTransfer2(
        networkId: String,
        originIds: [String],
        destIds: [String],
        date: String,
        time: String,
        dayOfWeek: Int
    ) async -> [ItineraryResult] {
        do {
            let rows: [Transfer2NewRow] = try await api.rpc(
                "find_2t_itineraries_new",
                params: [
                    "p_network_id": networkId,
                    "p_origin_stop_ids": originIds,
                    "p_destination_stop_ids": destIds,
                    "p_date": date,
                    "p_time": time,
                    "p_day_of_week": String(dayOfWeek),
                    "p_max_results": 20,
                ]
            )
            var results: [ItineraryResult] = []
            var seen = Set<String>()
            for row in rows {
                guard let result = mapTransfer2Row(row) else { continue }
                guard seen.insert(result.id).inserted else { continue }
                results.append(result)
            }
            return results
        } catch {
            if isRequestCancelled(error) { return [] }
            // Fail-soft : un timeout (57014) ou autre erreur sur 2-corresp.
            // ne doit pas casser le reste de la recherche.
            print("⚠️ find_2t_itineraries_new error (fail-soft):", error)
            return []
        }
    }

    private static func mapUnifiedRow(_ row: UnifiedItineraryRow) -> ItineraryResult? {
        switch row.kind {
        case "direct":
            guard let routeName = row.seg1RouteName,
                  let segDep = row.seg1DepartureTime,
                  let segArr = row.seg1ArrivalTime
            else { return nil }
            let segment = ItinerarySegment(
                routeId: row.seg1RouteId,
                tripId: row.seg1TripId,
                routeName: routeName,
                routeColor: row.seg1RouteColor,
                routeTextColor: row.seg1RouteTextColor,
                departureTime: segDep,
                arrivalTime: segArr,
                duration: row.seg1Duration,
                headsign: row.seg1Headsign
            )
            return ItineraryResult(
                kind: .direct,
                departureTime: row.departureTime,
                arrivalTime: row.arrivalTime,
                duration: row.totalDuration,
                routeId: row.seg1RouteId,
                routeName: row.seg1RouteName,
                routeColor: row.seg1RouteColor,
                routeTextColor: row.seg1RouteTextColor,
                headsign: row.seg1Headsign,
                segments: [segment],
                transferStop: nil,
                transferStops: [],
                waitTime: nil,
                waitTimes: [],
                intermediateStops: []
            )

        case "transfer":
            guard let seg1Name = row.seg1RouteName,
                  let seg2Name = row.seg2RouteName,
                  let seg1Dep = row.seg1DepartureTime,
                  let seg1Arr = row.seg1ArrivalTime,
                  let seg2Dep = row.seg2DepartureTime,
                  let seg2Arr = row.seg2ArrivalTime,
                  let xferName = row.transfer1StopName
            else { return nil }

            let seg1 = ItinerarySegment(
                routeId: row.seg1RouteId,
                tripId: row.seg1TripId,
                routeName: seg1Name,
                routeColor: row.seg1RouteColor,
                routeTextColor: row.seg1RouteTextColor,
                departureTime: seg1Dep,
                arrivalTime: seg1Arr,
                duration: row.seg1Duration,
                headsign: row.seg1Headsign
            )
            let seg2 = ItinerarySegment(
                routeId: row.seg2RouteId,
                tripId: row.seg2TripId,
                routeName: seg2Name,
                routeColor: row.seg2RouteColor,
                routeTextColor: row.seg2RouteTextColor,
                departureTime: seg2Dep,
                arrivalTime: seg2Arr,
                duration: row.seg2Duration,
                headsign: row.seg2Headsign
            )
            return ItineraryResult(
                kind: .transfer,
                departureTime: row.departureTime,
                arrivalTime: row.arrivalTime,
                duration: row.totalDuration,
                routeId: nil,
                routeName: nil,
                routeColor: nil,
                routeTextColor: nil,
                headsign: nil,
                segments: [seg1, seg2],
                transferStop: ItineraryTransferStop(
                    id: row.transfer1StopId,
                    name: xferName,
                    city: row.transfer1StopCity
                ),
                transferStops: [],
                waitTime: row.wait1,
                waitTimes: [],
                intermediateStops: []
            )

        default:
            return nil
        }
    }

    private static func mapTransfer2Row(_ row: Transfer2NewRow) -> ItineraryResult? {
        let segments: [ItinerarySegment] = [
            ItinerarySegment(routeId: row.seg1RouteId, tripId: row.seg1TripId, routeName: row.seg1RouteName, routeColor: row.seg1RouteColor,
                             routeTextColor: row.seg1RouteTextColor, departureTime: row.seg1DepartureTime,
                             arrivalTime: row.seg1ArrivalTime, duration: row.seg1Duration, headsign: row.seg1Headsign),
            ItinerarySegment(routeId: row.seg2RouteId, tripId: row.seg2TripId, routeName: row.seg2RouteName, routeColor: row.seg2RouteColor,
                             routeTextColor: row.seg2RouteTextColor, departureTime: row.seg2DepartureTime,
                             arrivalTime: row.seg2ArrivalTime, duration: row.seg2Duration, headsign: row.seg2Headsign),
            ItinerarySegment(routeId: row.seg3RouteId, tripId: row.seg3TripId, routeName: row.seg3RouteName, routeColor: row.seg3RouteColor,
                             routeTextColor: row.seg3RouteTextColor, departureTime: row.seg3DepartureTime,
                             arrivalTime: row.seg3ArrivalTime, duration: row.seg3Duration, headsign: row.seg3Headsign),
        ]
        let transfers = [
            ItineraryTransferStop(id: row.transfer1StopId, name: row.transfer1StopName, city: row.transfer1StopCity),
            ItineraryTransferStop(id: row.transfer2StopId, name: row.transfer2StopName, city: row.transfer2StopCity),
        ]
        return ItineraryResult(
            kind: .transfer2,
            departureTime: row.departureTime,
            arrivalTime: row.arrivalTime,
            duration: row.totalDuration,
            routeId: nil,
            routeName: nil,
            routeColor: nil,
            routeTextColor: nil,
            headsign: nil,
            segments: segments,
            transferStop: nil,
            transferStops: transfers,
            waitTime: nil,
            waitTimes: [row.wait1, row.wait2],
            intermediateStops: []
        )
    }

    // MARK: - Published GTFS (never falls back to the old timetable tables)

    enum PublishedError: LocalizedError {
        case searchTooLarge, manualStatusesUnavailable, versionChanged, invalidData
        var errorDescription: String? {
            switch self {
            case .searchTooLarge: return "Cette recherche dépasse la limite du service. Choisissez des arrêts plus précis ou un autre horaire."
            case .manualStatusesUnavailable: return "Les annulations et retards manuels sont indisponibles. Réessayez avant de choisir un trajet."
            case .versionChanged: return "Les horaires ont été mis à jour. Relancez la recherche."
            case .invalidData: return "Les données de cet itinéraire sont incohérentes. Relancez la recherche."
            }
        }
    }

    static func searchStopsChecked(networkId: String, query: String) async throws -> [ItinerarySearchStop] {
        if try await GTFSAppSource.resolve(networkId: networkId) {
            return try await publishedSearchStops(networkId: networkId, query: query)
        }
        return await searchStops(networkId: networkId, query: query)
    }

    private static func publishedSearchStops(networkId: String, query: String) async throws -> [ItinerarySearchStop] {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        guard key.count >= 2 else { return [] }
        let stops = try await GTFSAppDataService.shared.searchStops(networkId: networkId, query: query, mode: "name")
        let rows = stops.compactMap { row -> ItineraryStopSearchRow? in
            guard row.locationType == nil || row.locationType == 0,
                  let name = row.stopName, let latitude = row.stopLat, let longitude = row.stopLon,
                  name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).contains(key) else { return nil }
            return ItineraryStopSearchRow(stopId: row.stopId, stopName: name, stopLat: latitude, stopLon: longitude,
                city: GTFSAppSource.stopCity(networkId: networkId, stopDescription: row.stopDesc), networkId: networkId)
        }
        try Task.checkCancellation()
        return Array(groupNearbyStops(rows).prefix(30))
    }

    private static func publishedRoutingStops(networkId: String, stop: ItinerarySearchStop) async throws -> [String] {
        let catalogue = try await GTFSAppDataService.shared.stops(networkId: networkId)
        let selected = Set(stop.stopIds + [stop.stopId])
        let anchors = catalogue.filter { selected.contains($0.stopId) }
        guard !anchors.isEmpty else { throw PublishedError.invalidData }
        let parents = Set(anchors.compactMap { $0.locationType == 1 ? $0.stopId : $0.parentStation })
        let key = normalizeStopGroupingKey(stop.stopName)
        let ids = catalogue.filter { row in
            if selected.contains(row.stopId) { return true }
            if let parent = row.parentStation, parents.contains(parent) { return true }
            guard row.locationType == nil || row.locationType == 0,
                  let name = row.stopName, let lat = row.stopLat, let lon = row.stopLon else { return false }
            return normalizeStopGroupingKey(name) == key && abs(lat - stop.stopLat) < 0.0025 && abs(lon - stop.stopLon) < 0.0025
        }.map(\.stopId)
        guard !ids.isEmpty, ids.count <= 40 else { throw PublishedError.searchTooLarge }
        return ids
    }

    static func publishedSearch(networkId: String, origin: ItinerarySearchStop, destination: ItinerarySearchStop,
                                date: Date, time: Date) async throws -> [ItineraryResult] {
        async let originIds = publishedRoutingStops(networkId: networkId, stop: origin)
        async let destinationIds = publishedRoutingStops(networkId: networkId, stop: destination)
        return try await publishedItineraries(networkId: networkId, originIds: originIds, destinationIds: destinationIds, date: date, time: time)
    }

    private struct PublishedManualFlags {
        let cancelled: Set<String>
        let delayed: [String: DelayedTrip]
        let suppressions: [ManualStopSuppression]
    }

    private static func publishedManualFlags(networkId: String, day: String) async throws -> PublishedManualFlags {
        do {
            async let cancelled: [CancelledTrip] = api.fetch(from: "cancelled_trips",
                query: ["network_id": "eq.\(networkId)", "cancellation_date": "eq.\(day)"], select: "trip_id,reason")
            async let delayed: [DelayedTrip] = api.fetch(from: "delayed_trips",
                query: ["network_id": "eq.\(networkId)", "delay_date": "eq.\(day)"], select: "trip_id,delay_minutes,reason")
            async let suppressions: [ManualStopSuppression] = api.fetch(from: "manual_stop_suppressions",
                query: ["network_id": "eq.\(networkId)", "date_from": "lte.\(day)", "date_to": "gte.\(day)"],
                select: "id,network_id,trip_id,stop_id,stop_sequence,date_from,date_to,reason,description,affected_stops_names")
            let (cancelledRows, delayedRows, suppressedRows) = try await (cancelled, delayed, suppressions)
            return PublishedManualFlags(cancelled: Set(cancelledRows.map(\.tripId)),
                delayed: delayedRows.dictionaryByTripId(), suppressions: suppressedRows)
        } catch {
            if isRequestCancelled(error) { throw CancellationError() }
            throw PublishedError.manualStatusesUnavailable
        }
    }

    private static func publishedItineraries(networkId: String, originIds: [String], destinationIds: [String],
                                              date: Date, time: Date) async throws -> [ItineraryResult] {
        guard try await GTFSAppSource.resolve(networkId: networkId), let address = Config.gtfsServiceURL,
              let url = URL(string: address) else { throw GTFSAppDataError.disabled }
        let source = GTFSAppDataService.shared
        let manifest = try await source.manifest(networkId: networkId)
        guard let zone = TimeZone(identifier: manifest.timezone) else { throw PublishedError.invalidData }
        var feedCalendar = Calendar(identifier: .gregorian); feedCalendar.timeZone = zone
        var parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        let clock = Calendar.current.dateComponents([.hour, .minute, .second], from: time)
        parts.hour = clock.hour; parts.minute = clock.minute; parts.second = clock.second
        guard let threshold = feedCalendar.date(from: parts),
              let previousDate = Calendar.current.date(byAdding: .day, value: -1, to: date) else { throw PublishedError.invalidData }
        let client = try GTFSPrototypeClient(baseURL: url, requestTimeout: 60)
        var candidates: [GTFSItinerary] = []
        var dayDates: [String: Date] = [:]
        do {
            for serviceDate in [date, previousDate] {
                let day = GTFSAppSource.serviceDateString(on: serviceDate)
                guard let origin = GTFSAppSource.dateFromGTFS("00:00:00", on: serviceDate, timeZone: manifest.timezone) else { throw PublishedError.invalidData }
                let seconds = max(0, Int(threshold.timeIntervalSince(origin)))
                let from = String(format: "%02d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
                let response = try await client.itineraries(networkId: networkId, originStopIds: originIds,
                    destinationStopIds: destinationIds, serviceDate: day, from: from, maxTransfers: 2, limit: 20, version: manifest.version)
                candidates += response.items
                dayDates[day] = serviceDate
            }
        } catch GTFSPrototypeError.http(let status, let code, _) where status == 422 && code == "search_too_large" {
            throw PublishedError.searchTooLarge
        }
        async let routeRows = source.routes(networkId: networkId)
        async let stopRows = source.stops(networkId: networkId)
        let (loadedRoutes, loadedStops) = try await (routeRows, stopRows)
        let routes = Dictionary(loadedRoutes.map { ($0.routeId, $0) }, uniquingKeysWith: { first, _ in first })
        let stops = Dictionary(loadedStops.map { ($0.stopId, $0) }, uniquingKeysWith: { first, _ in first })
        var flags: [String: PublishedManualFlags] = [:]
        for day in Set(candidates.flatMap { $0.segments.map(\.serviceDate) }) {
            flags[day] = try await publishedManualFlags(networkId: networkId, day: day)
        }
        var results: [(Date, ItineraryResult)] = []
        for item in candidates {
            var segments: [ItinerarySegment] = []
            var instants: [(departure: Date, arrival: Date)] = []
            var unavailable = false
            for leg in item.segments {
                guard let day = dayDates[leg.serviceDate], let manual = flags[leg.serviceDate], let route = routes[leg.routeId],
                      stops[leg.fromStopId] != nil, stops[leg.toStopId] != nil,
                      let departure = GTFSAppSource.dateFromGTFS(leg.departureTime, on: day, timeZone: manifest.timezone),
                      let arrival = GTFSAppSource.dateFromGTFS(leg.arrivalTime, on: day, timeZone: manifest.timezone), arrival >= departure else {
                    throw PublishedError.invalidData
                }
                if ItineraryManualRules.rejectsLeg(tripId: leg.tripId, fromStopId: leg.fromStopId, fromSequence: leg.fromSequence,
                    toStopId: leg.toStopId, toSequence: leg.toSequence, cancelledTripIds: manual.cancelled,
                    suppressions: manual.suppressions.map { .init(tripId: $0.tripId, stopId: $0.stopId, sequence: $0.stopSequence) }) {
                    unavailable = true; break
                }
                let delay = manual.delayed[leg.tripId]?.delayMinutes ?? 0
                let actualDeparture = departure.addingTimeInterval(Double(delay * 60))
                let actualArrival = arrival.addingTimeInterval(Double(delay * 60))
                func shifted(_ raw: String) throws -> String {
                    guard let value = GTFSAppSource.secondsFromGTFS(raw) else { throw PublishedError.invalidData }
                    let seconds = max(0, value + delay * 60)
                    return String(format: "%02d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
                }
                segments.append(ItinerarySegment(routeId: leg.routeId, tripId: leg.tripId,
                    routeName: route.routeShortName ?? leg.routeId, routeColor: route.routeColor, routeTextColor: route.routeTextColor,
                    departureTime: try shifted(leg.departureTime), arrivalTime: try shifted(leg.arrivalTime),
                    duration: max(1, Int(actualArrival.timeIntervalSince(actualDeparture) / 60)), headsign: nil,
                    networkId: networkId, sourceVersion: manifest.version, serviceDate: leg.serviceDate,
                    fromStopId: leg.fromStopId, toStopId: leg.toStopId, fromSequence: leg.fromSequence, toSequence: leg.toSequence))
                instants.append((actualDeparture, actualArrival))
            }
            guard !unavailable, let first = segments.first, let last = segments.last,
                  let firstTime = instants.first, let lastTime = instants.last,
                  firstTime.departure >= threshold else { continue }
            var waits: [Int] = [], junctions: [ItineraryTransferStop] = []
            for index in item.transfers.indices {
                let change = item.transfers[index]
                let wait = instants[index + 1].departure.timeIntervalSince(instants[index].arrival)
                if !ItineraryManualRules.permitsConnection(arrival: instants[index].arrival,
                    departure: instants[index + 1].departure, minimumSeconds: change.walkSeconds) { unavailable = true; break }
                waits.append(max(0, Int(wait / 60)))
                let stop = stops[change.toStopId]
                junctions.append(ItineraryTransferStop(id: change.toStopId, name: stop?.stopName ?? change.toStopId,
                    city: GTFSAppSource.stopCity(networkId: networkId, stopDescription: stop?.stopDesc)))
            }
            guard !unavailable else { continue }
            let result = ItineraryResult(kind: segments.count == 1 ? .direct : (segments.count == 2 ? .transfer : .transfer2),
                departureTime: first.departureTime, arrivalTime: last.arrivalTime,
                duration: max(1, Int(lastTime.arrival.timeIntervalSince(firstTime.departure) / 60)),
                routeId: first.routeId, routeName: first.routeName, routeColor: first.routeColor, routeTextColor: first.routeTextColor,
                headsign: first.headsign, segments: segments, transferStop: junctions.first, transferStops: junctions,
                waitTime: waits.first, waitTimes: waits, intermediateStops: [],
                departureDate: firstTime.departure, arrivalDate: lastTime.arrival)
            results.append((lastTime.arrival, result))
        }
        try Task.checkCancellation()
        guard try await source.manifest(networkId: networkId).version == manifest.version else { throw PublishedError.versionChanged }
        return results.sorted { $0.0 < $1.0 }.map(\.1)
    }

    static func buildMapSegmentsChecked(networkId: String, result: ItineraryResult, origin: ItinerarySearchStop,
                                         destination: ItinerarySearchStop) async throws -> ([ItineraryMapSegment], [ItineraryMapStopAnnotation]) {
        if try await GTFSAppSource.resolve(networkId: networkId) {
            return try await publishedMapSegments(networkId: networkId, result: result)
        }
        return await buildMapSegments(networkId: networkId, result: result, origin: origin, destination: destination)
    }

    private static func publishedMapSegments(networkId: String, result: ItineraryResult) async throws -> ([ItineraryMapSegment], [ItineraryMapStopAnnotation]) {
        let source = GTFSAppDataService.shared
        let manifest = try await source.manifest(networkId: networkId)
        var segments: [ItineraryMapSegment] = [], annotations: [ItineraryMapStopAnnotation] = []
        for (index, leg) in result.segments.enumerated() {
            guard leg.networkId == networkId, leg.sourceVersion == manifest.version, let tripId = leg.tripId,
                  let fromSequence = leg.fromSequence, let toSequence = leg.toSequence,
                  let fromStopId = leg.fromStopId, let toStopId = leg.toStopId else { throw PublishedError.versionChanged }
            let all = try await source.tripStopTimes(networkId: networkId, tripId: tripId)
            let stops = all.filter { ($0.stopSequence ?? -1) >= fromSequence && ($0.stopSequence ?? Int.max) <= toSequence }
            guard stops.first?.stopId == fromStopId, stops.last?.stopId == toStopId else { throw PublishedError.invalidData }
            let coordinates = stops.compactMap { row -> CLLocationCoordinate2D? in
                guard let lat = row.stops?.stopLat, let lon = row.stops?.stopLon else { return nil }
                return CLLocationCoordinate2D(latitude: lat, longitude: lon)
            }
            guard let first = coordinates.first, let last = coordinates.last else { throw PublishedError.invalidData }
            let shapes = try await source.tripShapes(networkId: networkId, tripId: tripId)
            let path = shapes.isEmpty ? coordinates : (bestClippedShape(shapes, from: first, to: last) ?? coordinates)
            segments.append(ItineraryMapSegment(id: leg.id, routeName: leg.routeName, color: leg.badgeColor,
                coordinates: path, stopAnnotations: []))
            for (offset, stop) in stops.enumerated() {
                guard let lat = stop.stops?.stopLat, let lon = stop.stops?.stopLon, let id = stop.stopId else { continue }
                let role: ItineraryMapStopAnnotation.Role = index == 0 && offset == 0 ? .origin
                  : index == result.segments.count - 1 && offset == stops.count - 1 ? .destination
                  : offset == 0 || offset == stops.count - 1 ? .transfer : .intermediate
                annotations.append(ItineraryMapStopAnnotation(id: "\(leg.id)|\(stop.stopSequence ?? offset)",
                    name: stop.stops?.stopName ?? id, city: stop.stops?.city, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon), role: role,
                    fromRouteName: role == .transfer ? leg.routeName : nil,
                    fromRouteColor: role == .transfer ? leg.badgeColor : nil,
                    toRouteName: index + 1 < result.segments.count && offset == stops.count - 1 ? result.segments[index + 1].routeName : nil,
                    toRouteColor: index + 1 < result.segments.count && offset == stops.count - 1 ? result.segments[index + 1].badgeColor : nil,
                    alightTime: offset == stops.count - 1 ? leg.arrivalTime : nil,
                    boardTime: offset == 0 ? leg.departureTime : nil))
            }
        }
        guard !segments.isEmpty else { throw PublishedError.invalidData }
        guard try await source.manifest(networkId: networkId).version == manifest.version else { throw PublishedError.versionChanged }
        return (segments, annotations)
    }

    // MARK: - Full search (Itineraries.js calculateItinerary)

    static func calculateItineraries(
        networkId: String,
        origin: ItinerarySearchStop,
        destination: ItinerarySearchStop,
        date: Date,
        time: Date
    ) async -> (direct: [ItineraryResult], transfer: [ItineraryResult], transfer2: [ItineraryResult]) {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                let ids = await resolveRoutingStopIds(networkId: networkId, origin: origin, destination: destination)
                let result = try await publishedItineraries(networkId: networkId, originIds: ids.origin, destinationIds: ids.destination, date: date, time: time)
                return (result.filter { $0.kind == .direct }, result.filter { $0.kind == .transfer }, result.filter { $0.kind == .transfer2 })
            }
        } catch { return ([], [], []) }
        let dateStr = DateFormatter.shortDate.string(from: date)
        let timeHM = DateFormatter.hhmm.string(from: time)
        let rpcTime = reactRpcTime(from: time)
        let dayOfWeek = Calendar.current.component(.weekday, from: date) - 1
        let originIds = origin.stopIds.isEmpty ? [origin.stopId] : origin.stopIds
        let destIds = destination.stopIds.isEmpty ? [destination.stopId] : destination.stopIds

        async let directTask = findDirectRoutes(
            networkId: networkId,
            originIds: originIds,
            destIds: destIds,
            date: dateStr,
            time: timeHM,
            dayOfWeek: dayOfWeek
        )
        async let transferTask = findTransferRoutes(
            networkId: networkId,
            originIds: originIds,
            destIds: destIds,
            date: dateStr,
            time: rpcTime,
            dayOfWeek: dayOfWeek
        )
        async let transfer2Task = findTransfer2Routes(
            networkId: networkId,
            originIds: originIds,
            destIds: destIds,
            date: dateStr,
            time: rpcTime,
            dayOfWeek: dayOfWeek
        )

        let direct = await directTask
        let transferRaw = await transferTask
        let transfer2Raw = await transfer2Task

        let smartTransfers = filterDominatedTransfers(transferRaw, betterResults: direct)
        let smartTransfer2 = filterDominatedTransfer2(transfer2Raw, betterResults: direct + smartTransfers)

        return (direct, smartTransfers, smartTransfer2)
    }

    /// Itineraries.js : `selectedTime + ':00'`
    private static func reactRpcTime(from time: Date) -> String {
        let hm = DateFormatter.hhmm.string(from: time)
        return hm.count == 5 ? "\(hm):00" : DateFormatter.hhmmss.string(from: time)
    }

    // MARK: - Direct routes

    private static func fetchStopTimes(
        stopIds: [String],
        departureAfter: String?,
        select: String
    ) async throws -> [ItineraryStopTimeRow] {
        guard !stopIds.isEmpty else { return [] }
        let uniqueIds = Array(Set(stopIds))
        var rows: [ItineraryStopTimeRow] = []
        rows.reserveCapacity(min(uniqueIds.count * 8, 600))

        var index = uniqueIds.startIndex
        while index < uniqueIds.endIndex {
            let end = uniqueIds.index(index, offsetBy: stopTimesBatchSize, limitedBy: uniqueIds.endIndex) ?? uniqueIds.endIndex
            let chunk = Array(uniqueIds[index..<end])
            let stopIn = chunk.map { "\"\($0)\"" }.joined(separator: ",")
            var query: [String: String] = ["stop_id": "in.(\(stopIn))"]
            if let departureAfter {
                query["departure_time"] = "gte.\(departureAfter)"
            }
            let batch: [ItineraryStopTimeRow] = try await api.fetch(
                from: "stop_times",
                query: query,
                select: select,
                limit: 400
            )
            rows.append(contentsOf: batch)
            index = end
        }
        return rows
    }

    private static func findDirectRoutes(
        networkId: String,
        originIds: [String],
        destIds: [String],
        date: String,
        time: String,
        dayOfWeek: Int
    ) async -> [ItineraryResult] {
        do {
            // Comme bus-connect : filtrer par stop_id uniquement (le réseau est validé via trips).
            let originTimes = try await fetchStopTimes(
                stopIds: originIds,
                departureAfter: time,
                select: "trip_id,stop_id,departure_time,stop_sequence"
            )

            let destTimes = try await fetchStopTimes(
                stopIds: destIds,
                departureAfter: nil,
                select: "trip_id,stop_id,arrival_time,stop_sequence"
            )

            var originMap: [String: ItineraryStopTimeRow] = [:]
            for ot in originTimes {
                if let existing = originMap[ot.tripId] {
                    if ot.stopSequence < existing.stopSequence { originMap[ot.tripId] = ot }
                } else {
                    originMap[ot.tripId] = ot
                }
            }

            struct DirectTrip {
                let tripId: String
                let departureTime: String
                let arrivalTime: String
                let duration: Int
            }

            var directTrips: [DirectTrip] = []
            for dt in destTimes {
                guard let origin = originMap[dt.tripId], origin.stopSequence < dt.stopSequence else { continue }
                directTrips.append(DirectTrip(
                    tripId: dt.tripId,
                    departureTime: origin.departureTime ?? "",
                    arrivalTime: dt.arrivalTime ?? "",
                    duration: ItineraryFormatting.minutesBetween(
                        departure: origin.departureTime ?? "",
                        arrival: dt.arrivalTime ?? ""
                    )
                ))
            }
            guard !directTrips.isEmpty else { return [] }

            let tripIds = Array(Set(directTrips.map(\.tripId))).prefix(100)
            let tripIdIn = tripIds.map { "\"\($0)\"" }.joined(separator: ",")

            let trips: [ItineraryTripRow] = try await api.fetch(
                from: "trips",
                query: [
                    "network_id": "eq.\(networkId)",
                    "trip_id": "in.(\(tripIdIn))",
                ],
                select: "trip_id,trip_headsign,service_id,routes!inner(route_id,route_short_name,route_color,route_text_color,etat)",
                limit: 100
            )

            let activeTrips = trips.filter { trip in
                guard let etat = trip.routes?.etat else { return true }
                return etat == 1
            }
            guard !activeTrips.isEmpty else { return [] }

            let serviceIds = Array(Set(activeTrips.map(\.serviceId)))
            let validServices = try await validServiceIds(
                networkId: networkId,
                serviceIds: serviceIds,
                date: date,
                dayOfWeek: dayOfWeek
            )

            var results: [ItineraryResult] = []
            for dt in directTrips {
                guard let trip = activeTrips.first(where: { $0.tripId == dt.tripId }),
                      validServices.contains(trip.serviceId) else { continue }

                results.append(ItineraryResult(
                    kind: .direct,
                    departureTime: dt.departureTime,
                    arrivalTime: dt.arrivalTime,
                    duration: dt.duration,
                    routeId: trip.routes?.routeId,
                    routeName: trip.routes?.routeShortName,
                    routeColor: trip.routes?.routeColor,
                    routeTextColor: trip.routes?.routeTextColor,
                    headsign: trip.tripHeadsign,
                    segments: [],
                    transferStop: nil,
                    transferStops: [],
                    waitTime: nil,
                    waitTimes: [],
                    intermediateStops: []
                ))
            }

            results.sort { $0.departureTime.localizedStandardCompare($1.departureTime) == .orderedAscending }
            var unique: [ItineraryResult] = []
            var seen = Set<String>()
            for r in results {
                let key = "\(r.routeName ?? "")-\(r.departureTime)-\(r.arrivalTime)"
                if seen.insert(key).inserted { unique.append(r) }
            }
            return Array(unique.prefix(30))
        } catch {
            return []
        }
    }

    // MARK: - Transfer RPC

    private static func findTransferRoutes(
        networkId: String,
        originIds: [String],
        destIds: [String],
        date: String,
        time: String,
        dayOfWeek: Int
    ) async -> [ItineraryResult] {
        do {
            let rows: [TransferItineraryRow] = try await api.rpc(
                "find_itineraries_with_transfer",
                params: [
                    "p_network_id": networkId,
                    "p_origin_stop_ids": originIds,
                    "p_destination_stop_ids": destIds,
                    "p_date": date,
                    "p_time": time,
                    "p_day_of_week": String(dayOfWeek),
                ]
            )

            var seen = Set<String>()
            var results: [ItineraryResult] = []
            for r in rows {
                let key = "\(r.segment1RouteName)-\(r.segment1DepartureTime)-\(r.segment2RouteName)-\(r.segment2DepartureTime)"
                guard seen.insert(key).inserted else { continue }

                let seg1 = ItinerarySegment(
                    routeId: r.segment1RouteId,
                    tripId: nil,
                    routeName: r.segment1RouteName,
                    routeColor: r.segment1RouteColor,
                    routeTextColor: r.segment1RouteTextColor,
                    departureTime: r.segment1DepartureTime,
                    arrivalTime: r.segment1ArrivalTime,
                    duration: r.segment1Duration,
                    headsign: r.segment1Headsign
                )
                let seg2 = ItinerarySegment(
                    routeId: r.segment2RouteId,
                    tripId: nil,
                    routeName: r.segment2RouteName,
                    routeColor: r.segment2RouteColor,
                    routeTextColor: r.segment2RouteTextColor,
                    departureTime: r.segment2DepartureTime,
                    arrivalTime: r.segment2ArrivalTime,
                    duration: r.segment2Duration,
                    headsign: r.segment2Headsign
                )

                results.append(ItineraryResult(
                    kind: .transfer,
                    departureTime: r.segment1DepartureTime,
                    arrivalTime: r.segment2ArrivalTime,
                    duration: r.totalDuration,
                    routeId: nil,
                    routeName: nil,
                    routeColor: nil,
                    routeTextColor: nil,
                    headsign: nil,
                    segments: [seg1, seg2],
                    transferStop: ItineraryTransferStop(
                        id: r.transferStopId,
                        name: r.transferStopName,
                        city: r.transferStopCity
                    ),
                    transferStops: [],
                    waitTime: r.waitTime,
                    waitTimes: [],
                    intermediateStops: []
                ))
            }
            return results
        } catch {
            return []
        }
    }

    private static func findTransfer2Routes(
        networkId: String,
        originIds: [String],
        destIds: [String],
        date: String,
        time: String,
        dayOfWeek: Int
    ) async -> [ItineraryResult] {
        do {
            let rows: [Transfer2ItineraryRow] = try await api.rpc(
                "find_itineraries_2_transfers",
                params: [
                    "p_network_id": networkId,
                    "p_origin_stop_ids": originIds,
                    "p_destination_stop_ids": destIds,
                    "p_date": date,
                    "p_time": time,
                    "p_day_of_week": String(dayOfWeek),
                ]
            )

            var seen = Set<String>()
            var results: [ItineraryResult] = []
            for r in rows {
                let key = "\(r.seg1RouteName)-\(r.seg1Departure)-\(r.transfer1Stop)-\(r.seg2RouteName)-\(r.seg2Departure)-\(r.transfer2Stop)-\(r.seg3RouteName)-\(r.seg3Departure)"
                guard seen.insert(key).inserted else { continue }

                let segments = [
                    ItinerarySegment(routeId: nil, tripId: nil, routeName: r.seg1RouteName, routeColor: r.seg1RouteColor, routeTextColor: nil, departureTime: r.seg1Departure, arrivalTime: r.seg1Arrival, duration: nil, headsign: r.seg1Headsign),
                    ItinerarySegment(routeId: nil, tripId: nil, routeName: r.seg2RouteName, routeColor: r.seg2RouteColor, routeTextColor: nil, departureTime: r.seg2Departure, arrivalTime: r.seg2Arrival, duration: nil, headsign: r.seg2Headsign),
                    ItinerarySegment(routeId: nil, tripId: nil, routeName: r.seg3RouteName, routeColor: r.seg3RouteColor, routeTextColor: nil, departureTime: r.seg3Departure, arrivalTime: r.seg3Arrival, duration: nil, headsign: r.seg3Headsign),
                ]
                let transfers = [
                    ItineraryTransferStop(id: nil, name: r.transfer1Stop, city: r.transfer1City),
                    ItineraryTransferStop(id: nil, name: r.transfer2Stop, city: r.transfer2City),
                ]

                results.append(ItineraryResult(
                    kind: .transfer2,
                    departureTime: r.seg1Departure,
                    arrivalTime: r.seg3Arrival,
                    duration: r.totalDuration,
                    routeId: nil,
                    routeName: nil,
                    routeColor: nil,
                    routeTextColor: nil,
                    headsign: nil,
                    segments: segments,
                    transferStop: nil,
                    transferStops: transfers,
                    waitTime: nil,
                    waitTimes: [r.wait1, r.wait2],
                    intermediateStops: []
                ))
            }
            return results
        } catch {
            return []
        }
    }

    // MARK: - Map geometry (rapide : formes GTFS ou lignes directes)

    private struct MapSegmentPlan {
        let routeName: String
        let routeColor: String?
        let routeId: String?
        let tripId: String?
        let headsign: String?
        let from: ItinerarySearchStop
        let to: ItinerarySearchStop
    }

    static func buildMapSegments(
        networkId: String,
        result: ItineraryResult,
        origin: ItinerarySearchStop,
        destination: ItinerarySearchStop
    ) async -> ([ItineraryMapSegment], [ItineraryMapStopAnnotation]) {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                return try await publishedMapSegments(networkId: networkId, result: result)
            }
        } catch { return ([], []) }
        let plans = await buildSegmentPlans(
            networkId: networkId,
            result: result,
            origin: origin,
            destination: destination
        )

        var mapSegments: [ItineraryMapSegment] = []
        var annotations: [ItineraryMapStopAnnotation] = [
            ItineraryMapStopAnnotation(id: "origin", name: origin.stopName, city: origin.city, coordinate: origin.coordinate, role: .origin),
            ItineraryMapStopAnnotation(id: "destination", name: destination.stopName, city: destination.city, coordinate: destination.coordinate, role: .destination),
        ]

        for (index, plan) in plans.enumerated() {
            let resolvedRouteId: String?
            if let id = plan.routeId {
                resolvedRouteId = id
            } else {
                resolvedRouteId = await resolveRouteId(for: plan.routeName, networkId: networkId)
            }
            let coordinates = await segmentCoordinates(
                networkId: networkId,
                routeId: resolvedRouteId,
                tripId: plan.tripId,
                routeName: plan.routeName,
                headsign: plan.headsign,
                from: plan.from,
                to: plan.to
            )
            let color = (Color(hex: plan.routeColor ?? "") ?? .blue).darken(by: 0.16)
            mapSegments.append(ItineraryMapSegment(
                id: "seg-\(index)",
                routeName: plan.routeName,
                color: color,
                coordinates: coordinates,
                stopAnnotations: []
            ))

            if let resolvedRouteId {
                let intermediate = await intermediateStopsAlongPath(
                    networkId: networkId,
                    routeId: resolvedRouteId,
                    from: plan.from,
                    to: plan.to,
                    path: coordinates
                )
                for stop in intermediate where !annotations.contains(where: { $0.id == stop.id }) {
                    annotations.append(stop)
                }
            }
        }

        for index in 1..<plans.count {
            let xferStop = plans[index].from
            let incoming = plans[index - 1]
            let outgoing = plans[index]
            guard !isSameStop(xferStop, origin), !isSameStop(xferStop, destination) else { continue }
            guard index - 1 < result.segments.count, index < result.segments.count else { continue }

            let incomingSegment = result.segments[index - 1]
            let outgoingSegment = result.segments[index]
            let incomingColor = (Color(hex: incoming.routeColor ?? "") ?? .blue).darken(by: 0.16)
            let outgoingColor = (Color(hex: outgoing.routeColor ?? "") ?? .blue).darken(by: 0.16)
            annotations.append(ItineraryMapStopAnnotation(
                id: "xfer-\(index)-\(xferStop.stopId)",
                name: xferStop.stopName,
                city: xferStop.city,
                coordinate: xferStop.coordinate,
                role: .transfer,
                fromRouteName: incoming.routeName,
                fromRouteColor: incomingColor,
                toRouteName: outgoing.routeName,
                toRouteColor: outgoingColor,
                alightTime: incomingSegment.arrivalTime,
                boardTime: outgoingSegment.departureTime
            ))
        }

        return (mapSegments, annotations)
    }

    private static func buildSegmentPlans(
        networkId: String,
        result: ItineraryResult,
        origin: ItinerarySearchStop,
        destination: ItinerarySearchStop
    ) async -> [MapSegmentPlan] {
        switch result.kind {
        case .direct:
            if let segment = result.segments.first {
                return [
                    MapSegmentPlan(
                        routeName: segment.routeName,
                        routeColor: segment.routeColor,
                        routeId: segment.routeId,
                        tripId: segment.tripId,
                        headsign: segment.headsign,
                        from: origin,
                        to: destination
                    ),
                ]
            }
            return [
                MapSegmentPlan(
                    routeName: result.routeName ?? "",
                    routeColor: result.routeColor,
                    routeId: result.routeId,
                    tripId: nil,
                    headsign: result.headsign,
                    from: origin,
                    to: destination
                ),
            ]
        case .transfer, .transfer2:
            guard result.segments.count >= 2 else { break }
            var junctions = await resolveJunctionStops(
                networkId: networkId,
                result: result
            )
            if junctions.count != result.segments.count - 1 {
                junctions = syntheticJunctions(
                    result: result,
                    origin: origin,
                    destination: destination,
                    resolved: junctions
                )
            }
            var stops: [ItinerarySearchStop] = [origin]
            stops.append(contentsOf: junctions)
            stops.append(destination)
            stops = dedupeConsecutiveStops(stops)

            guard stops.count >= 2, stops.count - 1 == result.segments.count else { break }

            return zip(result.segments, zip(stops.dropLast(), stops.dropFirst())).map { segment, endpoints in
                MapSegmentPlan(
                    routeName: segment.routeName,
                    routeColor: segment.routeColor,
                    routeId: segment.routeId,
                    tripId: segment.tripId,
                    headsign: segment.headsign,
                    from: endpoints.0,
                    to: endpoints.1
                )
            }
        }

        return [
            MapSegmentPlan(
                routeName: result.routeName ?? result.segments.first?.routeName ?? "Trajet",
                routeColor: result.routeColor ?? result.segments.first?.routeColor,
                routeId: result.routeId ?? result.segments.first?.routeId,
                tripId: result.segments.first?.tripId,
                headsign: result.headsign ?? result.segments.first?.headsign,
                from: origin,
                to: destination
            ),
        ]
    }

    private static func resolveJunctionStops(
        networkId: String,
        result: ItineraryResult
    ) async -> [ItinerarySearchStop] {
        switch result.kind {
        case .transfer:
            guard let transfer = result.transferStop else { return [] }
            if let stop = await resolveTransferStopFlexible(networkId: networkId, transfer: transfer) {
                return [stop]
            }
            return []
        case .transfer2:
            var resolved: [ItinerarySearchStop] = []
            for transfer in result.transferStops {
                guard let stop = await resolveTransferStopFlexible(networkId: networkId, transfer: transfer) else {
                    return []
                }
                resolved.append(stop)
            }
            return resolved
        default:
            return []
        }
    }

    private static func resolveTransferStopFlexible(
        networkId: String,
        transfer: ItineraryTransferStop
    ) async -> ItinerarySearchStop? {
        if let stop = await resolveTransferStop(networkId: networkId, transfer: transfer) {
            return stop
        }
        return await resolveTransferStop(networkId: networkId, name: transfer.name, city: transfer.city)
    }

    private static func dedupeConsecutiveStops(_ stops: [ItinerarySearchStop]) -> [ItinerarySearchStop] {
        var deduped: [ItinerarySearchStop] = []
        for stop in stops {
            if let last = deduped.last, isSameStop(last, stop) { continue }
            deduped.append(stop)
        }
        return deduped
    }

    private static func syntheticJunctions(
        result: ItineraryResult,
        origin: ItinerarySearchStop,
        destination: ItinerarySearchStop,
        resolved: [ItinerarySearchStop]
    ) -> [ItinerarySearchStop] {
        let needed = max(0, result.segments.count - 1)
        guard needed > 0 else { return [] }
        if resolved.count == needed { return resolved }

        let transferNames: [String]
        switch result.kind {
        case .transfer:
            transferNames = [result.transferStop?.name ?? "Correspondance"]
        case .transfer2:
            transferNames = result.transferStops.map(\.name)
        default:
            return resolved
        }

        var junctions = resolved
        while junctions.count < needed {
            let index = junctions.count
            let name = index < transferNames.count ? transferNames[index] : "Correspondance \(index + 1)"
            let from = junctions.last ?? origin
            let to = destination
            let fraction = Double(index + 1) / Double(needed + 1)
            let city: String?
            if result.kind == .transfer2, index < result.transferStops.count {
                city = result.transferStops[index].city
            } else {
                city = result.transferStop?.city
            }
            junctions.append(
                ItinerarySearchStop(
                    stopId: "synthetic-xfer-\(index)",
                    stopName: name,
                    stopLat: from.stopLat + (to.stopLat - from.stopLat) * fraction,
                    stopLon: from.stopLon + (to.stopLon - from.stopLon) * fraction,
                    city: city,
                    networkId: origin.networkId,
                    stopIds: ["synthetic-xfer-\(index)"]
                )
            )
        }
        return Array(junctions.prefix(needed))
    }

    private static func isSameStop(_ a: ItinerarySearchStop, _ b: ItinerarySearchStop) -> Bool {
        if a.stopId == b.stopId { return true }
        if !Set(a.stopIds).isDisjoint(with: Set(b.stopIds)) { return true }
        let locA = CLLocation(latitude: a.stopLat, longitude: a.stopLon)
        let locB = CLLocation(latitude: b.stopLat, longitude: b.stopLon)
        return locA.distance(from: locB) < 80
    }

    private static func isSyntheticMapStop(_ stop: ItinerarySearchStop) -> Bool {
        stop.stopId.hasPrefix("synthetic-")
    }

    private static func segmentCoordinates(
        networkId: String,
        routeId: String?,
        tripId: String?,
        routeName: String,
        headsign: String?,
        from: ItinerarySearchStop,
        to: ItinerarySearchStop
    ) async -> [CLLocationCoordinate2D] {
        var resolvedId = routeId
        if resolvedId == nil {
            resolvedId = await resolveRouteId(for: routeName, networkId: networkId)
        }
        guard let resolvedId else {
            return [from.coordinate, to.coordinate]
        }

        let shapes = await shapesForItinerarySegment(
            networkId: networkId,
            routeId: resolvedId,
            tripId: tripId,
            headsign: headsign
        )
        guard !shapes.isEmpty else {
            return [from.coordinate, to.coordinate]
        }

        // 1) Shape GTFS exacte du trip (shape_id) + ordre stop_times — comme RouteMapView
        if !isSyntheticMapStop(from), !isSyntheticMapStop(to),
           let resolvedTripId = await resolveTripId(
               networkId: networkId,
               routeId: resolvedId,
               tripId: tripId,
               headsign: headsign
           ),
           let tripPath = await shapeFromTripStopSequence(
               networkId: networkId,
               tripId: resolvedTripId,
               shapes: shapes,
               from: from,
               to: to
           ) {
            return finalizeSegmentPath(tripPath, from: from.coordinate, to: to.coordinate)
        }

        let orderedShapes = await orderShapesForSegment(
            networkId: networkId,
            routeId: resolvedId,
            headsign: headsign,
            shapes: shapes,
            from: from,
            to: to
        )

        // 2) Repli : arrêts de la ligne + shapes route
        if !isSyntheticMapStop(from), !isSyntheticMapStop(to),
           let viaSequence = await shapeFromStopSequence(
               networkId: networkId,
               routeId: resolvedId,
               from: from,
               to: to,
               shapes: orderedShapes
           ) {
            return finalizeSegmentPath(viaSequence, from: from.coordinate, to: to.coordinate)
        }

        if let clipped = bestClippedShape(orderedShapes, from: from.coordinate, to: to.coordinate) {
            return finalizeSegmentPath(clipped, from: from.coordinate, to: to.coordinate)
        }

        return [from.coordinate, to.coordinate]
    }

    /// Shapes GTFS : priorité au `shape_id` du trip (tracé officiel), sinon toutes les shapes de la route.
    private static func shapesForItinerarySegment(
        networkId: String,
        routeId: String,
        tripId: String?,
        headsign: String?
    ) async -> [[CLLocationCoordinate2D]] {
        if let resolvedTripId = await resolveTripId(
            networkId: networkId,
            routeId: routeId,
            tripId: tripId,
            headsign: headsign
        ) {
            let cacheKey = "\(networkId)|trip|\(resolvedTripId)"
            if let cached = tripShapeCache[cacheKey] { return cached }
            let shapes = await api.fetchTripShape(networkId: networkId, tripId: resolvedTripId)
            if !shapes.isEmpty {
                tripShapeCache[cacheKey] = shapes
                return shapes
            }
        }
        return await cachedRouteShapes(networkId: networkId, routeId: routeId) ?? []
    }

    private static func normalizeHeadsign(_ value: String) -> String {
        value.folding(options: .diacriticInsensitive, locale: nil)
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func resolveTripId(
        networkId: String,
        routeId: String,
        tripId: String?,
        headsign: String?
    ) async -> String? {
        let explicit = tripId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !explicit.isEmpty { return explicit }

        let cacheKey = "\(networkId)|\(routeId)|\(headsign ?? "")"
        if let cached = tripIdByRouteHeadsignCache[cacheKey] {
            return cached.isEmpty ? nil : cached
        }

        struct TripRow: Decodable {
            let tripId: String
            let tripHeadsign: String?
            let shapeId: String?

            enum CodingKeys: String, CodingKey {
                case tripId = "trip_id"
                case tripHeadsign = "trip_headsign"
                case shapeId = "shape_id"
            }
        }

        let trips: [TripRow] = (try? await api.fetch(
            from: "trips",
            query: [
                "network_id": "eq.\(networkId)",
                "route_id": "eq.\(routeId)",
            ],
            select: "trip_id,trip_headsign,shape_id",
            limit: 250
        )) ?? []

        let target = normalizeHeadsign(headsign ?? "")
        let match: TripRow?
        if !target.isEmpty {
            match = trips.first { row in
                guard let shapeId = row.shapeId, !shapeId.isEmpty else { return false }
                let candidate = normalizeHeadsign(row.tripHeadsign ?? "")
                return candidate == target
                    || candidate.contains(target)
                    || target.contains(candidate)
            }
        } else {
            match = nil
        }

        let fallback = match
            ?? trips.first { ($0.shapeId ?? "").isEmpty == false }
        let tripId = fallback?.tripId ?? ""
        tripIdByRouteHeadsignCache[cacheKey] = tripId
        return tripId.isEmpty ? nil : tripId
    }

    /// Tracé le long de la shape GTFS du trip, entre deux arrêts (ordre stop_times).
    private static func shapeFromTripStopSequence(
        networkId: String,
        tripId: String,
        shapes: [[CLLocationCoordinate2D]],
        from: ItinerarySearchStop,
        to: ItinerarySearchStop
    ) async -> [CLLocationCoordinate2D]? {
        guard let shape = shapes.first(where: { $0.count >= 2 }) else { return nil }

        let rows = await api.fetchTripStopTimes(networkId: networkId, tripId: tripId)
        guard rows.count >= 2 else { return nil }

        let fromIds = Set(from.stopIds + [from.stopId])
        let toIds = Set(to.stopIds + [to.stopId])

        var bestStart: Int?
        var bestEnd: Int?
        var bestSpan = Int.max

        for (index, row) in rows.enumerated() {
            guard let stopId = row.stopId, fromIds.contains(stopId) else { continue }
            for (endIndex, endRow) in rows.enumerated() {
                guard let endStopId = endRow.stopId,
                      toIds.contains(endStopId),
                      endRow.sequence > row.sequence else { continue }
                let span = endRow.sequence - row.sequence
                if span < bestSpan {
                    bestSpan = span
                    bestStart = index
                    bestEnd = endIndex
                }
            }
        }

        guard let start = bestStart, let end = bestEnd, start < end else { return nil }

        let segmentRows = Array(rows[start...end])
        let mapStops: [MapStopItem] = segmentRows.compactMap { row in
            guard let stopId = row.stopId,
                  let lat = row.lat,
                  let lon = row.lon else { return nil }
            return MapStopItem(
                stopId: stopId,
                stopName: row.stopName,
                city: row.city,
                stopLat: lat,
                stopLon: lon,
                stopSequence: row.sequence
            )
        }
        guard mapStops.count >= 2 else { return nil }

        return stitchShapeAlongTrip(shape, stops: mapStops)
    }

    /// Assemble la shape GTFS du trip entre arrêts consécutifs (polyline ouverte, sens stop_times).
    private static func stitchShapeAlongTrip(
        _ shape: [CLLocationCoordinate2D],
        stops: [MapStopItem]
    ) -> [CLLocationCoordinate2D]? {
        guard shape.count >= 2, stops.count >= 2 else { return nil }
        var merged: [CLLocationCoordinate2D] = []

        for index in 0..<(stops.count - 1) {
            let from = stopCoordinate(stops[index])
            let to = stopCoordinate(stops[index + 1])
            let start = projectOnPolyline(from, shape: shape)
            let end = projectOnPolyline(to, shape: shape)
            let leg = extractShapeSection(shape, from: start, to: end)
            guard leg.count >= 2 else { continue }
            appendPolyline(&merged, leg)
        }

        return merged.count >= 2 ? merged : nil
    }

    /// Trie les shapes : celle qui colle le mieux aux extrémités (et au sens du trip) en premier.
    private static func orderShapesForSegment(
        networkId: String,
        routeId: String,
        headsign: String?,
        shapes: [[CLLocationCoordinate2D]],
        from: ItinerarySearchStop,
        to: ItinerarySearchStop
    ) async -> [[CLLocationCoordinate2D]] {
        let stops = (try? await api.fetchRouteAllStops(
            networkId: networkId,
            routeId: routeId,
            preferAll: false
        )) ?? []
        let normalizedHeadsign = headsign?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""

        return shapes.sorted { lhs, rhs in
            shapeSortScore(
                lhs,
                from: from,
                to: to,
                stops: stops,
                headsign: normalizedHeadsign
            ) < shapeSortScore(
                rhs,
                from: from,
                to: to,
                stops: stops,
                headsign: normalizedHeadsign
            )
        }
    }

    private static func shapeSortScore(
        _ shape: [CLLocationCoordinate2D],
        from: ItinerarySearchStop,
        to: ItinerarySearchStop,
        stops: [MapStopItem],
        headsign: String
    ) -> Double {
        guard shape.count >= 2 else { return .greatestFiniteMagnitude }
        let start = projectOnPolyline(from.coordinate, shape: shape)
        let end = projectOnPolyline(to.coordinate, shape: shape)
        var score = projectionDistanceMeters(from.coordinate, to: start)
            + projectionDistanceMeters(to.coordinate, to: end)

        if let clip = clipShapeAlongPolyline(shape, from: from.coordinate, to: to.coordinate) {
            let direct = max(coordinateDistanceMeters(from.coordinate, to.coordinate), 1)
            let length = polylineLengthMeters(clip)
            if length > direct * 4 {
                score += (length - direct * 4) * 0.4
            }
        } else {
            score += 5000
        }

        if !headsign.isEmpty, !stops.isEmpty,
           let first = stops.first?.stopName.lowercased(),
           let last = stops.last?.stopName.lowercased() {
            let reversed = extractShapeSection(shape, from: end, to: start)
            let forward = extractShapeSection(shape, from: start, to: end)
            let forwardLen = polylineLengthMeters(forward)
            let reverseLen = polylineLengthMeters(reversed)
            let headsignMatchesForward = headsign.contains(first) || first.contains(headsign)
            let headsignMatchesReverse = headsign.contains(last) || last.contains(headsign)
            if headsignMatchesForward, reverseLen < forwardLen * 0.85 {
                score += 800
            }
            if headsignMatchesReverse, forwardLen < reverseLen * 0.85 {
                score += 800
            }
        }

        return score
    }

    private static func finalizeSegmentPath(
        _ path: [CLLocationCoordinate2D],
        from: CLLocationCoordinate2D,
        to: CLLocationCoordinate2D
    ) -> [CLLocationCoordinate2D] {
        sanitizePath(path, from: from, to: to)
    }

    /// Nettoie les sauts isolés sans jeter toute la shape GTFS.
    private static func sanitizePath(
        _ path: [CLLocationCoordinate2D],
        from: CLLocationCoordinate2D,
        to: CLLocationCoordinate2D
    ) -> [CLLocationCoordinate2D] {
        guard path.count >= 2 else { return [from, to] }
        let direct = max(coordinateDistanceMeters(from, to), 1)
        let maxJump = max(900, direct * 4.5)
        let trimmed = trimPathSpikes(path, maxJumpMeters: maxJump)

        let total = polylineLengthMeters(trimmed)
        if total > direct * 12 + 2500, trimmed.count < 4 {
            return [from, to]
        }
        return trimmed.count >= 2 ? trimmed : [from, to]
    }

    private static func trimPathSpikes(
        _ path: [CLLocationCoordinate2D],
        maxJumpMeters: Double
    ) -> [CLLocationCoordinate2D] {
        guard path.count >= 3 else { return path }
        var result = [path[0]]
        for index in 1..<path.count {
            let point = path[index]
            let jump = coordinateDistanceMeters(result.last!, point)
            let isLast = index == path.count - 1
            if jump > maxJumpMeters, !isLast { continue }
            result.append(point)
        }
        return result.count >= 2 ? result : path
    }

    private static func shapeFromStopSequence(
        networkId: String,
        routeId: String,
        from: ItinerarySearchStop,
        to: ItinerarySearchStop,
        shapes: [[CLLocationCoordinate2D]]
    ) async -> [CLLocationCoordinate2D]? {
        if let clip = await shapeFromStopSequence(
            networkId: networkId,
            routeId: routeId,
            from: from,
            to: to,
            shapes: shapes,
            preferAll: false
        ) {
            return clip
        }
        return await shapeFromStopSequence(
            networkId: networkId,
            routeId: routeId,
            from: from,
            to: to,
            shapes: shapes,
            preferAll: true
        )
    }

    private static func shapeFromStopSequence(
        networkId: String,
        routeId: String,
        from: ItinerarySearchStop,
        to: ItinerarySearchStop,
        shapes: [[CLLocationCoordinate2D]],
        preferAll: Bool
    ) async -> [CLLocationCoordinate2D]? {
        let stops = (try? await api.fetchRouteAllStops(
            networkId: networkId,
            routeId: routeId,
            preferAll: preferAll
        )) ?? []
        guard stops.count >= 2 else { return nil }

        let fromIds = Set(from.stopIds + [from.stopId])
        let toIds = Set(to.stopIds + [to.stopId])
        let fromIndices = stops.indices.filter { fromIds.contains(stops[$0].stopId) }
        let toIndices = stops.indices.filter { toIds.contains(stops[$0].stopId) }
        guard !fromIndices.isEmpty, !toIndices.isEmpty else { return nil }

        var bestPair: (Int, Int)?
        var bestSpan = Int.max
        for fromIdx in fromIndices {
            for toIdx in toIndices where fromIdx < toIdx {
                let span = toIdx - fromIdx
                if span < bestSpan {
                    bestSpan = span
                    bestPair = (fromIdx, toIdx)
                }
            }
        }

        guard let (startIdx, endIdx) = bestPair else { return nil }
        let segmentStops = Array(stops[startIdx...endIdx])
        guard segmentStops.count >= 2 else { return nil }

        if let stitched = stitchShapeAlongStops(shapes, stops: segmentStops) {
            return stitched
        }

        let startCoord = CLLocationCoordinate2D(
            latitude: segmentStops.first!.stopLat,
            longitude: segmentStops.first!.stopLon
        )
        let endCoord = CLLocationCoordinate2D(
            latitude: segmentStops.last!.stopLat,
            longitude: segmentStops.last!.stopLon
        )
        return bestClippedShape(shapes, from: startCoord, to: endCoord)
    }

    /// Reconstruit le tracé réel en suivant la shape GTFS d'arrêt en arrêt (sens du voyage).
    private static func stitchShapeAlongStops(
        _ shapes: [[CLLocationCoordinate2D]],
        stops: [MapStopItem]
    ) -> [CLLocationCoordinate2D]? {
        guard stops.count >= 2 else { return nil }

        for shape in shapes where shape.count >= 2 {
            var merged: [CLLocationCoordinate2D] = []
            var previousEnd: ShapeProjection?

            for index in 0..<(stops.count - 1) {
                let from = stopCoordinate(stops[index])
                let to = stopCoordinate(stops[index + 1])
                guard let leg = clipShapeLeg(
                    shape,
                    from: from,
                    to: to,
                    continueFrom: previousEnd
                ) else { continue }
                appendPolyline(&merged, leg)
                previousEnd = projectOnPolyline(to, shape: shape)
            }

            if merged.count >= 2 {
                return merged
            }
        }

        return nil
    }

    private static func stopCoordinate(_ stop: MapStopItem) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: stop.stopLat, longitude: stop.stopLon)
    }

    private static func appendPolyline(
        _ merged: inout [CLLocationCoordinate2D],
        _ part: [CLLocationCoordinate2D]
    ) {
        guard !part.isEmpty else { return }
        if merged.isEmpty {
            merged.append(contentsOf: part)
            return
        }
        merged.append(contentsOf: part.dropFirst())
    }

    /// Un tronçon entre deux arrêts consécutifs (suit le sens du trajet, pas l'arc le plus court).
    private static func clipShapeLeg(
        _ shape: [CLLocationCoordinate2D],
        from: CLLocationCoordinate2D,
        to: CLLocationCoordinate2D,
        continueFrom: ShapeProjection?
    ) -> [CLLocationCoordinate2D]? {
        guard shape.count >= 2 else { return nil }
        let start = projectOnPolyline(from, shape: shape)
        let end = projectOnPolyline(to, shape: shape)
        let forward = extractShapeSection(shape, from: start, to: end)
        guard forward.count >= 2 else { return nil }

        guard isLikelyClosedLoop(shape) else { return forward }

        let reverse = extractShapeSection(shape, from: end, to: start)
        let reversePath = Array(reverse.reversed())
        guard reversePath.count >= 2 else { return forward }

        if let continueFrom {
            let forwardStart = shapePosition(start)
            let reverseStart = shapePosition(projectOnPolyline(from, shape: shape))
            let prev = shapePosition(continueFrom)
            let forwardGap = forwardDelta(from: prev, to: forwardStart, shapeCount: shape.count)
            let reverseGap = forwardDelta(from: prev, to: reverseStart, shapeCount: shape.count)
            if forwardGap < reverseGap {
                return pickLegArc(forward: forward, reverse: reversePath, direct: coordinateDistanceMeters(from, to))
            }
            return pickLegArc(forward: reversePath, reverse: forward, direct: coordinateDistanceMeters(from, to))
        }

        return pickLegArc(forward: forward, reverse: reversePath, direct: coordinateDistanceMeters(from, to))
    }

    private static func forwardDelta(from prev: Double, to next: Double, shapeCount: Int) -> Double {
        let span = Double(max(shapeCount - 1, 1))
        let raw = next - prev
        if raw >= 0 { return raw }
        return raw + span
    }

    /// Choisit l'arc qui ressemble à un trajet bus (pas un raccourci géométrique sur une boucle).
    private static func pickLegArc(
        forward: [CLLocationCoordinate2D],
        reverse: [CLLocationCoordinate2D],
        direct: Double
    ) -> [CLLocationCoordinate2D] {
        let safeDirect = max(direct, 1)
        let forwardLen = polylineLengthMeters(forward)
        let reverseLen = polylineLengthMeters(reverse)

        func roadLike(_ length: Double) -> Bool {
            length >= safeDirect * 0.75 && length <= safeDirect * 7
        }

        let forwardOk = roadLike(forwardLen)
        let reverseOk = roadLike(reverseLen)
        if forwardOk, !reverseOk { return forward }
        if reverseOk, !forwardOk { return reverse }

        if forwardOk, reverseOk {
            let target = safeDirect * 1.35
            let forwardScore = abs(forwardLen - target)
            let reverseScore = abs(reverseLen - target)
            return forwardScore <= reverseScore ? forward : reverse
        }

        return forwardLen >= reverseLen ? forward : reverse
    }

    private static func coordinateDistanceMeters(
        _ a: CLLocationCoordinate2D,
        _ b: CLLocationCoordinate2D
    ) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    private static func intermediateStopsAlongPath(
        networkId: String,
        routeId: String,
        from: ItinerarySearchStop,
        to: ItinerarySearchStop,
        path: [CLLocationCoordinate2D]
    ) async -> [ItineraryMapStopAnnotation] {
        guard path.count >= 2 else { return [] }
        let stops = (try? await api.fetchRouteAllStops(networkId: networkId, routeId: routeId)) ?? []
        guard !stops.isEmpty else { return [] }

        let start = projectOnPolyline(from.coordinate, shape: path)
        let end = projectOnPolyline(to.coordinate, shape: path)
        let lo = min(shapePosition(start), shapePosition(end)) + 0.02
        let hi = max(shapePosition(start), shapePosition(end)) - 0.02

        var excluded = Set(from.stopIds + to.stopIds)
        var results: [ItineraryMapStopAnnotation] = []

        for stop in stops {
            guard !excluded.contains(stop.stopId) else { continue }
            let coordinate = CLLocationCoordinate2D(latitude: stop.stopLat, longitude: stop.stopLon)
            let projection = projectOnPolyline(coordinate, shape: path)
            let position = shapePosition(projection)
            guard position > lo, position < hi else { continue }

            let dist = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
                .distance(from: CLLocation(
                    latitude: projection.coordinate.latitude,
                    longitude: projection.coordinate.longitude
                ))
            guard dist < 120 else { continue }

            excluded.insert(stop.stopId)
            results.append(ItineraryMapStopAnnotation(
                id: "stop-\(routeId)-\(stop.stopId)",
                name: stop.stopName,
                city: stop.city,
                coordinate: coordinate,
                role: .intermediate
            ))
        }
        return results
    }

    private static func shapePosition(_ projection: ShapeProjection) -> Double {
        Double(projection.index) + projection.t
    }

    private static func projectionDistanceMeters(
        _ point: CLLocationCoordinate2D,
        to projection: ShapeProjection
    ) -> Double {
        CLLocation(latitude: point.latitude, longitude: point.longitude)
            .distance(from: CLLocation(
                latitude: projection.coordinate.latitude,
                longitude: projection.coordinate.longitude
            ))
    }

    private static func isLikelyClosedLoop(_ shape: [CLLocationCoordinate2D]) -> Bool {
        guard shape.count >= 12,
              let first = shape.first,
              let last = shape.last else { return false }
        return coordinateDistanceMeters(first, last) < 450
    }

    /// Découpe la shape GTFS entre deux points (arc cohérent avec un trajet bus).
    private static func clipShapeAlongPolyline(
        _ shape: [CLLocationCoordinate2D],
        from: CLLocationCoordinate2D,
        to: CLLocationCoordinate2D
    ) -> [CLLocationCoordinate2D]? {
        guard shape.count >= 2 else { return nil }
        let start = projectOnPolyline(from, shape: shape)
        let end = projectOnPolyline(to, shape: shape)
        let endpointDistance = projectionDistanceMeters(from, to: start)
            + projectionDistanceMeters(to, to: end)
        guard endpointDistance < 600 else { return nil }

        let forward = extractShapeSection(shape, from: start, to: end)
        guard forward.count >= 2 else { return nil }

        guard isLikelyClosedLoop(shape) else { return forward }

        let reverse = extractShapeSection(shape, from: end, to: start)
        let reversePath = Array(reverse.reversed())
        guard reversePath.count >= 2 else { return forward }

        return pickLegArc(
            forward: forward,
            reverse: reversePath,
            direct: coordinateDistanceMeters(from, to)
        )
    }

    private static func bestClippedShape(
        _ shapes: [[CLLocationCoordinate2D]],
        from: CLLocationCoordinate2D,
        to: CLLocationCoordinate2D
    ) -> [CLLocationCoordinate2D]? {
        let direct = max(coordinateDistanceMeters(from, to), 1)
        var best: [CLLocationCoordinate2D]?
        var bestScore = Double.greatestFiniteMagnitude

        for shape in shapes where shape.count >= 2 {
            guard let clipped = clipShapeAlongPolyline(shape, from: from, to: to) else { continue }
            let start = projectOnPolyline(from, shape: shape)
            let end = projectOnPolyline(to, shape: shape)
            let endpointDistance = projectionDistanceMeters(from, to: start)
                + projectionDistanceMeters(to, to: end)
            let length = polylineLengthMeters(clipped)

            var detourPenalty = 0.0
            if direct > 100, length > direct * 3.5 {
                detourPenalty = (length - direct * 3.5) * 1.2
            }

            let score = endpointDistance * 2.0 + abs(length - direct) * 0.06 + detourPenalty
            if score < bestScore {
                bestScore = score
                best = clipped
            }
        }

        return best
    }

    private static func polylineLengthMeters(_ coords: [CLLocationCoordinate2D]) -> Double {
        guard coords.count >= 2 else { return 0 }
        var total = 0.0
        for index in 1..<coords.count {
            total += CLLocation(latitude: coords[index - 1].latitude, longitude: coords[index - 1].longitude)
                .distance(from: CLLocation(latitude: coords[index].latitude, longitude: coords[index].longitude))
        }
        return total
    }

    private static func clipShape(
        _ shape: [CLLocationCoordinate2D],
        from: CLLocationCoordinate2D,
        to: CLLocationCoordinate2D
    ) -> [CLLocationCoordinate2D] {
        clipShapeAlongPolyline(shape, from: from, to: to) ?? [from, to]
    }

    private struct ShapeProjection {
        let index: Int
        let t: Double
        let coordinate: CLLocationCoordinate2D
    }

    private static func projectOnPolyline(
        _ point: CLLocationCoordinate2D,
        shape: [CLLocationCoordinate2D]
    ) -> ShapeProjection {
        var best = ShapeProjection(index: 0, t: 0, coordinate: shape[0])
        var bestDist = Double.greatestFiniteMagnitude
        guard shape.count >= 2 else { return best }

        for index in 0..<(shape.count - 1) {
            let a = shape[index]
            let b = shape[index + 1]
            let abx = b.longitude - a.longitude
            let aby = b.latitude - a.latitude
            let apx = point.longitude - a.longitude
            let apy = point.latitude - a.latitude
            let ab2 = abx * abx + aby * aby
            var t = ab2 == 0 ? 0 : (apx * abx + apy * aby) / ab2
            t = max(0, min(1, t))
            let projected = CLLocationCoordinate2D(
                latitude: a.latitude + t * aby,
                longitude: a.longitude + t * abx
            )
            let dist = CLLocation(latitude: point.latitude, longitude: point.longitude)
                .distance(from: CLLocation(latitude: projected.latitude, longitude: projected.longitude))
            if dist < bestDist {
                bestDist = dist
                best = ShapeProjection(index: index, t: t, coordinate: projected)
            }
        }
        return best
    }

    private static func extractShapeSection(
        _ shape: [CLLocationCoordinate2D],
        from start: ShapeProjection,
        to end: ShapeProjection
    ) -> [CLLocationCoordinate2D] {
        var from = start
        var to = end
        if from.index > to.index || (from.index == to.index && from.t > to.t) {
            swap(&from, &to)
        }

        var coords = [from.coordinate]
        if from.index == to.index {
            if from.t < to.t { coords.append(to.coordinate) }
            return coords
        }

        let startNext = from.index + 1
        if startNext <= to.index {
            coords.append(contentsOf: shape[startNext...to.index])
        }
        coords.append(to.coordinate)
        return coords
    }

    private static func cachedRouteShapes(networkId: String, routeId: String) async -> [[CLLocationCoordinate2D]]? {
        let key = "\(networkId)|\(routeId)"
        if let cached = routeShapeCache[key] { return cached }
        guard let shapes = try? await api.fetchRouteShapes(networkId: networkId, routeId: routeId), !shapes.isEmpty else {
            return nil
        }
        routeShapeCache[key] = shapes
        return shapes
    }

    private static func resolveRouteId(for routeName: String, networkId: String) async -> String? {
        let trimmed = routeName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let key = "\(networkId)|\(trimmed)"
        if let cached = routeIdCache[key] { return cached }

        if let routes: [BusRoute] = try? await api.fetch(
            from: "routes",
            query: [
                "network_id": "eq.\(networkId)",
                "route_short_name": "eq.\(trimmed)",
            ],
            select: "route_id",
            limit: 1
        ), let routeId = routes.first?.routeId {
            routeIdCache[key] = routeId
            return routeId
        }

        if let pattern = makePostgrestIlikePattern(trimmed),
           let routes: [BusRoute] = try? await api.fetch(
            from: "routes",
            query: [
                "network_id": "eq.\(networkId)",
                "route_short_name": "ilike.\(pattern)",
            ],
            select: "route_id,route_short_name",
            limit: 5
           ) {
            let match = routes.first(where: { $0.routeShortName == trimmed })
                ?? routes.first(where: {
                    ($0.routeShortName ?? "").localizedCaseInsensitiveCompare(trimmed) == .orderedSame
                })
                ?? routes.first
            if let routeId = match?.routeId {
                routeIdCache[key] = routeId
                return routeId
            }
        }

        return nil
    }

    private static func resolveTransferStop(networkId: String, transfer: ItineraryTransferStop) async -> ItinerarySearchStop? {
        if let stopId = transfer.id, !stopId.isEmpty,
           let stop = await resolveStopById(networkId: networkId, stopId: stopId) {
            return stop
        }
        return await resolveTransferStop(networkId: networkId, name: transfer.name, city: transfer.city)
    }

    private static func resolveStopById(networkId: String, stopId: String) async -> ItinerarySearchStop? {
        let cacheKey = "\(networkId)|id|\(stopId)"
        if let cached = transferStopCache[cacheKey] { return cached }
        do {
            let rows: [ItineraryStopGeoRow] = try await api.fetch(
                from: "stops",
                query: [
                    "network_id": "eq.\(networkId)",
                    "stop_id": "eq.\(stopId)",
                ],
                select: "stop_id,stop_name,stop_lat,stop_lon,city",
                limit: 1
            )
            guard let row = rows.first else { return nil }
            var stop = ItinerarySearchStop(
                stopId: row.stopId,
                stopName: row.stopName,
                stopLat: row.stopLat,
                stopLon: row.stopLon,
                city: row.city,
                networkId: row.networkId ?? networkId,
                stopIds: [row.stopId]
            )
            let expandedIds = await expandStopIdsForRouting(networkId: networkId, stop: stop)
            stop.stopIds = expandedIds
            transferStopCache[cacheKey] = stop
            return stop
        } catch {
            return nil
        }
    }

    private static func resolveTransferStop(networkId: String, name: String, city: String?) async -> ItinerarySearchStop? {
        let cacheKey = "\(networkId)|\(name)|\(city ?? "")"
        if let cached = transferStopCache[cacheKey] { return cached }
        do {
            let rows: [ItineraryStopGeoRow] = try await api.fetch(
                from: "stops",
                query: [
                    "network_id": "eq.\(networkId)",
                    "stop_name": "eq.\(name)",
                ],
                select: "stop_id,stop_name,stop_lat,stop_lon,city,network_id",
                limit: 5
            )
            let match = rows.first { ($0.city ?? "") == (city ?? "") } ?? rows.first
            if let row = match {
                let stop = ItinerarySearchStop(
                    stopId: row.stopId,
                    stopName: row.stopName,
                    stopLat: row.stopLat,
                    stopLon: row.stopLon,
                    city: row.city,
                    networkId: row.networkId ?? networkId,
                    stopIds: [row.stopId]
                )
                transferStopCache[cacheKey] = stop
                return stop
            }

            if let pattern = makePostgrestIlikePattern(name) {
                let fuzzyRows: [ItineraryStopGeoRow] = try await api.fetch(
                    from: "stops",
                    query: [
                        "network_id": "eq.\(networkId)",
                        "stop_name": "ilike.\(pattern)",
                    ],
                    select: "stop_id,stop_name,stop_lat,stop_lon,city,network_id",
                    limit: 8
                )
                let fuzzyMatch = fuzzyRows.first { ($0.city ?? "") == (city ?? "") }
                    ?? fuzzyRows.first(where: { $0.stopName.localizedCaseInsensitiveCompare(name) == .orderedSame })
                    ?? fuzzyRows.first
                if let row = fuzzyMatch {
                    let stop = ItinerarySearchStop(
                        stopId: row.stopId,
                        stopName: row.stopName,
                        stopLat: row.stopLat,
                        stopLon: row.stopLon,
                        city: row.city,
                        networkId: row.networkId ?? networkId,
                        stopIds: [row.stopId]
                    )
                    transferStopCache[cacheKey] = stop
                    return stop
                }
            }
            return nil
        } catch {
            return nil
        }
    }

    // MARK: - Calendar

    private static func validServiceIds(
        networkId: String,
        serviceIds: [String],
        date: String,
        dayOfWeek: Int
    ) async throws -> Set<String> {
        guard let searchDate = DateFormatter.shortDate.date(from: date) else { return [] }
        let gtfsDate = DateFormatter.yyyyMMdd.string(from: searchDate)
        let dayStart = Calendar.current.startOfDay(for: searchDate)

        let serviceIn = serviceIds.map { "\"\($0)\"" }.joined(separator: ",")
        async let calendars: [ItineraryCalendarRow] = api.fetch(
            from: "calendar",
            query: [
                "network_id": "eq.\(networkId)",
                "service_id": "in.(\(serviceIn))",
            ]
        )
        async let calendarDates: [ItineraryCalendarDateRow] = api.fetch(
            from: "calendar_dates",
            query: [
                "network_id": "eq.\(networkId)",
                "service_id": "in.(\(serviceIn))",
            ]
        )

        let (cals, dates) = try await (calendars, calendarDates)
        var valid = Set<String>()
        let dayKeys = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        let dayKey = dayKeys[dayOfWeek]

        for cal in cals {
            guard let start = parseGtfsDate(cal.startDate),
                  let end = parseGtfsDate(cal.endDate),
                  dayStart >= start, dayStart <= end else { continue }
            if cal.isActive(dayKey: dayKey) { valid.insert(cal.serviceId) }
        }

        for cd in dates where calendarDateMatches(cd.date, isoDate: date, gtfsDate: gtfsDate) {
            if cd.exceptionType == 2 {
                valid.remove(cd.serviceId)
            } else if cd.exceptionType == 1 {
                valid.insert(cd.serviceId)
            }
        }
        return valid
    }

    private static func parseGtfsDate(_ raw: String) -> Date? {
        let compact = raw.replacingOccurrences(of: "-", with: "")
        guard compact.count == 8,
              let year = Int(compact.prefix(4)),
              let month = Int(compact.dropFirst(4).prefix(2)),
              let day = Int(compact.suffix(2)) else { return nil }
        return Calendar.current.date(from: DateComponents(year: year, month: month, day: day))
    }

    private static func calendarDateMatches(_ raw: String, isoDate: String, gtfsDate: String) -> Bool {
        if raw.hasPrefix(isoDate) || raw == isoDate { return true }
        let compact = raw.replacingOccurrences(of: "-", with: "")
        return compact.prefix(8) == gtfsDate
    }

    // MARK: - Filtering helpers

    private static func filterDominatedTransfers(_ transfers: [ItineraryResult], betterResults: [ItineraryResult]) -> [ItineraryResult] {
        transfers.filter { transfer in
            !betterResults.contains { better in
                better.departureTime <= transfer.departureTime && better.arrivalTime <= transfer.arrivalTime
            }
        }
    }

    private static func filterDominatedTransfer2(_ transfers: [ItineraryResult], betterResults: [ItineraryResult]) -> [ItineraryResult] {
        var notDominated: [ItineraryResult] = []
        var dominated: [ItineraryResult] = []

        for t2 in transfers {
            let dominatedByBetter = betterResults.contains { better in
                better.departureTime <= t2.departureTime && better.arrivalTime <= t2.arrivalTime
            }
            if dominatedByBetter { dominated.append(t2) } else { notDominated.append(t2) }
        }

        var seenCombos = Set(notDominated.map { $0.segments.map(\.routeName).joined(separator: "-") })
        var extras: [ItineraryResult] = []
        for t2 in dominated {
            let combo = t2.segments.map(\.routeName).joined(separator: "-")
            if !seenCombos.contains(combo) {
                seenCombos.insert(combo)
                extras.append(t2)
                if extras.count >= 5 { break }
            }
        }
        return notDominated + extras
    }

    private static func makePostgrestIlikePattern(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let blocked = "*%_\\(),"
        s = String(s.map { blocked.contains($0) ? " " : $0 })
        let collapsed = s.split(whereSeparator: \.isWhitespace).filter { !$0.isEmpty }.joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return "*\(collapsed)*"
    }
}

// MARK: - DTOs

private struct ItineraryStopTimeRow: Decodable {
    let tripId: String
    let stopId: String
    let departureTime: String?
    let arrivalTime: String?
    let stopSequence: Int

    enum CodingKeys: String, CodingKey {
        case tripId = "trip_id"
        case stopId = "stop_id"
        case departureTime = "departure_time"
        case arrivalTime = "arrival_time"
        case stopSequence = "stop_sequence"
    }
}

private struct ItineraryTripRow: Decodable {
    let tripId: String
    let tripHeadsign: String?
    let serviceId: String
    let routes: ItineraryRouteEmbed?

    enum CodingKeys: String, CodingKey {
        case tripId = "trip_id"
        case tripHeadsign = "trip_headsign"
        case serviceId = "service_id"
        case routes
    }
}

private struct ItineraryRouteEmbed: Decodable {
    let routeId: String
    let routeShortName: String?
    let routeColor: String?
    let routeTextColor: String?
    let etat: Int?

    enum CodingKeys: String, CodingKey {
        case routeId = "route_id"
        case routeShortName = "route_short_name"
        case routeColor = "route_color"
        case routeTextColor = "route_text_color"
        case etat
    }
}

private struct TransferItineraryRow: Decodable {
    let segment1RouteId: String
    let segment1RouteName: String
    let segment1RouteColor: String?
    let segment1RouteTextColor: String?
    let segment1DepartureTime: String
    let segment1ArrivalTime: String
    let segment1Duration: Int
    let segment1Headsign: String?
    let transferStopId: String
    let transferStopName: String
    let transferStopCity: String?
    let segment2RouteId: String
    let segment2RouteName: String
    let segment2RouteColor: String?
    let segment2RouteTextColor: String?
    let segment2DepartureTime: String
    let segment2ArrivalTime: String
    let segment2Duration: Int
    let segment2Headsign: String?
    let waitTime: Int
    let totalDuration: Int
}

private struct Transfer2ItineraryRow: Decodable {
    let seg1RouteName: String
    let seg1RouteColor: String?
    let seg1Departure: String
    let seg1Arrival: String
    let seg1Headsign: String?
    let transfer1Stop: String
    let transfer1City: String?
    let seg2RouteName: String
    let seg2RouteColor: String?
    let seg2Departure: String
    let seg2Arrival: String
    let seg2Headsign: String?
    let transfer2Stop: String
    let transfer2City: String?
    let seg3RouteName: String
    let seg3RouteColor: String?
    let seg3Departure: String
    let seg3Arrival: String
    let seg3Headsign: String?
    let totalDuration: Int
    let wait1: Int
    let wait2: Int
}

private struct ItineraryCalendarRow: Decodable {
    let serviceId: String
    let startDate: String
    let endDate: String
    let sunday: Bool?
    let monday: Bool?
    let tuesday: Bool?
    let wednesday: Bool?
    let thursday: Bool?
    let friday: Bool?
    let saturday: Bool?

    enum CodingKeys: String, CodingKey {
        case serviceId = "service_id"
        case startDate = "start_date"
        case endDate = "end_date"
        case sunday, monday, tuesday, wednesday, thursday, friday, saturday
    }

    func isActive(dayKey: String) -> Bool {
        switch dayKey {
        case "sunday": return sunday == true
        case "monday": return monday == true
        case "tuesday": return tuesday == true
        case "wednesday": return wednesday == true
        case "thursday": return thursday == true
        case "friday": return friday == true
        case "saturday": return saturday == true
        default: return false
        }
    }
}

private struct ItineraryCalendarDateRow: Decodable {
    let serviceId: String
    let date: String
    let exceptionType: Int

    enum CodingKeys: String, CodingKey {
        case serviceId = "service_id"
        case date
        case exceptionType = "exception_type"
    }
}

struct ItineraryStopGeoRow: Decodable {
    let stopId: String
    let stopName: String
    let stopLat: Double
    let stopLon: Double
    let city: String?
    let networkId: String?

    enum CodingKeys: String, CodingKey {
        case stopId = "stop_id"
        case stopName = "stop_name"
        case stopLat = "stop_lat"
        case stopLon = "stop_lon"
        case city
        case networkId = "network_id"
    }
}

private struct ItineraryStopSearchRow: Decodable {
    let stopId: String
    let stopName: String
    let stopLat: Double
    let stopLon: Double
    let city: String?
    let networkId: String
}

// MARK: - Unified RPC rows (find_itineraries_new / find_2t_itineraries_new)

/// Lignes renvoyées par `find_itineraries_new` (direct + 1 corresp.).
private struct UnifiedItineraryRow: Decodable {
    let kind: String
    let departureTime: String
    let arrivalTime: String
    let totalDuration: Int

    let seg1RouteId: String?
    let seg1RouteName: String?
    let seg1RouteColor: String?
    let seg1RouteTextColor: String?
    let seg1DepartureTime: String?
    let seg1ArrivalTime: String?
    let seg1Duration: Int?
    let seg1Headsign: String?
    let seg1TripId: String?

    let transfer1StopId: String?
    let transfer1StopName: String?
    let transfer1StopCity: String?
    let wait1: Int?

    let seg2RouteId: String?
    let seg2RouteName: String?
    let seg2RouteColor: String?
    let seg2RouteTextColor: String?
    let seg2DepartureTime: String?
    let seg2ArrivalTime: String?
    let seg2Duration: Int?
    let seg2Headsign: String?
    let seg2TripId: String?
}

/// Lignes renvoyées par `find_2t_itineraries_new` (2 correspondances).
private struct Transfer2NewRow: Decodable {
    let departureTime: String
    let arrivalTime: String
    let totalDuration: Int

    let seg1RouteId: String?
    let seg1RouteName: String
    let seg1RouteColor: String?
    let seg1RouteTextColor: String?
    let seg1DepartureTime: String
    let seg1ArrivalTime: String
    let seg1Duration: Int?
    let seg1Headsign: String?
    let seg1TripId: String?

    let transfer1StopId: String?
    let transfer1StopName: String
    let transfer1StopCity: String?
    let wait1: Int

    let seg2RouteId: String?
    let seg2RouteName: String
    let seg2RouteColor: String?
    let seg2RouteTextColor: String?
    let seg2DepartureTime: String
    let seg2ArrivalTime: String
    let seg2Duration: Int?
    let seg2Headsign: String?
    let seg2TripId: String?

    let transfer2StopId: String?
    let transfer2StopName: String
    let transfer2StopCity: String?
    let wait2: Int

    let seg3RouteId: String?
    let seg3RouteName: String
    let seg3RouteColor: String?
    let seg3RouteTextColor: String?
    let seg3DepartureTime: String
    let seg3ArrivalTime: String
    let seg3Duration: Int?
    let seg3Headsign: String?
    let seg3TripId: String?
}

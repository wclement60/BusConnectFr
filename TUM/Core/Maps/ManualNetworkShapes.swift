import Foundation
import CoreLocation

/// Tracés GTFS absents en base (ex. réseau KEOL Amiens) — fichier GeoJSON embarqué, comme bus-connect `public/data/keol-shapes.json`.
enum ManualNetworkShapes {
    private static let keolNetworkIds: Set<String> = ["KEOL", "keol", "ami-amiens"]
    private static let resourceName = "keol-shapes"
    private static let lock = NSLock()
    private static var shapesByShortName: [String: [[CLLocationCoordinate2D]]]?

    static func usesManualShapes(networkId: String) -> Bool {
        let normalized = networkId.trimmingCharacters(in: .whitespacesAndNewlines)
        return keolNetworkIds.contains(normalized) || keolNetworkIds.contains(normalized.lowercased())
    }

    /// Toutes les directions d'une ligne (match sur `route_short_name`, insensible à la casse).
    static func routeShapes(networkId: String, routeShortName: String?) -> [[CLLocationCoordinate2D]] {
        guard usesManualShapes(networkId: networkId) else { return [] }
        let key = normalizedShortName(routeShortName)
        guard !key.isEmpty else { return [] }
        return loadIndex()[key] ?? []
    }

    private static func normalizedShortName(_ value: String?) -> String {
        value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased() ?? ""
    }

    private static func loadIndex() -> [String: [[CLLocationCoordinate2D]]] {
        lock.lock()
        defer { lock.unlock() }
        if let shapesByShortName { return shapesByShortName }

        guard let url = Bundle.main.url(forResource: resourceName, withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let features = root["features"] as? [[String: Any]] else {
            shapesByShortName = [:]
            return [:]
        }

        var grouped: [String: [[CLLocationCoordinate2D]]] = [:]
        for feature in features {
            guard let geometry = feature["geometry"] as? [String: Any],
                  (geometry["type"] as? String) == "LineString",
                  let rawCoords = geometry["coordinates"] as? [[Any]],
                  let properties = feature["properties"] as? [String: Any],
                  let shortName = properties["route_short_name"] as? String else { continue }

            let key = normalizedShortName(shortName)
            guard !key.isEmpty else { continue }

            var points: [CLLocationCoordinate2D] = []
            points.reserveCapacity(rawCoords.count)
            for pair in rawCoords {
                guard pair.count >= 2,
                      let lon = numericValue(pair[0]),
                      let lat = numericValue(pair[1]) else { continue }
                points.append(CLLocationCoordinate2D(latitude: lat, longitude: lon))
            }
            guard points.count >= 2 else { continue }
            grouped[key, default: []].append(points)
        }

        shapesByShortName = grouped
        return grouped
    }

    private static func numericValue(_ value: Any) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        return nil
    }
}

// MARK: - Génération Mapbox (réseau ILE / Ilévia, comme bus-connect)

/// Génération de tracés via Mapbox Directions quand les shapes GTFS sont absents.
enum RouteShapeGenerator {
    private static let mapboxToken = "pk.eyJ1Ijoid2VpYmVsY2xlbWVudDYwIiwiYSI6ImNtMm9yZ3JpaDA4OGQybHIxcTBibHk4NXQifQ.iUZ4I9uI1lIWgamjWnDIYg"
    private static let maxWaypoints = 25
    private static let cacheDuration: TimeInterval = 60 * 60
    private static let lock = NSLock()
    private static var cache: [String: (shapes: [[CLLocationCoordinate2D]], timestamp: Date)] = [:]

    static func usesGeneratedShapes(networkId: String) -> Bool {
        networkId.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "ILE"
    }

    static func generateShapesForRoute(networkId: String, routeId: String) async -> [[CLLocationCoordinate2D]] {
        #if WIDGET_EXTENSION
        return []
        #else
        let cacheKey = "\(networkId)|\(routeId)"
        if let cached = cachedShapes(for: cacheKey) { return cached }

        let tripIds = await SupabaseService.shared.fetchRepresentativeTripIdsPerDirection(
            networkId: networkId,
            routeId: routeId
        )
        guard !tripIds.isEmpty else { return [] }

        var polylines: [[CLLocationCoordinate2D]] = []
        for tripId in tripIds {
            let stops = await SupabaseService.shared.fetchTripStopTimes(
                networkId: networkId,
                tripId: tripId,
                routeId: routeId
            )
            let coords = stops.compactMap { row -> CLLocationCoordinate2D? in
                guard let lat = row.lat, let lon = row.lon else { return nil }
                return CLLocationCoordinate2D(latitude: lat, longitude: lon)
            }
            guard coords.count >= 2 else { continue }

            let generated = await generateFromCoordinates(coords)
            polylines.append(generated.count >= 2 ? generated : coords)
        }

        if !polylines.isEmpty {
            storeCache(polylines, for: cacheKey)
        }
        return polylines
        #endif
    }

    /// Retour au dépôt hors GTFS : seule une géométrie routière reçue est affichée.
    /// La clé ne dépend pas du GPS du bus pour éviter un appel à chaque position.
    static func generateDepotLeg(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D
    ) async -> [CLLocationCoordinate2D] {
        guard [origin, destination].allSatisfy({
            CLLocationCoordinate2DIsValid($0) && $0.latitude.isFinite && $0.longitude.isFinite
        }) else { return [] }
        #if WIDGET_EXTENSION
        return []
        #else
        let key = "depot|\(origin.latitude),\(origin.longitude)|\(destination.latitude),\(destination.longitude)"
        if let cached = cachedShapes(for: key) { return cached.first ?? [] }
        let coordinates = await fetchMapboxRoute(for: [origin, destination])
        guard !Task.isCancelled, coordinates.count >= 2,
              coordinates.allSatisfy({ CLLocationCoordinate2DIsValid($0) }) else { return [] }
        storeCache([coordinates], for: key)
        return coordinates
        #endif
    }

    static func generateFromCoordinates(_ coordinates: [CLLocationCoordinate2D]) async -> [CLLocationCoordinate2D] {
        #if WIDGET_EXTENSION
        return coordinates
        #else
        let valid = coordinates.filter {
            CLLocationCoordinate2DIsValid($0)
                && abs($0.latitude) <= 90
                && abs($0.longitude) <= 180
        }
        guard valid.count >= 2 else { return valid }

        var allCoordinates: [CLLocationCoordinate2D] = []
        var index = 0
        while index < valid.count - 1 {
            let end = min(index + maxWaypoints, valid.count)
            let batch = Array(valid[index..<end])
            index += maxWaypoints - 1
            guard batch.count >= 2 else { continue }

            let batchCoords = await fetchMapboxRoute(for: batch)
            if batchCoords.isEmpty {
                allCoordinates.append(contentsOf: batch)
                continue
            }

            if let last = allCoordinates.last, let first = batchCoords.first,
               last.latitude == first.latitude, last.longitude == first.longitude {
                allCoordinates.append(contentsOf: batchCoords.dropFirst())
            } else {
                allCoordinates.append(contentsOf: batchCoords)
            }

            if index < valid.count - 1 {
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }

        return allCoordinates.count >= 2 ? allCoordinates : valid
        #endif
    }

    #if !WIDGET_EXTENSION
    private static func fetchMapboxRoute(for batch: [CLLocationCoordinate2D]) async -> [CLLocationCoordinate2D] {
        let path = batch
            .map { "\($0.longitude),\($0.latitude)" }
            .joined(separator: ";")
        guard let url = URL(string: "https://api.mapbox.com/directions/v5/mapbox/driving/\(path)?geometries=geojson&overview=full&access_token=\(mapboxToken)")
        else { return [] }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let routes = json["routes"] as? [[String: Any]],
              let first = routes.first,
              let geometry = first["geometry"] as? [String: Any],
              let rawCoords = geometry["coordinates"] as? [[Double]]
        else { return [] }

        let coords = rawCoords.compactMap { pair -> CLLocationCoordinate2D? in
            guard pair.count >= 2 else { return nil }
            return CLLocationCoordinate2D(latitude: pair[1], longitude: pair[0])
        }
        return coords.count >= 2 ? coords : []
    }

    private static func cachedShapes(for key: String) -> [[CLLocationCoordinate2D]]? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = cache[key],
              Date().timeIntervalSince(entry.timestamp) < cacheDuration else {
            return nil
        }
        return entry.shapes
    }

    private static func storeCache(_ shapes: [[CLLocationCoordinate2D]], for key: String) {
        lock.lock()
        cache[key] = (shapes, Date())
        lock.unlock()
    }
    #endif
}

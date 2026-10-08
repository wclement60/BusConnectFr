import Foundation

struct FavoriteTripCitywayRealtimeCall: Hashable {
    let journeyID: Int
    /// Convention GTFS (0/1), à partir du sens Cityway demandé (1/2).
    let directionId: Int
    let stopID: Int
    let stopName: String
    let stopOrder: Int
    let aimedDate: Date
    let expectedDate: Date?
    let isCancelled: Bool?
}

struct FavoriteTripCitywayRealtimeBatch {
    /// Réception des prévisions HTTP, distincte d'une mesure GPS de l'opérateur.
    let fetchedAt: Date
    let callsByJourney: [Int: [FavoriteTripCitywayRealtimeCall]]

    /// Identité de course exacte. Une boucle impose un passage unique ; en
    /// absence d'identifiants d'arrêt, seuls nom ET horaire théorique exacts
    /// permettent de reconnaître un passage. Aucun voisin n'est utilisé.
    func call(journeyID: Int, stopIDs: Set<Int>, stopOrder: Int?, aimedDate: Date?, stopName: String) -> FavoriteTripCitywayRealtimeCall? {
        let rows = callsByJourney[journeyID] ?? []
        var matching: [FavoriteTripCitywayRealtimeCall]
        if !stopIDs.isEmpty {
            matching = rows.filter { stopIDs.contains($0.stopID) }
            if matching.count == 1 { return matching.first }
            if let stopOrder { matching = matching.filter { $0.stopOrder == stopOrder } }
            if matching.count == 1 { return matching.first }
            if let aimedDate { matching = matching.filter { abs($0.aimedDate.timeIntervalSince(aimedDate)) < 1 } }
        } else {
            let name = Self.normalizedName(stopName)
            guard !name.isEmpty, let aimedDate else { return nil }
            matching = rows.filter {
                Self.normalizedName($0.stopName) == name && abs($0.aimedDate.timeIntervalSince(aimedDate)) < 1
            }
            if matching.count > 1, let stopOrder { matching = matching.filter { $0.stopOrder == stopOrder } }
        }
        return matching.count == 1 ? matching.first : nil
    }

    private static func normalizedName(_ raw: String) -> String {
        raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

enum FavoriteTripRealtimeError: Error {
    case unsupported, http(Int), invalidResponse, ambiguousIdentity
}

/// Lecture ponctuelle des prévisions SAE Cityway, également disponibles sans
/// position GPS. L'écran pilote la fréquence et la fenêtre utile des requêtes.
actor FavoriteTripRealtimeService {
    static let shared = FavoriteTripRealtimeService()

    private struct Key: Hashable {
        let network: String
        let route: String
        let day: String
    }
    private let session: URLSession
    private var cache: [Key: FavoriteTripCitywayRealtimeBatch] = [:]
    private var inFlight: [Key: Task<FavoriteTripCitywayRealtimeBatch, Error>] = [:]
    private let ttl: TimeInterval = 30

    init(session: URLSession = .shared) { self.session = session }

    func citywayPredictions(route: BusRoute, date: Date) async throws -> FavoriteTripCitywayRealtimeBatch {
        // IDFM forecasts use the separate PRIM provider. Never send its
        // identities to the Cityway realtime or GTFS mapping services.
        guard !IDFMTransportSource.matches(route.networkId) else {
            throw FavoriteTripRealtimeError.unsupported
        }
        let key = Key(network: route.networkId, route: route.routeId, day: FavoriteTripCreationClock.dayKey(date))
        if let cached = cache[key], Date().timeIntervalSince(cached.fetchedAt) < ttl { return cached }
        if let pending = inFlight[key] { return try await pending.value }
        let day = FavoriteTripCreationClock.calendar.startOfDay(for: date)
        let task = Task { try await self.fetch(route: route, date: day) }
        inFlight[key] = task
        do {
            let result = try await task.value
            inFlight[key] = nil
            cache[key] = result
            while cache.count > 8, let oldest = cache.min(by: { $0.value.fetchedAt < $1.value.fetchedAt })?.key {
                cache[oldest] = nil
            }
            return result
        } catch {
            inFlight[key] = nil
            throw error
        }
    }

    private func fetch(route: BusRoute, date: Date) async throws -> FavoriteTripCitywayRealtimeBatch {
        guard let line = await CitywaySDHLineResolver.resolve(
            networkId: route.networkId, routeShortName: route.routeShortName ?? route.routeId, routeId: route.routeId
        ) else { throw FavoriteTripRealtimeError.unsupported }
        // L'instant du début garantit que deux réponses lentes ne rajeunissent
        // pas artificiellement les premières prévisions reçues.
        let fetchedAt = Date()
        let calls = try await withThrowingTaskGroup(of: [FavoriteTripCitywayRealtimeCall].self) { group in
            for direction in [1, 2] {
                group.addTask {
                    let url = try Self.url(baseURL: line.baseURL, lineID: line.lineId, direction: direction, date: date)
                    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
                    request.setValue("application/json", forHTTPHeaderField: "Accept")
                    let (data, response) = try await self.session.data(for: request)
                    guard let http = response as? HTTPURLResponse else { throw FavoriteTripRealtimeError.invalidResponse }
                    guard (200..<300).contains(http.statusCode) else { throw FavoriteTripRealtimeError.http(http.statusCode) }
                    if let rawAge = http.value(forHTTPHeaderField: "Age"), let age = Double(rawAge), age > 120 {
                        throw FavoriteTripRealtimeError.invalidResponse
                    }
                    return try Self.parse(data: data, directionId: direction - 1, serviceDate: date)
                }
            }
            var all: [FavoriteTripCitywayRealtimeCall] = []
            for try await response in group { all.append(contentsOf: response) }
            return all
        }
        let grouped = Dictionary(grouping: calls, by: \.journeyID)
        guard grouped.values.allSatisfy({ Set($0.map(\.directionId)).count == 1 }) else {
            throw FavoriteTripRealtimeError.ambiguousIdentity
        }
        return FavoriteTripCitywayRealtimeBatch(fetchedAt: fetchedAt, callsByJourney: grouped.mapValues { $0.sorted { $0.stopOrder < $1.stopOrder } })
    }

    static func url(baseURL: String, lineID: Int, direction: Int, date: Date) throws -> URL {
        var components = URLComponents(url: try FavoriteTripCreationService.citywayURL(
            baseURL: baseURL, lineID: lineID, direction: direction, date: date
        ), resolvingAgainstBaseURL: false)!
        components.queryItems = components.queryItems?.map {
            $0.name == "realTime" ? URLQueryItem(name: "realTime", value: "true") : $0
        }
        guard let url = components.url else { throw FavoriteTripRealtimeError.invalidResponse }
        return url
    }

    static func parse(data: Data, directionId: Int, serviceDate: Date) throws -> [FavoriteTripCitywayRealtimeCall] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["stopHours"] as? [[String: Any]] else { throw FavoriteTripRealtimeError.invalidResponse }
        var calls: [Int: [Int: FavoriteTripCitywayRealtimeCall]] = [:]
        for (index, row) in rows.enumerated() {
            guard let stop = row["stop"] as? [String: Any],
                  let stopID = integer(stop["id"]) ?? integer(stop["logicalId"]), stopID > 0 else { continue }
            let order = integer(row["order"]) ?? index + 1
            for hour in row["hours"] as? [[String: Any]] ?? [] {
                guard let destination = hour["destination"] as? [String: Any],
                      let journey = integer(destination["vehicleJourneyId"]) ?? integer(destination["id"]), journey > 0,
                      let aimedText = hour["dateTime"] as? String,
                      let aimed = FavoriteTripCreationClock.parseLocalISO(aimedText),
                      FavoriteTripCreationClock.serviceTime(aimed, on: serviceDate) != nil else { continue }
                let predictedText = hour["realDateTime"] as? String ?? hour["realDatetime"] as? String
                let predicted = predictedText.flatMap(FavoriteTripCreationClock.parseLocalISO)
                let expected = predicted.flatMap { abs($0.timeIntervalSince(aimed)) <= 120 * 60 ? $0 : nil }
                let cancelled = ["isCanceled", "isCancelled", "canceled", "cancelled"].compactMap { flag(hour[$0]) }
                let call = FavoriteTripCitywayRealtimeCall(
                    journeyID: journey, directionId: directionId, stopID: stopID, stopName: stop["name"] as? String ?? "",
                    stopOrder: order, aimedDate: aimed, expectedDate: expected,
                    isCancelled: cancelled.isEmpty ? nil : cancelled.contains(true)
                )
                if let previous = calls[journey]?[order], previous != call { throw FavoriteTripRealtimeError.ambiguousIdentity }
                calls[journey, default: [:]][order] = call
            }
        }
        return calls.values.flatMap { $0.values }.sorted { $0.journeyID == $1.journeyID ? $0.stopOrder < $1.stopOrder : $0.journeyID < $1.journeyID }
    }

    private static func integer(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? String { return Int(value) }
        return nil
    }

    private static func flag(_ value: Any?) -> Bool? {
        if let value = value as? Bool { return value }
        if let value = value as? Int { return value != 0 }
        if let value = value as? String {
            switch value.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        return nil
    }
}

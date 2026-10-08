import Foundation

/// IDFM publishes separate arrival/departure rows at some stations (e.g. metro 4).
/// Collapse only adjacent repetitions of the exact same stop point, preserving
/// genuine loop visits and different platforms even when they share a name.
enum IDFMStopHours {
    static func normalized(_ rows: [[String: Any]]) -> [[String: Any]] {
        func integer(_ raw: Any?) -> Int? {
            if let value = raw as? Int { return value }
            if let value = raw as? String { return Int(value) }
            return nil
        }
        func number(_ raw: Any?) -> Double? {
            if let value = raw as? Double { return value }
            if let value = raw as? String { return Double(value) }
            return nil
        }
        func code(_ raw: Any?) -> String? {
            guard let value = raw as? String else { return nil }
            return value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func sameStop(_ lhs: [String: Any], _ rhs: [String: Any]) -> Bool {
            guard let left = lhs["stop"] as? [String: Any], let right = rhs["stop"] as? [String: Any],
                  let leftId = integer(left["id"]), leftId > 0,
                  let rightId = integer(right["id"]), leftId == rightId else { return false }
            return code(left["code"]) == code(right["code"])
                && integer(left["logicalId"]) == integer(right["logicalId"])
                && number(left["latitude"]) == number(right["latitude"])
                && number(left["longitude"]) == number(right["longitude"])
        }

        // An unknown order is a potential intervening stop, never permission to
        // move it aside and turn two genuine visits into adjacent duplicates.
        guard rows.allSatisfy({ (integer($0["order"]) ?? 0) > 0 }) else { return rows }

        let localFormatter = DateFormatter()
        localFormatter.locale = Locale(identifier: "en_US_POSIX")
        localFormatter.timeZone = TimeZone(identifier: "Europe/Paris")!
        localFormatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let isoFormatter = ISO8601DateFormatter()
        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var timestampCache: [String: Date] = [:]
        func timestamp(_ raw: Any?) -> (raw: String, date: Date)? {
            guard let value = raw as? String else { return nil }
            if let cached = timestampCache[value] { return (value, cached) }
            let parsed: Date?
            if value.count == 19 {
                parsed = localFormatter.date(from: value)
            } else {
                parsed = fractionalFormatter.date(from: value) ?? isoFormatter.date(from: value)
            }
            if let parsed { timestampCache[value] = parsed }
            return parsed.map { (value, $0) }
        }

        let ordered = rows.enumerated().sorted { left, right in
            let leftOrder = integer(left.element["order"]) ?? Int.max
            let rightOrder = integer(right.element["order"]) ?? Int.max
            return leftOrder == rightOrder ? left.offset < right.offset : leftOrder < rightOrder
        }.map(\.element)
        var result: [[String: Any]] = []
        var index = 0
        while index < ordered.count {
            let first = ordered[index]
            var end = index + 1
            while end < ordered.count, sameStop(first, ordered[end]) { end += 1 }
            guard end - index > 1 else {
                result.append(first)
                index = end
                continue
            }

            var merged = first
            var stop = first["stop"] as! [String: Any]
            var hoursByJourney: [Int: (hour: [String: Any], departure: Date, arrival: Date, arrivalRaw: String)] = [:]
            var journeyOrder: [Int] = []
            var unidentified: [[String: Any]] = []
            for row in ordered[index..<end] {
                if let nextStop = row["stop"] as? [String: Any] {
                    for flag in ["isFirst", "isLast"] where (nextStop[flag] as? Bool) == true {
                        stop[flag] = true
                    }
                }
                for hour in row["hours"] as? [[String: Any]] ?? [] {
                    guard let destination = hour["destination"] as? [String: Any],
                          let journey = integer(destination["vehicleJourneyId"]) ?? integer(destination["id"]), journey > 0,
                          let departure = timestamp(hour["dateTime"]) else {
                        // Do not discard malformed or unknown entries during normalization;
                        // the schedule decoder remains responsible for their validation.
                        unidentified.append(hour)
                        continue
                    }
                    let providedArrival = timestamp(hour["arrivalDateTime"])
                    let arrival = providedArrival.flatMap { $0.date <= departure.date ? $0 : nil } ?? departure
                    if var previous = hoursByJourney[journey] {
                        if departure.date > previous.departure {
                            previous.hour = hour
                            previous.departure = departure.date
                        }
                        if arrival.date < previous.arrival {
                            previous.arrival = arrival.date
                            previous.arrivalRaw = arrival.raw
                        }
                        hoursByJourney[journey] = previous
                    } else {
                        journeyOrder.append(journey)
                        hoursByJourney[journey] = (hour, departure.date, arrival.date, arrival.raw)
                    }
                }
            }
            merged["stop"] = stop
            merged["hours"] = journeyOrder.compactMap { journey -> [String: Any]? in
                guard let passage = hoursByJourney[journey] else { return nil }
                var hour = passage.hour
                hour["arrivalDateTime"] = passage.arrivalRaw
                return hour
            } + unidentified
            result.append(merged)
            index = end
        }
        return result
    }
}

/// Stable IDFM registration and presentation, shared by both catalogue sources.
enum IDFMTransportSource {
    static let networkId = "IDFM"

    static func matches(_ networkId: String) -> Bool {
        networkId.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(Self.networkId) == .orderedSame
    }

    static var network: BusNetwork {
        var network = BusNetwork(
            networkId: networkId,
            networkName: "Île-de-France Mobilités",
            networkDescription: "Métro, RER, trains, tramways et bus — horaires Oise Mobilité",
            region: "Île-de-France",
            logoUrl: nil
        )
        network.agencyName = "Île-de-France Mobilités"
        network.networkType = "Multimodal"
        return network
    }

    static func includingNetwork(in networks: [BusNetwork]) -> [BusNetwork] {
        // Administration owns display metadata; the canonical id still selects
        // the API provider independently of the network's presentation type.
        var result = networks.filter { !matches($0.networkId) }
        let position = networks.firstIndex { matches($0.networkId) } ?? result.endIndex
        let configured = configuredNetwork(from: networks.first { matches($0.networkId) })
        result.insert(configured, at: min(position, result.endIndex))
        return result
    }

    static func configuredNetwork(from metadata: BusNetwork?) -> BusNetwork {
        guard let metadata, matches(metadata.networkId) else { return network }
        func nonempty(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { return nil }
            return value
        }
        let fallback = network
        var configured = BusNetwork(
            networkId: networkId,
            networkName: nonempty(metadata.networkName) ?? fallback.networkName,
            networkDescription: nonempty(metadata.networkDescription) ?? fallback.networkDescription,
            region: nonempty(metadata.region) ?? fallback.region,
            logoUrl: nonempty(metadata.logoUrl) ?? fallback.logoUrl
        )
        let agency = nonempty(metadata.agencyName)
        configured.agencyName = agency == "Inconnu" ? fallback.agencyName : (agency ?? fallback.agencyName)
        configured.networkType = nonempty(metadata.networkType) ?? fallback.networkType
        return configured
    }

    static func category(for route: BusRoute) -> IDFMTransportCategory {
        switch route.routeType {
        case 1: return .metro
        case 0: return .tram
        case 3: return .bus
        case 2:
            let network = route.routeDesc?.trimmingCharacters(in: .whitespacesAndNewlines)
            if network?.caseInsensitiveCompare("RER") == .orderedSame { return .rer }
            if network?.caseInsensitiveCompare("Transilien") == .orderedSame { return .transilien }
            // The static regional GTFS leaves route_desc empty for rail. These
            // stable line codes come from Data/idfm-lines.json; printed letters
            // are not identities (and are also used by unrelated bus lines).
            switch route.routeId {
            case "IDFM:C01742", "IDFM:C01743", "IDFM:C01727", "IDFM:C01728", "IDFM:C01729":
                return .rer
            case "IDFM:C02711", "IDFM:C01737", "IDFM:C01739", "IDFM:C01738", "IDFM:C01740",
                 "IDFM:C01736", "IDFM:C01730", "IDFM:C01731", "IDFM:C01741":
                return .transilien
            default:
                return .other
            }
        default: return .other
        }
    }

    /// Presentation only: keep the API line number and saved identities intact.
    static func badgeMode(networkId: String, routeId: String, routeType: Int) -> String? {
        badgeMode(for: BusRoute(routeId: routeId, networkId: networkId,
            routeShortName: nil, routeLongName: nil, routeDesc: nil, routeType: routeType,
            routeColor: nil, routeTextColor: nil, etat: nil, displayOrder: nil, routeSortOrder: nil))
    }

    static func badgeMode(for route: BusRoute) -> String? {
        guard matches(route.networkId) else { return nil }
        switch category(for: route) {
        case .metro: return "Métro"
        case .rer: return "RER"
        case .transilien: return "Train"
        case .tram: return "Tram"
        case .bus: return "Bus"
        case .other: return route.routeType == 2 ? "Train" : nil
        }
    }

    static func badgeLabel(for route: BusRoute) -> String {
        let short = route.routeShortName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let long = route.routeLongName.flatMap { $0.isEmpty ? nil : $0 }
        return short.isEmpty ? (long ?? route.routeId) : short
    }

    static func badgeSymbol(forMode mode: String?) -> String? {
        switch mode {
        case "Métro": return "tram.fill"
        case "RER", "Train": return "train.side.front.car"
        case "Tram": return "tram"
        case "Bus": return "bus.fill"
        default: return nil
        }
    }
}

enum IDFMTransportCategory: String, CaseIterable, Identifiable {
    case metro, rer, transilien, tram, bus, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .metro: return "Métro"
        case .rer: return "RER"
        case .transilien: return "Transilien"
        case .tram: return "Tramway"
        case .bus: return "Bus"
        case .other: return "Autres"
        }
    }

    var symbol: String {
        switch self {
        case .metro: return "tram.fill"
        case .rer, .transilien: return "train.side.front.car"
        case .tram: return "tram"
        case .bus: return "bus.fill"
        case .other: return "cablecar.fill"
        }
    }
}

enum IDFMTransportError: LocalizedError {
    case invalidResponse
    case emptyCatalogue
    case staleLineIdentity

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Le catalogue Île-de-France Mobilités est momentanément indisponible."
        case .emptyCatalogue:
            return "Aucune ligne Île-de-France Mobilités publiée n’a été trouvée."
        case .staleLineIdentity:
            return "Reconnectez-vous pour actualiser cette ligne et consulter ses horaires."
        }
    }
}

/// Optional presentation data for an exact Cityway physical stop, never a GTFS row.
struct IDFMStopMetadata: Equatable, Sendable {
    let stopId: String
    let stopName: String?
    let city: String?
    let primQuayRef: String?
    let primStopAreaRef: String?
    let transportMode: Int?

    init(stopId: String, stopName: String?, city: String?, primQuayRef: String? = nil,
         primStopAreaRef: String? = nil, transportMode: Int? = nil) {
        self.stopId = stopId
        self.stopName = stopName
        self.city = city
        self.primQuayRef = primQuayRef
        self.primStopAreaRef = primStopAreaRef
        self.transportMode = transportMode
    }
}

/// Reduced Cityway catalogue with stable line codes for favourites. Numeric Id values are
/// only used when invoking Cityway and are never stored as the app's route identifiers.
actor IDFMTransportService {
    static let shared = IDFMTransportService()
    static let baseURL = "https://api.oisemob.cityway.fr"
    static let catalogueURL = URL(string: baseURL + "/api/transport/v3/line/GetLines/json?OperatorIds=47")!

    typealias Loader = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private static let freshLifetime: TimeInterval = 6 * 60 * 60
    private static let offlineLifetime: TimeInterval = 7 * 24 * 60 * 60
    private static let retryDelay: TimeInterval = 60

    private let cacheURL: URL?
    private let seedURL: URL?
    private let loader: Loader
    private let now: @Sendable () -> Date
    private var didReadDisk = false
    private var cached: Catalogue?
    private var refreshAfter = Date.distantPast
    private var inFlight: (id: UUID, task: Task<Catalogue, Error>)?
    private var metadataRefresh: Task<Void, Never>?
    private var validatedLines: [String: (date: Date, line: Line)] = [:]
    private var lineValidationInFlight: [String: Task<Line?, Error>] = [:]
    private var stopRoutes: [Int: (fetchedAt: Date, routes: [BusRoute])] = [:]
    private var stopMetadataCache: [Int: (date: Date, metadata: IDFMStopMetadata)] = [:]
    private var stopMetadataRetryAfter: [Int: Date] = [:]
    private var stopMetadataInFlight: [Int: Task<[Int: IDFMStopMetadata], Never>] = [:]
    private var stopMetadataTail: (id: UUID, task: Task<[Int: IDFMStopMetadata], Never>)?

    init(
        cacheURL: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("IDFMTransport/catalogue-v2.json"),
        seedURL: URL? = Bundle.main.url(forResource: "idfm-lines", withExtension: "json", subdirectory: "Data")
            ?? Bundle.main.url(forResource: "idfm-lines", withExtension: "json"),
        now: @escaping @Sendable () -> Date = { Date() },
        loader: @escaping Loader = { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw IDFMTransportError.invalidResponse }
            return (data, http)
        }
    ) {
        self.cacheURL = cacheURL
        self.seedURL = seedURL
        self.now = now
        self.loader = loader
    }

    func routes() async throws -> [BusRoute] {
        try await catalogue().routes
    }

    /// Publish the local snapshot before waiting for Cityway's occasionally slow
    /// full catalogue. A bundled snapshot is display data, never a newly fetched identity.
    func cachedRoutes() -> [BusRoute]? {
        loadDiskIfNeeded()
        return cached?.routes
    }

    func route(id: String) async throws -> BusRoute? {
        guard let code = Self.stableCode(id) else { return nil }
        let catalogue = try await catalogueForMetadata()
        return (newerValidatedLine(code: code, than: catalogue.fetchedAt) ?? catalogue.byCode[code])?.route
    }

    /// Human destinations already published by GetLines. Keys retain Cityway's
    /// 1/2 direction numbering; callers convert to 0/1 only at their UI boundary.
    func directionNames(routeId: String) async throws -> [Int: String] {
        guard let code = Self.stableCode(routeId) else { return [:] }
        let catalogue = try await catalogueForMetadata()
        return (newerValidatedLine(code: code, than: catalogue.fetchedAt) ?? catalogue.byCode[code])?.directionNames ?? [:]
    }

    private func newerValidatedLine(code: String, than date: Date) -> Line? {
        guard let validated = validatedLines[code], validated.date > date,
              (0...Self.freshLifetime).contains(now().timeIntervalSince(validated.date)) else { return nil }
        return validated.line
    }

    func stopMetadata(id: String) async -> IDFMStopMetadata? {
        await stopMetadata(ids: [id])[id]
    }

    /// Stale labels may decorate a favourite, but must not choose a live PRIM
    /// monitoring point after the physical-id metadata can no longer be checked.
    func primStopMetadata(id: String) async -> IDFMStopMetadata? {
        guard let numeric = Int(id), let metadata = await stopMetadata(id: id),
              let saved = stopMetadataCache[numeric],
              (0..<86_400).contains(now().timeIntervalSince(saved.date)) else { return nil }
        return metadata
    }

    /// Cityway accepts pipe-separated physical IDs. Small serial batches bound
    /// both URL size and concurrency; overlapping callers share pending work.
    /// Failures only omit enrichment: callers retain the saved favourite label.
    func stopMetadata(ids: [String]) async -> [String: IDFMStopMetadata] {
        let requested = ids.compactMap { raw -> (String, Int)? in
            guard !raw.isEmpty, raw.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let id = Int(raw), id > 0 else { return nil }
            return (raw, id)
        }
        let uniqueIds = Set(requested.map(\.1)).sorted()
        let date = now()
        let missing = uniqueIds.filter { id in
            if let saved = stopMetadataCache[id], (0..<86_400).contains(date.timeIntervalSince(saved.date)) { return false }
            return stopMetadataInFlight[id] == nil && date >= (stopMetadataRetryAfter[id] ?? .distantPast)
        }
        for offset in stride(from: 0, to: missing.count, by: 20) {
            let batch = Array(missing[offset..<min(offset + 20, missing.count)])
            let previous = stopMetadataTail?.task
            let token = UUID()
            let loader = loader
            let task = Task<[Int: IDFMStopMetadata], Never> {
                _ = await previous?.value
                let values = await Self.loadStopMetadata(ids: batch, loader: loader)
                let fetchedAt = now()
                for id in batch {
                    stopMetadataInFlight[id] = nil
                    if let value = values[id] {
                        stopMetadataCache[id] = (fetchedAt, value)
                        stopMetadataRetryAfter[id] = nil
                    } else {
                        stopMetadataRetryAfter[id] = fetchedAt.addingTimeInterval(Self.retryDelay)
                    }
                }
                if stopMetadataTail?.id == token { stopMetadataTail = nil }
                if stopMetadataCache.count > 500 {
                    let oldest = stopMetadataCache.sorted { $0.value.date < $1.value.date }
                        .prefix(stopMetadataCache.count - 500)
                    for entry in oldest { stopMetadataCache[entry.key] = nil }
                }
                if stopMetadataRetryAfter.count > 500 {
                    stopMetadataRetryAfter = stopMetadataRetryAfter.filter { $0.value > fetchedAt }
                    if stopMetadataRetryAfter.count > 500 { stopMetadataRetryAfter.removeAll(keepingCapacity: true) }
                }
                return values
            }
            for id in batch { stopMetadataInFlight[id] = task }
            stopMetadataTail = (token, task)
        }
        // Capture before awaiting: another caller can finish and clear a batch.
        let pending = uniqueIds.compactMap { stopMetadataInFlight[$0] }
        var values: [Int: IDFMStopMetadata] = [:]
        for id in uniqueIds {
            if let saved = stopMetadataCache[id],
               (0...Self.offlineLifetime).contains(date.timeIntervalSince(saved.date)) {
                values[id] = saved.metadata
            }
        }
        for task in pending { values.merge(await task.value) { _, fresh in fresh } }
        var result: [String: IDFMStopMetadata] = [:]
        for (raw, id) in requested { result[raw] = values[id] }
        return result
    }

    private static func loadStopMetadata(ids: [Int], loader: Loader) async -> [Int: IDFMStopMetadata] {
        var components = URLComponents(string: baseURL + "/api/transport/v3/stop/GetStopsDetails/json")!
        components.queryItems = [URLQueryItem(name: "StopIds", value: ids.map(String.init).joined(separator: "|"))]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 4
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await loader(request),
              (200..<300).contains(response.statusCode),
              let payload = try? JSONDecoder().decode(StopDetailsResponse.self, from: data),
              payload.statusCode == nil || payload.statusCode == 200,
              let stops = payload.data else { return [:] }
        let allowed = Set(ids)
        let grouped = Dictionary(grouping: stops, by: \.id)
        var result: [Int: IDFMStopMetadata] = [:]
        for (id, matches) in grouped where allowed.contains(id) && matches.count == 1 {
            guard let stop = matches.first, stop.operatorId == 47,
                  stableCode(stop.code ?? "") != nil,
                  stop.isDeleted != true, stop.isPublished != false else { continue }
            func label(_ value: String?) -> String? {
                guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !trimmed.isEmpty else { return nil }
                return trimmed
            }
            let name = label(stop.name)
            let city = label(stop.locality?.name)
            guard name != nil || city != nil else { continue }
            result[id] = IDFMStopMetadata(stopId: String(id), stopName: name, city: city,
                primQuayRef: stop.primReferences.quay, primStopAreaRef: stop.primReferences.area,
                transportMode: stop.transportMode)
        }
        return result
    }

    func routes(servingStopId: String) async throws -> [BusRoute] {
        guard let stopId = Int(servingStopId), stopId > 0 else { return [] }
        let date = now()
        if let saved = stopRoutes[stopId], (0..<300).contains(date.timeIntervalSince(saved.fetchedAt)) {
            return saved.routes
        }
        var components = URLComponents(url: Self.catalogueURL, resolvingAgainstBaseURL: false)!
        components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "StopIds", value: String(stopId))]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 25
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await loader(request)
        guard (200..<300).contains(response.statusCode) else { throw IDFMTransportError.invalidResponse }
        let payload = try JSONDecoder().decode(Response.self, from: data)
        guard payload.statusCode == nil || payload.statusCode == 200,
              let lines = payload.data else { throw IDFMTransportError.invalidResponse }
        let routes = Catalogue(lines: lines, fetchedAt: now()).routes
        // Keep this per-stop convenience cache bounded; only the global catalogue lives on disk.
        if stopRoutes.count >= 100 { stopRoutes.removeAll(keepingCapacity: true) }
        stopRoutes[stopId] = (now(), routes)
        return routes
    }

    #if !WIDGET_EXTENSION
    func resolvedLine(routeId: String) async throws -> CitywaySDHResolvedLine? {
        guard let code = Self.stableCode(routeId) else { return nil }
        loadDiskIfNeeded()
        let validated = validatedLines[code]
        // A newer complete catalogue can remove a line or supersede its previously
        // validated numeric id. Never let an older per-line result override it.
        if let cached, Self.age(of: cached, at: now()) <= Self.freshLifetime,
           cached.fetchedAt >= (validated?.date ?? .distantPast) {
            return cached.byCode[code].map { resolved($0, code: code) }
        }
        if let validated, (0...Self.freshLifetime).contains(now().timeIntervalSince(validated.date)) {
            return resolved(validated.line, code: code)
        }
        if let candidate = cached?.byCode[code] {
            if let line = try await validateLine(candidate, code: code) {
                return resolved(line, code: code)
            }
        }
        // No candidate, or Cityway reassigned its numeric id: only a fresh complete
        // catalogue may choose the replacement. Display numbers are never a fallback.
        let catalogue = try await catalogue()
        guard Self.age(of: catalogue, at: now()) <= Self.freshLifetime else {
            throw IDFMTransportError.staleLineIdentity
        }
        return catalogue.byCode[code].map { resolved($0, code: code) }
    }

    private func resolved(_ line: Line, code: String) -> CitywaySDHResolvedLine {
        return CitywaySDHResolvedLine(
            lineId: line.id,
            baseURL: Self.baseURL,
            networkId: IDFMTransportSource.networkId,
            routeId: code,
            lineNumber: line.number
        )
    }

    private func validateLine(_ candidate: Line, code: String) async throws -> Line? {
        if let existing = lineValidationInFlight[code] { return try await existing.value }
        let loader = loader
        let task = Task<Line?, Error> {
            let url = URL(string: Self.baseURL + "/api/transport/v3/line/GetLinesDetails/json?LineIds=\(candidate.id)")!
            var request = URLRequest(url: url)
            request.timeoutInterval = 12
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await loader(request)
            if response.statusCode == 204 || response.statusCode == 404 { return nil }
            guard (200..<300).contains(response.statusCode) else { throw IDFMTransportError.invalidResponse }
            let payload = try JSONDecoder().decode(Response.self, from: data)
            guard payload.statusCode == nil || payload.statusCode == 200,
                  let lines = payload.data else { throw IDFMTransportError.invalidResponse }
            let matches = lines.filter { $0.id == candidate.id }
            guard matches.count == 1, let line = matches.first,
                  Self.stableCode(line.code ?? "") == code,
                  line.isPublished != false, line.isDeleted != true else { return nil }
            return line
        }
        lineValidationInFlight[code] = task
        do {
            let line = try await task.value
            lineValidationInFlight[code] = nil
            if let line { validatedLines[code] = (now(), line) }
            return line
        } catch {
            lineValidationInFlight[code] = nil
            throw error
        }
    }

    #endif

    private func catalogueForMetadata() async throws -> Catalogue {
        loadDiskIfNeeded()
        if let cached {
            if Self.age(of: cached, at: now()) > Self.freshLifetime,
               now() >= refreshAfter, inFlight == nil, metadataRefresh == nil {
                metadataRefresh = Task {
                    _ = try? await self.catalogue()
                    self.metadataRefresh = nil
                }
            }
            return cached
        }
        return try await catalogue()
    }

    private func catalogue() async throws -> Catalogue {
        loadDiskIfNeeded()
        let date = now()
        if let cached, Self.age(of: cached, at: date) <= Self.freshLifetime { return cached }
        if let cached, date < refreshAfter,
           Self.age(of: cached, at: date) <= Self.offlineLifetime { return cached }

        let pending: (id: UUID, task: Task<Catalogue, Error>)
        if let inFlight {
            pending = inFlight
        } else {
            let loader = loader
            let now = now
            let task = Task<Catalogue, Error> {
                var request = URLRequest(url: Self.catalogueURL)
                // The UI already has its local snapshot. Allow the full catalogue
                // to finish even when Cityway spends ~30 s preparing its response.
                request.timeoutInterval = 45
                request.cachePolicy = .reloadIgnoringLocalCacheData
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                let (data, response) = try await loader(request)
                guard (200..<300).contains(response.statusCode) else {
                    throw IDFMTransportError.invalidResponse
                }
                let payload = try JSONDecoder().decode(Response.self, from: data)
                guard payload.statusCode == nil || payload.statusCode == 200,
                      let lines = payload.data else { throw IDFMTransportError.invalidResponse }
                let catalogue = Catalogue(lines: lines, fetchedAt: now())
                guard !catalogue.routes.isEmpty else { throw IDFMTransportError.emptyCatalogue }
                return catalogue
            }
            pending = (UUID(), task)
            inFlight = pending
        }

        do {
            let result = try await pending.task.value
            if inFlight?.id == pending.id {
                cached = result
                refreshAfter = .distantPast
                inFlight = nil
                saveToDisk(result)
            }
            return result
        } catch {
            if inFlight?.id == pending.id {
                inFlight = nil
                refreshAfter = now().addingTimeInterval(Self.retryDelay)
            }
            if let cached, Self.age(of: cached, at: now()) <= Self.offlineLifetime { return cached }
            throw error
        }
    }

    private static func age(of catalogue: Catalogue, at date: Date) -> TimeInterval {
        // Reject a cache timestamp far in the future, e.g. after a device clock correction.
        let age = date.timeIntervalSince(catalogue.fetchedAt)
        return age >= -300 ? max(0, age) : .infinity
    }

    private func loadDiskIfNeeded() {
        guard !didReadDisk else { return }
        didReadDisk = true
        func read(_ url: URL?) -> Catalogue? {
            guard let url,
              let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode(DiskCache.self, from: data),
              stored.version == 2 else { return nil }
            let catalogue = Catalogue(lines: stored.lines, fetchedAt: stored.fetchedAt)
            return catalogue.routes.isEmpty ? nil : catalogue
        }
        if let disk = read(cacheURL), Self.age(of: disk, at: now()) <= Self.offlineLifetime {
            cached = disk
            return
        }
        // A dated bundle is still useful for browsing after seven days. Its age is
        // preserved; resolvedLine separately proves any expired numeric identity.
        cached = read(seedURL)
    }

    private func saveToDisk(_ catalogue: Catalogue) {
        guard let cacheURL else { return }
        let record = DiskCache(version: 2, fetchedAt: catalogue.fetchedAt,
                               lines: Array(catalogue.byCode.values))
        do {
            let data = try JSONEncoder().encode(record)
            try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: cacheURL, options: .atomic)
        } catch {
            // Persistence is best effort. A disk failure must not hide fresh API data.
        }
    }

    private static func stableCode(_ raw: String) -> String? {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.hasPrefix("IDFM:"), code.count > "IDFM:".count else { return nil }
        return code
    }

    private struct Response: Decodable {
        let data: [Line]?
        let statusCode: Int?

        enum CodingKeys: String, CodingKey {
            case data = "Data", statusCode = "StatusCode"
        }
    }

    private struct StopDetailsResponse: Decodable {
        let data: [StopDetails]?
        let statusCode: Int?
        enum CodingKeys: String, CodingKey { case data = "Data", statusCode = "StatusCode" }
    }

    private struct StopDetails: Decodable {
        let id: Int
        let code: String?
        let name: String?
        let operatorId: Int?
        let locality: Locality?
        let isPublished: Bool?
        let isDeleted: Bool?
        let transportMode: Int?
        let amenities: [Amenity]?
        enum CodingKeys: String, CodingKey {
            case id = "Id", code = "Code", name = "Name", operatorId = "OperatorId", locality = "Locality"
            case isPublished = "IsPublished", isDeleted = "IsDeleted"
            case transportMode = "TransportMode", amenities = "Amenities"
        }
        struct Locality: Decodable {
            let name: String?
            enum CodingKeys: String, CodingKey { case name = "Name" }
        }
        struct Amenity: Decodable {
            let key: String?
            let value: String?
            enum CodingKeys: String, CodingKey { case key = "Key", value = "Value" }
        }
        var primReferences: (quay: String?, area: String?) {
            guard let code, code.hasPrefix("IDFM:") else { return (nil, nil) }
            let sources = Set((amenities ?? []).filter { $0.key == "source" }.compactMap(\.value))
            let areas = Set((amenities ?? []).filter { $0.key == "netex_monomodal_stopplace" }.compactMap(\.value))
            let areaPrefix = "IDFM:monomodalStopPlace:"
            if code.hasPrefix(areaPrefix) {
                let area = String(code.dropFirst(areaPrefix.count))
                guard !area.isEmpty, area.allSatisfy({ $0.isASCII && $0.isNumber }),
                      sources.isEmpty || sources == ["FR::monomodalStopPlace:\(area):FR1"],
                      areas.isEmpty || areas == ["monomodalStopPlace:\(area)"] else { return (nil, nil) }
                return (nil, "STIF:StopArea:SP:\(area):")
            }
            let quay = String(code.dropFirst(5))
            guard !quay.isEmpty, quay.allSatisfy({ $0.isASCII && $0.isNumber }) else { return (nil, nil) }
            guard sources.isEmpty || sources == ["FR::Quay:\(quay):FR1"] else { return (nil, nil) }
            var areaRef: String?
            if areas.count == 1, let area = areas.first, area.hasPrefix("monomodalStopPlace:") {
                let id = String(area.dropFirst("monomodalStopPlace:".count))
                if !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }) {
                    areaRef = "STIF:StopArea:SP:\(id):"
                }
            }
            return ("STIF:StopPoint:Q:\(quay):", areaRef)
        }
    }

    private struct DiskCache: Codable {
        let version: Int
        let fetchedAt: Date
        let lines: [Line]
    }

    private struct Catalogue {
        let fetchedAt: Date
        let byCode: [String: Line]
        let routes: [BusRoute]

        init(lines: [Line], fetchedAt: Date) {
            self.fetchedAt = fetchedAt
            var byCode: [String: Line] = [:]
            var ambiguous = Set<String>()
            for line in lines where line.isPublished != false && line.isDeleted != true && line.id > 0 {
                guard let code = stableCode(line.code ?? ""), !ambiguous.contains(code) else { continue }
                if let previous = byCode[code], previous.id != line.id {
                    // Conflicting stable codes must not silently pick a different physical line.
                    byCode.removeValue(forKey: code)
                    ambiguous.insert(code)
                } else {
                    byCode[code] = line
                }
            }
            self.byCode = byCode
            let categories = IDFMTransportCategory.allCases
            self.routes = byCode.values.map(\.route).sorted { lhs, rhs in
                let leftCategory = categories.firstIndex(of: IDFMTransportSource.category(for: lhs))!
                let rightCategory = categories.firstIndex(of: IDFMTransportSource.category(for: rhs))!
                if leftCategory != rightCategory { return leftCategory < rightCategory }
                for (left, right) in [(lhs.routeShortName ?? "", rhs.routeShortName ?? ""),
                                      (lhs.routeDesc ?? "", rhs.routeDesc ?? "")] {
                    let comparison = left.localizedStandardCompare(right)
                    if comparison != .orderedSame { return comparison == .orderedAscending }
                }
                return lhs.routeId < rhs.routeId
            }
        }
    }

    private struct Line: Codable {
        let id: Int
        let code: String?
        let number: String?
        let name: String?
        let color: String?
        let textColor: String?
        let transportMode: Int?
        let network: Network?
        let isPublished: Bool?
        let isDeleted: Bool?
        let lineDirections: [Direction]?

        enum CodingKeys: String, CodingKey {
            case id = "Id", code = "Code", number = "Number", name = "Name"
            case color = "Color", textColor = "TextColor", transportMode = "TransportMode"
            case network = "Network", isPublished = "IsPublished", isDeleted = "IsDeleted"
            case lineDirections = "LineDirections"
        }

        struct Network: Codable {
            let name: String?
            enum CodingKeys: String, CodingKey { case name = "Name" }
        }

        struct Direction: Codable {
            let direction: Int?
            let name: String?
            enum CodingKeys: String, CodingKey { case direction = "Direction", name = "Name" }
        }

        var directionNames: [Int: String] {
            var labels: [Int: [String]] = [:]
            for entry in lineDirections ?? [] {
                guard let direction = entry.direction, direction > 0, let name = entry.name else { continue }
                labels[direction, default: []].append(contentsOf: destinationNames(in: name))
            }
            return labels.compactMapValues { values in
                let names = uniqueNames(values)
                return names.isEmpty ? nil : names.joined(separator: " / ")
            }
        }

        private var longName: String {
            let directions = directionNames
            // RER and other branched routes can repeat the same terminus in both
            // directions. List each published name once, without inventing branches.
            let termini = uniqueNames(directions.keys.sorted().flatMap { direction in
                destinationNames(in: directions[direction] ?? "")
            })
            let endpoints = termini.joined(separator: termini.count == 2 ? " ↔ " : " / ")
            if let published = nonempty(name), normalized(published) != normalized(number ?? ""),
               normalized(published) != normalized(code ?? ""), !published.allSatisfy(\.isNumber) {
                return endpoints.isEmpty ? published : "\(published) · \(endpoints)"
            }
            if !endpoints.isEmpty { return endpoints }
            // A partial API response still gets a meaningful transport label;
            // a bare Number is not a long name.
            let mode: String
            switch transportMode {
            case 3: mode = "Métro"
            case 2: mode = "Tramway"
            case 0: mode = "Bus"
            case 4:
                let networkName = normalized(network?.name ?? "")
                mode = networkName == "rer" ? "RER" : (networkName == "transilien" ? "Transilien" : "Train")
            case 21: mode = "Funiculaire"
            default: mode = "Ligne"
            }
            return nonempty(number).map { "\(mode) \($0)" } ?? mode
        }

        private func destinationNames(in value: String) -> [String] {
            value.components(separatedBy: " / ").compactMap { raw in
                guard let label = nonempty(raw), !label.allSatisfy(\.isNumber),
                      normalized(label) != normalized(number ?? ""),
                      normalized(label) != normalized(code ?? ""),
                      !["aller", "retour", "direction 1", "direction 2"].contains(normalized(label))
                else { return nil }
                return label
            }
        }

        private func uniqueNames(_ names: [String]) -> [String] {
            var seen = Set<String>()
            return names.filter { seen.insert(normalized($0)).inserted }
        }

        private func normalized(_ value: String) -> String {
            value.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
        }

        var route: BusRoute {
            let gtfsType: Int
            switch transportMode {
            case 0: gtfsType = 3
            case 2: gtfsType = 0
            case 3: gtfsType = 1
            case 4: gtfsType = 2
            case 21: gtfsType = 7
            default: gtfsType = -1
            }
            return BusRoute(
                routeId: code!.trimmingCharacters(in: .whitespacesAndNewlines),
                networkId: IDFMTransportSource.networkId,
                routeShortName: nonempty(number) ?? nonempty(name),
                routeLongName: longName,
                routeDesc: nonempty(network?.name),
                routeType: gtfsType,
                routeColor: nonempty(color),
                routeTextColor: nonempty(textColor),
                etat: 1,
                displayOrder: nil,
                routeSortOrder: nil
            )
        }

        private func nonempty(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
                return nil
            }
            return value
        }
    }
}

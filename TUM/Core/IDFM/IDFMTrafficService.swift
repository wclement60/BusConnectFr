import Foundation

struct IDFMTrafficEnvelope: Decodable, Sendable {
    let source: String
    let fetchedAt: Date
    let expiresAt: Date
    let feedTimestamp: Date
    let alerts: [IDFMTrafficAlert]

    func isFresh(at now: Date) -> Bool {
        source == "idfm-gtfs-alerts" && fetchedAt <= now.addingTimeInterval(1)
            && expiresAt > now && expiresAt > fetchedAt
            && expiresAt.timeIntervalSince(fetchedAt) <= 300
            && feedTimestamp <= now.addingTimeInterval(1)
            && now.timeIntervalSince(feedTimestamp) < 600
            && expiresAt <= feedTimestamp.addingTimeInterval(600)
    }
}

struct IDFMTrafficAlert: Decodable, Sendable {
    struct Entity: Decodable, Sendable {
        let routeId: String?
        let stopId: String?
        let agencyId: String?
        let routeType: Int?
        let tripId: String?
        let directionId: Int?
    }
    let id: String
    let title: String
    let description: String
    let url: String?
    let cause: Int?
    let effect: Int?
    let activePeriods: [OiseMobActivePeriod]
    let informedEntities: [Entity]
}

/// One bounded, shared feed snapshot. Static labels come only from the published
/// GTFS catalogue; printed line numbers are never identifiers for traffic alerts.
actor IDFMTrafficService {
    static let shared = IDFMTrafficService()
    static let catalogNetworkId = 2_000_047 // Display grouping only, never a Cityway operator.
    static let endpoint = URL(string: "https://bus-connect-idfm-api.vercel.app/api/idfm/alerts")!
    typealias Loader = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    typealias Catalogue = @Sendable () async throws -> [BusRoute]

    private let loader: Loader
    private let catalogue: Catalogue
    private let now: @Sendable () -> Date
    private var cached: IDFMTrafficEnvelope?
    private var pending: (id: UUID, task: Task<IDFMTrafficEnvelope, Error>)?
    private var retryAfter = Date.distantPast

    init(loader: @escaping Loader = { try await IDFMTrafficService.download($0) },
         catalogue: @escaping Catalogue = {
             guard try await GTFSAppSource.resolve(networkId: "IDFM") else { return [] }
             return try await GTFSAppDataService.shared.routes(networkId: "IDFM")
         }, now: @escaping @Sendable () -> Date = { Date() }) {
        self.loader = loader
        self.catalogue = catalogue
        self.now = now
    }

    enum Failure: Error { case unavailable, invalidResponse, oversized }

    static func download(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { stream.task.cancel(); throw Failure.invalidResponse }
        guard http.statusCode == 200 else { stream.task.cancel(); throw Failure.unavailable }
        let maximumBytes = 4 * 1024 * 1024
        guard response.expectedContentLength <= maximumBytes else { stream.task.cancel(); throw Failure.oversized }
        var data = Data()
        do {
            for try await byte in stream {
                guard data.count < maximumBytes else { throw Failure.oversized }
                data.append(byte)
            }
        } catch { stream.task.cancel(); throw error }
        return (data, http)
    }

    static func decode(_ data: Data, at now: Date) throws -> IDFMTrafficEnvelope {
        guard data.count <= 4 * 1024 * 1024 else { throw Failure.oversized }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: raw) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            guard let date = formatter.date(from: raw) else { throw Failure.invalidResponse }
            return date
        }
        let envelope = try decoder.decode(IDFMTrafficEnvelope.self, from: data)
        guard envelope.isFresh(at: now), envelope.alerts.count <= 10_000,
              Set(envelope.alerts.map(\.id)).count == envelope.alerts.count,
              envelope.alerts.allSatisfy({ alert in
                  !alert.id.isEmpty && alert.id.utf8.count <= 2048 && alert.title.count <= 16_000
                    && alert.description.count <= 16_000 && alert.activePeriods.count <= 1000
                    && !alert.informedEntities.isEmpty && alert.informedEntities.count <= 10_000
                    && alert.activePeriods.allSatisfy { period in
                        guard let start = period.start, let end = period.end else { return true }
                        return start < end
                    }
              }) else { throw Failure.invalidResponse }
        return envelope
    }

    private func snapshot() async throws -> IDFMTrafficEnvelope {
        try Task.checkCancellation()
        if let cached, cached.isFresh(at: now()) { return cached }
        let work: (id: UUID, task: Task<IDFMTrafficEnvelope, Error>)
        if let pending { work = pending }
        else {
            guard now() >= retryAfter else { throw Failure.unavailable }
            let loader = loader, clock = now
            let task = Task<IDFMTrafficEnvelope, Error> {
                var request = URLRequest(url: Self.endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
                request.setValue("application/json", forHTTPHeaderField: "Accept")
                let (data, response) = try await loader(request)
                guard response.statusCode == 200 else { throw Failure.unavailable }
                return try Self.decode(data, at: clock())
            }
            work = (UUID(), task)
            pending = work
        }
        do {
            let value = try await work.task.value
            if pending?.id == work.id { pending = nil; cached = value; retryAfter = .distantPast }
            try Task.checkCancellation()
            guard value.isFresh(at: now()) else { throw Failure.unavailable }
            return value
        } catch {
            if pending?.id == work.id {
                pending = nil; cached = nil; retryAfter = now().addingTimeInterval(30)
            }
            throw error
        }
    }

    func fetchDisruptions() async throws -> [OiseMobDisruption] {
        let envelope = try await snapshot()
        let routes = try await catalogue()
        try Task.checkCancellation()
        guard envelope.isFresh(at: now()) else { return [] }
        return Self.disruptions(envelope, routes: routes, at: now())
    }

    func disruptionsForLine(routeId: String?, activeOnlyAt referenceDate: Date?) async -> [OiseMobDisruption] {
        guard let routeId, !routeId.isEmpty else { return [] }
        do {
            return try await fetchDisruptions().filter { disruption in
                disruption.affectedLines.contains { $0.id == routeId }
                    && (referenceDate.map { OiseMobDisruptionFormatting.isCurrentlyActive(disruption, at: $0) } ?? true)
            }
        } catch { return [] }
    }

    func freshExpiry() -> Date? {
        guard let cached, cached.isFresh(at: now()) else { return nil }
        return cached.expiresAt
    }

    /// Wake at the next source expiry or active-period boundary. No request is
    /// needed while the same feed remains fresh; this also updates idle screens.
    func refreshDelay() -> TimeInterval {
        let date = now()
        guard let cached, cached.isFresh(at: date) else { return 30 }
        let boundaries = cached.alerts.flatMap { $0.activePeriods.flatMap { [$0.start, $0.end].compactMap { $0 } } }
        let next = boundaries.filter { $0 > date }.min() ?? cached.expiresAt
        return max(1, min(120, min(next, cached.expiresAt).timeIntervalSince(date)))
    }

    func disruptedRouteIds() async -> Set<String> {
        guard let disruptions = try? await fetchDisruptions() else { return [] }
        return Set(disruptions.flatMap { $0.affectedLines.map(\.id) })
    }

    static func disruptions(_ envelope: IDFMTrafficEnvelope, routes: [BusRoute], at now: Date) -> [OiseMobDisruption] {
        guard envelope.isFresh(at: now) else { return [] }
        let known = Dictionary(grouping: routes.filter { $0.networkId == "IDFM" }, by: \.routeId)
            .compactMapValues { $0.count == 1 ? $0[0] : nil }
        return envelope.alerts.compactMap { alert in
            let title = plainText(alert.title), description = plainText(alert.description)
            let designatedBus = singleBusNumber(in: title)
            let routeIds = Set(alert.informedEntities.compactMap { entity -> String? in
                // The banner describes a known line, never a guessed stop/trip
                // association or every line of an unknown agency.
                guard let id = entity.routeId, let route = known[id],
                      entity.routeType == nil || entity.routeType == route.routeType,
                      entity.directionId == nil || [0, 1].contains(entity.directionId!) else { return nil }
                // This producer can attach every line serving an affected stop.
                // A uniquely designated bus in the title narrows those supplied
                // IDs; it never creates a new line association from free text.
                if let designatedBus {
                    let isBus = route.routeType == 3 || route.routeType == 11 || (700...799).contains(route.routeType)
                    guard isBus, route.routeShortName?.trimmingCharacters(in: .whitespacesAndNewlines)
                        .uppercased() == designatedBus else { return nil }
                }
                return id
            })
            guard !routeIds.isEmpty else { return nil }
            let lines = routeIds.sorted().compactMap { id -> OiseMobLine? in
                guard let route = known[id] else { return nil }
                return OiseMobLine(id: id, name: route.routeLongName ?? route.displayName,
                    number: route.routeShortName ?? route.displayName, code: id, color: route.routeColor,
                    transportMode: IDFMTransportSource.badgeMode(for: route) ?? "", networkId: catalogNetworkId,
                    networkName: "Île-de-France Mobilités", affectedDirections: nil)
            }
            let period = alert.activePeriods.first { $0.contains(now) }
                ?? alert.activePeriods.filter { ($0.start ?? .distantPast) > now }.min { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
            let formatter = ISO8601DateFormatter()
            let safeURL = alert.url.flatMap { raw -> String? in
                guard let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                      url.host != nil, url.user == nil, url.password == nil else { return nil }
                return url.absoluteString
            }
            let disruption = OiseMobDisruption(id: "idfm-alert-\(alert.id)", type: alert.cause == 10 ? "Travaux" : "Information trafic",
                title: title.isEmpty ? "Information trafic" : title, description: description.isEmpty ? nil : description,
                effectiveStartDate: period?.start.map { formatter.string(from: $0) } ?? "", effectiveEndDate: period?.end.map { formatter.string(from: $0) } ?? "",
                isMajor: [1, 2, 3, 4].contains(alert.effect ?? 0), isPublished: true, affectedLines: lines,
                attachments: safeURL.map { [OiseMobAttachment(id: alert.id, label: "Plus d’informations", url: $0)] } ?? [],
                cause: nil, effect: nil, sourceActivePeriods: alert.activePeriods, sourceExpiresAt: envelope.expiresAt)
            return OiseMobDisruptionFormatting.isRelevant(disruption, at: now) ? disruption : nil
        }
    }

    /// Restrict only the unambiguous producer heading "Bus N12 : …" (or
    /// "Bus N12 - Travaux …"). General and multi-line headings remain untouched.
    static func singleBusNumber(in title: String) -> String? {
        let pattern = #"^\s*Bus\s+([A-Z]{0,3}[0-9]{1,5}[A-Z]?|[A-Z]{1,3})\s*(:|[-–—])\s*(.*)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
              let numberRange = Range(match.range(at: 1), in: title),
              let separatorRange = Range(match.range(at: 2), in: title),
              let remainderRange = Range(match.range(at: 3), in: title) else { return nil }
        let remainder = String(title[remainderRange])
        // A dash can delimit a list of line numbers, unlike the known producer
        // categories. Require that category for this otherwise ambiguous form.
        if title[separatorRange] != ":" {
            let categories = #"^(?:Travaux|Arr[êe]t|D[ée]viation|Perturbation|Information|Interruption|Modification)\b"#
            guard remainder.range(of: categories, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        }
        guard remainder.range(of: #"\bBus\s+[A-Z0-9]+\s*:"#, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        return title[numberRange].uppercased()
    }

    /// GTFS translations sometimes contain HTML and numeric entities. Decode as
    /// plain text only; never create an HTML view or execute provider markup.
    static func plainText(_ raw: String) -> String {
        var value = raw
        for _ in 0..<2 {
            if let regex = try? NSRegularExpression(pattern: "&#(x[0-9a-fA-F]+|[0-9]+);") {
                let matches = regex.matches(in: value, range: NSRange(value.startIndex..., in: value))
                for match in matches.reversed() {
                    guard let capture = Range(match.range(at: 1), in: value), let range = Range(match.range, in: value) else { continue }
                    let text = String(value[capture])
                    let number = text.hasPrefix("x") ? UInt32(text.dropFirst(), radix: 16) : UInt32(text)
                    if let number, let scalar = UnicodeScalar(number), !CharacterSet.controlCharacters.contains(scalar) {
                        value.replaceSubrange(range, with: String(scalar))
                    }
                }
            }
            value = OiseMobDisruptionFormatting.stripHTML(value)
                .replacingOccurrences(of: "&apos;", with: "'")
        }
        return value
    }
}

import Foundation

// MARK: - Modèles Cityway (réponse partielle, on ne décode que ce dont on a besoin)

struct CitywayResponse<T: Decodable>: Decodable {
    let data: T?
    let message: String?
    let statusCode: Int?

    enum CodingKeys: String, CodingKey {
        case data = "Data"
        case message = "Message"
        case statusCode = "StatusCode"
    }
}

private struct CitywayOperatorRecord: Decodable {
    let id: Int
    let code: String
    let name: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case code = "Code"
        case name = "Name"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name)
    }
}

struct CitywayLine: Decodable, Identifiable, Hashable {
    let id: Int
    let code: String?
    let number: String?
    let name: String?
    let color: String?
    let textColor: String?
    let order: Int?
    let networkId: Int?
    let isPublished: Bool?
    let isCancelled: Bool?
    let isDeleted: Bool?
    let attachements: [CitywayAttachment]?
    let lineDirections: [CitywayLineDirection]?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case code = "Code"
        case number = "Number"
        case name = "Name"
        case color = "Color"
        case textColor = "TextColor"
        case order = "Order"
        case networkId = "NetworkId"
        case isPublished = "IsPublished"
        case isCancelled = "IsCancelled"
        case isDeleted = "IsDeleted"
        case attachements = "Attachements"
        case lineDirections = "LineDirections"
    }

    init(
        id: Int,
        code: String?,
        number: String?,
        name: String?,
        color: String? = nil,
        textColor: String? = nil,
        order: Int? = nil,
        networkId: Int? = nil,
        isPublished: Bool? = true,
        isCancelled: Bool? = false,
        isDeleted: Bool? = false,
        attachements: [CitywayAttachment]?,
        lineDirections: [CitywayLineDirection]? = nil
    ) {
        self.id = id
        self.code = code
        self.number = number
        self.name = name
        self.color = color
        self.textColor = textColor
        self.order = order
        self.networkId = networkId
        self.isPublished = isPublished
        self.isCancelled = isCancelled
        self.isDeleted = isDeleted
        self.attachements = attachements
        self.lineDirections = lineDirections
    }

    /// Libellé court (numéro/code de ligne) pour le badge.
    var displayCode: String {
        if let number = number?.trimmingCharacters(in: .whitespacesAndNewlines), !number.isEmpty {
            return number
        }
        if let code = code?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty {
            return code
        }
        return "?"
    }

    /// Libellé long (nom complet de la ligne).
    var displayName: String {
        (name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? displayCode
    }

    var visibleAttachments: [CitywayAttachment] {
        (attachements ?? []).filter { $0.hasUsableUrl }
    }
}

struct CitywayAttachment: Decodable, Hashable {
    let name: String?
    let description: String?
    let url: String?

    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case description = "Description"
        case url = "Url"
    }

    init(name: String?, description: String?, url: String?) {
        self.name = name
        self.description = description
        self.url = url
    }

    var hasUsableUrl: Bool {
        guard let url = url?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !url.isEmpty
    }

    var displayTitle: String {
        if let description = description?.trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty {
            return description
        }
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return "Fiche horaire"
    }
}

struct CitywayLineDirection: Decodable, Hashable {
    let lineId: Int?
    let direction: Int?
    let name: String?
    let origin: String?
    let destination: String?

    enum CodingKeys: String, CodingKey {
        case lineId = "LineId"
        case direction = "Direction"
        case name = "Name"
        case origin = "Origin"
        case destination = "Destination"
    }
}

// MARK: - Erreurs

enum CitywayError: LocalizedError {
    case missingNetworkCode
    case missingBaseUrl
    case invalidUrl
    case http(Int, String?)
    case api(String?)
    case decoding(Error)

    var errorDescription: String? {
        switch self {
        case .missingNetworkCode:
            return "Aucun identifiant Cityway (`network_code`) n'est associé à ce réseau."
        case .missingBaseUrl:
            return "Aucun portail Cityway n'est configuré pour ce réseau."
        case .invalidUrl:
            return "URL Cityway invalide."
        case .http(let code, let body):
            return "Cityway HTTP \(code)\(body.map { ": \($0)" } ?? "")"
        case .api(let message):
            return message ?? "Erreur Cityway inconnue."
        case .decoding(let error):
            return "Décodage Cityway : \(error.localizedDescription)"
        }
    }
}

// MARK: - Service

/// Cache thread-safe : GetOperators / GetLines partagés (prefetch + carte + tracking).
private actor CitywayLookupCache {
    private var operatorIdsByBase: [String: [String: Int]] = [:]
    private var inflightOperators: [String: Task<[String: Int], Never>] = [:]
    private var linesByKey: [String: (date: Date, lines: [CitywayLine])] = [:]

    func operatorIds(
        for base: String,
        load: @escaping () async -> [String: Int]
    ) async -> [String: Int] {
        if let cached = operatorIdsByBase[base] { return cached }
        if let inflight = inflightOperators[base] {
            return await inflight.value
        }
        let task = Task { await load() }
        inflightOperators[base] = task
        let result = await task.value
        inflightOperators[base] = nil
        operatorIdsByBase[base] = result
        return result
    }

    func cachedLines(for key: String, ttl: TimeInterval) -> [CitywayLine]? {
        guard let entry = linesByKey[key], Date().timeIntervalSince(entry.date) < ttl else {
            return nil
        }
        return entry.lines
    }

    func storeLines(_ lines: [CitywayLine], for key: String) {
        linesByKey[key] = (Date(), lines)
    }
}

/// Service léger pour interroger les portails Cityway (ex: api.oisemob.cityway.fr)
/// et récupérer la liste des lignes avec leurs fiches horaires PDF.
final class CitywayService {
    static let shared = CitywayService()

    private let session: URLSession
    private let decoder: JSONDecoder

    /// Base URL par défaut si aucune n'est fournie (réseaux Oise Mobilité).
    static let defaultBaseUrl = "https://api.oisemob.cityway.fr"

    /// Hôte par défaut servant les pièces jointes PDF lorsque l'URL retournée par Cityway est relative.
    /// (Le portail TIC/Oise sert les PDF depuis `files.oisemob.cityway.fr`.)
    static let defaultFilesBaseUrl = "https://files.oisemob.cityway.fr"

    private init(session: URLSession = .shared) {
        self.session = session
        let decoder = JSONDecoder()
        self.decoder = decoder
    }

    func fetchLines(networkCode: Int, baseUrl: String? = nil) async throws -> [CitywayLine] {
        try await fetchLinesRaw(
            id: networkCode,
            baseUrl: baseUrl,
            queryName: "NetworkIds"
        )
    }

    /// Lignes Cityway d’un réseau TUM : union OperatorIds + NetworkIds
    /// (Corolis urbain/interurbain : un seul des deux ne suffit pas).
    func fetchLines(
        tumNetworkId: String,
        networkCode: Int?,
        baseUrl: String? = nil
    ) async throws -> [CitywayLine] {
        var byId: [Int: CitywayLine] = [:]
        if let operatorId = await operatorId(forTumNetworkId: tumNetworkId, baseUrl: baseUrl) {
            let lines = (try? await fetchLinesRaw(
                id: operatorId,
                baseUrl: baseUrl,
                queryName: "OperatorIds"
            )) ?? []
            for line in lines { byId[line.id] = line }
        }
        if let networkCode, networkCode > 0 {
            let lines = (try? await fetchLinesRaw(
                id: networkCode,
                baseUrl: baseUrl,
                queryName: "NetworkIds"
            )) ?? []
            for line in lines { byId[line.id] = line }
        }
        return Array(byId.values)
    }

    private static let operatorCodeAliases: [String: String] = [
        "CAP": "LIBBUS",
        "PAS": "PASSTHELLE",
        "TOC": "COROLIS_URB",
        "TUSSENLIS": "TUS",
        "AIREMOB": "CCAC",
        "SABLONSBUS": "SABLONS",
        "MOBI": "CYPRE",
        "01-COROBVS": "COROLIS_INT",
        "COROBVS": "COROLIS_INT"
    ]

    private let lookupCache = CitywayLookupCache()
    private let cacheTtl: TimeInterval = 5 * 60

    func operatorId(forTumNetworkId networkId: String, baseUrl: String? = nil) async -> Int? {
        let operators = await loadOperatorIds(baseUrl: baseUrl)
        let key = SupabaseService.normalizedNetworkId(networkId)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        if let id = operators[key] { return id }
        if let alias = Self.operatorCodeAliases[key], let id = operators[alias] { return id }
        return nil
    }

    private func loadOperatorIds(baseUrl: String?) async -> [String: Int] {
        let base = (baseUrl?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? Self.defaultBaseUrl
        return await lookupCache.operatorIds(for: base) {
            await self.fetchOperatorIds(from: base)
        }
    }

    private func fetchOperatorIds(from base: String) async -> [String: Int] {
        guard var components = URLComponents(string: base) else { return [:] }
        components.path = (components.path.hasSuffix("/") ? components.path : components.path)
            + "/api/transport/v3/operator/GetOperators/json"
        guard let url = components.url else { return [:] }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let decoded = try? decoder.decode(CitywayResponse<[CitywayOperatorRecord]>.self, from: data)
        else { return [:] }
        var map: [String: Int] = [:]
        for op in decoded.data ?? [] {
            let code = op.code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard !code.isEmpty else { continue }
            map[code] = op.id
        }
        return map
    }

    private func fetchLinesRaw(
        id: Int,
        baseUrl: String?,
        queryName: String
    ) async throws -> [CitywayLine] {
        let base = (baseUrl?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? Self.defaultBaseUrl
        let cacheKey = "\(base)#\(queryName)#\(id)"

        if let cached = await lookupCache.cachedLines(for: cacheKey, ttl: cacheTtl) {
            return cached
        }

        guard let baseComponents = URLComponents(string: base) else {
            throw CitywayError.missingBaseUrl
        }

        var components = baseComponents
        components.path = (baseComponents.path.hasSuffix("/") ? baseComponents.path : baseComponents.path)
            + "/api/transport/v3/line/GetLines/json"
        components.queryItems = [URLQueryItem(name: queryName, value: String(id))]

        guard let url = components.url else { throw CitywayError.invalidUrl }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20

        let (data, response) = try await session.data(for: request)

        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let body = String(data: data, encoding: .utf8)
            throw CitywayError.http(http.statusCode, body)
        }

        let decoded = try decoder.decode(CitywayResponse<[CitywayLine]>.self, from: data)
        if let message = decoded.message, decoded.data == nil {
            throw CitywayError.api(message)
        }

        let lines = (decoded.data ?? [])
            .filter { ($0.isPublished ?? true) && !($0.isDeleted ?? false) }
            .sorted { ($0.order ?? Int.max) < ($1.order ?? Int.max) }

        await lookupCache.storeLines(lines, for: cacheKey)
        return lines
    }

    /// Résout une URL d'attachement Cityway (souvent relative type `/ftp/lines/xxx.pdf`)
    /// en URL absolue prête à être ouverte.
    func resolveAttachmentURL(_ raw: String, baseUrl: String? = nil) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let direct = URL(string: trimmed), let scheme = direct.scheme, scheme.hasPrefix("http") {
            return direct
        }

        // URL relative : on attache au host des fichiers (qui peut différer du host API).
        let filesBase = filesBaseUrl(forApiBase: baseUrl)
        let normalizedPath = trimmed.hasPrefix("/") ? trimmed : "/" + trimmed
        return URL(string: filesBase + normalizedPath)
    }

    private func filesBaseUrl(forApiBase apiBase: String?) -> String {
        // Mapping simple "api.xxx" -> "files.xxx" si on peut déduire, sinon fallback Oise.
        guard
            let apiBase,
            let url = URL(string: apiBase),
            let host = url.host
        else {
            return Self.defaultFilesBaseUrl
        }
        let filesHost = host.replacingOccurrences(of: "api.", with: "files.", options: [.anchored])
        let scheme = url.scheme ?? "https"
        return "\(scheme)://\(filesHost)"
    }
}

// MARK: - Catalogue réseaux (BDD ↔ network_code Cityway)

/// Réseaux TUM indexés par identifiant Cityway (`agency.network_code`).
@MainActor
final class CitywayNetworkCatalog {
    static let shared = CitywayNetworkCatalog()

    struct Entry {
        let networkId: String
        let networkName: String
        let agencyName: String
        let region: String
        let networkType: String?

        var logoURL: URL? { BusNetwork.logoURL(for: networkId) }

        var displayName: String { networkName }

        var subtitle: String? {
            if !agencyName.isEmpty, agencyName != networkName { return agencyName }
            return networkType
        }
    }

    private(set) var byCitywayCode: [Int: Entry] = [:]
    private var isLoaded = false

    func load(force: Bool = false) async throws {
        if isLoaded && !force { return }

        async let networksFetch: [BusNetwork] = SupabaseService.shared.fetch(
            from: "networks",
            order: "network_name"
        )
        async let agenciesFetch: [Agency] = SupabaseService.shared.fetch(
            from: "agency",
            select: "agency_id,network_id,agency_name,network_type,network_code,cityway_base_url"
        )

        let (networks, agencies) = try await (networksFetch, agenciesFetch)
        let networkMap = Dictionary(uniqueKeysWithValues: networks.map { ($0.networkId, $0) })

        var index: [Int: Entry] = [:]
        for agency in agencies {
            guard let code = agency.networkCode else { continue }
            let network = networkMap[agency.networkId]
            index[code] = Entry(
                networkId: agency.networkId,
                networkName: network?.networkName ?? agency.agencyName,
                agencyName: agency.agencyName,
                region: network?.regionDisplay ?? "Autres",
                networkType: agency.networkType
            )
        }

        // Instant System (Amétis / KEOL, etc.) — pas de network_code Cityway Oise Mob.
        for source in InstantSystemNetworkSource.allCases {
            if index[source.networkId] != nil { continue }
            let tumId = source.tumNetworkIds.first(where: { networkMap[$0] != nil })
                ?? source.tumNetworkIds.first
            let network = tumId.flatMap { networkMap[$0] }
            let agency = agencies.first { agency in
                source.tumNetworkIds.contains(agency.networkId)
            }
            index[source.networkId] = Entry(
                networkId: tumId ?? "is-\(source.networkId)",
                networkName: network?.networkName ?? source.displayName,
                agencyName: agency?.agencyName ?? source.agencyName,
                region: network?.regionDisplay ?? source.region,
                // Pas de badge "Bus" forcé — uniquement le type réel en BDD s'il existe.
                networkType: agency?.networkType
            )
        }

        // Ilévia (MEL open data) — pas de network_code Cityway Oise Mob.
        if index[IleviaTrafficSource.catalogNetworkId] == nil {
            let tumId = IleviaTrafficSource.tumNetworkIds.first(where: { networkMap[$0] != nil })
                ?? IleviaTrafficSource.tumNetworkIds.first
            let network = tumId.flatMap { networkMap[$0] }
            let agency = agencies.first { IleviaTrafficSource.tumNetworkIds.contains($0.networkId) }
            index[IleviaTrafficSource.catalogNetworkId] = Entry(
                networkId: tumId ?? "ILE",
                networkName: network?.networkName ?? IleviaTrafficSource.displayName,
                agencyName: agency?.agencyName ?? IleviaTrafficSource.agencyName,
                region: network?.regionDisplay ?? IleviaTrafficSource.region,
                networkType: agency?.networkType
            )
        }

        // IDFM alerts use exact published GTFS line IDs, never a Cityway operator code.
        let idfm = networkMap["IDFM"]
        index[IDFMTrafficService.catalogNetworkId] = Entry(
            networkId: "IDFM", networkName: idfm?.networkName ?? "Île-de-France Mobilités",
            agencyName: "Île-de-France Mobilités", region: "Île-de-France", networkType: nil
        )
        byCitywayCode = index
        isLoaded = true
    }

    func entry(forCitywayNetworkId id: Int) -> Entry? {
        byCitywayCode[id]
    }

    func citywayCode(forNetworkId networkId: String) -> Int? {
        if IDFMTransportSource.matches(networkId) { return nil }
        if let fromCatalog = byCitywayCode.first(where: {
            SupabaseService.networkIdsMatch($0.value.networkId, networkId)
        })?.key {
            return fromCatalog
        }
        if IleviaTrafficSource.matches(tumNetworkId: networkId) {
            return IleviaTrafficSource.catalogNetworkId
        }
        return InstantSystemNetworkSource.source(forTumNetworkId: networkId)?.networkId
    }
}

// MARK: - Oise Mobilité — perturbations (Info Trafic)

struct OiseMobResponse: Decodable {
    let statusCode: Int
    let data: [OiseMobDisruption]
}

struct OiseMobDisruption: Identifiable, Decodable, Hashable, Sendable {
    let id: String
    let type: String
    let title: String
    let description: String?
    let effectiveStartDate: String
    let effectiveEndDate: String
    let isMajor: Bool
    let isPublished: Bool
    let affectedLines: [OiseMobLine]
    let attachments: [OiseMobAttachment]
    let cause: OiseMobCodeLabel?
    let effect: OiseMobCodeLabel?
    /// Absent for legacy providers. An empty source period list means always
    /// relevant while this particular feed snapshot is still fresh.
    var sourceActivePeriods: [OiseMobActivePeriod]? = nil
    var sourceExpiresAt: Date? = nil
}

struct OiseMobActivePeriod: Decodable, Hashable, Sendable {
    let start: Date?
    let end: Date?

    func contains(_ date: Date) -> Bool {
        (start == nil || date >= start!) && (end == nil || date < end!)
    }
}

struct OiseMobAffectedStop: Decodable, Hashable, Sendable {
    let name: String?
    let code: String?
    let directionId: Int?
}

struct OiseMobAffectedDirection: Decodable, Hashable, Sendable {
    let name: String?
    let affectedStops: [OiseMobAffectedStop]?
}

struct OiseMobLine: Identifiable, Decodable, Hashable, Sendable {
    let id: String
    let name: String
    let number: String
    let code: String?
    let color: String?
    let transportMode: String
    let networkId: Int
    let networkName: String
    let affectedDirections: [OiseMobAffectedDirection]?
}

struct OiseMobAttachment: Decodable, Hashable, Sendable {
    let id: String?
    let label: String?
    let url: String?
}

struct OiseMobCodeLabel: Decodable, Hashable, Sendable {
    let code: String
    let description: String
}

enum OiseMobDisruptionStatus {
    case active
    case upcoming
}

enum OiseMobDisruptionFormatting {
    private static let isoDateParser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        // Dates Cityway sans fuseau = heure locale France.
        formatter.timeZone = TimeZone(identifier: "Europe/Paris")
        return formatter
    }()

    /// Instant System : `2026-07-15T03:00:00+0200`
    private static let isoOffsetParser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    private static let frDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        formatter.locale = Locale(identifier: "fr_FR")
        return formatter
    }()

    static func parseDate(_ value: String) -> Date? {
        if let date = isoDateParser.date(from: value) { return date }
        if let date = isoOffsetParser.date(from: value) { return date }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: value) { return date }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: value)
    }

    static func formatDate(_ value: String) -> String {
        guard let date = parseDate(value) else { return value }
        return frDateFormatter.string(from: date)
    }

    static func periodLabel(_ disruption: OiseMobDisruption) -> String? {
        let start = disruption.effectiveStartDate.trimmingCharacters(in: .whitespacesAndNewlines)
        let end = disruption.effectiveEndDate.trimmingCharacters(in: .whitespacesAndNewlines)
        if !start.isEmpty && !end.isEmpty { return "Du \(formatDate(start)) au \(formatDate(end))" }
        if !start.isEmpty { return "À partir du \(formatDate(start))" }
        if !end.isEmpty { return "Jusqu’au \(formatDate(end))" }
        return nil
    }

    static func statusOf(_ disruption: OiseMobDisruption, at now: Date = Date()) -> OiseMobDisruptionStatus {
        if let periods = disruption.sourceActivePeriods {
            return periods.isEmpty || periods.contains(where: { $0.contains(now) }) ? .active : .upcoming
        }
        guard let start = parseDate(disruption.effectiveStartDate) else { return .active }
        return start <= now ? .active : .upcoming
    }

    /// Visibility at wall-clock time, including future periods but excluding an
    /// expired source and alerts whose last period has ended.
    static func isRelevant(_ disruption: OiseMobDisruption, at now: Date = Date()) -> Bool {
        if let periods = disruption.sourceActivePeriods {
            guard let expiry = disruption.sourceExpiresAt, expiry > now else { return false }
            return periods.isEmpty || periods.contains { $0.end == nil || $0.end! > now }
        }
        return isCurrentlyActive(disruption, at: now) || statusOf(disruption, at: now) == .upcoming
    }

    static func isCurrentlyActive(_ disruption: OiseMobDisruption, at referenceDate: Date = Date(),
                                  observedAt now: Date = Date()) -> Bool {
        if let periods = disruption.sourceActivePeriods {
            guard let expiry = disruption.sourceExpiresAt, expiry > now else { return false }
            return periods.isEmpty || periods.contains { $0.contains(referenceDate) }
        }
        guard let start = parseDate(disruption.effectiveStartDate),
              let end = parseDate(disruption.effectiveEndDate) else { return false }
        return referenceDate >= start && referenceDate <= end
    }

    /// Plage journalière en minutes depuis minuit (ex. 20h→6h = 1200…360).
    struct DailyTimeWindow: Equatable {
        let startMinutes: Int
        let endMinutes: Int
    }

    /**
     Extrait les plages horaires journalières du texte API
     (« entre 20h00 et 6h00 », « de 22h à 5h »).
     */
    static func parseDailyTimeWindows(from text: String?) -> [DailyTimeWindow] {
        guard let text, !text.isEmpty else { return [] }
        let plain = stripHTML(text)
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "fr_FR"))
            .replacingOccurrences(of: "\u{00a0}", with: " ")
        guard !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }

        let pattern =
            #"(?:entre|de)\s+(\d{1,2})\s*(?:h(?:eures?)?|:)\s*(\d{2})?\s*(?:et|a|-|–|—)\s*(\d{1,2})\s*(?:h(?:eures?)?|:)\s*(\d{2})?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }

        let range = NSRange(plain.startIndex..<plain.endIndex, in: plain)
        var windows: [DailyTimeWindow] = []
        regex.enumerateMatches(in: plain, options: [], range: range) { match, _, _ in
            guard let match else { return }
            func group(_ idx: Int) -> String? {
                let r = match.range(at: idx)
                guard r.location != NSNotFound, let swift = Range(r, in: plain) else { return nil }
                return String(plain[swift])
            }
            guard let startHourStr = group(1), let endHourStr = group(3),
                  let startHour = Int(startHourStr), let endHour = Int(endHourStr),
                  startHour <= 23, endHour <= 23 else { return }
            let startMin = group(2).flatMap(Int.init) ?? 0
            let endMin = group(4).flatMap(Int.init) ?? 0
            guard startMin <= 59, endMin <= 59 else { return }
            let startMinutes = startHour * 60 + startMin
            let endMinutes = endHour * 60 + endMin
            guard startMinutes != endMinutes else { return }
            windows.append(DailyTimeWindow(startMinutes: startMinutes, endMinutes: endMinutes))
        }
        return windows
    }

    static func dailyTimeWindows(from disruption: OiseMobDisruption) -> [DailyTimeWindow] {
        parseDailyTimeWindows(from: "\(disruption.title)\n\(disruption.description ?? "")")
    }

    /// true si `referenceDate` tombe dans la plage (gère le wrap minuit 20h→6h).
    static func isWithinDailyTimeWindow(_ referenceDate: Date, window: DailyTimeWindow) -> Bool {
        let minutes =
            Calendar.current.component(.hour, from: referenceDate) * 60
            + Calendar.current.component(.minute, from: referenceDate)
        if window.startMinutes < window.endMinutes {
            return minutes >= window.startMinutes && minutes < window.endMinutes
        }
        return minutes >= window.startMinutes || minutes < window.endMinutes
    }

    /**
     Perturbation qui impacte vraiment le service à `referenceDate` :
     calendrier API + éventuelle plage horaire journalière du texte
     (ex. travaux de nuit 20h–6h → pas d’arrêts barrés en journée).
     */
    static func affectsService(
        _ disruption: OiseMobDisruption,
        at referenceDate: Date = Date()
    ) -> Bool {
        guard isCurrentlyActive(disruption, at: referenceDate) else { return false }
        if disruption.sourceActivePeriods != nil { return true }
        let windows = dailyTimeWindows(from: disruption)
        if windows.isEmpty { return true }
        return windows.contains { isWithinDailyTimeWindow(referenceDate, window: $0) }
    }

    static func stripHTML(_ html: String) -> String {
        html
            .replacingOccurrences(of: "<br>|<br/>|<br />|</p>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func lineNumberMatches(apiLineNumber: String, routeShortName: String) -> Bool {
        lineMatches(
            apiLineNumber: apiLineNumber,
            apiLineCode: nil,
            routeShortName: routeShortName,
            routeId: nil
        )
    }

    static func lineMatches(
        apiLine: OiseMobLine,
        routeShortName: String,
        routeId: String? = nil
    ) -> Bool {
        if apiLine.networkId == IDFMTrafficService.catalogNetworkId {
            return routeId == apiLine.id
        }
        return lineMatches(
            apiLineNumber: apiLine.number,
            apiLineCode: apiLine.code,
            routeShortName: routeShortName,
            routeId: routeId
        )
    }

    static func lineMatches(
        citywayLine: CitywayLine,
        routeShortName: String,
        routeId: String? = nil
    ) -> Bool {
        lineMatches(
            apiLineNumber: citywayLine.number ?? "",
            apiLineCode: citywayLine.code,
            routeShortName: routeShortName,
            routeId: routeId
        )
    }

    private static func lineMatches(
        apiLineNumber: String,
        apiLineCode: String?,
        routeShortName: String,
        routeId: String?
    ) -> Bool {
        let routeCandidates = [routeShortName, routeId]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .filter { !$0.isEmpty }
        let apiCandidates = [apiLineNumber, apiLineCode]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .filter { !$0.isEmpty }

        for route in routeCandidates {
            for api in apiCandidates {
                if route == api { return true }
                if route == "M1", api == "ME1" { return true }
                if route == "ME1", api == "M1" { return true }
                if route == "M2", api == "ME2" { return true }
                if route == "ME2", api == "M2" { return true }
                // Amétis : navette M1 parfois codée NAM1
                if route == "M1", api == "NAM1" { return true }
                if route == "NAM1", api == "M1" { return true }
                // Ilévia : tram interne = 71 / fiches PDF "RT"
                if route == "TRAM", api == "71" || api == "RT" { return true }
                if route == "71" || route == "RT", api == "TRAM" { return true }
                if route == "RT", api == "71" { return true }
                if route == "71", api == "RT" { return true }
            }
        }
        return false
    }

    static func severityStyle(for disruption: OiseMobDisruption) -> (label: String, background: String, foreground: String) {
        if disruption.type == "Travaux" {
            return ("Travaux", "fee2e2", "991b1b")
        }
        if disruption.type == "Arrêt non desservi" {
            return ("Arrêt non desservi", "fed7aa", "9a3412")
        }
        return (disruption.type.isEmpty ? "Information" : disruption.type, "dbeafe", "1e40af")
    }
}

@MainActor
private enum CitywayNetworkLookup {
    static func code(for networkId: String) async -> Int? {
        try? await CitywayNetworkCatalog.shared.load()
        return CitywayNetworkCatalog.shared.citywayCode(forNetworkId: networkId)
    }
}

private struct AgencyNetworkCodeRow: Decodable {
    let networkCode: Int?
}

actor OiseMobDisruptionService {
    static let shared = OiseMobDisruptionService()

    /// `IncludeIncomings=true` : comme le site Oise Mobilité, pour inclure les
    /// perturbations publiées mais pas encore démarrées (« à venir »).
    private let url = URL(string: "https://api.oisemob.cityway.fr/disrupt/api/v1/fr/disruptions?IncludeIncomings=true")!

    func fetchDisruptions() async throws -> [OiseMobDisruption] {
        async let oiseTask = fetchOiseMobDisruptions()
        async let instantTask = InstantSystemDisruptionService.shared.fetchDisruptions()
        async let ileviaTask = IleviaDisruptionService.shared.fetchDisruptions()
        async let idfmTask = IDFMTrafficService.shared.fetchDisruptions()
        // One provider outage must not hide the other networks' traffic feed.
        let oise = try? await oiseTask
        let instant = try? await instantTask
        let ilevia = try? await ileviaTask
        let idfm = try? await idfmTask
        guard oise != nil || instant != nil || ilevia != nil || idfm != nil else {
            throw URLError(.cannotLoadFromNetwork)
        }
        return (oise ?? []) + (instant ?? []) + (ilevia ?? []) + (idfm ?? [])
    }

    private func fetchOiseMobDisruptions() async throws -> [OiseMobDisruption] {
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        let (data, _) = try await URLSession.shared.data(for: request)
        let response = try JSONDecoder().decode(OiseMobResponse.self, from: data)
        return response.data.filter(\.isPublished)
    }

    /// Retourne `(perturbations pour la ligne, citywayNetworkId résolu)`.
    /// - Parameter activeOnlyAt: si non `nil`, ne garde que les perturbations actives à cette date
    ///   (bannière info trafic). Passer `nil` pour toutes les perturbations publiées de la ligne
    ///   (matching `affectedStops` sur l'horaire du trajet).
    func disruptionsForLine(
        networkId: String,
        routeShortName: String,
        routeId: String? = nil,
        activeOnlyAt referenceDate: Date? = Date()
    ) async -> (disruptions: [OiseMobDisruption], citywayNetworkId: Int?) {
        if IDFMTransportSource.matches(networkId) {
            let items = await IDFMTrafficService.shared.disruptionsForLine(routeId: routeId, activeOnlyAt: referenceDate)
            // No Cityway affected-stop text heuristics apply to GTFS alerts.
            return (items, nil)
        }
        let trimmedName = routeShortName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return ([], nil) }

        // Amétis (Instant System) — même contrat que Cityway Oise Mob.
        if let isSource = InstantSystemNetworkSource.source(forTumNetworkId: networkId) {
            let items = await InstantSystemDisruptionService.shared.disruptionsForLine(
                networkId: networkId,
                routeShortName: trimmedName,
                routeId: routeId,
                activeOnlyAt: referenceDate
            )
            return (items, isSource.networkId)
        }

        // Ilévia (MEL GeoServer)
        if IleviaTrafficSource.matches(tumNetworkId: networkId) {
            let items = await IleviaDisruptionService.shared.disruptionsForLine(
                networkId: networkId,
                routeShortName: trimmedName,
                routeId: routeId,
                activeOnlyAt: referenceDate
            )
            return (items, IleviaTrafficSource.catalogNetworkId)
        }

        do {
            guard let citywayNetworkId = await lookupCitywayNetworkId(for: networkId) else {
                return ([], nil)
            }

            let allDisruptions = try await fetchOiseMobDisruptions()
            let filtered = allDisruptions
                .filter { disruption in
                    if let referenceDate {
                        guard OiseMobDisruptionFormatting.isCurrentlyActive(disruption, at: referenceDate) else {
                            return false
                        }
                    }
                    return disruption.affectedLines.contains { line in
                        line.networkId == citywayNetworkId
                            && OiseMobDisruptionFormatting.lineMatches(
                                apiLine: line,
                                routeShortName: trimmedName,
                                routeId: routeId
                            )
                    }
                }
                .sorted { $0.effectiveStartDate > $1.effectiveStartDate }
            return (filtered, citywayNetworkId)
        } catch {
            return ([], nil)
        }
    }

    /// Renvoie tous les `number`/`code` (≃ route_short_name) des lignes ayant
    /// une perturbation en cours ou à venir pour le réseau `networkId`.
    func disruptedLineShortNames(networkId: String) async -> Set<String> {
        // For IDFM these keys are raw route IDs. Short names are not unique.
        if IDFMTransportSource.matches(networkId) {
            return await IDFMTrafficService.shared.disruptedRouteIds()
        }
        // Amétis / Instant System en priorité si le réseau y est branché.
        let instantNames = await InstantSystemDisruptionService.shared
            .disruptedLineShortNames(networkId: networkId)
        if !instantNames.isEmpty { return instantNames }
        if InstantSystemNetworkSource.source(forTumNetworkId: networkId) != nil {
            return instantNames
        }

        if IleviaTrafficSource.matches(tumNetworkId: networkId) {
            return await IleviaDisruptionService.shared.disruptedLineShortNames(networkId: networkId)
        }

        guard let citywayNetworkId = await lookupCitywayNetworkId(for: networkId) else { return [] }
        let now = Date()
        do {
            let all = try await fetchOiseMobDisruptions()
            var result = Set<String>()
            for disruption in all {
                let relevant = OiseMobDisruptionFormatting.isCurrentlyActive(disruption, at: now)
                    || OiseMobDisruptionFormatting.statusOf(disruption) == .upcoming
                guard relevant else { continue }
                for line in disruption.affectedLines where line.networkId == citywayNetworkId {
                    result.insert(line.number.uppercased())
                    if let code = line.code { result.insert(code.uppercased()) }
                }
            }
            return result
        } catch {
            return []
        }
    }

    private func lookupCitywayNetworkId(for networkId: String) async -> Int? {
        if let fromCatalog = await CitywayNetworkLookup.code(for: networkId) {
            return fromCatalog
        }

        let agencies: [AgencyNetworkCodeRow] = (try? await SupabaseService.shared.fetch(
            from: "agency",
            query: ["network_id": "eq.\(networkId)"],
            select: "network_code"
        )) ?? []
        return agencies.compactMap(\.networkCode).first
    }
}

// MARK: - Instant System (Amétis / plan.ametis.fr)

/// Réseaux Instant System branchés sur Info Trafic.
/// API : `https://prod.instant-system.com/InstantCore/v3/networks/{id}/lines/disruptions`
enum InstantSystemNetworkSource: CaseIterable {
    case ametis

    /// Identifiant Instant System (`80` = Amétis Amiens).
    var networkId: Int {
        switch self {
        case .ametis: return 80
        }
    }

    /// `network_id` TUM / variants connus.
    var tumNetworkIds: Set<String> {
        switch self {
        case .ametis: return ["KEOL", "keol", "ami-amiens"]
        }
    }

    var displayName: String {
        switch self {
        case .ametis: return "Amétis"
        }
    }

    var agencyName: String {
        switch self {
        case .ametis: return "Keolis Amiens"
        }
    }

    var region: String {
        switch self {
        case .ametis: return "Hauts-de-France"
        }
    }

    static func source(forTumNetworkId networkId: String) -> InstantSystemNetworkSource? {
        let key = networkId.trimmingCharacters(in: .whitespacesAndNewlines)
        return allCases.first { $0.tumNetworkIds.contains(key) || $0.tumNetworkIds.contains(key.uppercased()) }
    }

    static func source(forInstantSystemNetworkId id: Int) -> InstantSystemNetworkSource? {
        allCases.first { $0.networkId == id }
    }
}

private struct InstantSystemLinesDisruptionsResponse: Decodable {
    let disruptions: [InstantSystemDisruption]?
}

private struct InstantSystemDisruption: Decodable {
    let id: String
    let title: String
    let message: String?
    let messages: [InstantSystemMessage]?
    let level: String?
    let category: String?
    let criticity: String?
    let startValidity: String
    let endValidity: String
    let lines: [InstantSystemLine]?
}

private struct InstantSystemMessage: Decodable {
    let text: String?
}

private struct InstantSystemLine: Decodable {
    let id: String
    let sName: String?
    let lName: String?
    let mode: String?
    let color: String?
    let textColor: String?
}

actor InstantSystemDisruptionService {
    static let shared = InstantSystemDisruptionService()

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.httpAdditionalHeaders = [
            "Accept": "application/json",
            "User-Agent": "BusConnect/iOS"
        ]
        return URLSession(configuration: config)
    }()

    /// Toutes les perturbations Instant System, mappées au modèle Info Trafic existant.
    func fetchDisruptions() async throws -> [OiseMobDisruption] {
        var merged: [OiseMobDisruption] = []
        for source in InstantSystemNetworkSource.allCases {
            let items = try await fetchDisruptions(for: source)
            merged.append(contentsOf: items)
        }
        return merged
    }

    func fetchDisruptions(for source: InstantSystemNetworkSource) async throws -> [OiseMobDisruption] {
        let url = URL(
            string: "https://prod.instant-system.com/InstantCore/v3/networks/\(source.networkId)/lines/disruptions"
        )!
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        let decoded = try JSONDecoder().decode(InstantSystemLinesDisruptionsResponse.self, from: data)
        let unique = Dictionary(grouping: decoded.disruptions ?? [], by: \.id)
            .compactMap(\.value.first)
        var mapped = unique.map { mapDisruption($0, source: source) }

        // Certains plans PDF ne sont que sur la page web (pas dans le JSON API).
        if source == .ametis {
            let webByTitle = await fetchAmetisWebAttachmentsByTitle()
            if !webByTitle.isEmpty {
                mapped = mapped.map { enrich($0, webAttachmentsByTitle: webByTitle) }
            }
        }
        return mapped
    }

    /// Perturbations d'une ligne TUM (KEOL / Amétis).
    func disruptionsForLine(
        networkId: String,
        routeShortName: String,
        routeId: String? = nil,
        activeOnlyAt referenceDate: Date? = nil
    ) async -> [OiseMobDisruption] {
        guard let source = InstantSystemNetworkSource.source(forTumNetworkId: networkId) else {
            return []
        }
        let trimmed = routeShortName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        do {
            let all = try await fetchDisruptions(for: source)
            return all.filter { disruption in
                if let referenceDate {
                    guard OiseMobDisruptionFormatting.isCurrentlyActive(disruption, at: referenceDate) else {
                        return false
                    }
                }
                return disruption.affectedLines.contains { line in
                    OiseMobDisruptionFormatting.lineMatches(
                        apiLine: line,
                        routeShortName: trimmed,
                        routeId: routeId
                    )
                }
            }
            .sorted { $0.effectiveStartDate > $1.effectiveStartDate }
        } catch {
            return []
        }
    }

    func disruptedLineShortNames(networkId: String) async -> Set<String> {
        guard let source = InstantSystemNetworkSource.source(forTumNetworkId: networkId) else {
            return []
        }
        let now = Date()
        do {
            let all = try await fetchDisruptions(for: source)
            var result = Set<String>()
            for disruption in all {
                let relevant = OiseMobDisruptionFormatting.isCurrentlyActive(disruption, at: now)
                    || OiseMobDisruptionFormatting.statusOf(disruption) == .upcoming
                guard relevant else { continue }
                for line in disruption.affectedLines {
                    let number = line.number.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    if !number.isEmpty { result.insert(number) }
                    if let code = line.code?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                       !code.isEmpty {
                        result.insert(code)
                    }
                }
            }
            return result
        } catch {
            return []
        }
    }

    private func mapDisruption(
        _ disruption: InstantSystemDisruption,
        source: InstantSystemNetworkSource
    ) -> OiseMobDisruption {
        let rawHTML = disruption.messages?.compactMap(\.text).first
            ?? disruption.message
            ?? ""
        let attachments = Self.attachmentsFromHTML(rawHTML)
        // Description sans les CTA « cliquez ici » (le lien est dans attachments).
        let description: String? = {
            guard !rawHTML.isEmpty else { return nil }
            var text = rawHTML
            if !attachments.isEmpty {
                text = text.replacingOccurrences(
                    of: #"<p[^>]*>\s*Pour visualiser[^<]*<a[^>]*>.*?</a>\s*!?\s*</p>"#,
                    with: "",
                    options: [.regularExpression, .caseInsensitive]
                )
            }
            return text.isEmpty ? nil : text
        }()
        let typeLabel: String = {
            let title = disruption.title.lowercased()
            if title.contains("travaux") { return "Travaux" }
            if title.contains("arrêt") || title.contains("non desserv") { return "Arrêt non desservi" }
            if title.contains("déviation") || title.contains("deviation") { return "Déviation" }
            if (disruption.category ?? "").uppercased() == "INFO" { return "Information" }
            return disruption.category?.capitalized ?? "Information"
        }()
        let isMajor = (disruption.criticity ?? "").uppercased() == "MAJOR"
            || (disruption.level ?? "").uppercased() == "CRITICAL"

        let lines = (disruption.lines ?? []).map { line -> OiseMobLine in
            let short = (line.sName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let color: String? = {
                guard let raw = line.color?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                    return nil
                }
                return raw.hasPrefix("#") ? raw : "#\(raw)"
            }()
            return OiseMobLine(
                id: line.id,
                name: line.lName ?? short,
                number: short,
                code: short,
                color: color,
                transportMode: (line.mode ?? "BUS").uppercased(),
                networkId: source.networkId,
                networkName: "\(source.displayName) - \(source.agencyName)",
                affectedDirections: nil
            )
        }

        return OiseMobDisruption(
            id: "is-\(source.networkId)-\(disruption.id)",
            type: typeLabel,
            title: disruption.title,
            description: description,
            effectiveStartDate: disruption.startValidity,
            effectiveEndDate: disruption.endValidity,
            isMajor: isMajor,
            isPublished: true,
            affectedLines: lines,
            attachments: attachments,
            cause: nil,
            effect: nil
        )
    }

    /// Extrait les liens PDF / plans de déviation du HTML Instant System
    /// (ex. « Pour visualiser le plan de déviation, cliquez ici ! »).
    private static func attachmentsFromHTML(_ html: String) -> [OiseMobAttachment] {
        guard !html.isEmpty else { return [] }
        let pattern = #"<a[^>]+href=["']([^"']+)["'][^>]*>(.*?)</a>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var seen = Set<String>()
        var result: [OiseMobAttachment] = []

        for match in matches {
            guard match.numberOfRanges >= 3,
                  let urlRange = Range(match.range(at: 1), in: html),
                  let labelRange = Range(match.range(at: 2), in: html) else { continue }
            let url = String(html[urlRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty, seen.insert(url).inserted else { continue }
            guard url.hasPrefix("http://") || url.hasPrefix("https://") else { continue }

            let label = deviationPlanLabel(for: url, anchorText: String(html[labelRange]), surroundingHTML: html)
            result.append(OiseMobAttachment(id: url, label: label, url: url))
        }
        return result
    }

    /// Complète les PDF présents uniquement sur https://www.plan.ametis.fr/fr/traffic-infos
    private func fetchAmetisWebAttachmentsByTitle() async -> [String: [OiseMobAttachment]] {
        let pageURL = URL(string: "https://www.plan.ametis.fr/fr/traffic-infos")!
        var request = URLRequest(url: pageURL)
        request.setValue("text/html", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return [:]
            }
            guard let html = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .isoLatin1) else { return [:] }
            return Self.parseAmetisTrafficInfosHTML(html)
        } catch {
            return [:]
        }
    }

    private static func parseAmetisTrafficInfosHTML(_ html: String) -> [String: [OiseMobAttachment]] {
        let titlePattern = #"class="is-Disruption-Item-Header-Title"[^>]*>(.*?)</p>"#
        guard let titleRegex = try? NSRegularExpression(
            pattern: titlePattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return [:] }

        let linkPattern = #"<a[^>]+href=["'](https?://[^"']+)["'][^>]*>(.*?)</a>"#
        guard let linkRegex = try? NSRegularExpression(
            pattern: linkPattern,
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else { return [:] }

        let ns = html as NSString
        let titleMatches = titleRegex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var result: [String: [OiseMobAttachment]] = [:]

        for (index, match) in titleMatches.enumerated() {
            guard let titleRange = Range(match.range(at: 1), in: html) else { continue }
            let title = OiseMobDisruptionFormatting.stripHTML(String(html[titleRange]))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }

            let start = match.range.location + match.range.length
            let end: Int = {
                if index + 1 < titleMatches.count {
                    return titleMatches[index + 1].range.location
                }
                return min(ns.length, start + 8000)
            }()
            guard end > start else { continue }
            let chunkRange = NSRange(location: start, length: end - start)
            let chunk = ns.substring(with: chunkRange)

            var attachments: [OiseMobAttachment] = []
            var seen = Set<String>()
            let linkMatches = linkRegex.matches(in: chunk, range: NSRange(location: 0, length: (chunk as NSString).length))
            for linkMatch in linkMatches {
                guard linkMatch.numberOfRanges >= 3,
                      let urlRange = Range(linkMatch.range(at: 1), in: chunk),
                      let labelRange = Range(linkMatch.range(at: 2), in: chunk) else { continue }
                let url = String(chunk[urlRange])
                guard seen.insert(url).inserted else { continue }
                // Ignorer les liens internes du site (accueil, etc.)
                if url.contains("plan.ametis.fr") && !url.lowercased().hasSuffix(".pdf") { continue }
                guard url.lowercased().contains(".pdf")
                        || url.contains("storage.googleapis.com")
                        || url.contains("uploads-prod") else { continue }

                let label = deviationPlanLabel(
                    for: url,
                    anchorText: String(chunk[labelRange]),
                    surroundingHTML: chunk
                )
                attachments.append(OiseMobAttachment(id: url, label: label, url: url))
            }
            if !attachments.isEmpty {
                let key = normalizeTitleKey(title)
                result[key, default: []].append(contentsOf: attachments)
            }
        }

        // Déduplique les URLs par titre
        for key in result.keys {
            var seen = Set<String>()
            result[key] = result[key]?.filter { att in
                guard let url = att.url else { return false }
                return seen.insert(url).inserted
            }
        }
        return result
    }

    private func enrich(
        _ disruption: OiseMobDisruption,
        webAttachmentsByTitle: [String: [OiseMobAttachment]]
    ) -> OiseMobDisruption {
        let key = Self.normalizeTitleKey(disruption.title)
        guard let extras = webAttachmentsByTitle[key], !extras.isEmpty else { return disruption }

        var seen = Set(disruption.attachments.compactMap(\.url))
        let mergedExtras = extras.filter { att in
            guard let url = att.url else { return false }
            return seen.insert(url).inserted
        }
        guard !mergedExtras.isEmpty else { return disruption }

        return OiseMobDisruption(
            id: disruption.id,
            type: disruption.type,
            title: disruption.title,
            description: disruption.description,
            effectiveStartDate: disruption.effectiveStartDate,
            effectiveEndDate: disruption.effectiveEndDate,
            isMajor: disruption.isMajor,
            isPublished: disruption.isPublished,
            affectedLines: disruption.affectedLines,
            attachments: disruption.attachments + mergedExtras,
            cause: disruption.cause,
            effect: disruption.effect
        )
    }

    private static func normalizeTitleKey(_ title: String) -> String {
        title
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    private static func deviationPlanLabel(
        for url: String,
        anchorText: String,
        surroundingHTML: String
    ) -> String {
        let file = (URL(string: url)?.lastPathComponent ?? "")
            .replacingOccurrences(of: ".pdf", with: "", options: .caseInsensitive)
        let fileLower = file.lowercased()

        // Ex. travaux-avenue-de-la-Paix-n2.pdf / ...-L.pdf
        if let dash = fileLower.split(separator: "-").last, dash.count <= 4, dash != "2026", dash != "juillet" {
            let suffix = String(dash).uppercased()
            if suffix.rangeOfCharacter(from: .decimalDigits) != nil || suffix.count <= 3 {
                return "Pour visualiser le plan de déviation (\(suffix)), cliquez ici !"
            }
        }

        let lower = surroundingHTML.lowercased()
        if lower.contains("plan de déviation") || lower.contains("plan de deviation") || fileLower.contains("travaux") {
            return "Pour visualiser le plan de déviation, cliquez ici !"
        }

        let rawLabel = OiseMobDisruptionFormatting.stripHTML(anchorText)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !rawLabel.isEmpty, rawLabel.lowercased() != "ici", rawLabel.lowercased() != "ici !" {
            return rawLabel
        }
        if url.lowercased().hasSuffix(".pdf") {
            return "Pour visualiser le plan de déviation, cliquez ici !"
        }
        return "Voir le document"
    }
}

// MARK: - Ilévia (MEL open data / GeoServer)

/// Info trafic Ilévia via l'open data Métropole Européenne de Lille.
/// Source : `dsp_ilevia:perturbations` (aussi utilisée par transportmel.fr).
enum IleviaTrafficSource {
    /// Identifiant synthétique pour le regroupement Info Trafic (hors codes Cityway).
    static let catalogNetworkId = 90590
    static let tumNetworkIds: Set<String> = ["ILE", "ile", "ilevia", "ILEVIA"]
    static let displayName = "Ilévia"
    static let agencyName = "Keolis Lille"
    static let region = "Hauts-de-France"
    static let apiURL = URL(
        string: "https://data.lillemetropole.fr/geoserver/ogc/features/v1/collections/dsp_ilevia:perturbations/items?f=application%2Fjson&limit=500"
    )!

    static func matches(tumNetworkId: String) -> Bool {
        let key = tumNetworkId.trimmingCharacters(in: .whitespacesAndNewlines)
        return tumNetworkIds.contains(key) || tumNetworkIds.contains(key.uppercased())
    }
}

private struct IleviaGeoJSONResponse: Decodable {
    let features: [IleviaGeoJSONFeature]?
    let numberMatched: Int?
    let numberReturned: Int?
}

private struct IleviaGeoJSONFeature: Decodable {
    let properties: IleviaPerturbationProperties?
}

private struct IleviaPerturbationProperties: Decodable {
    let identifiantPerturbation: String?
    let typePerturbation: String?
    let heureFinPrevue: String?
    let cible: String?
    let identifiantMessage: String?
    let message: String?
    let dateModification: String?
    let objectid: Int?

    enum CodingKeys: String, CodingKey {
        case identifiantPerturbation = "identifiant_perturbation"
        case typePerturbation = "type_perturbation"
        case heureFinPrevue = "heure_fin_prevue"
        case cible
        case identifiantMessage = "identifiant_message"
        case message
        case dateModification = "date_modification"
        case objectid
    }
}

actor IleviaDisruptionService {
    static let shared = IleviaDisruptionService()

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.httpAdditionalHeaders = [
            "Accept": "application/geo+json, application/json",
            "User-Agent": "BusConnect/iOS"
        ]
        return URLSession(configuration: config)
    }()

    func fetchDisruptions() async throws -> [OiseMobDisruption] {
        var request = URLRequest(url: IleviaTrafficSource.apiURL)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        let decoded = try JSONDecoder().decode(IleviaGeoJSONResponse.self, from: data)
        return Self.mapFeatures(decoded.features ?? [])
    }

    func disruptionsForLine(
        networkId: String,
        routeShortName: String,
        routeId: String? = nil,
        activeOnlyAt referenceDate: Date? = nil
    ) async -> [OiseMobDisruption] {
        guard IleviaTrafficSource.matches(tumNetworkId: networkId) else { return [] }
        let trimmed = routeShortName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        do {
            let all = try await fetchDisruptions()
            return all.filter { disruption in
                if let referenceDate {
                    guard OiseMobDisruptionFormatting.isCurrentlyActive(disruption, at: referenceDate) else {
                        return false
                    }
                }
                return disruption.affectedLines.contains { line in
                    OiseMobDisruptionFormatting.lineMatches(
                        apiLine: line,
                        routeShortName: trimmed,
                        routeId: routeId
                    )
                }
            }
            .sorted { $0.effectiveStartDate > $1.effectiveStartDate }
        } catch {
            return []
        }
    }

    func disruptedLineShortNames(networkId: String) async -> Set<String> {
        guard IleviaTrafficSource.matches(tumNetworkId: networkId) else { return [] }
        let now = Date()
        do {
            let all = try await fetchDisruptions()
            var result = Set<String>()
            for disruption in all {
                let relevant = OiseMobDisruptionFormatting.isCurrentlyActive(disruption, at: now)
                    || OiseMobDisruptionFormatting.statusOf(disruption) == .upcoming
                guard relevant else { continue }
                for line in disruption.affectedLines {
                    let number = line.number.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    if !number.isEmpty { result.insert(number) }
                    if let code = line.code?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                       !code.isEmpty {
                        result.insert(code)
                    }
                }
            }
            return result
        } catch {
            return []
        }
    }

    private static func mapFeatures(_ features: [IleviaGeoJSONFeature]) -> [OiseMobDisruption] {
        var grouped: [String: (props: IleviaPerturbationProperties, lines: Set<String>)] = [:]

        for feature in features {
            guard let props = feature.properties else { continue }
            let pid = (props.identifiantPerturbation ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pid.isEmpty else { continue }
            var lines = grouped[pid]?.lines ?? []
            for code in lineCodes(from: props.cible) {
                lines.insert(code)
            }
            if let existing = grouped[pid] {
                let newMsg = props.message ?? ""
                let oldMsg = existing.props.message ?? ""
                let keepProps = newMsg.count > oldMsg.count ? props : existing.props
                grouped[pid] = (keepProps, lines.union(existing.lines))
            } else {
                grouped[pid] = (props, lines)
            }
        }

        return grouped.map { id, bundle in
            mapDisruption(id: id, props: bundle.props, lineCodes: bundle.lines.sorted())
        }
        .sorted { $0.effectiveStartDate > $1.effectiveStartDate }
    }

    private static func lineCodes(from cible: String?) -> [String] {
        guard let cible, !cible.isEmpty else { return [] }
        let pattern = #"LineRef::([^:]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            return []
        }
        let ns = cible as NSString
        let matches = regex.matches(in: cible, range: NSRange(location: 0, length: ns.length))
        return matches.compactMap { match -> String? in
            guard match.numberOfRanges >= 2,
                  let range = Range(match.range(at: 1), in: cible) else { return nil }
            var code = String(cible[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            if code == "71" { code = "TRAM" } // doc MEL
            return code.isEmpty ? nil : code
        }
    }

    private static func mapDisruption(
        id: String,
        props: IleviaPerturbationProperties,
        lineCodes: [String]
    ) -> OiseMobDisruption {
        let rawHTML = props.message ?? ""
        let plain = OiseMobDisruptionFormatting.stripHTML(rawHTML)
            .replacingOccurrences(of: "►", with: "•")
            .replacingOccurrences(of: "▶", with: "•")
        let title = deriveTitle(from: plain)
        let typeLabel = deriveType(from: props.typePerturbation, message: plain)
        let dates = deriveDates(props: props, plainMessage: plain)

        let lines = lineCodes.map { code in
            OiseMobLine(
                id: "ilevia-\(code)",
                name: code,
                number: code,
                code: code,
                color: nil,
                transportMode: transportMode(for: code),
                networkId: IleviaTrafficSource.catalogNetworkId,
                networkName: "\(IleviaTrafficSource.displayName) - \(IleviaTrafficSource.agencyName)",
                affectedDirections: nil
            )
        }

        let externalId = id
            .replacingOccurrences(of: "ILEVIA:Item::", with: "")
            .replacingOccurrences(of: ":LOC", with: "")

        return OiseMobDisruption(
            id: "ilevia-\(externalId)",
            type: typeLabel,
            title: title,
            description: plain.isEmpty ? nil : plain,
            effectiveStartDate: dates.start,
            effectiveEndDate: dates.end,
            isMajor: typeLabel == "Travaux" || plain.localizedCaseInsensitiveContains("interrompu"),
            isPublished: true,
            affectedLines: lines,
            attachments: [],
            cause: nil,
            effect: nil
        )
    }

    private static func transportMode(for code: String) -> String {
        let upper = code.uppercased()
        if upper == "TRAM" || upper == "T" { return "TRAMWAY" }
        if upper.hasPrefix("M") && upper.dropFirst().allSatisfy(\.isNumber) { return "METRO" }
        return "BUS"
    }

    private static func deriveTitle(from plain: String) -> String {
        let trimmed = plain.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Info trafic Ilévia" }
        let first = trimmed.split(whereSeparator: { $0 == "." || $0 == ":" || $0 == "\n" }).first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? trimmed
        if first.count <= 90 { return first }
        return String(first.prefix(89)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    private static func deriveType(from apiType: String?, message: String) -> String {
        let lower = "\(apiType ?? "") \(message)".lowercased()
        if lower.contains("travaux") { return "Travaux" }
        if lower.contains("déviation") || lower.contains("deviation") { return "Déviation" }
        if lower.contains("non desserv") || lower.contains("arrêt") { return "Arrêt non desservi" }
        if let apiType, !apiType.isEmpty { return apiType }
        return "Information"
    }

    private static func deriveDates(
        props: IleviaPerturbationProperties,
        plainMessage: String
    ) -> (start: String, end: String) {
        let apiEnd = props.heureFinPrevue ?? ""
        let apiUpdated = props.dateModification ?? ""
        let parsed = parseMessageDateRange(plainMessage)

        let end: String = {
            if let parsedEnd = parsed.end,
               let apiEndDate = OiseMobDisruptionFormatting.parseDate(apiEnd),
               parsedEnd > apiEndDate {
                return isoString(parsedEnd)
            }
            if !apiEnd.isEmpty { return apiEnd }
            if let parsedEnd = parsed.end { return isoString(parsedEnd) }
            return apiUpdated
        }()

        let start: String = {
            if let parsedStart = parsed.start { return isoString(parsedStart) }
            if !apiUpdated.isEmpty { return apiUpdated }
            // Fallback : début de journée Paris
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: "Europe/Paris") ?? .current
            let startOfDay = cal.startOfDay(for: Date())
            return isoString(startOfDay)
        }()

        return (start, end)
    }

    private static func parseMessageDateRange(_ text: String) -> (start: Date?, end: Date?) {
        // Du 11/05/2026 au 11/08/2026 | Du 06/07 au 30/08/2026 | jusqu'au 14/08/2026
        let year = Calendar.current.component(.year, from: Date())
        let rangePattern = #"[Dd]u\s+(\d{1,2})/(\d{1,2})(?:/(\d{2,4}))?\s+au\s+(\d{1,2})/(\d{1,2})(?:/(\d{2,4}))?"#
        if let regex = try? NSRegularExpression(pattern: rangePattern),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           match.numberOfRanges >= 7 {
            let start = dateFromMatch(text, match, dayAt: 1, monthAt: 2, yearAt: 3, fallbackYear: year)
            let endYearFallback = Calendar.current.component(.year, from: start ?? Date())
            let end = dateFromMatch(text, match, dayAt: 4, monthAt: 5, yearAt: 6, fallbackYear: endYearFallback)
            return (start, end)
        }

        let untilPattern = #"[Jj]usqu['’]au\s+(\d{1,2})/(\d{1,2})(?:/(\d{2,4}))?"#
        if let regex = try? NSRegularExpression(pattern: untilPattern),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) {
            let end = dateFromMatch(text, match, dayAt: 1, monthAt: 2, yearAt: 3, fallbackYear: year)
            return (nil, end)
        }
        return (nil, nil)
    }

    private static func dateFromMatch(
        _ text: String,
        _ match: NSTextCheckingResult,
        dayAt: Int,
        monthAt: Int,
        yearAt: Int,
        fallbackYear: Int
    ) -> Date? {
        func group(_ idx: Int) -> String? {
            guard idx < match.numberOfRanges else { return nil }
            let r = match.range(at: idx)
            guard r.location != NSNotFound, let swift = Range(r, in: text) else { return nil }
            return String(text[swift])
        }
        guard let day = Int(group(dayAt) ?? ""),
              let month = Int(group(monthAt) ?? "") else { return nil }
        var year = Int(group(yearAt) ?? "") ?? fallbackYear
        if year < 100 { year += 2000 }
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 23
        comps.minute = 59
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Paris") ?? .current
        return cal.date(from: comps)
    }

    private static func isoString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Europe/Paris")
        return formatter.string(from: date)
    }
}

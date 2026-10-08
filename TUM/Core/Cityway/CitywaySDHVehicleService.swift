import Foundation
import CoreLocation
import Combine

// MARK: - Cityway SDH Vehicle Tracking (SignalR)
//
// Le site Oise Mobilité (widget Cityway) ne poll pas le GTFS-RT à la minute :
// il pousse les positions via un hub ASP.NET SignalR :
//
//   POST {api}/sdh/vehicles/negotiate?negotiateVersion=1
//   WSS  {api}/sdh/vehicles?id=<connectionToken>
//   Join("#lineId:{lineId}:{direction}")   // direction Cityway 1-based
//   Join("#vJourneyId:{vehicleJourneyId}")
//   ← dataReceived / obsoleteReceived (~12–25 s)
//
// Le `?id=` vu dans DevTools est un token de session SignalR, pas un id véhicule.

/// Destination de dépôt annoncée par Server R, sans doubler le préfixe « Vers ».
enum CitywayDepotDestination {
    struct Location {
        let city: String
        let coordinate: CLLocationCoordinate2D
    }

    /// Coordonnées confirmées : un dépôt inconnu garde son libellé sans
    /// emprunter les coordonnées d'un autre dépôt de la même ville.
    private static let locations: [String: Location] = [
        "DEPOT CREIL RD": Location(
            city: "Creil",
            coordinate: CLLocationCoordinate2D(latitude: 49.272421, longitude: 2.495467)
        )
    ]

    struct Record: Codable, Equatable {
        let id: String
        let name: String
        let networkId: String?
        let city: String
        let latitude: Double
        let longitude: Double
        let isActive: Bool
    }

    static func matchKey(_ raw: String?) -> String? {
        name(from: raw)?.folding(options: .diacriticInsensitive, locale: Locale(identifier: "fr_FR"))
            .uppercased(with: Locale(identifier: "fr_FR"))
    }

    static func location(for raw: String?, networkId: String? = nil, catalog: [Record]? = nil) -> Location? {
        guard let key = matchKey(raw) else { return nil }
        // nil = aucune réponse reçue ; [] = catalogue distant volontairement vide.
        guard let catalog else { return locations[key] }
        let network = networkId?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let matches = catalog.filter { matchKey($0.name) == key }
        let local = matches.first { row in
            guard let scope = row.networkId?.trimmingCharacters(in: .whitespacesAndNewlines), !scope.isEmpty,
                  let network, !network.isEmpty else { return false }
            return scope.uppercased() == network
        }
        let global = matches.first { $0.networkId == nil }
        // Un dépôt désactivé pour ce réseau masque également son homonyme global.
        guard let row = local ?? global, row.isActive else { return nil }
        let coordinate = CLLocationCoordinate2D(latitude: row.latitude, longitude: row.longitude)
        guard row.latitude.isFinite, row.longitude.isFinite, CLLocationCoordinate2DIsValid(coordinate) else { return nil }
        return Location(city: row.city, coordinate: coordinate)
    }

    static func name(from raw: String?) -> String? {
        guard let raw else { return nil }
        var name = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        name = name.replacingOccurrences(
            of: #"^vers\s*:?\s+"#, with: "", options: .caseInsensitive.union(.regularExpression)
        )
        let normalized = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
        guard normalized.range(of: #"\bdepots?\b"#, options: .regularExpression) != nil else { return nil }
        return name
    }
}

/// Catalogue commun à l'admin, iOS et Android. La dernière réponse complète
/// reste disponible hors ligne, y compris un catalogue vide ou désactivé.
@MainActor
final class CitywayDepotCatalog: ObservableObject {
    typealias Record = CitywayDepotDestination.Record
    typealias FetchPage = (Int, Int) async throws -> [Record]
    static let shared = CitywayDepotCatalog { offset, limit in
        try await SupabaseService.shared.fetch(
            from: "bus_depots", select: "id,name,network_id,city,latitude,longitude,is_active",
            order: "id.asc", limit: limit, offset: offset
        )
    }

    @Published private(set) var revision = 0
    private(set) var records: [Record]?
    private let preferences: UserDefaults
    private let fetchPage: FetchPage
    private let cacheKey = "busconnect.depot-catalog.v1"
    private var inFlight: Task<[Record]?, Never>?
    private var lastAttempt: Date?

    init(preferences: UserDefaults = .standard, fetchPage: @escaping FetchPage) {
        self.preferences = preferences
        self.fetchPage = fetchPage
        if let data = preferences.data(forKey: cacheKey) {
            records = try? JSONDecoder().decode([Record].self, from: data)
        }
    }

    func location(for destination: String?, networkId: String) -> CitywayDepotDestination.Location? {
        CitywayDepotDestination.location(for: destination, networkId: networkId, catalog: records)
    }

    func refresh(force: Bool = false) async {
        if let inFlight {
            _ = await inFlight.value
            return
        }
        if !force, let lastAttempt, Date().timeIntervalSince(lastAttempt) < 300 { return }
        lastAttempt = Date()
        let fetchPage = self.fetchPage
        let task = Task<[Record]?, Never> {
            do {
                var rows: [Record] = []
                let pageSize = 500
                while true {
                    let page = try await fetchPage(rows.count, pageSize)
                    guard !Task.isCancelled else { return nil }
                    rows.append(contentsOf: page)
                    if page.count < pageSize { return rows }
                }
            } catch {
                return nil
            }
        }
        inFlight = task
        let loaded = await task.value
        inFlight = nil
        guard let loaded else { return }
        if records != loaded {
            records = loaded
            if let data = try? JSONEncoder().encode(loaded) { preferences.set(data, forKey: cacheKey) }
            revision &+= 1
        }
    }
}

/// Progression estimée sur le segment terminus → dépôt, depuis le GPS.
/// Ce segment n'est pas un itinéraire routier et ne fournit aucun horaire.
enum CitywayDepotLegProgress {
    static func fraction(
        from origin: CLLocationCoordinate2D,
        to depot: CLLocationCoordinate2D,
        vehicle: CLLocationCoordinate2D
    ) -> Double? {
        guard [origin, depot, vehicle].allSatisfy({
            CLLocationCoordinate2DIsValid($0) && $0.latitude.isFinite && $0.longitude.isFinite
        }) else { return nil }
        let start = CLLocation(latitude: origin.latitude, longitude: origin.longitude)
        let end = CLLocation(latitude: depot.latitude, longitude: depot.longitude)
        let bus = CLLocation(latitude: vehicle.latitude, longitude: vehicle.longitude)
        let length = start.distance(from: end)
        guard length > 160 else { return nil }
        let remaining = bus.distance(from: end)
        let travelled = bus.distance(from: start)
        if remaining <= 80 { return 1 }
        if travelled <= 80 { return 0 }
        let projection = (travelled * travelled + length * length - remaining * remaining)
            / (2 * length * length)
        // Réserver le dernier point à l'arrivée effective à proximité du dépôt.
        return min(0.99, max(0, projection))
    }
}

// MARK: - Models

struct CitywaySDHVehiclePayload: Decodable, Sendable {
    let operatorRef: String?
    let vehicleRef: String?
    let vJourneyId: Int?
    let vJourneyMode: String?
    let lineName: String?
    let lineNumber: String?
    let lineId: Int?
    let direction: Int?
    let latitude: Double?
    let longitude: Double?
    let vehicleAtStop: Bool?
    let bearing: Double?
    let destination: String?
    let recordedAtTime: String?
    let isDisrupted: Bool?
    let stopTimeList: [CitywaySDHStopTime]?

    enum CodingKeys: String, CodingKey {
        case operatorRef = "OperatorRef"
        case vehicleRef = "VehicleRef"
        case vJourneyId = "VJourneyId"
        case vJourneyMode = "VJourneyMode"
        case lineName = "LineName"
        case lineNumber = "LineNumber"
        case lineId = "LineId"
        case direction = "Direction"
        case latitude = "Latitude"
        case longitude = "Longitude"
        case vehicleAtStop = "VehicleAtStop"
        case bearing = "Bearing"
        case destination = "Destination"
        case recordedAtTime = "RecordedAtTime"
        case isDisrupted = "IsDisrupted"
        case stopTimeList = "StopTimeList"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        operatorRef = try c.decodeIfPresent(String.self, forKey: .operatorRef)
        vehicleRef = try c.decodeIfPresent(String.self, forKey: .vehicleRef)
        vJourneyId = Self.decodeInt(c, .vJourneyId)
        vJourneyMode = try c.decodeIfPresent(String.self, forKey: .vJourneyMode)
        lineName = try c.decodeIfPresent(String.self, forKey: .lineName)
        lineNumber = try c.decodeIfPresent(String.self, forKey: .lineNumber)
        lineId = Self.decodeInt(c, .lineId)
        direction = Self.decodeInt(c, .direction)
        latitude = Self.decodeDouble(c, .latitude)
        longitude = Self.decodeDouble(c, .longitude)
        vehicleAtStop = try c.decodeIfPresent(Bool.self, forKey: .vehicleAtStop)
        bearing = Self.decodeDouble(c, .bearing)
        destination = try c.decodeIfPresent(String.self, forKey: .destination)
        // Server R : string ISO, epoch numérique, ou parfois absent.
        recordedAtTime = Self.decodeDateString(c, .recordedAtTime)
        isDisrupted = try c.decodeIfPresent(Bool.self, forKey: .isDisrupted)
        stopTimeList = try c.decodeIfPresent([CitywaySDHStopTime].self, forKey: .stopTimeList)
    }

    private static func decodeInt(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Int? {
        if let v = try? c.decodeIfPresent(Int.self, forKey: key) { return v }
        if let d = try? c.decodeIfPresent(Double.self, forKey: key) { return Int(d) }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) { return Int(s) }
        return nil
    }

    private static func decodeDouble(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> Double? {
        if let v = try? c.decodeIfPresent(Double.self, forKey: key) { return v }
        if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return Double(i) }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) { return Double(s) }
        return nil
    }

    /// `RecordedAtTime` string ou epoch (sec / ms) — aligné RN `parseCitywaySDHVehiclePayload`.
    private static func decodeDateString(
        _ c: KeyedDecodingContainer<CodingKeys>,
        _ key: CodingKeys
    ) -> String? {
        if let s = try? c.decodeIfPresent(String.self, forKey: key) {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return String(i) }
        if let d = try? c.decodeIfPresent(Double.self, forKey: key), d.isFinite {
            return String(Int(d.rounded()))
        }
        return nil
    }

    /// Cityway Direction (1/2) → GTFS `direction_id` (0/1).
    var gtfsDirectionId: Int? {
        guard let direction else { return nil }
        return max(0, direction - 1)
    }

    var nextStop: CitywaySDHStopTime? {
        stopTimeList?.first
    }

    /// Retard en minutes (Expected − Aimed) sur le prochain arrêt, si disponible.
    var delayMinutes: Int? {
        guard let next = nextStop,
              let aimed = next.aimedDate,
              let expected = next.expectedDate else { return nil }
        return Int((expected.timeIntervalSince(aimed) / 60.0).rounded())
    }

    /// Horodatage opérateur utilisable aussi pour des prévisions sans coordonnées GPS.
    var observedAt: Date? { Self.positionStamp(recordedAtTime: recordedAtTime) }

    func toActiveVehiclePosition(networkId: String, routeId: String) -> ActiveVehiclePosition? {
        guard let latitude, let longitude else { return nil }
        guard (-90.0...90.0).contains(latitude), (-180.0...180.0).contains(longitude) else { return nil }

        let vehicleId = vehicleRef?.trimmingCharacters(in: .whitespacesAndNewlines)
        let tripId = vJourneyId.map(String.init)
        let next = nextStop
        let atStop = vehicleAtStop == true
        // Horodatage = `RecordedAtTime` Server R uniquement (jamais l’instant de
        // réception : ça faussait le badge « dernière position » à l’ouverture).
        let stamp = Self.positionStamp(recordedAtTime: recordedAtTime)

        return ActiveVehiclePosition(
            vehicleId: (vehicleId?.isEmpty == false) ? vehicleId : tripId,
            vehicleLabel: vehicleId,
            networkId: networkId,
            routeId: routeId,
            tripId: tripId,
            directionId: gtfsDirectionId,
            stopId: next?.stopPointId.map(String.init),
            stopSequence: next?.stopPointOrder,
            currentStatus: atStop ? "STOPPED_AT" : "IN_TRANSIT_TO",
            latitude: latitude,
            longitude: longitude,
            lat: nil,
            lon: nil,
            bearing: bearing,
            speed: nil,
            timestamp: stamp.map { String(Int($0.timeIntervalSince1970)) },
            isApproximate: false
        )
    }

    /// `RecordedAtTime` si plausible ; `nil` si absent / fuseau absurde (pas de `Date()`).
    private static func positionStamp(recordedAtTime: String?) -> Date? {
        guard let recorded = parseDate(recordedAtTime) else { return nil }
        let age = Date().timeIntervalSince(recorded)
        // Rejet uniquement des fuseaux absurdes. Un bus coupé depuis 44 min a un
        // vrai `RecordedAtTime` vieux : le garder (sinon `timestamp == nil` →
        // badge « Live » + pin fantôme).
        guard age >= -5, age < 6 * 3_600 else { return nil }
        return recorded
    }

    private static func makeLocalFormatter(_ format: String) -> DateFormatter {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = format
        return df
    }

    private static let localISOFormatter = makeLocalFormatter("yyyy-MM-dd'T'HH:mm:ss")
    private static let localSpaceFormatter = makeLocalFormatter("yyyy-MM-dd HH:mm:ss")
    private static let isoFractionalFormatter: ISO8601DateFormatter = {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return iso
    }()
    private static let isoPlainFormatter: ISO8601DateFormatter = {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        return iso
    }()

    /// Parse `RecordedAtTime` Server R — aligné RN `parseCitywayDate`.
    /// Gère epoch, `/Date(ms)/`, ISO, et le faux « Z » (heure locale + suffixe UTC).
    private static func parseDate(_ raw: String?) -> Date? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }

        // Epoch numérique en string (sec 10 digits / ms 13 digits).
        if text.range(of: #"^\d{10,13}$"#, options: .regularExpression) != nil,
           let n = Double(text) {
            let seconds = text.count >= 13 ? n / 1000 : n
            return Date(timeIntervalSince1970: seconds)
        }

        // .NET `/Date(1722264660000)/` ou `/Date(1722264660000+0200)/`.
        if let dotNet = text.range(
            of: #"^/Date\((-?\d+)(?:[+-]\d{4})?\)/$"#,
            options: [.regularExpression, .caseInsensitive]
        ) {
            let inner = String(text[dotNet])
            if let numRange = inner.range(of: #"-?\d+"#, options: .regularExpression),
               let ms = Double(inner[numRange]) {
                return Date(timeIntervalSince1970: ms / 1000)
            }
        }

        // Normaliser +0200 → +02:00 (ISO8601DateFormatter).
        if let tz = text.range(of: #"([+-]\d{2})(\d{2})$"#, options: .regularExpression) {
            let suffix = String(text[tz])
            if suffix.count == 5, !suffix.contains(":") {
                let normalized = "\(suffix.prefix(3)):\(suffix.suffix(2))"
                text.replaceSubrange(tz, with: normalized)
            }
        }

        func asLocalWallClock(_ value: String) -> Date? {
            let pattern = #"^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2}):(\d{2})"#
            guard let match = value.range(of: pattern, options: .regularExpression) else {
                return nil
            }
            let head = String(value[match])
            let df = head.contains("T") ? Self.localISOFormatter : Self.localSpaceFormatter
            return df.date(from: head)
        }

        func ageOk(_ date: Date) -> Bool {
            let age = Date().timeIntervalSince(date)
            return age >= -5 && age < 3_600
        }

        let hasExplicitZone = text.range(
            of: #"[zZ]|[+-]\d{2}:\d{2}$"#,
            options: .regularExpression
        ) != nil

        if hasExplicitZone {
            let zoned = Self.isoFractionalFormatter.date(from: text)
                ?? Self.isoPlainFormatter.date(from: text)
            if let zoned {
                if ageOk(zoned) { return zoned }
                // Z/offset souvent faux sur Server R (heure locale + « Z ») → futur.
                if Date().timeIntervalSince(zoned) < -5,
                   let local = asLocalWallClock(text),
                   ageOk(local) {
                    return local
                }
                // Vieux mais parseable : renvoyer (positionStamp filtrera > 6 h).
                return zoned
            }
        }

        // "2026-07-26T05:20:23" / avec fraction — heure locale.
        if let local = asLocalWallClock(text) { return local }

        return Self.isoFractionalFormatter.date(from: text)
            ?? Self.isoPlainFormatter.date(from: text)
    }
}

struct CitywaySDHStopTime: Decodable, Sendable {
    let stopPointId: Int?
    let stopPointName: String?
    let stopPointOrder: Int?
    let aimedTime: String?
    let expectedTime: String?
    let waitingTime: Int?
    let isMonitored: Bool?
    let isCancelled: Bool?

    enum CodingKeys: String, CodingKey {
        case stopPointId = "StopPointId"
        case stopPointName = "StopPointName"
        case stopPointOrder = "StopPointOrder"
        case aimedTime = "AimedTime"
        case expectedTime = "ExpectedTime"
        case waitingTime = "WaitingTime"
        case isMonitored = "IsMonitored"
        case isCancelled = "IsCancelled"
    }

    var aimedDate: Date? { Self.parse(aimedTime) }
    var expectedDate: Date? { Self.parse(expectedTime) }

    /// `aimedDate` / `expectedDate` sont relues en boucle (retard de course,
    /// ancrage timeline, une fois par arrêt et par passe de rendu) toujours sur
    /// les mêmes chaînes : on garde formateurs et résultats.
    private static let parseLock = NSLock()
    private static var parseCache: [String: Date] = [:]
    private static let isoFractional: ISO8601DateFormatter = {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return iso
    }()
    private static let isoPlain: ISO8601DateFormatter = {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        return iso
    }()
    private static let localFallback: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return df
    }()

    private static func parse(_ raw: String?) -> Date? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        parseLock.lock()
        if let hit = parseCache[raw] {
            parseLock.unlock()
            return hit
        }
        parseLock.unlock()

        let parsed = isoFractional.date(from: raw)
            ?? isoPlain.date(from: raw)
            ?? localFallback.date(from: String(raw.prefix(19)))
        guard let parsed else { return nil }

        parseLock.lock()
        if parseCache.count > 8_000 { parseCache.removeAll(keepingCapacity: true) }
        parseCache[raw] = parsed
        parseLock.unlock()
        return parsed
    }
}

enum CitywaySDHVehicleEvent: Sendable {
    /// `channelLineId` = LineId du Join SignalR (`#lineId:{id}:{dir}`) — source de
    /// vérité pour rattacher le bus à la bonne ligne GTFS (le `LineId` JSON peut
    /// être absent / faux → bus B affiché comme A).
    case upsert(CitywaySDHVehiclePayload, channelLineId: Int? = nil)
    case obsolete(CitywaySDHVehiclePayload, channelLineId: Int? = nil)

    var payload: CitywaySDHVehiclePayload {
        switch self {
        case .upsert(let p, _), .obsolete(let p, _): return p
        }
    }

    var channelLineId: Int? {
        switch self {
        case .upsert(_, let id), .obsolete(_, let id): return id
        }
    }

    /// LineId effectif : channel Join > payload JSON.
    var effectiveLineId: Int? { channelLineId ?? payload.lineId }
}


// MARK: - Timeline anchor (Cityway Server R)

/// Place l'icône bus sur la timeline GTFS.
///
/// Approche alignée oise-mobilite / SAE Cityway :
/// **prochain arrêt Server R** (nom / Order / stop_sequence) comme plafond,
/// GPS uniquement pour affiner entre l’arrêt courant et ce prochain arrêt.
/// Ne pas traiter `StopPointOrder` 1…N comme un index GTFS aveugle (en déviation
/// Order=1 = « Hôpital » alors que l’index 0 GTFS est encore « Campus »).
/// GPS ne dépasse Server R que si le bus est physiquement à un arrêt ultérieur
/// alors que l’annonce SAE est encore loin (Order en retard réel).
enum CitywaySDHTimelineAnchor {
    private static let atStopMeters: CLLocationDistance = 40
    /// Server R clairement en retard : bus loin de l’arrêt annoncé ET collé
    /// physiquement à un arrêt ultérieur → on peut dépasser le plafond Order.
    private static let citywayLagFarMeters: CLLocationDistance = 250
    /// Bus déjà reparti le long du segment (réf. RN `STOP_LEFT_METERS`).
    private static let stopLeftMeters: CLLocationDistance = 15
    /// Avance max toleree sur l'horaire. Au-dela, un arret n'est pas encore
    /// atteignable : l'ancre est plafonnee (homonymes « Gare-Jeanne d'Arc » /
    /// « Jeanne d'Arc », Order Server R en avance, pause au terminus).
    private static let scheduleAheadTolerance: TimeInterval = 180
    /// Écart d'horaire minimal pour qu'un tour de boucle départage deux segments
    /// géométriquement identiques (Gambetta ×2).
    private static let loopPassageClockMargin: TimeInterval = 180

    struct Resolved: Sendable {
        let stopId: String?
        let stopSequence: Int?
        let currentStatus: String
        let stopIndex: Int
    }

        /// Dernier index que le bus peut avoir atteint d'apres l'horaire attendu
    /// (theorique + retard **de cet arret**), avec `scheduleAheadTolerance` de marge.
    /// Renvoie 0 quand aucun arret n'est encore du (trajet pas commence),
    /// `nil` si aucun horaire exploitable.
    ///
    /// Le retard doit etre pris arret par arret : un retard trip unique
    /// (ex. +7 min herite d'un seul arret en anomalie) decalerait tout
    /// l'horaire et recalerait en arriere un bus deja plus loin. Retard
    /// inconnu => 0, pour que le plafond reste permissif : il ne corrige que
    /// les sauts grossiers, jamais un ancrage GPS correct.
    ///
    /// Si un **seul** arret a un Expected fantome (+31) alors que les suivants
    /// sont deja dus, on ne fige pas le plafond dessus : on continue tant qu'un
    /// arret ulterieur reste atteignable (sinon l'icone bus reste bloquee).
    static func scheduleCeilingIndex(
        stops: [StopTimeEntry],
        delayMinutesForStop: ((StopTimeEntry) -> Int)? = nil,
        now: Date = Date()
    ) -> Int? {
        guard !stops.isEmpty else { return nil }
        let limit = now.addingTimeInterval(scheduleAheadTolerance)
        var lastDue = -1
        var sawSchedule = false
        for (idx, stop) in stops.enumerated() {
            guard let dep = stop.departureDate(referenceDate: now) else { continue }
            sawSchedule = true
            let shift = Double((delayMinutesForStop?(stop) ?? 0) * 60)
            let effective = dep.addingTimeInterval(shift)
            if effective <= limit {
                lastDue = idx
                continue
            }
            // Pic de retard isole : theorique deja atteint + un arret suivant
            // encore "due" → ne pas break (anomalie API / travaux).
            if dep <= limit, hasLaterDueStop(
                stops: stops,
                after: idx,
                delayMinutesForStop: delayMinutesForStop,
                limit: limit,
                now: now
            ) {
                lastDue = idx
                continue
            }
            break
        }
        guard sawSchedule else { return nil }
        return min(lastDue + 1, stops.count - 1)
    }

    private static func hasLaterDueStop(
        stops: [StopTimeEntry],
        after idx: Int,
        delayMinutesForStop: ((StopTimeEntry) -> Int)?,
        limit: Date,
        now: Date
    ) -> Bool {
        let end = min(idx + 4, stops.count - 1)
        guard end > idx else { return false }
        for k in (idx + 1)...end {
            guard let depK = stops[k].departureDate(referenceDate: now) else { continue }
            let shiftK = Double((delayMinutesForStop?(stops[k]) ?? 0) * 60)
            if depK.addingTimeInterval(shiftK) <= limit { return true }
            if depK > limit { return false }
        }
        return false
    }

    static func resolve(
        coordinate: CLLocationCoordinate2D,
        vehicleStatus: String?,
        rawCitywayOrder: Int?,
        stopTimeList: [CitywaySDHStopTime]?,
        stops: [StopTimeEntry],
        minIndex: Int = 0,
        delayMinutesForStop: ((StopTimeEntry) -> Int)? = nil,
        now: Date = Date(),
        networkId: String? = nil
    ) -> Resolved? {
        _ = delayMinutesForStop
        guard !stops.isEmpty else { return nil }
        let vehicleLoc = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let gtfsSequences = Set(stops.compactMap(\.stopSequence))

        // 1) GPS : projection segment, corrigée si le bus est collé à un arrêt
        //    (déviation hors shape GTFS → projection Campus↔Crèvecœur fausse).
        //    Ligne boucle (Départ ≈ Arrivée) : ne pas `max` vers le terminus
        //    quand le bus est encore au départ / tôt dans l’horaire.
        var gpsNext = gpsNextStopIndexPure(
            vehicleLoc: vehicleLoc,
            stops: stops,
            minIndex: minIndex
        ) ?? 0
        // Plafond = horaire théorique uniquement. Un Expected fantôme (+11 API)
        // ne doit pas recaler un GPS déjà plus loin (Campus vs Jean Racine).
        let ceilingHint = scheduleCeilingIndex(
            stops: stops,
            delayMinutesForStop: nil,
            now: now
        )
        // Snap proche : uniquement au poteau (< 40 m) et pas un drive-by
        // (Hôpital desservi après Seuris — réf. bus-connect).
        if let nearIdx = closestStopIndex(
            vehicleLoc,
            stops: stops,
            maxMeters: 60,
            loopAwareCeiling: ceilingHint,
            stopTimeList: stopTimeList,
            floorIndex: minIndex,
            networkId: networkId
        ), nearIdx > gpsNext {
            if let dNear = distance(vehicleLoc, to: stops[nearIdx]),
               dNear < atStopMeters,
               !isDriveByLaterStop(
                vehicleLoc: vehicleLoc,
                stops: stops,
                targetIdx: nearIdx,
                delayMinutesForStop: nil,
                now: now
               ) {
                gpsNext = nearIdx
            }
        }
        while gpsNext > minIndex,
              isDriveByLaterStop(
                vehicleLoc: vehicleLoc,
                stops: stops,
                targetIdx: gpsNext,
                delayMinutesForStop: nil,
                now: now
              ) {
            gpsNext -= 1
        }

        // 2) Server R : prochain arrêt annoncé (StopPointId / Aimed / nom).
        //    `minIndex` (sticky) comme plancher — sinon « Gambetta » colle toujours
        //    au 1er homonyme (cregamb2) alors que le bus est à cregamb9.
        let citywayNext = mapCitywayNextIndex(
            rawOrder: rawCitywayOrder,
            next: stopTimeList?.first,
            stops: stops,
            gtfsSequences: gtfsSequences,
            floorIndex: minIndex,
            networkId: networkId,
            now: now
        )

        // 3) Fusion GPS ↔ Server R :
        //    l’Order / Expected peut rester coincé (retard API) alors que le
        //    GPS est déjà plus loin. On suit le GPS dès qu’il n’est pas un
        //    drive-by (Hôpital vu trop tôt). Sinon on garde l’Order.
        let anchor: Int = {
            guard let cityway = citywayNext else { return gpsNext }
            // Homonyme (Gambetta₁ / Gambetta₂, même poteau) : le GPS colle au
            // 1er passage. Server R (Aimed / Order / StopPointId) vise le 2e.
            if gpsNext < cityway,
               stops.indices.contains(gpsNext),
               stops.indices.contains(cityway),
               areHomonymStops(stops[gpsNext], stops[cityway]) {
                return cityway
            }
            if gpsNext <= cityway { return gpsNext }
            let gpsIdx = min(gpsNext, stops.count - 1)
            let driveBy = isDriveByLaterStop(
                vehicleLoc: vehicleLoc,
                stops: stops,
                targetIdx: gpsIdx,
                delayMinutesForStop: nil,
                now: now
            )
            if driveBy { return cityway }
            let leftCityway = vehicleHasLeftStop(
                vehicleLoc: vehicleLoc, stops: stops, index: cityway
            )
            let farFromAnnounced = distance(vehicleLoc, to: stops[cityway])
                .map { $0 > citywayLagFarMeters } ?? false
            if leftCityway || farFromAnnounced {
                return gpsNext
            }
            return cityway
        }()

        // 4) Anti-recul sticky : évite le jitter GPS quand Server R est absent.
        //    Soft backfill 1 arrêt max si le bus est physiquement au poteau
        //    antérieur — jamais un saut arrière dépôt / Order périmé.
        let idx: Int = {
            if anchor >= minIndex { return anchor }
            if let d = distance(vehicleLoc, to: stops[anchor]),
               d < atStopMeters,
               minIndex - anchor <= 1 {
                return anchor
            }
            return minIndex
        }()

        // 5) Plafond horaire : un arret prevu bien plus tard n'est pas atteignable.
        //    Echappatoire GPS : arrêts intermédiaires (lag Server R réel).
        //    Terminus d’arrivée interdit tant que le plafond est encore tôt —
        //    sinon un bus en pause à Gare SNCF se colle sur Arrivée d’une course
        //    qui n’a pas commencé (C1 Creil 17:25 → Arrivée 18:09).
        let capped: Int = {
            let target = min(max(0, idx), stops.count - 1)
            guard let ceiling = ceilingHint, target > ceiling else { return idx }
            let atLast = target == stops.count - 1
            let earlyCeiling = ceiling < max(2, stops.count / 2)
            if atLast, earlyCeiling {
                return ceiling
            }
            if let d = distance(vehicleLoc, to: stops[target]), d < atStopMeters {
                if isLoopTerminusAmbiguous(
                    vehicleLoc: vehicleLoc,
                    stops: stops,
                    candidateIndex: target,
                    ceiling: ceiling
                ) {
                    return ceiling
                }
                return idx
            }
            return ceiling
        }()

        var final = min(max(0, capped), stops.count - 1)
        // STOPPED_AT / Order souvent en retard : +1 arrêt max, sauf drive-by
        // (Hôpital géométriquement après Seuris avant d’y être desservi).
        if final < stops.count - 1,
           vehicleHasLeftStop(vehicleLoc: vehicleLoc, stops: stops, index: final),
           !isDriveByLaterStop(
            vehicleLoc: vehicleLoc,
            stops: stops,
            targetIdx: final + 1,
            delayMinutesForStop: nil,
            now: now
           ) {
            final += 1
        }

        let stop = stops[final]
        let statusHint = vehicleStatus?.uppercased() ?? ""
        let feedStopped = statusHint.contains("STOPPED_AT")
            || statusHint == "STOPPED"
            || statusHint == "1"
        let dFinal = distance(vehicleLoc, to: stop)
        let atFinal = (dFinal.map { $0 < atStopMeters } ?? false)
            && !vehicleHasLeftStop(vehicleLoc: vehicleLoc, stops: stops, index: final)
        // Server R / feed prime : ne PAS inventer STOPPED_AT par GPS seul.
        // Ne jamais republier STOPPED_AT si le bus a déjà quitté le poteau.
        let resolvedStatus: String = {
            if feedStopped && atFinal { return "STOPPED_AT" }
            if !feedStopped,
               let raw = vehicleStatus?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty {
                return raw
            }
            return "IN_TRANSIT_TO"
        }()

        return Resolved(
            stopId: stop.stopId,
            stopSequence: stop.stopSequence,
            currentStatus: resolvedStatus,
            stopIndex: final
        )
    }

    // MARK: Cityway → index GTFS

    /// Index du prochain arrêt GTFS d'après Server R.
    /// Priorité : **StopPointId** (distingue cregamb2/cregamb9) → Aimed → nom → Order.
    static func mapCitywayNextIndex(
        rawOrder: Int?,
        next: CitywaySDHStopTime?,
        stops: [StopTimeEntry],
        gtfsSequences: Set<Int>,
        floorIndex: Int,
        networkId: String? = nil,
        now: Date = Date()
    ) -> Int? {
        let order = next?.stopPointOrder ?? rawOrder
        let start = min(max(0, floorIndex), max(0, stops.count - 1))

        // 1) StopPointId Cityway → stop_id TUM. Un même id (boucle Gambetta)
        //    désigne plusieurs passages : Aimed / Order tranche, pas firstIndex.
        if let spid = next?.stopPointId {
            var matches: [(offset: Int, element: StopTimeEntry)] = []
            if let net = networkId,
               let tumId = CitywayScheduleMapStore.cachedStopId(
                networkId: net, citywayStopId: spid
               ) {
                for (idx, stop) in stops.enumerated() where idx >= start {
                    if stop.stopId == tumId { matches.append((idx, stop)) }
                }
            }
            if matches.isEmpty {
                let token = String(spid)
                for (idx, stop) in stops.enumerated() where idx >= start {
                    guard let sid = stop.stopId else { continue }
                    if sid == token || sid.hasSuffix(token) || sid.hasSuffix(":\(token)") {
                        matches.append((idx, stop))
                    }
                }
            }
            if let idx = pickHomonymIndex(
                candidates: matches,
                next: next,
                order: order,
                now: now
            ) {
                return idx
            }
        }

        // 2) Nom Server R — si plusieurs « Gambetta », départager par Aimed / Order.
        if let name = next?.stopPointName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty {
            let needle = normalizeStopName(name)
            let exact = stops.enumerated().filter { offset, stop in
                offset >= start && normalizeStopName(stop.displayName) == needle
            }
            if let idx = pickHomonymIndex(
                candidates: exact,
                next: next,
                order: order,
                now: now
            ) {
                return idx
            }
            let partial = stops.enumerated().filter { offset, stop in
                offset >= start
                    && namesLooselyMatch(needle, normalizeStopName(stop.displayName))
                    && !loopTerminusNameConflict(needle, normalizeStopName(stop.displayName))
            }
            if let idx = pickHomonymIndex(
                candidates: partial,
                next: next,
                order: order,
                now: now
            ) {
                return idx
            }
        }

        // 3) Order = stop_sequence GTFS exact (si cohérent avec le nom).
        if let order, gtfsSequences.contains(order),
           let idx = stops.firstIndex(where: { $0.stopSequence == order }),
           idx >= start {
            if nameAgrees(next?.stopPointName, with: stops[idx]) { return idx }
        }

        // 4) Order = rang 1…N — seulement si le nom du stop GTFS matche.
        if let order, order >= 1, order <= stops.count {
            let idx = order - 1
            if idx >= start, nameAgrees(next?.stopPointName, with: stops[idx]) {
                return idx
            }
        }

        return nil
    }

    /// Parmi plusieurs arrêts au même nom (Creil Gambetta ×2, Juillet ×2…),
    /// choisir celui qui colle à Aimed / Order Server R — pas toujours le 1er.
    private static func pickHomonymIndex(
        candidates: [(offset: Int, element: StopTimeEntry)],
        next: CitywaySDHStopTime?,
        order: Int?,
        now: Date
    ) -> Int? {
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 { return candidates[0].offset }

        let cal = Calendar.current
        func depMins(_ stop: StopTimeEntry) -> Int? {
            guard let dep = stop.departureDate(referenceDate: now) else { return nil }
            return cal.component(.hour, from: dep) * 60 + cal.component(.minute, from: dep)
        }

        // Aimed ±2 min → le bon passage (15:00 vs 15:07).
        if let aimed = next?.aimedDate {
            let aimedMins = cal.component(.hour, from: aimed) * 60
                + cal.component(.minute, from: aimed)
            let scored = candidates.compactMap { c -> (Int, Int)? in
                guard let dm = depMins(c.element) else { return nil }
                return (c.offset, abs(dm - aimedMins))
            }
            if let best = scored.min(by: { $0.1 < $1.1 }), best.1 <= 2 {
                return best.0
            }
            if let best = scored.min(by: { $0.1 < $1.1 }) {
                return best.0
            }
        }

        // Order = stop_sequence d’un candidat.
        if let order,
           let hit = candidates.first(where: { $0.element.stopSequence == order }) {
            return hit.offset
        }
        // Order = rang 1…N proche d’un candidat — seulement si ça colle
        // vraiment (sinon order=1 ramène toujours à Gambetta₁).
        if let order {
            let target = order - 1
            if let best = candidates.min(by: {
                abs($0.offset - target) < abs($1.offset - target)
            }), abs(best.offset - target) <= 1 {
                return best.offset
            }
        }

        // Passage dont l’horaire est le plus proche de maintenant
        // (15:00 vs 15:20 → le 2e à 15:18).
        let nowMins = cal.component(.hour, from: now) * 60
            + cal.component(.minute, from: now)
        let byTime = candidates.compactMap { c -> (Int, Int)? in
            guard let dm = depMins(c.element) else { return nil }
            return (c.offset, abs(dm - nowMins))
        }
        if let best = byTime.min(by: { $0.1 < $1.1 }) {
            return best.0
        }

        // Nom le plus court (= plus précis), puis index le plus bas.
        return candidates.min(by: { a, b in
            let la = normalizeStopName(a.element.displayName).count
            let lb = normalizeStopName(b.element.displayName).count
            if la != lb { return la < lb }
            return a.offset < b.offset
        })?.offset
    }

    /// `true` si pas de nom Server R, ou s’il correspond au stop GTFS.
    private static func nameAgrees(_ rawName: String?, with stop: StopTimeEntry) -> Bool {
        guard let raw = rawName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return true }
        let needle = normalizeStopName(raw)
        let hay = normalizeStopName(stop.displayName)
        return needle == hay || namesLooselyMatch(needle, hay)
    }

    /// Même poteau visité deux fois (Creil Gambetta ×2) : même `stop_id` et/ou
    /// même nom + GPS quasi identique. Ce n’est pas un drive-by Hôpital/Seuris.
    static func areHomonymStops(_ lhs: StopTimeEntry, _ rhs: StopTimeEntry) -> Bool {
        if let a = lhs.stopId?.trimmingCharacters(in: .whitespacesAndNewlines),
           let b = rhs.stopId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !a.isEmpty, a == b {
            return true
        }
        let na = normalizeStopName(lhs.displayName)
        let nb = normalizeStopName(rhs.displayName)
        guard !na.isEmpty, na == nb else { return false }
        guard let la = stopLocation(lhs), let lb = stopLocation(rhs) else { return true }
        return la.distance(from: lb) < 80
    }

    // MARK: GPS helpers

    /// Progression GPS le long des arrêts (index + fraction 0…1), sans Order
    /// ni retard API. Même projection que `gpsNextStopIndex`.
    static func gpsRailProgress(
        coordinate: CLLocationCoordinate2D,
        stops: [StopTimeEntry],
        minIndex: Int = 0
    ) -> Double? {
        guard !stops.isEmpty else { return nil }
        if stops.count < 2 { return 0 }
        let vehicleLoc = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        guard let best = bestGpsSegment(
            vehicleLoc: vehicleLoc, stops: stops, minIndex: minIndex
        ) else { return 0 }
        if best.traveled < stopLeftMeters, let fromLoc = stopLocation(stops[best.index]),
           vehicleLoc.distance(from: fromLoc) < atStopMeters {
            return Double(best.index)
        }
        let frac = min(1, max(0, best.traveled / best.segment))
        return Double(best.index) + frac
    }

    /// Prochain arrêt GPS (destination du segment, ou l’arrêt si déjà au poteau).
    static func gpsNextStopIndex(
        coordinate: CLLocationCoordinate2D,
        stops: [StopTimeEntry],
        minIndex: Int = 0
    ) -> Int? {
        gpsNextStopIndexPure(
            vehicleLoc: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude),
            stops: stops,
            minIndex: minIndex
        )
    }

    /// Bus déjà reparti de l'arrêt `index` le long du segment vers `index+1`
    /// (réf. RN `vehicleHasLeftStop`).
    static func vehicleHasLeftStop(
        coordinate: CLLocationCoordinate2D,
        stops: [StopTimeEntry],
        index: Int
    ) -> Bool {
        vehicleHasLeftStop(
            vehicleLoc: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude),
            stops: stops,
            index: index
        )
    }

    /// Projection GPS sur les segments GTFS. À lateral comparable, préfère le
    /// segment le plus tôt (évite Seuris→Hôpital quand on vise encore Seuris).
    /// `minIndex` évite de retomber sur le 1er Gambetta au 2e passage.
    private static func gpsNextStopIndexPure(
        vehicleLoc: CLLocation,
        stops: [StopTimeEntry],
        minIndex: Int = 0
    ) -> Int? {
        guard stops.count >= 2 else { return stops.isEmpty ? nil : 0 }
        guard let best = bestGpsSegment(
            vehicleLoc: vehicleLoc, stops: stops, minIndex: minIndex
        ) else { return 0 }
        if best.traveled < stopLeftMeters, let fromLoc = stopLocation(stops[best.index]),
           vehicleLoc.distance(from: fromLoc) < atStopMeters {
            return best.index
        }
        return best.index + 1
    }

    private struct GpsSegmentScore {
        let index: Int
        let traveled: CLLocationDistance
        let segment: CLLocationDistance
        let lateral: CLLocationDistance
    }

    private static func bestGpsSegment(
        vehicleLoc: CLLocation,
        stops: [StopTimeEntry],
        minIndex: Int = 0,
        now: Date = Date()
    ) -> GpsSegmentScore? {
        var scored: [GpsSegmentScore] = []
        for i in 0..<(stops.count - 1) {
            guard let a = stopLocation(stops[i]), let b = stopLocation(stops[i + 1]) else { continue }
            let seg = a.distance(from: b)
            guard seg > 1 else { continue }
            let da = vehicleLoc.distance(from: a)
            let db = vehicleLoc.distance(from: b)
            let traveled = max(0, min(seg, (seg * seg + da * da - db * db) / (2 * seg)))
            let lateral = max(0, da + db - seg)
            scored.append(GpsSegmentScore(index: i, traveled: traveled, segment: seg, lateral: lateral))
        }
        guard !scored.isEmpty else { return nil }
        func pick(_ pool: [GpsSegmentScore]) -> GpsSegmentScore? {
            let minLateral = pool.map(\.lateral).min() ?? .infinity
            let ties = pool
                .filter { $0.lateral <= minLateral + 25 }
                .sorted { $0.index < $1.index }
            if let byClock = closestSegmentByClock(ties, stops: stops, now: now) {
                return byClock
            }
            return ties.first ?? pool.min(by: { $0.lateral < $1.lateral })
        }
        let floor = min(max(0, minIndex), max(0, stops.count - 1))
        let preferred = scored.filter { $0.index >= max(0, floor - 1) }
        return pick(preferred.isEmpty ? scored : preferred)
    }

    /// Deux tours au même poteau (Gambetta ×2) : les segments sont géométriquement
    /// identiques et l'index le plus bas ramenait l'icône au 1er tour dès que le
    /// plancher sticky était réinitialisé. L'horloge tranche — uniquement entre
    /// passages du **même** poteau distants de plusieurs arrêts : deux segments
    /// adjacents d'un demi-tour restent départagés par l'index le plus tôt.
    private static func closestSegmentByClock(
        _ ties: [GpsSegmentScore],
        stops: [StopTimeEntry],
        now: Date
    ) -> GpsSegmentScore? {
        guard ties.count > 1, let earliest = ties.first else { return nil }
        let passages = ties.filter {
            $0.index == earliest.index
                || ($0.index - earliest.index >= 2
                    && areHomonymStops(stops[earliest.index], stops[$0.index]))
        }
        guard passages.count > 1 else { return nil }
        let scored: [(segment: GpsSegmentScore, gap: TimeInterval)] = passages.compactMap { tie in
            guard let dep = stops[tie.index].departureDate(referenceDate: now) else { return nil }
            return (tie, abs(dep.timeIntervalSince(now)))
        }
        guard scored.count > 1, let best = scored.min(by: { $0.gap < $1.gap }) else { return nil }
        let rivals = scored.filter { $0.segment.index != best.segment.index }
        guard rivals.allSatisfy({ $0.gap - best.gap > loopPassageClockMargin }) else { return nil }
        return best.segment
    }

    /// Drive-by : bus près d'un arrêt desservi plus tard (Hôpital avant Seuris).
    /// Géométrie + horaire **théorique** seulement — un Expected API (+11)
    /// ne doit pas faire passer Campus pour un drive-by.
    /// Un homonyme plus tôt (Gambetta₁ vs Gambetta₂, même GPS) n’est pas un drive-by.
    private static func isDriveByLaterStop(
        vehicleLoc: CLLocation,
        stops: [StopTimeEntry],
        targetIdx: Int,
        delayMinutesForStop: ((StopTimeEntry) -> Int)?,
        now: Date
    ) -> Bool {
        _ = delayMinutesForStop
        guard targetIdx > 0, targetIdx < stops.count else { return false }
        guard let dTarget = distance(vehicleLoc, to: stops[targetIdx]) else { return false }
        let target = stops[targetIdx]
        for j in 0..<targetIdx {
            if areHomonymStops(stops[j], target) { continue }
            if let dep = stops[j].departureDate(referenceDate: now),
               dep > now.addingTimeInterval(60) {
                return true
            }
            if let d = distance(vehicleLoc, to: stops[j]),
               d < 150, d <= dTarget + 40 {
                return true
            }
        }
        return false
    }

    private static func distance(_ vehicleLoc: CLLocation, to stop: StopTimeEntry) -> CLLocationDistance? {
        guard let loc = stopLocation(stop) else { return nil }
        return vehicleLoc.distance(from: loc)
    }

    /// Bus déjà reparti de l'arrêt `index` le long du segment vers `index+1`
    /// (réf. RN `vehicleHasLeftStop`). Empêche un STOPPED_AT / Order périmé
    /// de recoller l'icône au poteau derrière le bus.
    private static func vehicleHasLeftStop(
        vehicleLoc: CLLocation,
        stops: [StopTimeEntry],
        index: Int
    ) -> Bool {
        guard index >= 0, index < stops.count - 1,
              let from = stopLocation(stops[index]),
              let to = stopLocation(stops[index + 1])
        else { return false }
        let segment = from.distance(from: to)
        guard segment > 1 else { return false }
        let dFrom = vehicleLoc.distance(from: from)
        let dTo = vehicleLoc.distance(from: to)
        let past = (segment * segment + dFrom * dFrom - dTo * dTo) / (2 * segment)
        return past >= stopLeftMeters
    }

    private static func closestStopIndex(
        _ vehicleLoc: CLLocation,
        stops: [StopTimeEntry],
        maxMeters: CLLocationDistance,
        loopAwareCeiling: Int? = nil,
        stopTimeList: [CitywaySDHStopTime]? = nil,
        floorIndex: Int = 0,
        networkId: String? = nil
    ) -> Int? {
        let start = min(max(0, floorIndex), max(0, stops.count - 1))
        var candidates: [(idx: Int, dist: CLLocationDistance)] = []
        for (idx, stop) in stops.enumerated() where idx >= start {
            guard let d = distance(vehicleLoc, to: stop), d <= maxMeters else { continue }
            candidates.append((idx, d))
        }
        // Si sticky a trop avancé, retomber sur toute la ligne (filet).
        if candidates.isEmpty {
            for (idx, stop) in stops.enumerated() {
                guard let d = distance(vehicleLoc, to: stop), d <= maxMeters else { continue }
                candidates.append((idx, d))
            }
        }
        guard !candidates.isEmpty else { return nil }

        // Homonymes même GPS (cregamb2 / cregamb9) : Server R départage.
        if candidates.count > 1,
           let next = stopTimeList?.first,
           let preferred = mapCitywayNextIndex(
            rawOrder: next.stopPointOrder,
            next: next,
            stops: stops,
            gtfsSequences: Set(stops.compactMap(\.stopSequence)),
            floorIndex: start,
            networkId: networkId
           ),
           candidates.contains(where: { $0.idx == preferred }) {
            return preferred
        }

        // Ligne boucle : 1er et dernier arrêt souvent < 100 m → le GPS seul
        // choisit Arrivée alors que le bus est à Départ.
        if isLoopTerminusPair(stops),
           let first = candidates.first(where: { $0.idx == 0 }),
           let last = candidates.first(where: { $0.idx == stops.count - 1 }) {
            // StopTimeList : nom exact / sans conflit départ↔arrivée.
            if let raw = stopTimeList?.first?.stopPointName?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty {
                let needle = normalizeStopName(raw)
                let nameHits = candidates.filter {
                    let hay = normalizeStopName(stops[$0.idx].displayName)
                    return hay == needle || (namesLooselyMatch(needle, hay)
                        && !loopTerminusNameConflict(needle, hay))
                }
                if let hit = pickHomonymIndex(
                    candidates: nameHits.map { (offset: $0.idx, element: stops[$0.idx]) },
                    next: stopTimeList?.first,
                    order: stopTimeList?.first?.stopPointOrder,
                    now: Date()
                ) {
                    return hit
                }
            }
            let ceiling = loopAwareCeiling ?? 0
            let early = ceiling <= max(2, stops.count / 4)
            let late = ceiling >= stops.count - 2
            if early { return first.idx }
            if late { return last.idx }
            // En cours de route : ne pas coller aux termini par proximité seule.
            let mid = candidates.filter { $0.idx != 0 && $0.idx != stops.count - 1 }
            if let bestMid = mid.min(by: { $0.dist < $1.dist }) {
                return bestMid.idx
            }
            return nil
        }

        // Distances quasi égales (même quai) → préférer l’index sticky / le plus avancé
        // cohérent avec le plafond horaire plutôt que le 1er de la liste.
        if let best = candidates.min(by: { $0.dist < $1.dist }) {
            let tied = candidates.filter { abs($0.dist - best.dist) < 5 }
            if tied.count > 1 {
                if let ceiling = loopAwareCeiling {
                    let atOrBefore = tied.filter { $0.idx <= ceiling }
                    if let pick = atOrBefore.max(by: { $0.idx < $1.idx }) {
                        return pick.idx
                    }
                }
                return tied.max(by: { $0.idx < $1.idx })?.idx
            }
            return best.idx
        }
        return nil
    }

    /// 1er et dernier arrêt géographiquement proches (C1 Creil, etc.).
    private static func isLoopTerminusPair(_ stops: [StopTimeEntry]) -> Bool {
        guard stops.count >= 3,
              let first = stopLocation(stops[0]),
              let last = stopLocation(stops[stops.count - 1]) else { return false }
        return first.distance(from: last) < 150
    }

    /// Candidat terminus Ambigu : GPS proche d’Arrivée ET de Départ, plafond encore tôt.
    private static func isLoopTerminusAmbiguous(
        vehicleLoc: CLLocation,
        stops: [StopTimeEntry],
        candidateIndex: Int,
        ceiling: Int
    ) -> Bool {
        guard isLoopTerminusPair(stops), candidateIndex == stops.count - 1 else { return false }
        guard ceiling < stops.count / 2 else { return false }
        guard let dFirst = distance(vehicleLoc, to: stops[0]), dFirst < 120 else { return false }
        return true
    }

    /// « gare … départ » ne doit pas matcher « gare … arrivée » (et inverse).
    private static func loopTerminusNameConflict(_ a: String, _ b: String) -> Bool {
        func role(_ s: String) -> String? {
            if s.contains("depart") || s.contains("départ") || s.hasSuffix(" dep") { return "dep" }
            if s.contains("arrivee") || s.contains("arrivée") || s.contains("arrive") { return "arr" }
            return nil
        }
        guard let ra = role(a), let rb = role(b) else { return false }
        return ra != rb
    }

    private static func stopLocation(_ stop: StopTimeEntry) -> CLLocation? {
        guard let lat = stop.stops?.stopLat, let lon = stop.stops?.stopLon else { return nil }
        return CLLocation(latitude: lat, longitude: lon)
    }

    /// `folding` + regex coûtent ~10 µs et cette fonction est appelée en boucle
    /// serrée (matching arrêts / homonymes). Le résultat ne dépend que de `raw`.
    private static let nameCacheLock = NSLock()
    private static var nameCache: [String: String] = [:]

    static func normalizeStopName(_ raw: String) -> String {
        if raw.isEmpty { return "" }
        nameCacheLock.lock()
        if let hit = nameCache[raw] {
            nameCacheLock.unlock()
            return hit
        }
        nameCacheLock.unlock()

        let normalized = raw
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)

        nameCacheLock.lock()
        if nameCache.count > 4_000 { nameCache.removeAll(keepingCapacity: true) }
        nameCache[raw] = normalized
        nameCacheLock.unlock()
        return normalized
    }

    private static func namesLooselyMatch(_ a: String, _ b: String) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        if loopTerminusNameConflict(a, b) { return false }
        let short = a.count <= b.count ? a : b
        let long = a.count <= b.count ? b : a
        guard short.count >= 5 else { return false }
        return long.contains(short)
    }
}


// MARK: - Matching GTFS ↔ Cityway

enum CitywaySDHVehicleMatching {
    /// Associe des véhicules (déjà annotés d’un `tripId` GTFS si possible) aux trajets TUM.
    ///
    /// Important : ne pas rattacher un bus « au feeling » (sens / proximité) tant que
    /// le `VJourneyId` n’est pas résolu → sinon timeline sens inverse puis « déco »
    /// quand la vraie course arrive 1–2 pushes plus tard.
    static func mapToTripIds(
        vehicles: [ActiveVehiclePosition],
        trips: [AvailableTrip],
        currentTripId: String?,
        now: Date = Date()
    ) -> [String: ActiveVehiclePosition] {
        var byTrip: [String: ActiveVehiclePosition] = [:]
        var usedVehicleIds: Set<String> = []

        // 1) Match exact / soft sur tripId GTFS uniquement (pas un VJourneyId brut).
        for vehicle in vehicles {
            guard let vTripId = vehicle.tripId, !vTripId.isEmpty else { continue }
            if isUnresolvedCitywayTripId(vTripId, trips: trips) { continue }
            if let match = trips.first(where: { SupabaseService.tripIdsMatch($0.tripId, vTripId) }) {
                byTrip[match.tripId] = withTripId(vehicle, match.tripId, directionId: match.directionId)
                usedVehicleIds.insert(vehicle.id)
            }
        }

        // 2) Soft-match uniquement si le sens Cityway est CONNU et aligné.
        //    Jamais si tripId = VJourneyId encore non résolu.
        //
        //    Exclusivité mutuelle : on ne rattache que si le couple (bus, course)
        //    est le seul possible **des deux côtés**. Sinon c'est l'ordre
        //    d'itération qui décidait à la place de la donnée — avec 2 bus du même
        //    sens non résolus, le premier servi raflait la course de l'autre (et
        //    `preferCurrent` collait n'importe lequel sur le trajet affiché).
        //    Sans coordonnées dans `AvailableTrip`, aucun arbitrage géographique
        //    n'est possible ici : mieux vaut ne rien rattacher qu'un mauvais trip.
        let activeTrips = trips.filter { isTripActive($0, at: now) }
        // Ordre stable : évite que le binding change d'un push à l'autre.
        let eligible = vehicles
            .filter { vehicle in
                guard !usedVehicleIds.contains(vehicle.id) else { return false }
                if let vTripId = vehicle.tripId, isUnresolvedCitywayTripId(vTripId, trips: trips) {
                    return false
                }
                return vehicle.directionId != nil
            }
            .sorted { $0.id < $1.id }
        for vehicle in eligible where !usedVehicleIds.contains(vehicle.id) {
            let candidates = activeTrips.filter { trip in
                byTrip[trip.tripId] == nil && directionMatches(vehicle, trip)
            }
            // Un seul candidat actif dans ce sens → OK. Sinon exiger le trajet courant.
            let trip: AvailableTrip?
            if candidates.count == 1 {
                trip = candidates.first
            } else {
                trip = preferCurrent(candidates, currentTripId: currentTripId)
            }
            guard let trip else { continue }
            // Un autre bus non résolu du même sens pourrait être celui-ci → on
            // s'abstient plutôt que de tirer au sort.
            let hasRival = eligible.contains { other in
                other.id != vehicle.id
                    && !usedVehicleIds.contains(other.id)
                    && directionMatches(other, trip)
            }
            guard !hasRival else { continue }
            byTrip[trip.tripId] = withTripId(vehicle, trip.tripId, directionId: trip.directionId)
            usedVehicleIds.insert(vehicle.id)
        }

        // 3) Ne plus soft-matcher « 1 bus libre → trajet affiché ».
        //    Avec 4 bus sur la ligne, l’orphelin (souvent une course précédente
        //    déjà à Carnot) se collait au mauvais trip_id. Le binding précis
        //    (StopTimeList / VJourney / horaire) se fait dans TimetableView.
        return byTrip
    }

    static func withTripId(
        _ vehicle: ActiveVehiclePosition,
        _ tripId: String,
        directionId: Int? = nil
    ) -> ActiveVehiclePosition {
        ActiveVehiclePosition(
            vehicleId: vehicle.vehicleId,
            vehicleLabel: vehicle.vehicleLabel,
            networkId: vehicle.networkId,
            routeId: vehicle.routeId,
            tripId: tripId,
            directionId: directionId ?? vehicle.directionId,
            stopId: vehicle.stopId,
            stopSequence: vehicle.stopSequence,
            currentStatus: vehicle.currentStatus,
            latitude: vehicle.latitude,
            longitude: vehicle.longitude,
            lat: vehicle.lat,
            lon: vehicle.lon,
            bearing: vehicle.bearing,
            speed: vehicle.speed,
            timestamp: vehicle.timestamp,
            isApproximate: vehicle.isApproximate
        )
    }

    /// `tripId` numérique Cityway (VJourneyId) pas encore mappé à un trip GTFS.
    ///
    /// Attention : beaucoup de réseaux GTFS-RT (TBM, etc.) publient aussi des
    /// `trip_id` purement numériques. Ce n’est un VJourney Cityway que si le
    /// hub Server R est actif **et** que l’id ne correspond à aucune course GTFS.
    static func isUnresolvedCitywayTripId(_ tripId: String, trips: [AvailableTrip]) -> Bool {
        let trimmed = tripId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count >= 5, trimmed.allSatisfy(\.isNumber) else { return false }
        return !trips.contains { SupabaseService.tripIdsMatch($0.tripId, trimmed) }
    }

    /// Forme brute d’un VJourneyId Server R (chiffres ≥ 5), sans consulter la grille.
    /// À n’utiliser que lorsque Cityway SDH est la source véhicule de la ligne ;
    /// sinon les `trip_id` GTFS-RT numériques (TBM…) seraient traités comme Cityway
    /// et le panneau / la timeline colleraient un mauvais départ.
    static func looksLikeCitywayVJourneyId(_ tripId: String, citywayActive: Bool) -> Bool {
        guard citywayActive else { return false }
        let trimmed = tripId.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.count >= 5 && trimmed.allSatisfy(\.isNumber)
    }

    /// Compare numéros de ligne Cityway / GTFS (« C1 », « Ligne C1 », « 01 » / « 1 »).
    static func lineTokensMatch(_ lhs: String, _ rhs: String) -> Bool {
        let a = normalizeLineToken(lhs)
        let b = normalizeLineToken(rhs)
        guard !a.isEmpty, !b.isEmpty else { return false }
        return a == b
    }

    static func normalizeLineToken(_ raw: String) -> String {
        var token = raw
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .uppercased()
            .replacingOccurrences(of: "LIGNE", with: "")
            .replacingOccurrences(of: "LINE", with: "")
            .filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
        while token.hasPrefix("0"), token.count > 1, token.dropFirst().first?.isNumber == true {
            token.removeFirst()
        }
        return token
    }

    /// Le push Server R appartient-il à la ligne GTFS affichée ?
    /// Filtre les bus B (vers Zola) indûment reçus sur C1 / A, etc.
    static func payloadBelongsToRoute(
        _ payload: CitywaySDHVehiclePayload,
        routeShortName: String,
        stopTimes: [StopTimeEntry] = [],
        directionName: String? = nil
    ) -> Bool {
        let dest = payload.destination?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? payload.stopTimeList?.last?.stopPointName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return vehicleMetaBelongsToRoute(
            lineNumber: payload.lineNumber,
            destination: dest,
            stopTimeList: payload.stopTimeList ?? [],
            routeShortName: routeShortName,
            stopTimes: stopTimes,
            tripHeadsigns: directionName.map { [$0] } ?? []
        )
    }

    /// Même filtre à partir des métadonnées déjà stockées (compteur Plan interactif).
    ///
    /// `LineNumber` = source de vérité ligne (les 2 sens). Les `stopTimes` du
    /// trajet affiché ne doivent **pas** éliminer un bus de l’autre direction.
    static func vehicleMetaBelongsToRoute(
        lineNumber: String?,
        destination: String?,
        stopTimeList: [CitywaySDHStopTime],
        routeShortName: String,
        stopTimes: [StopTimeEntry] = [],
        tripHeadsigns: [String] = []
    ) -> Bool {
        let short = routeShortName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let number = lineNumber?.trimmingCharacters(in: .whitespacesAndNewlines),
           !number.isEmpty, !short.isEmpty {
            return Self.lineTokensMatch(number, short)
        }
        // Pas de LineNumber : destination / dernier arrêt hors parcours → autre ligne.
        // (Ne pas exiger un overlap StopTimeList avec le seul sens affiché.)
        if !stopTimes.isEmpty {
            let destRaw = destination?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? stopTimeList.last?.stopPointName?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let destRaw, !destRaw.isEmpty {
                let dest = CitywaySDHTimelineAnchor.normalizeStopName(destRaw)
                let onRoute = stopTimes.contains { stop in
                    let name = CitywaySDHTimelineAnchor.normalizeStopName(stop.stops?.stopName ?? "")
                    guard !name.isEmpty, !dest.isEmpty else { return false }
                    return name == dest || name.contains(dest) || dest.contains(name)
                }
                let dirOK = tripHeadsigns.contains { head in
                    let d = CitywaySDHTimelineAnchor.normalizeStopName(head)
                    guard !d.isEmpty else { return false }
                    return d.contains(dest) || dest.contains(d)
                }
                // Ex. destination « Zola » sur la carte C1 → bus de la ligne B.
                if !onRoute && !dirOK { return false }
            }
        }
        return true
    }

    /// Index nom d'arrêt normalisé → coordonnées (StopTimeList ↔ GPS véhicule).
    static func stopCoordinatesByNormalizedName(
        from stops: [StopTimeEntry]
    ) -> [String: CLLocationCoordinate2D] {
        var out: [String: CLLocationCoordinate2D] = [:]
        for stop in stops {
            guard let lat = stop.stops?.stopLat, let lon = stop.stops?.stopLon else { continue }
            let key = CitywaySDHTimelineAnchor.normalizeStopName(stop.displayName)
            guard !key.isEmpty, out[key] == nil else { continue }
            out[key] = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
        return out
    }

    /// Variante pour arrêts carte / panel (lat/lon + nom).
    static func stopCoordinatesByNormalizedName(
        names: [(name: String, lat: Double?, lon: Double?)]
    ) -> [String: CLLocationCoordinate2D] {
        var out: [String: CLLocationCoordinate2D] = [:]
        for entry in names {
            guard let lat = entry.lat, let lon = entry.lon else { continue }
            let key = CitywaySDHTimelineAnchor.normalizeStopName(entry.name)
            guard !key.isEmpty, out[key] == nil else { continue }
            out[key] = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
        return out
    }

    static func coordinate(
        forStopName raw: String?,
        in map: [String: CLLocationCoordinate2D]
    ) -> CLLocationCoordinate2D? {
        let key = CitywaySDHTimelineAnchor.normalizeStopName(raw ?? "")
        guard !key.isEmpty else { return nil }
        if let c = map[key] { return c }
        for (k, c) in map where k.contains(key) || key.contains(k) {
            return c
        }
        return nil
    }

    /// Bus rattache a une course dont le 1er Aimed / depart est encore tres loin
    /// alors qu'il n'est pas au quai de depart — typiquement le prochain VJourney
    /// Server R pendant qu'un trajet en cours tourne encore.
    static func isImplausibleFarFutureDepartureTrip(
        stopTimeList: [CitywaySDHStopTime],
        vehicleCoordinate: CLLocationCoordinate2D?,
        stopCoordinatesByNormalizedName: [String: CLLocationCoordinate2D],
        tripDepartureMinutes: Int? = nil,
        now: Date = Date()
    ) -> Bool {
        let cal = Calendar.current
        let wallNow = cal.component(.hour, from: now) * 60
            + cal.component(.minute, from: now)

        let firstAimed = stopTimeList.first?.aimedDate.map {
            cal.component(.hour, from: $0) * 60 + cal.component(.minute, from: $0)
        }

        let nearFirst: Bool = {
            guard let vehicleCoordinate,
                  let firstCoord = coordinate(
                    forStopName: stopTimeList.first?.stopPointName,
                    in: stopCoordinatesByNormalizedName
                  )
            else { return false }
            let dFirst = CLLocation(
                latitude: vehicleCoordinate.latitude,
                longitude: vehicleCoordinate.longitude
            ).distance(
                from: CLLocation(latitude: firstCoord.latitude, longitude: firstCoord.longitude)
            )
            return dFirst < 250
        }()

        // Sticky GTFS lointain : ne le garder que si la StopTimeList raconte
        // la même course future ET que le bus est au quai de départ.
        if let tripDep = tripDepartureMinutes, tripDep > wallNow + 90 {
            let listMatchesFuture = firstAimed.map { abs($0 - tripDep) <= 5 } ?? false
            if listMatchesFuture, nearFirst { return false }
            return true
        }

        // StopTimeList seule (pas encore de trip_id) avec Aimed > 90 min.
        if let firstAimed, firstAimed > wallNow + 90 {
            return !nearFirst
        }
        return false
    }

    /// Heure de départ (minutes depuis minuit) annoncée par Server R.
    /// Préfère l'entrée dont le nom colle au 1er arrêt GTFS du parcours
    /// (liste encore complète) ; sinon le 1er Aimed de la liste (aligné RN).
    static func stopTimeListDepartureMinutes(
        _ stopTimeList: [CitywaySDHStopTime],
        routeStopTimes: [StopTimeEntry]
    ) -> Int? {
        guard !stopTimeList.isEmpty else { return nil }
        let routeName = CitywaySDHTimelineAnchor.normalizeStopName(
            routeStopTimes.first?.displayName ?? ""
        )
        let entry: CitywaySDHStopTime = {
            if !routeName.isEmpty,
               let hit = stopTimeList.first(where: { st in
                   let n = CitywaySDHTimelineAnchor.normalizeStopName(st.stopPointName ?? "")
                   guard !n.isEmpty else { return false }
                   return n == routeName || n.contains(routeName) || routeName.contains(n)
               }) {
                return hit
            }
            return stopTimeList[0]
        }()
        guard let aimed = entry.aimedDate else { return nil }
        let cal = Calendar.current
        return cal.component(.hour, from: aimed) * 60 + cal.component(.minute, from: aimed)
    }

    /// Aimed Server R colle à une course *plus tôt* de la grille (pas CE trajet).
    /// Complète le cas inverse de « bus au quai pour la course d'après » :
    /// bus déjà au terminus / loin (Gare-Jeanne d'Arc) alors que la fiche
    /// affichée n'y passe que dans quelques minutes.
    static func vehicleAimedMatchesEarlierTrip(
        tripId: String,
        trips: [AvailableTrip],
        stopTimes: [StopTimeEntry],
        stopTimeList: [CitywaySDHStopTime]?
    ) -> Bool {
        guard let stopTimeList, !stopTimeList.isEmpty, !stopTimes.isEmpty else { return false }
        guard let trip = trips.first(where: { SupabaseService.tripIdsMatch($0.tripId, tripId) })
        else { return false }
        let tripDep = trip.departureMinutes
        guard tripDep != Int.max else { return false }
        guard let aimedDep = stopTimeListDepartureMinutes(
            stopTimeList, routeStopTimes: stopTimes
        ) else { return false }
        // Aimed = CE trajet (ou à peine avant) → OK.
        if aimedDep >= tripDep - 3 { return false }
        // Aimed aligne une autre course plus tôt.
        return trips.contains { other in
            guard !SupabaseService.tripIdsMatch(other.tripId, tripId) else { return false }
            let otherDep = other.departureMinutes
            guard otherDep != Int.max else { return false }
            return otherDep < tripDep && abs(otherDep - aimedDep) <= 5
        }
    }

    /// La course GTFS part-elle bien à l'heure annoncée par Server R ?
    /// Écarte les autres instances de la même course (même trajet, autre horaire).
    static func tripDepartureMatchesStopTimeList(
        tripDepartureMinutes: Int?,
        stopTimeList: [CitywaySDHStopTime],
        routeStopTimes: [StopTimeEntry],
        toleranceMinutes: Int = 10
    ) -> Bool {
        guard let expected = stopTimeListDepartureMinutes(
            stopTimeList,
            routeStopTimes: routeStopTimes
        ) else { return true }
        guard let dep = tripDepartureMinutes, dep != Int.max else { return true }
        return abs(dep - expected) <= toleranceMinutes
    }

    /// Server R annonce le *prochain* VJourney (1er Aimed très en avance) alors que
    /// le bus roule encore sur sa course actuelle.
    static func stopTimeListStartsFarInFuture(
        _ stopTimeList: [CitywaySDHStopTime],
        now: Date = Date(),
        thresholdMinutes: Int = 60
    ) -> Bool {
        guard let aimed = stopTimeList.first?.aimedDate else { return false }
        let cal = Calendar.current
        let wallNow = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        let first = cal.component(.hour, from: aimed) * 60 + cal.component(.minute, from: aimed)
        return first > wallNow + thresholdMinutes
    }

    /// Minutes depuis minuit d'un horaire GTFS (`HH:mm:ss`, heures > 24 possibles).
    static func gtfsMinutes(_ raw: String?) -> Int? {
        guard let raw, !raw.isEmpty else { return nil }
        let parts = raw.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }
        return parts[0] * 60 + parts[1]
    }

    /// Course réellement en cours déduite du GPS : l'arrêt le plus proche du bus donne
    /// son avancement (minutes depuis le départ) ; la bonne course est celle dont
    /// `départ + avancement` tombe sur l'horloge.
    ///
    /// Sert quand Server R pousse une course future (StopTimeList 17:xx à 13:xx) :
    /// les Aimed ne sont plus exploitables, seule la position l'est.
    static func matchActiveTripByGpsProgress(
        trips: [AvailableTrip],
        routeStopTimes: [StopTimeEntry],
        vehicleCoordinate: CLLocationCoordinate2D?,
        vehicleDirectionId: Int? = nil,
        excludingTripIds: Set<String> = [],
        now: Date = Date(),
        maxStopDistanceMeters: CLLocationDistance = 600,
        toleranceMinutes: Int = 15
    ) -> String? {
        guard let vehicleCoordinate, routeStopTimes.count >= 2, !trips.isEmpty else { return nil }
        let cal = Calendar.current
        let wallNow = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        guard let originMins = gtfsMinutes(
            routeStopTimes.first?.departureTime ?? routeStopTimes.first?.arrivalTime
        ) else { return nil }

        // Avancement du bus le long du parcours (offset depuis le départ).
        let loc = CLLocation(
            latitude: vehicleCoordinate.latitude,
            longitude: vehicleCoordinate.longitude
        )
        var nearest: (offset: Int, distance: CLLocationDistance)?
        for entry in routeStopTimes {
            guard let lat = entry.stops?.stopLat,
                  let lon = entry.stops?.stopLon,
                  let mins = gtfsMinutes(entry.departureTime ?? entry.arrivalTime)
            else { continue }
            let d = loc.distance(from: CLLocation(latitude: lat, longitude: lon))
            if nearest == nil || d < nearest!.distance {
                nearest = (mins - originMins, d)
            }
        }
        guard let nearest, nearest.distance <= maxStopDistanceMeters else { return nil }

        func arrivalMins(_ trip: AvailableTrip) -> Int {
            gtfsMinutes(trip.lastArrivalTime) ?? (trip.departureMinutes + 180)
        }

        let candidates = trips.filter { trip in
            if excludingTripIds.contains(where: { SupabaseService.tripIdsMatch($0, trip.tripId) }) {
                return false
            }
            guard trip.departureMinutes != Int.max else { return false }
            if let vDir = vehicleDirectionId, let tDir = trip.directionId, vDir != tDir {
                return false
            }
            // Course en service maintenant (horloge murale).
            return trip.departureMinutes <= wallNow + 5 && arrivalMins(trip) >= wallNow - 5
        }
        guard !candidates.isEmpty else { return nil }

        let best = candidates.min { lhs, rhs in
            abs(lhs.departureMinutes + nearest.offset - wallNow)
                < abs(rhs.departureMinutes + nearest.offset - wallNow)
        }
        guard let best,
              abs(best.departureMinutes + nearest.offset - wallNow) <= toleranceMinutes
        else { return nil }
        return best.tripId
    }

    /// Bus au terminus d'arrivée d'une course dont le départ (1er arrêt) est encore
    /// loin / futur — typiquement le trajet du bus de l'autre terminus (sens opposé).
    static func isImplausibleOppositeTerminusTrip(
        stopTimeList: [CitywaySDHStopTime],
        vehicleCoordinate: CLLocationCoordinate2D?,
        stopCoordinatesByNormalizedName: [String: CLLocationCoordinate2D],
        now: Date = Date()
    ) -> Bool {
        guard let vehicleCoordinate,
              !stopCoordinatesByNormalizedName.isEmpty,
              stopTimeList.count >= 2,
              let first = stopTimeList.first,
              let last = stopTimeList.last,
              let firstCoord = coordinate(
                forStopName: first.stopPointName,
                in: stopCoordinatesByNormalizedName
              ),
              let lastCoord = coordinate(
                forStopName: last.stopPointName,
                in: stopCoordinatesByNormalizedName
              )
        else { return false }

        let loc = CLLocation(
            latitude: vehicleCoordinate.latitude,
            longitude: vehicleCoordinate.longitude
        )
        let dFirst = loc.distance(
            from: CLLocation(latitude: firstCoord.latitude, longitude: firstCoord.longitude)
        )
        let dLast = loc.distance(
            from: CLLocation(latitude: lastCoord.latitude, longitude: lastCoord.longitude)
        )
        // Au terminus d'arrivée (quai / ~300 m).
        guard dLast < 300 else { return false }

        let cal = Calendar.current
        let wallNow = cal.component(.hour, from: now) * 60
            + cal.component(.minute, from: now)

        // Arrivée encore clairement dans le futur alors qu’on est déjà au poteau
        // → course pas commencée / mauvaise course (StopTimeList tronquée OK).
        // Seuil 25 min : une avance réelle au terminus reste possible en deçà.
        if let aimed = last.aimedDate {
            let lastAimed = cal.component(.hour, from: aimed) * 60
                + cal.component(.minute, from: aimed)
            if lastAimed > wallNow + 25 { return true }
        }

        // Loin du départ + départ encore à venir.
        guard dFirst > 700 else { return false }
        if let aimed = first.aimedDate {
            let firstAimed = cal.component(.hour, from: aimed) * 60
                + cal.component(.minute, from: aimed)
            if firstAimed >= wallNow - 2 { return true }
        }
        // Liste encore longue depuis le terminus opposé.
        if stopTimeList.count >= 4, dFirst > 1_200 { return true }
        return false
    }

    /// Rattache un bus Server R à un `trip_id` GTFS de la BDD (`get_available_trips`).
    ///
    /// Server R ne fournit PAS de trip_id GTFS — seulement `VJourneyId` + `StopTimeList`
    /// (Aimed) + GPS. Les horaires / trip_id viennent des trips GTFS TUM.
    ///
    /// Priorité de match :
    /// 1. Dernier Aimed (terminus restant) ↔ `lastArrivalTime` GTFS (±3 min)
    /// 2. 1er Aimed ↔ `firstDepartureTime` (bus encore au terminus / liste complète)
    /// 3. Fenêtre active **horloge murale** + destination (secours)
    ///
    /// - Parameter excludingTripIds: courses déjà prises par un autre bus (2 bus
    ///   collés au terminus ne doivent pas rafler la même course / celle du voisin).
    /// - Parameter vehicleCoordinate / stopCoordinatesByNormalizedName: veto GPS
    ///   si le bus est au terminus d'arrivée d'une course qui part de l'autre bout.
    static func matchGtfsTripId(
        stopTimeList: [CitywaySDHStopTime],
        trips: [AvailableTrip],
        vehicleDirectionId: Int? = nil,
        destination: String? = nil,
        now: Date = Date(),
        excludingTripIds: Set<String> = [],
        vehicleCoordinate: CLLocationCoordinate2D? = nil,
        stopCoordinatesByNormalizedName: [String: CLLocationCoordinate2D] = [:]
    ) -> String? {
        if isImplausibleOppositeTerminusTrip(
            stopTimeList: stopTimeList,
            vehicleCoordinate: vehicleCoordinate,
            stopCoordinatesByNormalizedName: stopCoordinatesByNormalizedName,
            now: now
        ) {
            return nil
        }
        let ranked = rankGtfsTripMatches(
            stopTimeList: stopTimeList,
            trips: trips,
            vehicleDirectionId: vehicleDirectionId,
            destination: destination,
            now: now,
            excludingTripIds: excludingTripIds,
            vehicleCoordinate: vehicleCoordinate,
            stopCoordinatesByNormalizedName: stopCoordinatesByNormalizedName
        )
        guard let best = ranked.first, best.score >= 80 else {
            return matchTripIdViaActiveWindow(
                stopTimeList: stopTimeList,
                trips: trips.filter { trip in
                    !excludingTripIds.contains(where: { SupabaseService.tripIdsMatch($0, trip.tripId) })
                },
                vehicleDirectionId: vehicleDirectionId,
                destination: destination,
                now: now,
                vehicleCoordinate: vehicleCoordinate,
                stopCoordinatesByNormalizedName: stopCoordinatesByNormalizedName
            )
        }
        // Égalité de score sur des sens différents → s'abstenir.
        let tied = ranked.filter { $0.score == best.score }
        if tied.count > 1, Set(tied.compactMap(\.trip.directionId)).count > 1 {
            return nil
        }
        return best.trip.tripId
    }

    /// Scores (vehicle×trip) pour arbitrer 2 bus collés : un trip_id = un véhicule.
    struct GtfsTripMatch: Sendable {
        let trip: AvailableTrip
        let score: Int
    }

    static func rankGtfsTripMatches(
        stopTimeList: [CitywaySDHStopTime],
        trips: [AvailableTrip],
        vehicleDirectionId: Int? = nil,
        destination: String? = nil,
        now: Date = Date(),
        excludingTripIds: Set<String> = [],
        vehicleCoordinate: CLLocationCoordinate2D? = nil,
        stopCoordinatesByNormalizedName: [String: CLLocationCoordinate2D] = [:]
    ) -> [GtfsTripMatch] {
        guard !stopTimeList.isEmpty, !trips.isEmpty else { return [] }
        if isImplausibleOppositeTerminusTrip(
            stopTimeList: stopTimeList,
            vehicleCoordinate: vehicleCoordinate,
            stopCoordinatesByNormalizedName: stopCoordinatesByNormalizedName,
            now: now
        ) {
            return []
        }
        let cal = Calendar.current
        func mins(_ date: Date) -> Int {
            cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date)
        }
        func arrivalMins(_ trip: AvailableTrip) -> Int? {
            guard let t = trip.lastArrivalTime, !t.isEmpty else { return nil }
            let parts = t.split(separator: ":").compactMap { Int($0) }
            guard parts.count >= 2 else { return nil }
            return parts[0] * 60 + parts[1]
        }
        let firstAimed = stopTimeList.first?.aimedDate.map(mins)
        let lastAimed = stopTimeList.last?.aimedDate.map(mins)
        let wallNow = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        let dest = CitywaySDHTimelineAnchor.normalizeStopName(destination ?? "")

        // Proximité GPS du 1er / dernier arrêt Server R (si coords dispo).
        let gpsNearFirst: Bool
        let gpsFarFromFirst: Bool
        if let vehicleCoordinate,
           let firstCoord = coordinate(
            forStopName: stopTimeList.first?.stopPointName,
            in: stopCoordinatesByNormalizedName
           ) {
            let loc = CLLocation(
                latitude: vehicleCoordinate.latitude,
                longitude: vehicleCoordinate.longitude
            )
            let dFirst = loc.distance(
                from: CLLocation(latitude: firstCoord.latitude, longitude: firstCoord.longitude)
            )
            gpsNearFirst = dFirst < 250
            gpsFarFromFirst = dFirst > 1_200
        } else {
            gpsNearFirst = false
            gpsFarFromFirst = false
        }

        var candidates = trips.filter { trip in
            if excludingTripIds.contains(where: { SupabaseService.tripIdsMatch($0, trip.tripId) }) {
                return false
            }
            guard trip.departureMinutes != Int.max || trip.sortMinutes != Int.max else { return false }
            if let vDir = vehicleDirectionId, let tDir = trip.directionId, vDir != tDir {
                return false
            }
            return true
        }
        if !dest.isEmpty {
            let byHeadsign = candidates.filter { trip in
                let head = CitywaySDHTimelineAnchor.normalizeStopName(trip.tripHeadsign ?? "")
                guard !head.isEmpty else { return false }
                return head == dest || head.contains(dest) || dest.contains(head)
            }
            if !byHeadsign.isEmpty { candidates = byHeadsign }
        }
        guard !candidates.isEmpty else { return [] }

        func score(_ trip: AvailableTrip) -> Int {
            var s = 0
            let dep = trip.departureMinutes
            let arr = arrivalMins(trip)

            // Preuve la plus forte : `StopTimeList` ne contient que les arrêts
            // *restants*, donc son dernier Aimed est bien l'arrivée au terminus de
            // cette course, alors que son 1er Aimed n'est le départ que si le bus
            // n'a pas encore démarré. Le dernier Aimed pèse donc plus lourd.
            if let lastAimed, let arr, abs(arr - lastAimed) <= 3 {
                s += 140 - abs(arr - lastAimed)
            }
            var firstDepHit = false
            if let firstAimed {
                let dDep = min(abs(dep - firstAimed), abs(trip.sortMinutes - firstAimed))
                if dDep <= 3 {
                    s += 100 - dDep
                    firstDepHit = true
                }
            }

            // Fenêtre murale : course déjà en service (ou départ imminent).
            if let arr, dep != Int.max {
                let active = dep <= wallNow + 5 && arr >= wallNow - 5
                if active { s += 35 }
                // Course future lointaine sans 1er Aimed collé au départ →
                // typiquement le trajet du bus *derrière* au terminus.
                if dep > wallNow + 15, !firstDepHit {
                    s -= 120
                }
                // Départ lointain : Server R envoie parfois le *prochain* VJourney
                // (Aimed 17:xx) alors que le bus est encore en service → « DÉPART
                // DANS 200+ MIN ». N’accepter que si GPS au quai de départ.
                if dep > wallNow + 90 {
                    if gpsNearFirst {
                        s -= 40
                    } else {
                        s -= 250
                    }
                } else if dep > wallNow + 45, gpsFarFromFirst {
                    s -= 250
                }
            }

            // Bonus léger : Aimed « maintenant » dans la course.
            if let firstAimed, let arr, dep != Int.max,
               dep <= firstAimed + 5, arr >= firstAimed - 5 {
                s += 15
            }

            // GPS : proche du 1er arrêt = bon candidat départ ; loin + départ
            // futur = souvent voleur — SAUF si le 1er Aimed colle déjà au départ
            // GTFS (bus en approche / StopTimeList de CE trajet). Sinon score
            // < 80 → timeline « Hors ligne » alors que la carte a le véhicule.
            if gpsNearFirst { s += 50 }
            if gpsFarFromFirst, let firstAimed, firstAimed >= wallNow - 2 {
                s -= firstDepHit ? 40 : 180
            } else if gpsFarFromFirst, dep > wallNow {
                s -= firstDepHit ? 30 : 120
            }
            return s
        }

        return candidates
            .map { GtfsTripMatch(trip: $0, score: score($0)) }
            .filter { $0.score > 0 }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                // À score égal : départ le plus proche de l’horloge (pas le plus tardif).
                let ld = abs(lhs.trip.departureMinutes - wallNow)
                let rd = abs(rhs.trip.departureMinutes - wallNow)
                return ld < rd
            }
    }

    /// Assigne au plus une course GTFS par véhicule (et une seule fois chaque trip_id).
    /// Évite que 2 bus collés au terminus se disputent / s’échangent les trajets.
    static func assignExclusiveGtfsTripIds(
        vehicles: [(
            id: String,
            stopTimeList: [CitywaySDHStopTime],
            directionId: Int?,
            destination: String?,
            coordinate: CLLocationCoordinate2D?
        )],
        trips: [AvailableTrip],
        now: Date = Date(),
        stopCoordinatesByNormalizedName: [String: CLLocationCoordinate2D] = [:]
    ) -> [String: String] {
        struct Edge {
            let vehicleId: String
            let tripId: String
            let score: Int
            let departureMinutes: Int
        }
        var edges: [Edge] = []
        for v in vehicles {
            guard !v.stopTimeList.isEmpty else { continue }
            let ranked = rankGtfsTripMatches(
                stopTimeList: v.stopTimeList,
                trips: trips,
                vehicleDirectionId: v.directionId,
                destination: v.destination,
                now: now,
                vehicleCoordinate: v.coordinate,
                stopCoordinatesByNormalizedName: stopCoordinatesByNormalizedName
            )
            for match in ranked where match.score >= 80 {
                edges.append(Edge(
                    vehicleId: v.id,
                    tripId: match.trip.tripId,
                    score: match.score,
                    departureMinutes: match.trip.departureMinutes
                ))
            }
        }
        // Meilleur score d’abord ; en cas d’égalité, départ le plus tôt
        // (le bus « devant » / déjà en service avant celui qui part après).
        edges.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.departureMinutes != b.departureMinutes {
                return a.departureMinutes < b.departureMinutes
            }
            return a.vehicleId < b.vehicleId
        }
        var assignedVehicle = Set<String>()
        var assignedTrip = Set<String>()
        var result: [String: String] = [:]
        for edge in edges {
            if assignedVehicle.contains(edge.vehicleId) { continue }
            if assignedTrip.contains(where: { SupabaseService.tripIdsMatch($0, edge.tripId) }) {
                continue
            }
            assignedVehicle.insert(edge.vehicleId)
            assignedTrip.insert(edge.tripId)
            result[edge.vehicleId] = edge.tripId
        }
        return result
    }

    /// AimedTime du 1er arrêt Server R ↔ départ GTFS (±5 min), filtré par sens.
    /// Conservé pour les call sites historiques — préfère `matchGtfsTripId`.
    static func matchTripIdViaStopTimeList(
        stopTimeList: [CitywaySDHStopTime],
        trips: [AvailableTrip],
        vehicleDirectionId: Int? = nil
    ) -> String? {
        matchGtfsTripId(
            stopTimeList: stopTimeList,
            trips: trips,
            vehicleDirectionId: vehicleDirectionId
        )
    }

    /// Bus en cours de route : trip GTFS déjà parti, pas encore arrivé, même sens / destination.
    /// Couvre le cas où `StopTimeList` ne contient plus le 1er départ (Aimed du prochain arrêt).
    /// Utilise l’**horloge murale** (pas le 1er Aimed) pour ne pas coller une course
    /// future du bus voisin quand deux véhicules sont au même terminus.
    static func matchTripIdViaActiveWindow(
        stopTimeList: [CitywaySDHStopTime],
        trips: [AvailableTrip],
        vehicleDirectionId: Int? = nil,
        destination: String? = nil,
        now: Date = Date(),
        vehicleCoordinate: CLLocationCoordinate2D? = nil,
        stopCoordinatesByNormalizedName: [String: CLLocationCoordinate2D] = [:]
    ) -> String? {
        guard stopTimeList.first?.aimedDate != nil, !trips.isEmpty else { return nil }
        if isImplausibleOppositeTerminusTrip(
            stopTimeList: stopTimeList,
            vehicleCoordinate: vehicleCoordinate,
            stopCoordinatesByNormalizedName: stopCoordinatesByNormalizedName,
            now: now
        ) {
            return nil
        }
        let cal = Calendar.current
        let wallNow = cal.component(.hour, from: now) * 60
            + cal.component(.minute, from: now)
        let firstAimed = stopTimeList.first.flatMap(\.aimedDate).map {
            cal.component(.hour, from: $0) * 60 + cal.component(.minute, from: $0)
        }

        // GPS loin du 1er arrêt + départ encore futur → pas une course « active »
        // pour ce bus — sauf si le 1er Aimed colle au départ GTFS d’un candidat
        // (approche légitime ; le hard-reject cassait le bind timeline vs carte).
        if let vehicleCoordinate,
           let firstCoord = coordinate(
            forStopName: stopTimeList.first?.stopPointName,
            in: stopCoordinatesByNormalizedName
           ) {
            let loc = CLLocation(
                latitude: vehicleCoordinate.latitude,
                longitude: vehicleCoordinate.longitude
            )
            let dFirst = loc.distance(
                from: CLLocation(latitude: firstCoord.latitude, longitude: firstCoord.longitude)
            )
            if dFirst > 700, let firstAimed, firstAimed >= wallNow - 2 {
                let aimedMatchesATripDeparture = trips.contains { trip in
                    if let vDir = vehicleDirectionId, let tDir = trip.directionId, vDir != tDir {
                        return false
                    }
                    let dDep = min(
                        abs(trip.departureMinutes - firstAimed),
                        abs(trip.sortMinutes - firstAimed)
                    )
                    return dDep <= 3
                }
                if !aimedMatchesATripDeparture { return nil }
            }
        }

        func arrivalMins(_ trip: AvailableTrip) -> Int {
            guard let t = trip.lastArrivalTime else { return trip.departureMinutes + 180 }
            let parts = t.split(separator: ":").compactMap { Int($0) }
            guard parts.count >= 2 else { return trip.departureMinutes + 180 }
            return parts[0] * 60 + parts[1]
        }

        let dest = CitywaySDHTimelineAnchor.normalizeStopName(destination ?? "")
        var candidates = trips.filter { trip in
            if let vDir = vehicleDirectionId, let tDir = trip.directionId, vDir != tDir {
                return false
            }
            let dep = trip.departureMinutes
            guard dep != Int.max else { return false }
            let arr = arrivalMins(trip)
            // Actif maintenant (horloge), pas « actif » autour d’un Aimed futur.
            return dep <= wallNow + 5 && arr >= wallNow - 5
        }
        if !dest.isEmpty {
            let byHeadsign = candidates.filter { trip in
                let head = CitywaySDHTimelineAnchor.normalizeStopName(trip.tripHeadsign ?? "")
                guard !head.isEmpty else { return false }
                return head == dest || head.contains(dest) || dest.contains(head)
            }
            if !byHeadsign.isEmpty { candidates = byHeadsign }
        }
        // Parmi les courses actives : celle dont le 1er Aimed colle le mieux,
        // sinon la plus récemment partie (pas la plus tardive).
        if let firstAimed {
            let aimedHits = candidates.filter {
                abs($0.departureMinutes - firstAimed) <= 5
                    || abs($0.sortMinutes - firstAimed) <= 5
            }
            if let hit = aimedHits.max(by: { $0.departureMinutes < $1.departureMinutes }) {
                return hit.tripId
            }
        }
        return candidates
            .filter { $0.departureMinutes <= wallNow + 5 }
            .max(by: { $0.departureMinutes < $1.departureMinutes })?
            .tripId
    }

    /// Catalogue lat/lon (et stop_id GTFS) pour enrichir un StopTimeList sans attendre la BDD.
    struct StopCoordinateHint: Sendable {
        let stopId: String?
        let stopName: String
        let lat: Double
        let lon: Double
    }

    /// Interim modal / carte : Aimed Server R → rangées timeline (avant match GTFS BDD).
    /// Évite « Aucun arrêt disponible » et les points noirs qui n’apparaissent qu’après
    /// la résolution RPC. Passe `coordinateHints` (arrêts déjà sur la carte) pour
    /// poser lat/lon + stop_id GTFS tout de suite.
    static func vehicleStopRows(
        from stopTimeList: [CitywaySDHStopTime],
        coordinateHints: [StopCoordinateHint] = []
    ) -> [VehicleStopRow] {
        guard stopTimeList.count >= 2 else { return [] }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = "HH:mm:ss"

        var hintByName: [String: StopCoordinateHint] = [:]
        for hint in coordinateHints {
            let key = CitywaySDHTimelineAnchor.normalizeStopName(hint.stopName)
            guard !key.isEmpty else { continue }
            if hintByName[key] == nil { hintByName[key] = hint }
        }

        return stopTimeList.enumerated().compactMap { idx, st in
            guard let aimed = st.aimedDate else { return nil }
            let name = st.stopPointName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty else { return nil }
            let norm = CitywaySDHTimelineAnchor.normalizeStopName(name)
            let hint = hintByName[norm] ?? hintByName.first(where: { key, _ in
                !norm.isEmpty && (key.contains(norm) || norm.contains(key))
            })?.value
            return VehicleStopRow(
                sequence: st.stopPointOrder ?? (idx + 1),
                stopId: hint?.stopId ?? st.stopPointId.map(String.init),
                stopName: name,
                stopDesc: nil,
                city: nil,
                lat: hint?.lat,
                lon: hint?.lon,
                scheduledTime: df.string(from: aimed)
            )
        }
    }

    /// Au moins 2 arrêts (ou 1er + dernier) avec nom + Aimed ±3 min alignés sur le GTFS.
    static func stopTimeListMatchesStops(
        _ list: [CitywaySDHStopTime],
        stops: [StopTimeEntry]
    ) -> Bool {
        let cal = Calendar.current
        func mins(_ date: Date) -> Int {
            cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date)
        }
        func stopMins(_ stop: StopTimeEntry) -> Int? {
            let raw = stop.departureTime ?? stop.arrivalTime
            guard let raw, !raw.isEmpty else { return nil }
            let parts = raw.split(separator: ":").compactMap { Int($0) }
            guard parts.count >= 2 else { return nil }
            return (parts[0] % 24) * 60 + parts[1]
        }
        var hits = 0
        for st in list {
            guard let aimed = st.aimedDate else { continue }
            let aimedM = mins(aimed)
            let stName = CitywaySDHTimelineAnchor.normalizeStopName(st.stopPointName ?? "")
            for stop in stops {
                guard let sm = stopMins(stop), abs(sm - aimedM) <= 3 else { continue }
                let gName = CitywaySDHTimelineAnchor.normalizeStopName(stop.stops?.stopName ?? "")
                let nameOK = stName.isEmpty || gName.isEmpty
                    || stName == gName
                    || stName.contains(gName)
                    || gName.contains(stName)
                if nameOK { hits += 1; break }
            }
            if hits >= 2 { return true }
        }
        guard let firstST = list.first, let lastST = list.last,
              let firstAimed = firstST.aimedDate, let lastAimed = lastST.aimedDate,
              let firstStop = stops.first, let lastStop = stops.last,
              let firstSM = stopMins(firstStop), let lastSM = stopMins(lastStop)
        else { return hits >= 1 && stops.count <= 3 }
        let firstName = CitywaySDHTimelineAnchor.normalizeStopName(firstST.stopPointName ?? "")
        let lastName = CitywaySDHTimelineAnchor.normalizeStopName(lastST.stopPointName ?? "")
        let gFirst = CitywaySDHTimelineAnchor.normalizeStopName(firstStop.stops?.stopName ?? "")
        let gLast = CitywaySDHTimelineAnchor.normalizeStopName(lastStop.stops?.stopName ?? "")
        let endsOK = (firstName.isEmpty || gFirst.isEmpty || firstName.contains(gFirst) || gFirst.contains(firstName))
            && (lastName.isEmpty || gLast.isEmpty || lastName.contains(gLast) || gLast.contains(lastName))
        return endsOK
            && abs(mins(firstAimed) - firstSM) <= 3
            && abs(mins(lastAimed) - lastSM) <= 3
    }

    /// Ancre `stopId` / `stopSequence` sur le GTFS (les ids Cityway ne matchent pas).
    /// En transit : `stopSequence` = prochain arrêt le long du trajet (comme GTFS-RT).
    ///
    /// Passe `stopTimeList` (Server R) pour ne pas confondre les homonymes
    /// (ex. Juilly Gare → Juilly Mét) ni traiter `StopPointOrder` comme un
    /// `stop_sequence` GTFS quand les numérotations divergent.
    static func enrichWithNearestStop(
        _ vehicle: ActiveVehiclePosition,
        stops: [StopTimeEntry],
        stopTimeList: [CitywaySDHStopTime]? = nil,
        minStopIndex: Int = 0,
        delayMinutesForStop: ((StopTimeEntry) -> Int)? = nil,
        networkId: String? = nil
    ) -> ActiveVehiclePosition {
        guard let coord = vehicle.coordinate, !stops.isEmpty else { return vehicle }
        guard let resolved = CitywaySDHTimelineAnchor.resolve(
            coordinate: coord,
            vehicleStatus: vehicle.currentStatus,
            rawCitywayOrder: vehicle.stopSequence,
            stopTimeList: stopTimeList,
            stops: stops,
            minIndex: minStopIndex,
            delayMinutesForStop: delayMinutesForStop,
            networkId: networkId ?? vehicle.networkId
        ) else { return vehicle }

        return ActiveVehiclePosition(
            vehicleId: vehicle.vehicleId,
            vehicleLabel: vehicle.vehicleLabel,
            networkId: vehicle.networkId,
            routeId: vehicle.routeId,
            tripId: vehicle.tripId,
            directionId: vehicle.directionId,
            stopId: resolved.stopId ?? vehicle.stopId,
            stopSequence: resolved.stopSequence ?? vehicle.stopSequence,
            currentStatus: resolved.currentStatus,
            latitude: vehicle.latitude,
            longitude: vehicle.longitude,
            lat: vehicle.lat,
            lon: vehicle.lon,
            bearing: vehicle.bearing,
            speed: vehicle.speed,
            timestamp: vehicle.timestamp,
            isApproximate: false
        )
    }

    /// Sens strict : si l’un des deux est inconnu → pas de match (évite sens inverse).
    private static func directionMatches(_ vehicle: ActiveVehiclePosition, _ trip: AvailableTrip) -> Bool {
        guard let vDir = vehicle.directionId, let tDir = trip.directionId else { return false }
        return vDir == tDir
    }

    private static func preferCurrent(
        _ trips: [AvailableTrip],
        currentTripId: String?
    ) -> AvailableTrip? {
        guard let currentTripId else { return nil }
        return trips.first { $0.tripId == currentTripId }
    }

    private static func isTripActive(_ trip: AvailableTrip, at now: Date) -> Bool {
        let mins = Calendar.current.component(.hour, from: now) * 60
            + Calendar.current.component(.minute, from: now)
        let dep = trip.departureMinutes
        guard dep != Int.max else { return false }
        let arr: Int = {
            guard let t = trip.lastArrivalTime, !t.isEmpty else { return dep + 180 }
            let parts = t.split(separator: ":").compactMap { Int($0) }
            guard parts.count >= 2 else { return dep + 180 }
            return parts[0] * 60 + parts[1]
        }()
        // Marge : -10 min avant départ, +45 min après arrivée théorique.
        return mins >= dep - 10 && mins <= arr + 45
    }
}

struct CitywaySDHResolvedLine: Sendable {
    let lineId: Int
    let baseURL: String
    let networkId: String
    let routeId: String
    /// Numéro / code Cityway (ex. « B », « C1 ») — pour invalider un mauvais cache.
    let lineNumber: String?
}

// MARK: - Trip delay history (Server R passthrough)

/// Chrono « dernière position » — **uniquement** `RecordedAtTime` / timestamp feed.
/// Jamais `Date()` (sinon 1ʳᵉ ouverture = faux « à l'instant »).
/// Même GPS + push heartbeat qui rafraîchit l’horodatage → on garde le plus ancien.
enum VehicleLastMovedStore {
    struct Entry: Sendable {
        var movedAt: Date
        var lat: Double
        var lon: Double
    }

    private static let lock = NSLock()
    private static var entries: [String: Entry] = [:]
    /// Dernier message SignalR reçu pour ce bus (horloge locale). Distinct du
    /// `RecordedAtTime` : Server R peut couper sans envoyer `obsolete`.
    private static var lastHeardAt: [String: Date] = [:]
    static let moveThresholdMeters: CLLocationDistance = 5
    /// Aligné `ActiveVehiclePosition.isVeryStale` — plus de fix feed fiable.
    static let feedStaleSeconds: TimeInterval = 120
    /// GPS figé trop longtemps (heartbeat qui rafraîchit `RecordedAtTime` sans
    /// bouger) : Oise Mobilité ne montre plus ces bus, les APIs véhicule non plus.
    static let immobileStaleSeconds: TimeInterval = 600

    static func entry(for key: String) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        return entries[key]
    }

    /// À appeler uniquement sur un vrai push / upsert Server R (pas sur un
    /// republish local du cache) — sert à retirer les bus que le hub a laissés
    /// tomber sans événement `obsolete`.
    static func noteHeard(for key: String) {
        guard !key.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        lastHeardAt[key] = Date()
    }

    static func noteHeard(for vehicle: ActiveVehiclePosition) {
        noteHeard(for: vehicle.globalMapKey)
        if let id = vehicle.vehicleId, !id.isEmpty {
            noteHeard(for: id)
        }
    }

    /// Le hub n’a plus parlé de ce bus depuis `feedStaleSeconds`.
    static func isSilent(_ vehicle: ActiveVehiclePosition, now: Date = Date()) -> Bool {
        let keys = [vehicle.globalMapKey, vehicle.vehicleId].compactMap { key -> String? in
            guard let key, !key.isEmpty else { return nil }
            return key
        }
        lock.lock()
        defer { lock.unlock() }
        let heard = keys.compactMap { lastHeardAt[$0] }.max()
        guard let heard else { return false }
        return now.timeIntervalSince(heard) >= feedStaleSeconds
    }

    /// Faut-il retirer ce bus de la carte / flotte ?
    /// - fix feed ≥ 2 min, ou
    /// - plus aucun message SignalR depuis 2 min, ou
    /// - GPS immobile ≥ 10 min (badge « il y a 44 min » alors que le heartbeat
    ///   gardait `isVeryStale == false`).
    static func shouldDropFromMap(_ vehicle: ActiveVehiclePosition, now: Date = Date()) -> Bool {
        if let elapsed = vehicle.elapsedSeconds, TimeInterval(elapsed) >= feedStaleSeconds {
            return true
        }
        if isSilent(vehicle, now: now) { return true }
        lock.lock()
        let movedAt = entries[vehicle.globalMapKey]?.movedAt
        lock.unlock()
        if let movedAt {
            let movedAge = now.timeIntervalSince(movedAt)
            if vehicle.elapsedSeconds == nil, movedAge >= feedStaleSeconds {
                return true
            }
            if movedAge >= immobileStaleSeconds {
                return true
            }
        }
        return vehicle.isVeryStale
    }

    static func remember(key: String, movedAt: Date, lat: Double, lon: Double) {
        lock.lock()
        defer { lock.unlock() }
        entries[key] = Entry(movedAt: movedAt, lat: lat, lon: lon)
    }

    /// Restaure le chrono si la position n’a pas vraiment changé ; sinon `nil`.
    static func restoredMovedAt(for key: String, coord: CLLocationCoordinate2D) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        guard let cached = entries[key] else { return nil }
        let prev = CLLocation(latitude: cached.lat, longitude: cached.lon)
        let next = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
        guard prev.distance(from: next) < moveThresholdMeters else { return nil }
        return cached.movedAt
    }

    /// Appelé à chaque push / snapshot SDH. Sans timestamp feed → no-op.
    nonisolated static func observe(_ vehicle: ActiveVehiclePosition) {
        guard let coord = vehicle.coordinate,
              let feed = feedDate(from: vehicle) else { return }
        let key = vehicle.globalMapKey
        lock.lock()
        defer { lock.unlock() }

        if let cached = entries[key] {
            let prev = CLLocation(latitude: cached.lat, longitude: cached.lon)
            let next = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
            if prev.distance(from: next) < moveThresholdMeters {
                // Même GPS : garder l’horodatage le plus ancien (ignore heartbeat frais).
                if feed < cached.movedAt {
                    entries[key] = Entry(
                        movedAt: feed, lat: coord.latitude, lon: coord.longitude
                    )
                }
                return
            }
            // GPS a bougé → reset chrono à la réception du push.
            // `RecordedAtTime` Server R a souvent déjà 10–20 s de retard → badge
            // restait coincé à « il y a 18 s » au lieu de revenir à 0.
            // Ignore seulement une observation clairement plus vieille (objet figé).
            if feed.addingTimeInterval(2) < cached.movedAt {
                return
            }
            entries[key] = Entry(
                movedAt: Date(), lat: coord.latitude, lon: coord.longitude
            )
            return
        }

        // Première fois : horodatage Server R tel quel (âge réel à l’ouverture).
        entries[key] = Entry(movedAt: feed, lat: coord.latitude, lon: coord.longitude)
    }

    nonisolated static func observe(vehicles: [ActiveVehiclePosition]) {
        for vehicle in vehicles { observe(vehicle) }
    }

    nonisolated static func forget(keys: [String]) {
        lock.lock()
        defer { lock.unlock() }
        for key in keys {
            entries.removeValue(forKey: key)
            lastHeardAt.removeValue(forKey: key)
        }
    }

    nonisolated static func feedDate(from vehicle: ActiveVehiclePosition) -> Date? {
        ActiveVehiclePosition.dateFromRealtimeTimestamp(vehicle.timestamp)
    }
}

/// Cache des dernières positions SDH + flag « ce réseau/ligne préfère Cityway ».
/// Évite le flash GTFS-RT → Cityway (bus qui saute) à l’ouverture timeline / carte.
actor CitywaySDHPositionCache {
    static let shared = CitywaySDHPositionCache()

    private var preferredKeys: Set<String> = []
    private var snapshots: [String: [ActiveVehiclePosition]] = [:]
    /// Début d’attente SDH par clé (fallback GTFS-RT après grâce).
    private var awaitStartedAt: [String: Date] = [:]

    private static let gtfsFallbackGrace: TimeInterval = 10

    private func key(networkId: String, routeId: String?) -> String {
        let net = SupabaseService.normalizedNetworkId(networkId)
        if let routeId, !routeId.isEmpty { return "\(net)|\(routeId)" }
        return net
    }

    func markPreferred(networkId: String, routeId: String? = nil) {
        let k = key(networkId: networkId, routeId: routeId)
        preferredKeys.insert(k)
        if awaitStartedAt[k] == nil { awaitStartedAt[k] = Date() }
    }

    func isPreferred(networkId: String, routeId: String? = nil) -> Bool {
        let k = key(networkId: networkId, routeId: routeId)
        if preferredKeys.contains(k) { return true }
        // Préférence au niveau réseau (plan multi-lignes).
        return preferredKeys.contains(key(networkId: networkId, routeId: nil))
    }

    /// Fusionne les positions (par `globalMapKey`) — ne remplace pas tout le
    /// snapshot : un 2ᵉ client SDH (carte) peut n’avoir reçu que 1–2 upserts.
    func store(_ vehicles: [ActiveVehiclePosition], networkId: String, routeId: String? = nil) {
        let k = key(networkId: networkId, routeId: routeId)
        preferredKeys.insert(k)
        var merged: [String: ActiveVehiclePosition] = [:]
        for v in snapshots[k] ?? [] {
            merged[v.globalMapKey] = v
        }
        // Snapshot réseau (multi-lignes) en secours — **uniquement** les bus
        // déjà tagués avec ce `routeId` (sinon A/B/C1 se mélangent dans le
        // compteur « Plan interactif » de la fiche horaire).
        if merged.isEmpty, let routeId, !routeId.isEmpty {
            for v in snapshots[key(networkId: networkId, routeId: nil)] ?? []
            where v.routeId == routeId {
                merged[v.globalMapKey] = v
            }
        }
        for v in vehicles {
            if VehicleLastMovedStore.shouldDropFromMap(v) { continue }
            if let existing = merged[v.globalMapKey], Self.isFresher(existing, than: v) {
                continue
            }
            merged[v.globalMapKey] = v
        }
        snapshots[k] = merged.values.filter { !VehicleLastMovedStore.shouldDropFromMap($0) }
        awaitStartedAt[k] = nil
        VehicleLastMovedStore.observe(vehicles: vehicles)
    }

    /// `lhs` a un `RecordedAtTime` plus récent que `rhs` (hors égalité).
    private static func isFresher(_ lhs: ActiveVehiclePosition, than rhs: ActiveVehiclePosition) -> Bool {
        guard let left = VehicleLastMovedStore.feedDate(from: lhs),
              let right = VehicleLastMovedStore.feedDate(from: rhs) else {
            return false
        }
        return left > right.addingTimeInterval(1)
    }

    /// Remplace le snapshot d’une ligne (flotte complète connue — ex. après purge).
    func replace(_ vehicles: [ActiveVehiclePosition], networkId: String, routeId: String) {
        let k = key(networkId: networkId, routeId: routeId)
        preferredKeys.insert(k)
        snapshots[k] = vehicles
        awaitStartedAt[k] = nil
        VehicleLastMovedStore.observe(vehicles: vehicles)
    }

    /// Retire un véhicule obsolete du snapshot (événement Server R `.obsolete`).
    func remove(vehicleKeys: [String], networkId: String, routeId: String? = nil) {
        let k = key(networkId: networkId, routeId: routeId)
        guard var list = snapshots[k], !list.isEmpty else { return }
        let drop = Set(vehicleKeys)
        list.removeAll { drop.contains($0.globalMapKey) || drop.contains($0.id) }
        snapshots[k] = list
        VehicleLastMovedStore.forget(keys: Array(drop))
    }

    func snapshot(networkId: String, routeId: String? = nil) -> [ActiveVehiclePosition] {
        let k = key(networkId: networkId, routeId: routeId)
        let raw: [ActiveVehiclePosition]
        if let hit = snapshots[k], !hit.isEmpty {
            raw = hit
        } else {
            let networkWide = snapshots[key(networkId: networkId, routeId: nil)] ?? []
            if let routeId, !routeId.isEmpty {
                raw = networkWide.filter { $0.routeId == routeId }
            } else {
                raw = networkWide
            }
        }
        return raw.filter { !VehicleLastMovedStore.shouldDropFromMap($0) }
    }

    /// `true` si on doit encore attendre SDH (pas de GTFS-RT).
    func shouldWaitForSDH(networkId: String, routeId: String? = nil) -> Bool {
        guard isPreferred(networkId: networkId, routeId: routeId) else { return false }
        let k = key(networkId: networkId, routeId: routeId)
        guard let start = awaitStartedAt[k] ?? awaitStartedAt[key(networkId: networkId, routeId: nil)] else {
            // Préféré mais déjà alimenté (await cleared) → ne pas attendre.
            return false
        }
        return Date().timeIntervalSince(start) < Self.gtfsFallbackGrace
    }

    func clear(networkId: String, routeId: String? = nil) {
        let k = key(networkId: networkId, routeId: routeId)
        preferredKeys.remove(k)
        snapshots.removeValue(forKey: k)
        awaitStartedAt.removeValue(forKey: k)
    }
}

enum CitywaySDHError: LocalizedError {
    case unsupportedNetwork
    case negotiateFailed(String)
    case invalidURL
    case handshakeFailed
    case notConnected
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedNetwork: return "Réseau sans hub Cityway SDH."
        case .negotiateFailed(let m): return "SignalR negotiate: \(m)"
        case .invalidURL: return "URL Cityway SDH invalide."
        case .handshakeFailed: return "Handshake SignalR échoué."
        case .notConnected: return "Hub Cityway SDH non connecté."
        case .decoding(let m): return "Décodage SDH: \(m)"
        }
    }
}

// MARK: - Line resolver (cache)

private actor CitywaySDHLineCache {
    private var cache: [String: CitywaySDHResolvedLine] = [:]
    private var negativeCache: Set<String> = []

    func get(_ key: String) -> CitywaySDHResolvedLine? { cache[key] }
    func isNegative(_ key: String) -> Bool { negativeCache.contains(key) }
    func store(_ value: CitywaySDHResolvedLine, for key: String) { cache[key] = value }
    func markNegative(_ key: String) { negativeCache.insert(key) }
}

enum CitywaySDHLineResolver {
    private static let cache = CitywaySDHLineCache()
    /// Invalide les mauvais mappings cache (ex. C1 → LineId de B).
    private static let cacheEpoch = "v8"

    /// Badge / `agency.network_type` contenant « CITYWAY » (Server R, HUB, etc.).
    static func matchesCitywayNetworkType(_ networkType: String?) -> Bool {
        guard let raw = networkType?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        let normalized = raw
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .lowercased()
        return normalized.contains("cityway")
    }

    /// Alias historique — tout type CITYWAY (pas seulement « SERVER R »).
    static func matchesServerRNetworkType(_ networkType: String?) -> Bool {
        matchesCitywayNetworkType(networkType)
    }

    /// Réseau Cityway (hub SignalR `/sdh/vehicles`) — hors Amétis / Ilévia.
    static func isServerRNetwork(networkId: String, networkType: String? = nil) async -> Bool {
        // IDFM exposes a timetable catalogue; live vehicles are not enabled yet.
        if IDFMTransportSource.matches(networkId) { return false }
        if InstantSystemNetworkSource.source(forTumNetworkId: networkId) != nil { return false }
        if IleviaTrafficSource.matches(tumNetworkId: networkId) { return false }
        if matchesCitywayNetworkType(networkType) { return true }

        let agency = await fetchAgency(networkId: networkId)
        if matchesCitywayNetworkType(agency?.networkType) { return true }

        try? await CitywayNetworkCatalog.shared.load()
        let citywayNetworkCode = await resolvedCitywayNetworkCode(
            networkId: networkId,
            agency: agency
        )
        let base = citywayBaseURL(from: agency)
        let operatorId = await CitywayService.shared.operatorId(
            forTumNetworkId: networkId,
            baseUrl: base
        )
        let hasCitywayId = (operatorId != nil)
            || (citywayNetworkCode != nil
                && citywayNetworkCode != IleviaTrafficSource.catalogNetworkId
                && InstantSystemNetworkSource.source(forInstantSystemNetworkId: citywayNetworkCode ?? -1) == nil)
        guard hasCitywayId else {
            return false
        }
        return base.contains("cityway.fr")
    }

    private static func fetchAgency(networkId: String) async -> Agency? {
        let canonical = SupabaseService.normalizedNetworkId(networkId)
        let select = "agency_id,network_id,agency_name,network_type,network_code,cityway_base_url"
        var agencies: [Agency] = (try? await SupabaseService.shared.fetch(
            from: "agency",
            query: ["network_id": "eq.\(canonical)"],
            select: select,
            limit: 1
        )) ?? []
        if agencies.isEmpty,
           canonical.caseInsensitiveCompare(networkId.trimmingCharacters(in: .whitespacesAndNewlines)) != .orderedSame {
            agencies = (try? await SupabaseService.shared.fetch(
                from: "agency",
                query: ["network_id": "eq.\(networkId)"],
                select: select,
                limit: 1
            )) ?? []
        }
        return agencies.first
    }

    private static func citywayBaseURL(from agency: Agency?) -> String {
        (agency?.citywayBaseUrl?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : $0 }
            ?? CitywayService.defaultBaseUrl
    }

    private static func resolvedCitywayNetworkCode(networkId: String, agency: Agency?) async -> Int? {
        let catalogCode = await MainActor.run {
            CitywayNetworkCatalog.shared.citywayCode(forNetworkId: networkId)
        }
        if let catalogCode,
           catalogCode != IleviaTrafficSource.catalogNetworkId,
           InstantSystemNetworkSource.source(forInstantSystemNetworkId: catalogCode) == nil {
            return catalogCode
        }
        if let code = agency?.networkCode, code > 0 { return code }
        return nil
    }

    static func resolve(
        networkId: String,
        routeShortName: String,
        routeId: String
    ) async -> CitywaySDHResolvedLine? {
        if IDFMTransportSource.matches(networkId) {
            return try? await IDFMTransportService.shared.resolvedLine(routeId: routeId)
        }
        let short = routeShortName.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = "\(cacheEpoch)|\(SupabaseService.normalizedNetworkId(networkId))|\(routeId)|\(short.uppercased())"
        if let cached = await cache.get(key) {
            // Rejeter un cache incohérent (numéro Cityway ≠ shortName demandé).
            if Self.lineIdentityMatches(cached.lineNumber, shortName: short) {
                return cached
            }
        }
        if await cache.isNegative(key) { return nil }

        // Instant System / Ilévia : pas de hub SDH Oise Mob.
        if InstantSystemNetworkSource.source(forTumNetworkId: networkId) != nil
            || IleviaTrafficSource.matches(tumNetworkId: networkId) {
            await cache.markNegative(key)
            // Au cas où un markPreferred aurait fuité : ne jamais bloquer le GTFS-RT.
            await CitywaySDHPositionCache.shared.clear(networkId: networkId, routeId: routeId)
            await CitywaySDHPositionCache.shared.clear(networkId: networkId, routeId: nil)
            return nil
        }

        try? await CitywayNetworkCatalog.shared.load()
        let agency = await fetchAgency(networkId: networkId)
        let base = citywayBaseURL(from: agency)
        let citywayNetworkCode = await resolvedCitywayNetworkCode(
            networkId: networkId,
            agency: agency
        )
        let operatorId = await CitywayService.shared.operatorId(
            forTumNetworkId: networkId,
            baseUrl: base
        )
        let isCitywayType = matchesCitywayNetworkType(agency?.networkType)
        let hasCitywayId = operatorId != nil || citywayNetworkCode != nil
        guard hasCitywayId || isCitywayType else {
            await cache.markNegative(key)
            return nil
        }

        // Les hubs SDH Cityway (Oise Mob et clones) exposent /sdh/vehicles sur l'hôte api.*.
        guard base.contains("cityway.fr") else {
            await cache.markNegative(key)
            return nil
        }

        guard let lines = try? await CitywayService.shared.fetchLines(
            tumNetworkId: networkId,
            networkCode: citywayNetworkCode,
            baseUrl: base
        ), !lines.isEmpty else {
            return nil
        }

        // Matching strict : Number puis Code (= shortName), jamais via routeId seul
        // (un route_id GTFS qui matche le Code Cityway de la B collait C1 → B / Zola).
        let match = Self.pickLine(lines: lines, routeShortName: short, routeId: routeId)
        guard let match else {
            return nil
        }

        let lineNumber = (match.number?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : $0 }
            ?? match.code?.trimmingCharacters(in: .whitespacesAndNewlines)

        let resolved = CitywaySDHResolvedLine(
            lineId: match.id,
            baseURL: base,
            networkId: networkId,
            routeId: routeId,
            lineNumber: lineNumber
        )
        await cache.store(resolved, for: key)
        return resolved
    }

    /// `true` si le numéro Cityway correspond au shortName GTFS (C1, B, A…).
    static func lineIdentityMatches(_ citywayNumber: String?, shortName: String) -> Bool {
        let short = shortName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !short.isEmpty else { return true }
        guard let raw = citywayNumber?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return true }
        let tokens = Set(short.uppercased().split(separator: " ").map(String.init))
        return tokens.contains(raw.uppercased()) || raw.caseInsensitiveCompare(short) == .orderedSame
    }

    private static func pickLine(
        lines: [CitywayLine],
        routeShortName: String,
        routeId: String
    ) -> CitywayLine? {
        let short = routeShortName.trimmingCharacters(in: .whitespacesAndNewlines)
        let shortUpper = short.uppercased()

        func norm(_ s: String?) -> String {
            (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        }

        func compositeMatch(_ line: CitywayLine) -> Bool {
            let number = norm(line.number)
            let code = norm(line.code)
            if number == shortUpper || code == shortUpper { return true }
            let glued = [number, code].filter { !$0.isEmpty }.joined(separator: " ")
            if glued == shortUpper { return true }
            guard !number.isEmpty, !code.isEmpty else { return false }
            let tokens = Set(shortUpper.split(separator: " ").map(String.init))
            let codeTokens = code.split(separator: " ").map(String.init)
            return tokens.contains(number) && codeTokens.allSatisfy { tokens.contains($0) }
        }

        func tokenMatch(_ line: CitywayLine) -> Bool {
            CitywaySDHVehicleMatching.lineTokensMatch(line.number ?? "", short)
                || CitywaySDHVehicleMatching.lineTokensMatch(line.code ?? "", short)
        }

        // 1) Number exact (ex. « C1 », « B »). Plusieurs lignes peuvent
        //    partager le Number (HOPLA « Le Bus » / « Le Bus TAD »).
        if !shortUpper.isEmpty {
            let numberHits = lines.filter { norm($0.number) == shortUpper || tokenMatch($0) }
            if numberHits.count == 1 { return numberHits[0] }
            if numberHits.count > 1 {
                let ridUpper = routeId.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                if let hit = numberHits.first(where: { norm($0.code) == shortUpper }) { return hit }
                if !ridUpper.isEmpty, let hit = numberHits.first(where: { norm($0.code) == ridUpper }) {
                    return hit
                }
                if let hit = numberHits.max(by: { norm($0.code).count < norm($1.code).count }),
                   compositeMatch(hit) {
                    return hit
                }
                return numberHits[0]
            }
        }
        // 1b) « HOPLA Le Bus » = Number HOPLA + Code Le Bus.
        if !shortUpper.isEmpty {
            let compositeHits = lines.filter(compositeMatch)
            if let hit = compositeHits.max(by: { norm($0.code).count < norm($1.code).count }) {
                return hit
            }
        }
        // 2) Code exact.
        if !shortUpper.isEmpty,
           let hit = lines.first(where: { norm($0.code) == shortUpper }) {
            return hit
        }
        // 3) Repli lineMatches **sans** routeId (évite faux positifs).
        if !short.isEmpty,
           let hit = lines.first(where: {
               OiseMobDisruptionFormatting.lineMatches(
                citywayLine: $0,
                routeShortName: short,
                routeId: nil
               )
           }) {
            return hit
        }
        // 4) Dernier recours routeId seulement si court (code ligne), pas un UUID GTFS.
        let rid = routeId.trimmingCharacters(in: .whitespacesAndNewlines)
        if rid.count <= 6, !rid.isEmpty,
           let hit = lines.first(where: {
               OiseMobDisruptionFormatting.lineMatches(
                citywayLine: $0,
                routeShortName: rid,
                routeId: nil
               )
           }) {
            return hit
        }
        return nil
    }
}

// MARK: - SignalR client

/// Client SignalR JSON minimal pour le hub `/sdh/vehicles`.
final class CitywaySDHVehicleService: @unchecked Sendable {
    private let baseURL: String
    private let session: URLSession
    private let stateQueue = DispatchQueue(label: "fr.tum.cityway.sdh.state")

    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var invocationId = 0
    private var joinedQueries: [String] = []
    private var shouldReconnect = false
    private var isHandshaken = false
    private var continuation: AsyncStream<CitywaySDHVehicleEvent>.Continuation?
    /// Completions SignalR (type 3) en attente pour `invoke Join`.
    private var pendingCompletions: [String: CheckedContinuation<Void, Never>] = [:]

    /// Dernier frame reçu du hub, ping serveur (type 6) compris.
    ///
    /// Indispensable : une socket « demi-ouverte » (veille Wi-Fi, timeout NAT
    /// opérateur, bascule réseau) ne fait PAS échouer `receive()`. Sans repère
    /// temporel, `receiveTask` reste suspendue à vie, `scheduleReconnect()`
    /// n'est jamais appelé, et tout l'aval croit la connexion saine.
    private var lastInboundAt: Date?
    private var watchdogTask: Task<Void, Never>?
    /// Le hub pousse un keep-alive toutes les ~15 s : on s'aligne dessus pour
    /// entretenir le NAT et détecter une socket cassée via l'erreur de `send`.
    private static let keepAliveInterval: TimeInterval = 15
    /// Trois keep-alive manqués = socket morte, pas un creux de trafic GPS
    /// (les positions, elles, n'arrivent que toutes les ~12–25 s).
    private static let inboundSilenceTimeout: TimeInterval = 45

    init(baseURL: String = CitywayService.defaultBaseUrl, session: URLSession = .shared) {
        self.baseURL = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.session = session
    }

    /// Souscrit aux positions d'une ligne (directions Cityway 1-based, typiquement `[1, 2]`).
    func subscribe(lineId: Int, directions: [Int]) -> AsyncStream<CitywaySDHVehicleEvent> {
        let queries = directions.map { "#lineId:\(lineId):\($0)" }
        return subscribe(queries: queries)
    }

    func subscribe(queries: [String]) -> AsyncStream<CitywaySDHVehicleEvent> {
        stateQueue.sync {
            joinedQueries = queries
            shouldReconnect = true
        }

        return AsyncStream { continuation in
            self.stateQueue.sync { self.continuation = continuation }

            continuation.onTermination = { [weak self] _ in
                Task { await self?.disconnect() }
            }

            Task { [weak self] in
                await self?.connectAndJoin()
            }
        }
    }

    func disconnect() async {
        let (queries, cont, handshaken): ([String], AsyncStream<CitywaySDHVehicleEvent>.Continuation?, Bool) =
            stateQueue.sync {
                shouldReconnect = false
                let q = joinedQueries
                joinedQueries = []
                let c = continuation
                continuation = nil
                let h = isHandshaken
                return (q, c, h)
            }

        if handshaken {
            for q in queries {
                sendInvocation(target: "Leave", arguments: [q])
            }
        }

        watchdogTask?.cancel()
        watchdogTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        stateQueue.sync {
            isHandshaken = false
            lastInboundAt = nil
        }
        cont?.finish()
    }

    // MARK: - Liveness

    /// Silence du hub, `nil` si aucune connexion établie.
    var secondsSinceLastInbound: TimeInterval? {
        stateQueue.sync {
            guard isHandshaken, let last = lastInboundAt else { return nil }
            return Date().timeIntervalSince(last)
        }
    }

    /// Reconnecte si le hub est muet depuis `maxSilence`.
    ///
    /// Appelé au retour au premier plan et à la réouverture d'un écran : le
    /// watchdog finirait par le faire, mais l'utilisateur regarde l'écran et
    /// attendrait jusqu'à 45 s devant un « Connexion… ». Ne fait rien si le
    /// flux est sain, donc sans risque à appeler largement.
    @discardableResult
    func reconnectIfStale(maxSilence: TimeInterval = 25) -> Bool {
        let stale: Bool = stateQueue.sync {
            guard shouldReconnect, isHandshaken, let last = lastInboundAt else { return false }
            return Date().timeIntervalSince(last) >= maxSilence
        }
        guard stale else { return false }
        print("♻️ Cityway SDH muet → reconnexion immédiate")
        reconnectNow()
        return true
    }

    /// Surveille le silence du hub et entretient la session.
    ///
    /// C'est le seul mécanisme capable de rattraper une socket demi-ouverte :
    /// les autres chemins de reconnexion supposent une erreur de `receive()`
    /// ou un frame de close, qui n'arrivent jamais dans ce cas.
    private func startWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.keepAliveInterval * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                let alive = self.stateQueue.sync { self.shouldReconnect && self.isHandshaken }
                guard alive else { return }
                self.sendPing()
                // `reconnectNow()` relancera un watchdog après le Join.
                if self.reconnectIfStale(maxSilence: Self.inboundSilenceTimeout) { return }
            }
        }
    }

    // MARK: - Connection

    private func connectAndJoin() async {
        do {
            let token = try await negotiate()
            try await openWebSocket(connectionToken: token)
            try await performHandshake()
            // Comme le widget oise-mobilite.fr : écouter AVANT Join.
            // Sinon le burst immédiat de `dataReceived` (flotte courante) est perdu
            // et on attend le cycle suivant (~12–25 s).
            startReceiving()
            startWatchdog()
            let queries = stateQueue.sync { joinedQueries }
            // Joins en parallèle : dir 1 + dir 2 en même temps (sinon jusqu’à
            // 2 s × N avant que la 2ᵉ flotte arrive → « Connexion… » alors
            // que la carte a déjà les bus de l’autre sens).
            await withTaskGroup(of: Void.self) { group in
                for q in queries {
                    group.addTask { await self.invokeJoin(q) }
                }
                await group.waitForAll()
            }
            print("✅ Cityway SDH connecté (\(queries.joined(separator: ", ")))")
        } catch {
            print("⚠️ Cityway SDH connexion: \(error.localizedDescription)")
            scheduleReconnect()
        }
    }

    /// `Join` en invoke SignalR (avec completion) — le serveur pousse alors
    /// tout de suite les véhicules déjà en ligne sur ce channel.
    private func invokeJoin(_ query: String) async {
        let id = stateQueue.sync { () -> String in
            invocationId += 1
            return String(invocationId)
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            stateQueue.sync {
                pendingCompletions[id] = cont
            }
            let message: [String: Any] = [
                "type": 1,
                "invocationId": id,
                "target": "Join",
                "arguments": [query]
            ]
            guard
                let data = try? JSONSerialization.data(withJSONObject: message),
                let json = String(data: data, encoding: .utf8),
                let ws = webSocketTask
            else {
                stateQueue.sync { pendingCompletions.removeValue(forKey: id) }
                cont.resume()
                return
            }
            ws.send(.string(json + Self.recordSeparator)) { [weak self] error in
                if let error {
                    print("⚠️ Cityway SDH Join \(query): \(error.localizedDescription)")
                    let pending: CheckedContinuation<Void, Never>? = self?.stateQueue.sync {
                        self?.pendingCompletions.removeValue(forKey: id)
                    }
                    pending?.resume()
                }
                // Sinon : attend type 3 Completion (ou timeout ci-dessous).
            }
            // Filet : ne pas bloquer indéfiniment si le hub ne renvoie pas de completion.
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self else { return }
                let pending: CheckedContinuation<Void, Never>? = self.stateQueue.sync {
                    let c = self.pendingCompletions.removeValue(forKey: id)
                    return c
                }
                pending?.resume()
            }
        }
    }

    private func negotiate() async throws -> String {
        guard let url = URL(string: "\(baseURL)/sdh/vehicles/negotiate?negotiateVersion=1") else {
            throw CitywaySDHError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data()
        request.setValue("text/plain;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw CitywaySDHError.negotiateFailed("HTTP \(http.statusCode) \(body.prefix(200))")
        }
        guard
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let token = (json["connectionToken"] as? String) ?? (json["connectionId"] as? String),
            !token.isEmpty
        else {
            throw CitywaySDHError.negotiateFailed("token manquant")
        }
        return token
    }

    private func openWebSocket(connectionToken: String) async throws {
        guard var components = URLComponents(string: "\(baseURL)/sdh/vehicles") else {
            throw CitywaySDHError.invalidURL
        }
        // https → wss, http → ws
        if components.scheme == "https" { components.scheme = "wss" }
        else if components.scheme == "http" { components.scheme = "ws" }
        components.queryItems = [URLQueryItem(name: "id", value: connectionToken)]
        guard let url = components.url else { throw CitywaySDHError.invalidURL }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let task = session.webSocketTask(with: request)
        webSocketTask = task
        task.resume()
    }

    private func performHandshake() async throws {
        guard let ws = webSocketTask else { throw CitywaySDHError.notConnected }
        let payload = #"{"protocol":"json","version":1}"# + Self.recordSeparator
        try await ws.send(.string(payload))

        let message = try await ws.receive()
        let text: String
        switch message {
        case .string(let s): text = s
        case .data(let d): text = String(data: d, encoding: .utf8) ?? ""
        @unknown default: text = ""
        }
        // Réponse attendue : "{}\x1e"
        let trimmed = text.replacingOccurrences(of: Self.recordSeparator, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == "{}" || trimmed.isEmpty || trimmed.contains("{}") else {
            throw CitywaySDHError.handshakeFailed
        }
        stateQueue.sync {
            isHandshaken = true
            // Point de départ du watchdog : sinon une socket qui meurt avant le
            // 1er push n'a aucune référence de silence.
            lastInboundAt = Date()
        }
    }

    // MARK: - Send / receive

    private static let recordSeparator = "\u{1e}"

    private func sendInvocation(target: String, arguments: [Any]) {
        let id = stateQueue.sync { () -> String in
            invocationId += 1
            return String(invocationId)
        }

        let message: [String: Any] = [
            "type": 1,
            "invocationId": id,
            "target": target,
            "arguments": arguments
        ]
        guard
            let data = try? JSONSerialization.data(withJSONObject: message),
            let json = String(data: data, encoding: .utf8)
        else { return }
        webSocketTask?.send(.string(json + Self.recordSeparator)) { error in
            if let error {
                print("⚠️ Cityway SDH send \(target): \(error.localizedDescription)")
            }
        }
    }

    private func sendPing() {
        webSocketTask?.send(.string(#"{"type":6}"# + Self.recordSeparator)) { _ in }
    }

    private func startReceiving() {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    guard let ws = self.webSocketTask else { break }
                    let message = try await ws.receive()
                    self.stateQueue.sync { self.lastInboundAt = Date() }
                    let text: String
                    switch message {
                    case .string(let s): text = s
                    case .data(let d):
                        guard let s = String(data: d, encoding: .utf8) else { continue }
                        text = s
                    @unknown default:
                        continue
                    }
                    self.handleRaw(text)
                } catch {
                    guard !Task.isCancelled else { break }
                    print("⚠️ Cityway SDH déconnecté: \(error.localizedDescription)")
                    self.isHandshaken = false
                    self.scheduleReconnect()
                    break
                }
            }
        }
    }

    private func handleRaw(_ text: String) {
        let parts = text.components(separatedBy: Self.recordSeparator)
        for part in parts {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            guard
                let data = trimmed.data(using: .utf8),
                let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let type = obj["type"] as? Int
            else { continue }

            switch type {
            case 1:
                handleInvocation(obj)
            case 3:
                // Completion d’un invoke (Join / Leave).
                if let invId = obj["invocationId"] as? String {
                    let pending: CheckedContinuation<Void, Never>? = stateQueue.sync {
                        pendingCompletions.removeValue(forKey: invId)
                    }
                    pending?.resume()
                }
            case 6:
                sendPing()
            case 7:
                isHandshaken = false
                scheduleReconnect()
            default:
                break
            }
        }
    }

    private func handleInvocation(_ obj: [String: Any]) {
        guard let target = obj["target"] as? String else { return }
        // Ignorer `channelMonitoring` etc. (args = "#lineId:…" non-JSON).
        guard target == "dataReceived" || target == "obsoleteReceived" else { return }
        let args = obj["arguments"] as? [Any] ?? []
        // dataReceived(query, jsonString) / obsoleteReceived(query, jsonString)
        guard args.count >= 2 else { return }
        let channelLineId = Self.parseChannelLineId(args[0])
        let payloadData: Data?
        if let jsonString = args[1] as? String {
            // Doit ressembler à un objet JSON véhicule, pas à "#lineId:…".
            guard jsonString.first == "{" else { return }
            payloadData = jsonString.data(using: .utf8)
        } else if let dict = args[1] as? [String: Any] {
            payloadData = try? JSONSerialization.data(withJSONObject: dict)
        } else {
            return
        }
        guard let payloadData else { return }
        do {
            let payload = try JSONDecoder().decode(CitywaySDHVehiclePayload.self, from: payloadData)
            let cont = stateQueue.sync { continuation }
            switch target {
            case "dataReceived":
                cont?.yield(.upsert(payload, channelLineId: channelLineId))
            case "obsoleteReceived":
                cont?.yield(.obsolete(payload, channelLineId: channelLineId))
            default:
                break
            }
        } catch {
            // Ne pas spammer : payload partiel / obsolete parfois minimal.
            #if DEBUG
            print("⚠️ Cityway SDH decode \(target): \(error.localizedDescription)")
            #endif
        }
    }

    /// Extrait `123` depuis `"#lineId:123:1"` / `"#lineId:123:2"`.
    private static func parseChannelLineId(_ raw: Any?) -> Int? {
        let text: String?
        if let s = raw as? String {
            text = s
        } else if let n = raw as? Int {
            return n
        } else {
            text = nil
        }
        guard let text else { return nil }
        // #lineId:{id}:{direction}
        let parts = text.split(separator: ":")
        guard parts.count >= 2,
              parts[0].hasSuffix("lineId") || parts[0] == "#lineId" || parts[0].contains("lineId"),
              let id = Int(parts[1]) else {
            return nil
        }
        return id
    }

    /// Reconnexion sans le délai de 3 s de `scheduleReconnect()` — celui-ci
    /// amortit une rafale d'erreurs réseau, alors qu'ici la socket est déjà
    /// muette depuis des dizaines de secondes.
    private func reconnectNow() {
        let should = stateQueue.sync { shouldReconnect }
        guard should else { return }
        watchdogTask?.cancel()
        watchdogTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.webSocketTask?.cancel(with: .goingAway, reason: nil)
            self.webSocketTask = nil
            self.stateQueue.sync {
                self.isHandshaken = false
                self.lastInboundAt = nil
            }
            await self.connectAndJoin()
        }
    }

    private func scheduleReconnect() {
        let should = stateQueue.sync { shouldReconnect }
        guard should else { return }

        watchdogTask?.cancel()
        watchdogTask = nil
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, !Task.isCancelled else { return }
            let still = self.stateQueue.sync { self.shouldReconnect }
            guard still else { return }
            self.webSocketTask?.cancel(with: .goingAway, reason: nil)
            self.webSocketTask = nil
            self.stateQueue.sync {
                self.isHandshaken = false
                self.lastInboundAt = nil
            }
            await self.connectAndJoin()
        }
    }
}

// MARK: - Shared line hub (timeline + carte = 1 WebSocket)

/// Une seule connexion SignalR par ligne Cityway, partagée entre
/// `TimetableView` et `RouteMapView`. Sinon chaque écran attend son propre
/// 1er `dataReceived` (~12–25 s) alors que l’autre avait déjà les bus.
actor CitywaySDHLineBroker {
    static let shared = CitywaySDHLineBroker()

    private struct LineSession {
        var service: CitywaySDHVehicleService
        var pump: Task<Void, Never>?
        var listeners: [UUID: AsyncStream<CitywaySDHVehicleEvent>.Continuation] = [:]
        /// Dernier upsert par véhicule — rejoué aux nouveaux listeners pour
        /// coller au burst Join (site oise-mobilite.fr = flotte tout de suite).
        var fleetByKey: [String: CitywaySDHVehicleEvent] = [:]
    }

    private var sessions: [String: LineSession] = [:]

    private func sessionKey(baseURL: String, lineId: Int) -> String {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return "\(base)|\(lineId)"
    }

    private func vehicleKey(for event: CitywaySDHVehicleEvent) -> String? {
        let p = event.payload
        if let ref = p.vehicleRef?.trimmingCharacters(in: .whitespacesAndNewlines), !ref.isEmpty {
            return ref.lowercased()
        }
        if let vj = p.vJourneyId { return "vj:\(vj)" }
        return nil
    }

    /// Souscription multiplexée. Annuler le `Task` qui itère (ou laisser
    /// terminer le stream) décrémente le refcount ; le WebSocket ne coupe
    /// que quand plus aucun listener.
    func subscribe(
        lineId: Int,
        baseURL: String,
        directions: [Int] = [1, 2]
    ) -> AsyncStream<CitywaySDHVehicleEvent> {
        let key = sessionKey(baseURL: baseURL, lineId: lineId)
        let listenerId = UUID()

        return AsyncStream { continuation in
            Task {
                await self.addListener(
                    key: key,
                    lineId: lineId,
                    baseURL: baseURL,
                    directions: directions,
                    listenerId: listenerId,
                    continuation: continuation
                )
            }
            continuation.onTermination = { _ in
                Task { await self.removeListener(key: key, listenerId: listenerId) }
            }
        }
    }

    private func addListener(
        key: String,
        lineId: Int,
        baseURL: String,
        directions: [Int],
        listenerId: UUID,
        continuation: AsyncStream<CitywaySDHVehicleEvent>.Continuation
    ) {
        if sessions[key] == nil {
            let service = CitywaySDHVehicleService(baseURL: baseURL)
            let stream = service.subscribe(lineId: lineId, directions: directions)
            let pump = Task {
                for await event in stream {
                    await self.fanOut(key: key, event: event)
                }
            }
            sessions[key] = LineSession(service: service, pump: pump, listeners: [:])
        } else {
            // Session déjà là, mais peut-être adossée à une socket morte (retour
            // d'écran après une veille). Sans ce réveil le nouvel écran n'hérite
            // que du replay `fleetByKey` périmé — bus figés, purgés à 2 min, puis
            // plus rien : « Connexion… » à vie.
            sessions[key]?.service.reconnectIfStale()
        }
        sessions[key]?.listeners[listenerId] = continuation

        // Rejouer la flotte déjà connue (carte → timeline ou inverse) sans
        // attendre le prochain cycle GPS ~12–25 s.
        if let fleet = sessions[key]?.fleetByKey.values {
            for event in fleet {
                continuation.yield(event)
            }
        }
    }

    private func fanOut(key: String, event: CitywaySDHVehicleEvent) {
        guard var session = sessions[key] else { return }
        if let vk = vehicleKey(for: event) {
            switch event {
            case .upsert:
                session.fleetByKey[vk] = event
            case .obsolete:
                session.fleetByKey.removeValue(forKey: vk)
            }
            sessions[key] = session
        }
        for cont in session.listeners.values {
            cont.yield(event)
        }
    }

    /// Réveille les lignes dont le hub est muet (retour au premier plan).
    /// No-op sur un flux sain.
    func reviveStaleSessions(maxSilence: TimeInterval = 25) {
        for session in sessions.values {
            session.service.reconnectIfStale(maxSilence: maxSilence)
        }
    }

    /// Flotte déjà connue pour une ligne (même source que le replay aux
    /// nouveaux listeners). Permet à la timeline de se resynchroniser sans
    /// ouvrir le plan interactif (2ᵉ listener).
    func fleetSnapshot(lineId: Int, baseURL: String) -> [CitywaySDHVehicleEvent] {
        let key = sessionKey(baseURL: baseURL, lineId: lineId)
        guard let session = sessions[key] else { return [] }
        return Array(session.fleetByKey.values)
    }

    private func removeListener(key: String, listenerId: UUID) async {
        guard var session = sessions[key] else { return }
        session.listeners.removeValue(forKey: listenerId)
        if session.listeners.isEmpty {
            session.pump?.cancel()
            await session.service.disconnect()
            sessions.removeValue(forKey: key)
        } else {
            sessions[key] = session
        }
    }
}

// MARK: - VJourneyId → trip_id GTFS (via horaires Cityway)

/// Index des courses Cityway du jour : `VJourneyId` → départ + sens.
actor CitywaySDHTripIdResolver {
    static let shared = CitywaySDHTripIdResolver()

    struct JourneyKey: Sendable {
        let vJourneyId: Int
        let citywayDirection: Int // 1-based
        let departureMinutes: Int
        /// Heure au dernier arrêt desservi : discrimine deux courses qui partent à
        /// la même minute (sens opposés d'une ligne symétrique).
        var arrivalMinutes: Int?
    }

    private var cache: [String: [Int: JourneyKey]] = [:] // cacheKey → vJourneyId → key
    private var gtfsTripCache: [String: String] = [:] // "net|vj" → gtfs tripId
    private var journeyStopsCache: [Int: [VehicleStopRow]] = [:]

    /// Précharge l'index des courses du jour (départs ↔ VJourneyId).
    func warmup(lineId: Int, baseURL: String, date: Date = Date()) async {
        _ = await journeyIndex(lineId: lineId, baseURL: baseURL, date: date)
    }

    /// Résout le `trip_id` GTFS TUM pour un VJourneyId Cityway.
    /// - Parameter vehicleDirectionId: sens GTFS du push live (0/1) — utilisé en
    ///   repli seulement : l’index horaires prime car son sens et son heure de
    ///   départ viennent de la même grille (évite course sens inverse).
    func resolveGtfsTripId(
        vJourneyId: Int,
        lineId: Int,
        baseURL: String,
        networkId: String,
        trips: [AvailableTrip],
        date: Date = Date(),
        vehicleDirectionId: Int? = nil
    ) async -> String? {
        let memoKey = "\(SupabaseService.normalizedNetworkId(networkId))|\(vJourneyId)|\(vehicleDirectionId.map(String.init) ?? "-")"
        if let cached = gtfsTripCache[memoKey] { return cached }

        // AXO (et futurs réseaux cityway) : table sync VJourneyId → trip_id TUM.
        // Exact, stable, plus de soft-match horaire fragile.
        if let mapped = await CitywayScheduleMapStore.tripId(
            networkId: networkId,
            vJourneyId: vJourneyId,
            date: date
        ) {
            gtfsTripCache[memoKey] = mapped
            return mapped
        }

        let index = await journeyIndex(lineId: lineId, baseURL: baseURL, date: date)
        guard let journey = index[vJourneyId] else { return nil }
        // `citywayDirection` et `departureMinutes` sortent du MÊME appel d'index
        // (grille de ce sens) : ils sont cohérents entre eux. Chercher l'horaire
        // dans l'autre sens compare deux grilles différentes, et comme une ligne
        // symétrique part souvent à la même minute des deux termini, ça renvoyait
        // une course du sens inverse (bus bien positionné, mauvais trajet).
        // Le sens live ne sert donc que de repli si l'index ne donne rien.
        // Le sens Cityway (1/2) ne correspond pas forcément au `direction_id` GTFS
        // (0/1) : selon l'import, le mapping est parfois inversé. Filtrer dessus
        // renvoyait la course du sens opposé, qui part souvent à la même minute sur
        // une ligne symétrique. Le sens ne sert donc plus que de préférence.
        let scheduleDir = max(0, journey.citywayDirection - 1)
        let preferredDirection = vehicleDirectionId ?? scheduleDir

        // Le même trip_id peut désigner deux courses sur deux réseaux : ne comparer
        // les heures de départ qu'à l'intérieur du réseau demandé.
        let wantedNetwork = SupabaseService.normalizedNetworkId(networkId)
        let scoped = trips.filter { trip in
            guard let net = trip.networkId else { return true }
            return SupabaseService.normalizedNetworkId(net) == wantedNetwork
        }

        #if DEBUG
        let shortlist = scoped
            .filter { abs($0.departureMinutes - journey.departureMinutes) <= 20 }
            .sorted {
                abs($0.departureMinutes - journey.departureMinutes)
                    < abs($1.departureMinutes - journey.departureMinutes)
            }
            .prefix(5)
            .map {
                "\($0.tripId)@\(Self.hhmm($0.departureMinutes))→\($0.lastArrivalTime ?? "-")/dir\($0.directionId.map(String.init) ?? "-")"
            }
            .joined(separator: " ")
        print("""
        🔎 vj=\(vJourneyId) cityway \(Self.hhmm(journey.departureMinutes))→\
        \(journey.arrivalMinutes.map(Self.hhmm) ?? "-") \
        candidats=\(scoped.count) → \(shortlist)
        """)
        #endif

        if let match = Self.bestTripByJourney(
            scoped,
            departureMinutes: journey.departureMinutes,
            arrivalMinutes: journey.arrivalMinutes,
            preferredDirection: preferredDirection
        ) {
            gtfsTripCache[memoKey] = match
            return match
        }
        return nil
    }

    private static func hhmm(_ minutes: Int) -> String {
        guard minutes != Int.max else { return "??:??" }
        return String(format: "%02d:%02d", (minutes / 60) % 24, minutes % 60)
    }

    /// Course GTFS correspondant à la course Cityway, identifiée par le couple
    /// (départ au 1er arrêt, arrivée au terminus). Le seul départ ne suffit pas :
    /// les deux sens d'une ligne symétrique partent souvent à la même minute, et
    /// deux courses successives peuvent n'être espacées que de quelques minutes.
    private static func bestTripByJourney(
        _ candidates: [AvailableTrip],
        departureMinutes: Int,
        arrivalMinutes: Int?,
        preferredDirection: Int?
    ) -> String? {
        func depDelta(_ trip: AvailableTrip) -> Int {
            min(
                abs(trip.departureMinutes - departureMinutes),
                abs(trip.sortMinutes - departureMinutes)
            )
        }
        func arrDelta(_ trip: AvailableTrip) -> Int? {
            guard let arrivalMinutes,
                  let arr = CitywaySDHVehicleMatching.gtfsMinutes(trip.lastArrivalTime)
            else { return nil }
            return abs(arr - arrivalMinutes)
        }

        let scored: [(trip: AvailableTrip, cost: Int)] = candidates.compactMap { trip in
            let dep = depDelta(trip)
            guard dep <= 5 else { return nil }
            guard let arr = arrDelta(trip) else {
                // Arrivée inconnue : recevable, mais moins sûr qu'un couple complet.
                return (trip, dep * 3 + 8)
            }
            guard arr <= 10 else { return nil }
            return (trip, dep * 3 + arr)
        }
        guard !scored.isEmpty else { return nil }

        return scored.min { lhs, rhs in
            if lhs.cost != rhs.cost { return lhs.cost < rhs.cost }
            let lPref = lhs.trip.directionId == preferredDirection
            let rPref = rhs.trip.directionId == preferredDirection
            if lPref != rPref { return lPref }
            return lhs.trip.tripId < rhs.trip.tripId
        }?.trip.tripId
    }

    /// Arrêts de la course Cityway (même source que le panneau oise-mobilite.fr).
    func fetchJourneyStops(vJourneyId: Int, baseURL: String) async -> [VehicleStopRow] {
        if let cached = journeyStopsCache[vJourneyId], !cached.isEmpty { return cached }
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/api/transport/v3/stop/GetVehicleJourneyStops/json?vehicleJourneyId=\(vJourneyId)") else {
            return []
        }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = json["Data"] as? [[String: Any]]
        else { return [] }

        let stops: [VehicleStopRow] = rows.compactMap { row in
            guard let order = row["Order"] as? Int ?? (row["Order"] as? Double).map(Int.init) else { return nil }
            let name = (row["Name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let code = (row["Code"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let lat = row["Latitude"] as? Double ?? (row["Latitude"] as? NSNumber)?.doubleValue
            let lon = row["Longitude"] as? Double ?? (row["Longitude"] as? NSNumber)?.doubleValue
            let city = ((row["Locality"] as? [String: Any])?["Name"] as? String)
            let scheduled = Self.extractJourneyStopTime(from: row) ?? ""
            return VehicleStopRow(
                sequence: order,
                stopId: code,
                stopName: name.isEmpty ? (code ?? "Arrêt") : name,
                stopDesc: nil,
                city: city,
                lat: lat,
                lon: lon,
                scheduledTime: scheduled
            )
        }
        .sorted { $0.sequence < $1.sequence }

        if !stops.isEmpty { journeyStopsCache[vJourneyId] = stops }
        return stops
    }

    /// Horaires théoriques d’une course Cityway (tous les arrêts), via l’API Schedules.
    /// Complète `GetVehicleJourneyStops` qui n’a souvent aucune heure.
    func fetchJourneyScheduleTimes(
        vJourneyId: Int,
        lineId: Int,
        citywayDirection: Int,
        baseURL: String,
        date: Date = Date()
    ) async -> [Int: String] {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = "yyyy-MM-dd'_'HH-mm"
        var cal = Calendar.current
        cal.timeZone = .current
        let dateParam = df.string(from: cal.startOfDay(for: date))
        guard var components = URLComponents(string: "\(base)/media/api/v1/fr/Schedules/Line/\(lineId)") else {
            return [:]
        }
        components.queryItems = [
            URLQueryItem(name: "realTime", value: "false"),
            URLQueryItem(name: "direction", value: String(citywayDirection)),
            URLQueryItem(name: "vehicleJourneyId", value: String(vJourneyId)),
            URLQueryItem(name: "nbItems", value: "200"),
            URLQueryItem(name: "date", value: dateParam),
            URLQueryItem(name: "userId", value: "TSI_OISEMOB")
        ]
        guard let url = components.url else { return [:] }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stopHours = json["stopHours"] as? [[String: Any]]
        else { return [:] }

        var result: [Int: String] = [:]
        for (index, stop) in stopHours.enumerated() {
            let order = (stop["order"] as? Int)
                ?? (stop["Order"] as? Int)
                ?? (stop["order"] as? Double).map(Int.init)
                ?? (stop["Order"] as? Double).map(Int.init)
                ?? (index + 1)
            let hours = (stop["hours"] as? [[String: Any]]) ?? []
            let match = hours.first { hour in
                guard let dest = hour["destination"] as? [String: Any] else { return false }
                if let i = dest["vehicleJourneyId"] as? Int { return i == vJourneyId }
                if let d = dest["vehicleJourneyId"] as? Double { return Int(d) == vJourneyId }
                if let s = dest["vehicleJourneyId"] as? String { return Int(s) == vJourneyId }
                return hours.count == 1
            } ?? hours.first
            guard let dateTime = match?["dateTime"] as? String,
                  let time = Self.timeOfDay(fromISO: dateTime)
            else { continue }
            result[order] = time
        }
        return result
    }

    private static func extractJourneyStopTime(from row: [String: Any]) -> String? {
        let keys = [
            "AimedDepartureTime", "AimedArrivalTime", "DepartureTime", "ArrivalTime",
            "AimedTime", "Time", "Hour", "DepartureHour"
        ]
        for key in keys {
            if let raw = row[key] as? String, let time = timeOfDay(fromISO: raw) ?? normalizedClock(raw) {
                return time
            }
        }
        if let dep = row["Departure"] as? [String: Any] {
            for key in ["AimedTime", "AimedDepartureTime", "Time"] {
                if let raw = dep[key] as? String, let time = timeOfDay(fromISO: raw) ?? normalizedClock(raw) {
                    return time
                }
            }
        }
        return nil
    }

    private static func timeOfDay(fromISO raw: String) -> String? {
        guard let tPart = raw.split(separator: "T").last else { return nil }
        let time = String(tPart.prefix(8))
        return normalizedClock(time)
    }

    private static func normalizedClock(_ raw: String) -> String? {
        let parts = raw.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }
        if parts.count >= 3 {
            return String(format: "%02d:%02d:%02d", parts[0], parts[1], parts[2])
        }
        return String(format: "%02d:%02d:00", parts[0], parts[1])
    }

    /// Fusionne les heures Aimed/Expected du push SDH sur les arrêts Cityway.
    func applyRealtimeTimes(
        stops: [VehicleStopRow],
        stopTimeList: [CitywaySDHStopTime]?
    ) -> [VehicleStopRow] {
        guard let stopTimeList, !stopTimeList.isEmpty else { return stops }
        var byOrder: [Int: CitywaySDHStopTime] = [:]
        var byId: [Int: CitywaySDHStopTime] = [:]
        for st in stopTimeList {
            if let o = st.stopPointOrder { byOrder[o] = st }
            if let id = st.stopPointId { byId[id] = st }
        }
        return stops.map { stop in
            let rt = byOrder[stop.sequence]
            let time: String = {
                if let aimed = rt?.aimedTime, aimed.count >= 16 {
                    // "2026-07-26T05:36:00" → "05:36:00"
                    let part = aimed.split(separator: "T").last.map(String.init) ?? aimed
                    return String(part.prefix(8))
                }
                return stop.scheduledTime
            }()
            return VehicleStopRow(
                sequence: stop.sequence,
                stopId: stop.stopId,
                stopName: rt?.stopPointName ?? stop.stopName,
                stopDesc: stop.stopDesc,
                city: stop.city,
                lat: stop.lat,
                lon: stop.lon,
                scheduledTime: time
            )
        }
    }

    /// Retards Server R (`Expected − Aimed`) → snapshot pour `VehicleInfoPanel`.
    /// Repli quand le GTFS-RT / SIRI n’a pas encore matché le trip (plan interactif).
    nonisolated func realtimeSnapshot(
        from stopTimeList: [CitywaySDHStopTime]?,
        stops: [VehicleStopRow]
    ) -> TripRealtimeSnapshot? {
        guard let stopTimeList, !stopTimeList.isEmpty else { return nil }

        var byOrder: [Int: CitywaySDHStopTime] = [:]
        for st in stopTimeList {
            if let order = st.stopPointOrder { byOrder[order] = st }
        }

        func delayMinutes(for st: CitywaySDHStopTime) -> Int? {
            guard let aimed = st.aimedDate, let expected = st.expectedDate else { return nil }
            let d = Int((expected.timeIntervalSince(aimed) / 60.0).rounded())
            guard abs(d) <= 120 else { return nil }
            return d
        }

        func matchStopTime(for stop: VehicleStopRow) -> CitywaySDHStopTime? {
            if let hit = byOrder[stop.sequence] { return hit }
            guard let sched = stop.scheduledDepartureDate() else { return nil }
            let cal = Calendar.current
            let schedMins = cal.component(.hour, from: sched) * 60 + cal.component(.minute, from: sched)
            let stopName = CitywaySDHTimelineAnchor.normalizeStopName(stop.stopName)
            let hits = stopTimeList.filter { st in
                guard let aimed = st.aimedDate else { return false }
                let aimedMins = cal.component(.hour, from: aimed) * 60 + cal.component(.minute, from: aimed)
                guard abs(aimedMins - schedMins) <= 2 else { return false }
                let stName = CitywaySDHTimelineAnchor.normalizeStopName(st.stopPointName ?? "")
                if stopName.isEmpty || stName.isEmpty { return true }
                return stName == stopName || stName.contains(stopName) || stopName.contains(stName)
            }
            // Homonymes : Aimed ±2 suffit ; sinon le 1er match collait Gambetta₁.
            return hits.first
        }

        var delayBySeq: [Int: Int] = [:]
        var delayByStopId: [String: Int] = [:]
        var firstDelay: Int?

        for stop in stops {
            guard let st = matchStopTime(for: stop), let delay = delayMinutes(for: st) else { continue }
            delayBySeq[stop.sequence] = delay
            if let sid = stop.stopId, !sid.isEmpty {
                delayByStopId[sid] = delay
            }
            if firstDelay == nil { firstDelay = delay }
        }

        // Courses Cityway pures (séquences = StopPointOrder).
        for st in stopTimeList {
            guard let order = st.stopPointOrder, delayBySeq[order] == nil,
                  let delay = delayMinutes(for: st) else { continue }
            delayBySeq[order] = delay
            if firstDelay == nil { firstDelay = delay }
        }

        guard !delayBySeq.isEmpty || !delayByStopId.isEmpty else { return nil }
        var bySeq = delayBySeq
        var byId = delayByStopId
        let trip = TripRealtimeDelaySanitizer.sanitize(
            delayByStopSequence: &bySeq,
            delayByStopId: &byId,
            vehicleStops: stops,
            tripDelayMinutes: firstDelay
        )
        return TripRealtimeSnapshot(
            tripDelayMinutes: trip,
            delayByStopId: byId,
            delayByStopSequence: bySeq
        )
    }

    private func journeyIndex(lineId: Int, baseURL: String, date: Date) async -> [Int: JourneyKey] {
        let day = Self.dayKey(date)
        let cacheKey = "\(baseURL)|\(lineId)|\(day)"
        if let cached = cache[cacheKey] { return cached }

        // Dir 1 + 2 en parallèle (chaque Schedules/Line peut prendre plusieurs s).
        async let dir1 = fetchScheduleJourneys(
            lineId: lineId, direction: 1, baseURL: baseURL, date: date
        )
        async let dir2 = fetchScheduleJourneys(
            lineId: lineId, direction: 2, baseURL: baseURL, date: date
        )
        let (journeys1, journeys2) = await (dir1, dir2)
        var result: [Int: JourneyKey] = [:]
        for j in journeys1 { result[j.vJourneyId] = j }
        for j in journeys2 { result[j.vJourneyId] = j }
        cache[cacheKey] = result
        return result
    }

    private func fetchScheduleJourneys(
        lineId: Int,
        direction: Int,
        baseURL: String,
        date: Date
    ) async -> [JourneyKey] {
        let base = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = "yyyy-MM-dd'_'HH-mm"
        // Minuit local pour récupérer toute la journée.
        var cal = Calendar.current
        cal.timeZone = .current
        let startOfDay = cal.startOfDay(for: date)
        let dateParam = df.string(from: startOfDay)
        guard var components = URLComponents(string: "\(base)/media/api/v1/fr/Schedules/Line/\(lineId)") else {
            return []
        }
        components.queryItems = [
            // Théorique : l'index sert à comparer avec les heures théoriques GTFS.
            // En `realTime=true` un bus en avance/retard de quelques minutes faisait
            // basculer le match sur la course voisine (13:45 au lieu de 13:49).
            URLQueryItem(name: "realTime", value: "false"),
            URLQueryItem(name: "direction", value: String(direction)),
            URLQueryItem(name: "vehicleJourneyId", value: "null"),
            // 40 tronquait la journée (C2 : 43 courses au sens 1, 45 au sens 2).
            URLQueryItem(name: "nbItems", value: "200"),
            URLQueryItem(name: "date", value: dateParam),
            URLQueryItem(name: "userId", value: "TSI_OISEMOB")
        ]
        guard let url = components.url else { return [] }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stopHours = json["stopHours"] as? [[String: Any]]
        else { return [] }

        // Une course n'apparaît que dans la colonne des arrêts qu'elle dessert.
        // Sur C2 sens 1, seules 12 des 43 courses partent du 1er arrêt du tracé
        // (Campus UniLaSalle) : les 28 autres démarrent en cours de ligne
        // (Hôpital -Quai A). Ne lire que `stopHours.first` laissait donc la
        // majorité des bus hors de l'index, donc sans trip_id résolu — d'où les
        // rattachements de secours sur une course arbitraire.
        // On balaie les arrêts dans l'ordre du tracé et on retient le 1er
        // passage de chaque course : c'est son vrai départ (et l'ordre du tracé
        // reste juste pour une course qui franchit minuit).
        let orderedStops = stopHours.sorted {
            (($0["order"] as? Int) ?? Int.max) < (($1["order"] as? Int) ?? Int.max)
        }
        var order: [Int] = []
        var firstByVj: [Int: Int] = [:]
        var lastByVj: [Int: Int] = [:]
        for stop in orderedStops {
            guard let hours = stop["hours"] as? [[String: Any]] else { continue }
            for hour in hours {
                guard let dest = hour["destination"] as? [String: Any] else { continue }
                let vj: Int? = {
                    if let i = dest["vehicleJourneyId"] as? Int { return i }
                    if let d = dest["vehicleJourneyId"] as? Double { return Int(d) }
                    if let s = dest["vehicleJourneyId"] as? String { return Int(s) }
                    return nil
                }()
                guard let vj,
                      let dateTime = hour["dateTime"] as? String,
                      let mins = Self.minutesSinceMidnight(fromISO: dateTime)
                else { continue }
                if firstByVj[vj] == nil {
                    firstByVj[vj] = mins
                    order.append(vj)
                }
                // Balayage dans l'ordre du tracé : le dernier vu est le terminus.
                lastByVj[vj] = mins
            }
        }
        return order.compactMap { vj in
            guard let dep = firstByVj[vj] else { return nil }
            return JourneyKey(
                vJourneyId: vj,
                citywayDirection: direction,
                departureMinutes: dep,
                arrivalMinutes: lastByVj[vj].flatMap { $0 > dep ? $0 : nil }
            )
        }
    }

    private static func dayKey(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: date)
    }

    private static func minutesSinceMidnight(fromISO raw: String) -> Int? {
        // "2026-07-26T05:26:00" ou avec fuseau
        guard let tPart = raw.split(separator: "T").last else { return nil }
        let time = String(tPart.prefix(8)) // HH:MM:SS
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count >= 2 else { return nil }
        return parts[0] * 60 + parts[1]
    }
}

/// Index `véhicule → trip_id` publié par le flux GTFS-RT VehiclePositions du réseau
/// (`vehicle.vehicle.id` + `vehicle.trip.tripId`).
///
/// C'est la seule source qui affecte explicitement une course à un véhicule : Server R
/// ne pousse qu'un `VJourneyId` Cityway, qu'il faut sinon rapprocher des horaires. Quand
/// le réseau publie ce flux, il fait donc autorité sur toute heuristique.
actor GtfsRtVehicleTripIndex {
    static let shared = GtfsRtVehicleTripIndex()

    private struct Entry {
        let map: [String: String]
        let date: Date
    }

    private var byNetwork: [String: Entry] = [:]
    private var inFlight: [String: Task<[String: String], Never>] = [:]
    /// Le flux est republié toutes les ~30 s ; `RTDataCache` amortit déjà les appels.
    private let ttl: TimeInterval = 20

    func tripId(networkId: String, vehicleLabel: String?, vehicleId: String?) async -> String? {
        // Résolution panneau / clic : attendre le 1er fetch. Le chemin Server R
        // passe par `tripsByVehicle` (non bloquant) ; ici on a besoin de l’index.
        let map = await tripsByVehicle(networkId: networkId, waitForFirstFetch: true)
        guard !map.isEmpty else { return nil }
        for key in [vehicleLabel, vehicleId].compactMap(Self.normalize) {
            if let hit = map[key] { return hit }
        }
        return nil
    }

    func tripsByVehicle(
        networkId: String,
        waitForFirstFetch: Bool = false
    ) async -> [String: String] {
        let key = SupabaseService.normalizedNetworkId(networkId)
        if let entry = byNetwork[key], Date().timeIntervalSince(entry.date) < ttl {
            return entry.map
        }
        // Server R pousse les positions en continu : ne jamais bloquer son traitement
        // sur un appel réseau. Index périmé → on rend la version connue et on
        // rafraîchit derrière (les positions restent celles de Server R, seul le
        // rattachement à la course peut avoir jusqu'à un cycle de retard).
        if let entry = byNetwork[key] {
            if inFlight[key] == nil {
                Task { _ = await self.refresh(networkId: networkId) }
            }
            return entry.map
        }
        // 1er appel : par défaut ne JAMAIS bloquer Server R sur le fetch GTFS-RT
        // (~3–8 s). Soft-match Aimed / VJourney en parallèle ; on raffine derrière.
        // Exception : résolution explicite d’un clic véhicule (`waitForFirstFetch`)
        // sur un réseau GTFS-RT pur — sans index on tombait sur le GPS heuristique
        // et le mauvais départ.
        if waitForFirstFetch {
            return await refresh(networkId: networkId)
        }
        if inFlight[key] == nil {
            Task { _ = await self.refresh(networkId: networkId) }
        }
        return [:]
    }

    @discardableResult
    private func refresh(networkId: String) async -> [String: String] {
        let key = SupabaseService.normalizedNetworkId(networkId)
        if let running = inFlight[key] {
            return await running.value
        }
        let task = Task<[String: String], Never> {
            let positions = await VehicleRealtimeService.fetchVehiclePositions(networkId: networkId)
            var out: [String: String] = [:]
            for position in positions {
                guard let trip = position.tripId?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                      !trip.isEmpty
                else { continue }
                for id in [position.vehicleLabel, position.vehicleId].compactMap(Self.normalize) {
                    out[id] = trip
                }
            }
            return out
        }
        inFlight[key] = task
        let map = await task.value
        inFlight[key] = nil
        // Mémoriser même un résultat vide (réseau sans flux GTFS-RT), sinon chaque
        // rafale Server R relancerait un appel réseau bloquant.
        byNetwork[key] = Entry(map: map, date: Date())
        return map
    }

    private static func normalize(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              !value.isEmpty
        else { return nil }
        return value
    }
}

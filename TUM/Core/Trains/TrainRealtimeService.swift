import Foundation

// MARK: - Snapshot temps reel (valeur Sendable, lisible cote MainActor)

struct TrainRealtimeSnapshot: Sendable {
    /// tripId -> info temps reel (GTFS-RT).
    var trips: [String: TripRealtime] = [:]
    /// trainNumber -> (gare normalisee -> info SIRI).
    var siriByTrain: [String: [String: SiriStopInfo]] = [:]
    /// gare normalisee -> entrees SIRI (fallback par heure).
    var siriByStation: [String: [SiriStationEntry]] = [:]

    struct TripRealtime: Sendable {
        var cancelled: Bool = false
        var delaySec: Int? = nil      // retard representatif (premier stopTimeUpdate)
        var reason: String? = nil     // libelle FR depuis service-alerts
    }

    struct SiriStopInfo: Sendable {
        var depPlatform: String?
        var arrPlatform: String?
        var depStatus: String?
        var arrStatus: String?
        var depDelaySec: Int?
    }

    struct SiriStationEntry: Sendable {
        var trainNum: String
        var depTime: String?   // HH:MM prevu
        var platform: String?
        var depStatus: String?
        var arrStatus: String?
        var depDelaySec: Int?
    }

    // MARK: Lookups (port de lookupPlatform / lookupSIRIStatus)

    func tripRealtime(tripId: String) -> TripRealtime? { trips[tripId] }

    func platform(trainNumber: String?, station: String, depTime: String?) -> String? {
        let norm = TrainRealtimeSupport.normalizeSIRI(station)
        let stripped = TrainRealtimeSupport.stripGare(norm)

        if let tn = trainNumber, let stops = siriByTrain[tn] {
            if let info = stops[norm], let p = info.depPlatform ?? info.arrPlatform { return p }
            for (key, val) in stops where key.hasPrefix(norm + " ") || norm.hasPrefix(key + " ") || TrainRealtimeSupport.stripGare(key) == stripped {
                if let p = val.depPlatform ?? val.arrPlatform { return p }
            }
        }

        if let entries = stationEntries(norm: norm, stripped: stripped) {
            if let tn = trainNumber {
                if let m = entries.first(where: { $0.trainNum == tn && $0.platform != nil }) { return m.platform }
            }
            if let depTime, let tn = trainNumber {
                if let m = entries.first(where: { $0.depTime == depTime && $0.trainNum == tn && $0.platform != nil }) { return m.platform }
            }
            if let depTime, let target = TrainSchedulesService.minutes(depTime) {
                let matches = entries.filter {
                    guard let t = $0.depTime, let tm = TrainSchedulesService.minutes(t), $0.platform != nil else { return false }
                    return abs(tm - target) <= 1
                }
                if matches.count == 1 { return matches[0].platform }
            }
        }
        return nil
    }

    struct StatusResult { let status: String; let delaySec: Int?; let label: String? }

    func status(trainNumber: String?, station: String, depTime: String?) -> StatusResult? {
        let norm = TrainRealtimeSupport.normalizeSIRI(station)
        let stripped = TrainRealtimeSupport.stripGare(norm)

        func build(_ info: SiriStopInfo) -> StatusResult? {
            let status = info.depStatus ?? info.arrStatus
            let delaySec = info.depDelaySec
            if status == nil && delaySec == nil { return nil }
            if status == "onTime" && (delaySec == nil || delaySec == 0) { return nil }
            let delayMin = delaySec.map { Int(($0.magnitude + 30) / 60) * ($0 < 0 ? -1 : 1) }
            var label = TrainRealtimeSupport.statusLabel(status)
            if label == nil, let dm = delayMin, dm > 0 { label = "Retard signalé (+\(dm) min)" }
            else if status == "delayed", let dm = delayMin, dm > 0 { label = "Retard signalé (+\(dm) min)" }
            let finalStatus = status ?? ((delayMin ?? 0) > 0 ? "delayed" : "onTime")
            return StatusResult(status: finalStatus, delaySec: delaySec, label: label)
        }

        if let tn = trainNumber, let stops = siriByTrain[tn] {
            if let info = stops[norm], let r = build(info) { return r }
            for (key, val) in stops where key.hasPrefix(norm + " ") || norm.hasPrefix(key + " ") || TrainRealtimeSupport.stripGare(key) == stripped {
                if let r = build(val) { return r }
            }
        }
        if let entries = stationEntries(norm: norm, stripped: stripped) {
            func toInfo(_ e: SiriStationEntry) -> SiriStopInfo {
                SiriStopInfo(depPlatform: e.platform, arrPlatform: nil, depStatus: e.depStatus, arrStatus: e.arrStatus, depDelaySec: e.depDelaySec)
            }
            if let tn = trainNumber {
                if let e = entries.first(where: { $0.trainNum == tn }), let r = build(toInfo(e)) { return r }
                if let depTime, let e = entries.first(where: { $0.depTime == depTime && $0.trainNum == tn }), let r = build(toInfo(e)) { return r }
            }
            // Fallback sans numero de train : correspondance unique par heure.
            if let depTime, let target = TrainSchedulesService.minutes(depTime) {
                let matches = entries.filter {
                    guard let t = $0.depTime, let tm = TrainSchedulesService.minutes(t) else { return false }
                    return abs(tm - target) <= 1
                }
                if matches.count == 1, let r = build(toInfo(matches[0])) { return r }
            }
        }
        return nil
    }

    private func stationEntries(norm: String, stripped: String) -> [SiriStationEntry]? {
        if let e = siriByStation[norm] { return e }
        for (key, val) in siriByStation where key.hasPrefix(norm + " ") || norm.hasPrefix(key + " ") || TrainRealtimeSupport.stripGare(key) == stripped {
            return val
        }
        return nil
    }
}

// MARK: - Service temps reel

actor TrainRealtimeService {
    static let shared = TrainRealtimeService()
    private init() {}

    private let tuURL = URL(string: "https://proxy.transport.data.gouv.fr/resource/sncf-gtfs-rt-trip-updates")!
    private let saURL = URL(string: "https://proxy.transport.data.gouv.fr/resource/sncf-gtfs-rt-service-alerts")!
    private let siriURL = URL(string: "https://proxy.transport.data.gouv.fr/resource/sncf-siri-lite-estimated-timetable")!

    private let cacheTTL: TimeInterval = 60
    private var cached: TrainRealtimeSnapshot?
    private var cachedAt: Date?
    private var inflight: Task<TrainRealtimeSnapshot, Never>?

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 18
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    /// Cache disponible (meme perime) pour affichage immediat.
    func cachedSnapshot(maxAge: TimeInterval = 300) -> TrainRealtimeSnapshot? {
        guard let cached, let cachedAt else { return nil }
        guard Date().timeIntervalSince(cachedAt) <= maxAge else { return nil }
        return cached
    }

    /// Precharge en arriere-plan si le cache est absent ou expire.
    func preloadIfNeeded() {
        if let cached, let cachedAt, Date().timeIntervalSince(cachedAt) < cacheTTL { return }
        Task { _ = await snapshot() }
    }

    func snapshot() async -> TrainRealtimeSnapshot {
        if let cached, let cachedAt, Date().timeIntervalSince(cachedAt) < cacheTTL { return cached }
        if let inflight { return await inflight.value }

        let task = Task { await buildSnapshot() }
        inflight = task
        let snap = await task.value
        inflight = nil
        cached = snap
        cachedAt = Date()
        return snap
    }

    private func buildSnapshot() async -> TrainRealtimeSnapshot {
        async let trips = fetchTripUpdates()
        async let siriData = fetchSiri()
        let (tripMap, siri) = await (trips, siriData)

        var snap = TrainRealtimeSnapshot()
        snap.trips = tripMap
        snap.siriByTrain = siri.byTrain
        snap.siriByStation = siri.byStation
        return snap
    }

    // MARK: GTFS-RT (trip updates + service alerts)

    private func fetchTripUpdates() async -> [String: TrainRealtimeSnapshot.TripRealtime] {
        async let tuResult = data(tuURL)
        async let saResult = data(saURL)
        guard let tuData = await tuResult else { return [:] }
        let saData = await saResult

        // Index des alertes par prefixe de tripId.
        var alertByPrefix: [String: String] = [:]
        if let saData, let feed = try? GtfsRtDecoder.decode(saData) {
            for entity in feed.entities {
                guard let alert = entity.alert else { continue }
                let header = alert.headerText ?? ""
                for sel in alert.informedTripIds {
                    let prefix = sel.split(separator: ":").first.map(String.init) ?? sel
                    if alertByPrefix[prefix] == nil { alertByPrefix[prefix] = header }
                }
            }
        }

        var result: [String: TrainRealtimeSnapshot.TripRealtime] = [:]
        guard let feed = try? GtfsRtDecoder.decode(tuData) else { return [:] }
        for entity in feed.entities {
            guard let tu = entity.tripUpdate, let tripId = tu.tripId else { continue }
            var rt = TrainRealtimeSnapshot.TripRealtime()
            rt.cancelled = tu.scheduleRelationship == 3  // CANCELED
            rt.delaySec = tu.stopTimeUpdates.first(where: { $0.departureDelay != nil })?.departureDelay
                ?? tu.stopTimeUpdates.first(where: { $0.arrivalDelay != nil })?.arrivalDelay
            let prefix = tripId.split(separator: ":").first.map(String.init) ?? tripId
            rt.reason = alertByPrefix[prefix]
            result[tripId] = rt
        }
        return result
    }

    // MARK: SIRI Lite ET (voies / statuts)

    private func fetchSiri() async -> (byTrain: [String: [String: TrainRealtimeSnapshot.SiriStopInfo]], byStation: [String: [TrainRealtimeSnapshot.SiriStationEntry]]) {
        guard let xml = try? await data(siriURL) else { return ([:], [:]) }
        return await Task.detached(priority: .userInitiated) {
            SiriEstimatedTimetableParser().parse(xml)
        }.value
    }

    // MARK: Reseau

    private func data(_ url: URL) async -> Data? {
        guard let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else { return nil }
        return data
    }
}

// MARK: - Normalisation SIRI partagee

enum TrainRealtimeSupport {
    static func normalizeSIRI(_ name: String) -> String {
        var s = name
            .replacingOccurrences(of: "&amp;", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        s = s.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en")).lowercased()
        s = String(s.unicodeScalars.filter {
            ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || $0 == " "
        })
        let parts = s.split(separator: " ", omittingEmptySubsequences: true)
        return parts.joined(separator: " ")
    }

    static func stripGare(_ norm: String) -> String {
        var s = norm
        for p in ["gare du ", "gare de la ", "gare de ", "gare des ", "gare d ", "gare "] {
            s = s.replacingOccurrences(of: p, with: "")
        }
        let parts = s.split(separator: " ", omittingEmptySubsequences: true)
        return parts.joined(separator: " ")
    }

    static func statusLabel(_ status: String?) -> String? {
        switch status {
        case "delayed": return "Retard signalé"
        case "cancelled": return "Train supprimé"
        case "early": return "En avance"
        case "notExpected": return "Non attendu"
        case "missed": return "Train manqué"
        case "onTime": return "À l'heure"
        default: return nil
        }
    }
}

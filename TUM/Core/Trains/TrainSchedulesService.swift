import Foundation

/// Logique horaires SNCF (port fidele de src/services/trainService.js du web) :
/// recherche de gares, departs par gare, itineraire direct + 1 correspondance.
actor TrainSchedulesService {
    static let shared = TrainSchedulesService()
    private init() {}

    private let data = TrainDataService.shared

    private struct StationSearchEntry {
        let name: String
        let norm: String
        let lines: [SncfLineInfo]
    }
    private var stationSearchCache: [StationSearchEntry]?

    // MARK: - Normalisation

    /// Strip diacritiques + minuscules.
    private static func foldLower(_ s: String) -> String {
        s.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en")).lowercased()
    }

    /// normalizeStation : retire guillemets, garde [a-z0-9 ].
    static func normalizeStation(_ name: String) -> String {
        var s = name
        if s.hasPrefix("\"") { s.removeFirst() }
        if s.hasSuffix("\"") { s.removeLast() }
        s = foldLower(s)
        s = String(s.unicodeScalars.filter { isAllowed($0) })
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// normalizeForSearch : tirets -> espaces, espaces multiples reduits.
    static func normalizeForSearch(_ name: String) -> String {
        var s = name.replacingOccurrences(of: "-", with: " ")
        s = foldLower(s)
        s = String(s.unicodeScalars.filter { isAllowed($0) })
        let parts = s.split(separator: " ", omittingEmptySubsequences: true)
        return parts.joined(separator: " ")
    }

    private static func isAllowed(_ scalar: Unicode.Scalar) -> Bool {
        (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") || scalar == " "
    }

    /// Normalise les heures GTFS (peuvent depasser 24h) en 0-23.
    static func normalizeTime(_ t: String?) -> String? {
        guard let t, let colon = t.firstIndex(of: ":") else { return t }
        let hStr = String(t[t.startIndex..<colon])
        let mStr = String(t[t.index(after: colon)...])
        guard let h = Int(hStr), let m = Int(mStr) else { return t }
        return String(format: "%02d:%02d", h % 24, m)
    }

    private static func normalizeStops(_ stops: [SncfStop]) -> [SncfStop] {
        stops.map { SncfStop(n: $0.n, a: normalizeTime($0.a), d: normalizeTime($0.d)) }
    }

    // MARK: - Alias de gares (normalise -> nom officiel)

    private static let aliases: [String: String] = [
        "paris nord": "Paris Gare du Nord",
        "gare du nord": "Paris Gare du Nord",
        "gare de lyon": "Paris Gare de Lyon Hall 1 - 2",
        "paris lyon": "Paris Gare de Lyon Hall 1 - 2",
        "paris est": "Paris Est",
        "gare de l est": "Paris Est",
        "gare de lest": "Paris Est",
        "paris bercy": "Paris Bercy Bourg. Pays d'Auv.",
        "gare de bercy": "Paris Bercy Bourg. Pays d'Auv.",
        "paris austerlitz": "Paris Austerlitz",
        "gare d austerlitz": "Paris Austerlitz",
        "gare dausterlitz": "Paris Austerlitz",
        "paris montparnasse": "Paris Montparnasse Hall 1 - 2",
        "gare montparnasse": "Paris Montparnasse Hall 1 - 2",
        "montparnasse": "Paris Montparnasse Hall 1 - 2",
        "paris saint lazare": "Paris Saint-Lazare",
        "paris st lazare": "Paris Saint-Lazare",
        "gare saint lazare": "Paris Saint-Lazare",
        "saint lazare": "Paris Saint-Lazare",
        "st lazare": "Paris Saint-Lazare",
        "lyon part dieu": "Lyon Part Dieu",
        "part dieu": "Lyon Part Dieu",
        "lyon perrache": "Lyon Perrache",
        "marseille st charles": "Marseille Saint-Charles",
        "marseille saint charles": "Marseille Saint-Charles",
        "lille flandres": "Lille Flandres",
        "lille europe": "Lille Europe",
        "bordeaux st jean": "Bordeaux Saint-Jean",
        "bordeaux saint jean": "Bordeaux Saint-Jean",
        "strasbourg": "Strasbourg",
        "toulouse matabiau": "Toulouse Matabiau",
        "nantes": "Nantes",
        "rennes": "Rennes",
        "montpellier st roch": "Montpellier Saint-Roch",
        "montpellier saint roch": "Montpellier Saint-Roch",
    ]

    /// Variantes de noms pour le matching (sans "paris", sans "gare de/du", etc.)
    private static func stationVariants(_ norm: String) -> [String] {
        var variants = [norm]
        if norm.hasPrefix("paris ") {
            variants.append(String(norm.dropFirst("paris ".count)))
        }
        let withoutGare = stripGarePrefix(norm)
        if withoutGare != norm { variants.append(withoutGare) }
        if norm.hasPrefix("paris ") {
            let parisWithoutGare = stripGarePrefix(String(norm.dropFirst("paris ".count)))
            if !parisWithoutGare.isEmpty { variants.append(parisWithoutGare) }
        }
        return variants
    }

    /// Equivalent de /\bgare (du |de la |de |des |d )?/ retire.
    private static func stripGarePrefix(_ norm: String) -> String {
        let patterns = ["gare du ", "gare de la ", "gare de ", "gare des ", "gare d ", "gare "]
        var s = norm
        for p in patterns {
            s = s.replacingOccurrences(of: p, with: "")
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Autocomplete

    func searchStations(_ query: String, limit: Int = 15) async -> [TrainStationSuggestion] {
        guard let index = try? await data.loadStationsIndex() else { return [] }
        let q = Self.normalizeForSearch(query)
        if q.isEmpty { return [] }

        let entries = stationSearchEntries(from: index)

        var seen = Set<String>()
        var results: [TrainStationSuggestion] = []

        func add(_ e: StationSearchEntry) -> Bool {
            if seen.contains(e.name) { return false }
            seen.insert(e.name)
            results.append(TrainStationSuggestion(name: e.name, lines: e.lines))
            return results.count >= limit
        }

        // 0) Alias
        for (alias, official) in Self.aliases {
            if alias.hasPrefix(q) || q.hasPrefix(alias) {
                if let e = entries.first(where: { $0.name == official }), add(e) { return results }
            }
        }
        // 1) Commence par q
        for e in entries where e.norm.hasPrefix(q) {
            if add(e) { return results }
        }
        // 2) Contient q
        for e in entries where e.norm.contains(q) {
            if add(e) { return results }
        }
        return results
    }

    private func stationSearchEntries(from index: SncfStationsIndex) -> [StationSearchEntry] {
        if let stationSearchCache { return stationSearchCache }
        let built = index.names.map { name -> StationSearchEntry in
            let key = Self.normalizeStation(name)
            return StationSearchEntry(
                name: name,
                norm: Self.normalizeForSearch(name),
                lines: index.stations[key]?.lines ?? []
            )
        }
        stationSearchCache = built
        return built
    }

    // MARK: - Departs depuis une gare

    func getStationDepartures(station: String, dateStr: String, timeStr: String) async -> [TrainDeparture] {
        guard let index = try? await data.loadStationsIndex() else { return [] }
        var norm = Self.normalizeStation(station)

        if index.stations[norm] == nil {
            if let match = Self.aliases.first(where: { $0.key == norm || norm.contains($0.key) }) {
                norm = Self.normalizeStation(match.value)
            }
        }
        guard let entry = index.stations[norm] else { return [] }

        let normVariants = Self.stationVariants(norm)
        let lines = Array(entry.lines.prefix(25))
        let details = await data.loadLineDetails(hashes: lines.map { $0.h }, maxConcurrent: 6)

        let reqMin = Self.minutes(timeStr) ?? 0
        var departures: [TrainDeparture] = []

        for lineInfo in lines {
            guard let detail = details[lineInfo.h] else { continue }
            for trip in detail.trips {
                guard trip.dates.contains(dateStr) else { continue }
                guard let stopIdx = trip.stops.firstIndex(where: { stopMatches($0.n, variants: normVariants) }) else { continue }
                if stopIdx >= trip.stops.count - 1 { continue } // terminus = pas un depart
                let stop = trip.stops[stopIdx]
                guard let depTime = stop.d, let depMin = Self.minutes(depTime) else { continue }
                if depMin < reqMin - 90 { continue }
                let terminus = trip.stops.last?.n ?? "—"
                departures.append(TrainDeparture(
                    time: Self.normalizeTime(depTime) ?? depTime,
                    lineName: lineInfo.sn,
                    lineColor: lineInfo.color,
                    lineTextColor: lineInfo.textColor,
                    lineType: lineInfo.type,
                    lineHash: lineInfo.h,
                    terminus: terminus,
                    headsign: trip.headsign.isEmpty ? terminus : trip.headsign,
                    tripId: trip.id,
                    stops: Self.normalizeStops(Array(trip.stops[stopIdx...])),
                    prevStops: Self.normalizeStops(Array(trip.stops[..<stopIdx]))
                ))
            }
        }

        departures.sort { $0.time < $1.time }
        return departures
    }

    private func stopMatches(_ stopName: String, variants: [String]) -> Bool {
        let stopNorm = Self.normalizeStation(stopName)
        let stopVariants = Self.stationVariants(stopNorm)
        return variants.contains(where: { stopVariants.contains($0) })
            || stopVariants.contains(where: { variants.contains($0) })
    }

    // MARK: - Itineraire A -> B

    struct ItinerarySearch {
        var direct: [TrainItineraryResult]
        var withTransfer: [TrainItineraryResult]
    }

    func findItinerary(from: String, to: String, dateStr: String, timeStr: String, directOnly: Bool = false) async -> ItinerarySearch {
        guard let index = try? await data.loadStationsIndex() else { return ItinerarySearch(direct: [], withTransfer: []) }
        let fromNorm = Self.normalizeStation(from)
        let toNorm = Self.normalizeStation(to)
        guard index.stations[fromNorm] != nil, index.stations[toNorm] != nil else {
            return ItinerarySearch(direct: [], withTransfer: [])
        }

        let legs = await directLegs(index: index, fromNorm: fromNorm, toNorm: toNorm, dateStr: dateStr, timeStr: timeStr)
        let directResults = legs.map {
            TrainItineraryResult(kind: .direct, departure: $0.departure, arrival: $0.arrival,
                                 duration: $0.duration, transferStation: nil, legs: [$0])
        }

        var withTransfer: [TrainItineraryResult] = []
        if !directOnly && directResults.count < 5 {
            withTransfer = await findTransferRoutes(index: index, fromNorm: fromNorm, toNorm: toNorm,
                                                    dateStr: dateStr, timeStr: timeStr)
        }
        return ItinerarySearch(direct: Array(directResults.prefix(20)),
                               withTransfer: Array(withTransfer.prefix(15)))
    }

    /// Trajets directs entre deux gares normalisees, tries par heure de depart.
    private func directLegs(index: SncfStationsIndex, fromNorm: String, toNorm: String, dateStr: String, timeStr: String) async -> [TrainLeg] {
        guard let fromEntry = index.stations[fromNorm], let toEntry = index.stations[toNorm] else { return [] }
        let fromHashes = Set(fromEntry.lines.map { $0.h })
        let directLineInfos = toEntry.lines.filter { fromHashes.contains($0.h) }
        guard !directLineInfos.isEmpty else { return [] }

        let details = await data.loadLineDetails(hashes: directLineInfos.map { $0.h })
        var results: [TrainLeg] = []

        for lineInfo in directLineInfos {
            guard let detail = details[lineInfo.h] else { continue }
            for trip in detail.trips {
                guard trip.dates.contains(dateStr) else { continue }
                guard let fromIdx = trip.stops.firstIndex(where: { Self.normalizeStation($0.n) == fromNorm }),
                      let toIdx = trip.stops.firstIndex(where: { Self.normalizeStation($0.n) == toNorm }),
                      fromIdx < toIdx else { continue }
                guard let depTime = trip.stops[fromIdx].d, depTime >= timeStr else { continue }
                let arrTime = trip.stops[toIdx].a ?? trip.stops[toIdx].d ?? depTime
                results.append(TrainLeg(
                    departure: Self.normalizeTime(depTime) ?? depTime,
                    arrival: Self.normalizeTime(arrTime) ?? arrTime,
                    duration: Self.calcDuration(depTime, arrTime),
                    lineName: lineInfo.sn,
                    lineColor: lineInfo.color,
                    lineTextColor: lineInfo.textColor,
                    lineType: lineInfo.type,
                    lineHash: lineInfo.h,
                    from: trip.stops[fromIdx].n,
                    to: trip.stops[toIdx].n,
                    stopsCount: toIdx - fromIdx,
                    stops: Self.normalizeStops(Array(trip.stops[fromIdx...toIdx])),
                    tripId: trip.id,
                    headsign: trip.headsign.isEmpty ? (trip.stops.last?.n ?? "") : trip.headsign
                ))
            }
        }
        results.sort { $0.departure < $1.departure }
        return results
    }

    private func findTransferRoutes(index: SncfStationsIndex, fromNorm: String, toNorm: String, dateStr: String, timeStr: String) async -> [TrainItineraryResult] {
        guard let fromEntry = index.stations[fromNorm], let toEntry = index.stations[toNorm] else { return [] }

        let fromDetails = await data.loadLineDetails(hashes: fromEntry.lines.map { $0.h })
        let toDetails = await data.loadLineDetails(hashes: toEntry.lines.map { $0.h })

        // Gares atteignables depuis fromNorm.
        var reachableFromA: [String: Set<String>] = [:]
        for lineInfo in fromEntry.lines {
            guard let detail = fromDetails[lineInfo.h] else { continue }
            for trip in detail.trips {
                guard let fromIdx = trip.stops.firstIndex(where: { Self.normalizeStation($0.n) == fromNorm }) else { continue }
                for j in (fromIdx + 1)..<trip.stops.count {
                    let sn = Self.normalizeStation(trip.stops[j].n)
                    reachableFromA[sn, default: []].insert(lineInfo.h)
                }
            }
        }

        // Gares d'ou on peut atteindre toNorm.
        var canReachB: [String: Set<String>] = [:]
        for lineInfo in toEntry.lines {
            guard let detail = toDetails[lineInfo.h] else { continue }
            for trip in detail.trips {
                guard let toIdx = trip.stops.firstIndex(where: { Self.normalizeStation($0.n) == toNorm }) else { continue }
                if toIdx > 0 {
                    for j in 0..<toIdx {
                        let sn = Self.normalizeStation(trip.stops[j].n)
                        canReachB[sn, default: []].insert(lineInfo.h)
                    }
                }
            }
        }

        // Candidats de correspondance + score.
        struct Candidate { let norm: String; let name: String; let score: Int }
        var candidates: [Candidate] = []
        for (norm, fromLinesSet) in reachableFromA {
            guard let toLinesSet = canReachB[norm], norm != fromNorm, norm != toNorm else { continue }
            guard let name = stationName(index: index, norm: norm) else { continue }
            let score = fromLinesSet.count * 10 + toLinesSet.count * 10 + (index.stations[norm]?.lines.count ?? 0)
            candidates.append(Candidate(norm: norm, name: name, score: score))
        }
        candidates.sort { $0.score > $1.score }
        let topTransfers = Array(candidates.prefix(15))
        guard !topTransfers.isEmpty else { return [] }

        var allResults: [TrainItineraryResult] = []
        for transfer in topTransfers {
            let legA = await directLegs(index: index, fromNorm: fromNorm, toNorm: transfer.norm, dateStr: dateStr, timeStr: timeStr)
            if legA.isEmpty { continue }
            for firstLeg in legA.prefix(3) {
                let transferTime = Self.addMinutes(firstLeg.arrival, 5)
                let legB = await directLegs(index: index, fromNorm: transfer.norm, toNorm: toNorm, dateStr: dateStr, timeStr: transferTime)
                guard let secondLeg = legB.first else { continue }
                allResults.append(TrainItineraryResult(
                    kind: .transfer,
                    departure: firstLeg.departure,
                    arrival: secondLeg.arrival,
                    duration: Self.calcDuration(firstLeg.departure, secondLeg.arrival),
                    transferStation: transfer.name,
                    legs: [firstLeg, secondLeg]
                ))
            }
        }

        allResults.sort { $0.departure < $1.departure }
        // Dedup par transferStation|departure|arrival
        var seen = Set<String>()
        return allResults.filter { r in
            let key = "\(r.transferStation ?? "")|\(r.departure)|\(r.arrival)"
            if seen.contains(key) { return false }
            seen.insert(key)
            return true
        }
    }

    private func stationName(index: SncfStationsIndex, norm: String) -> String? {
        index.stations[norm]?.name
    }

    // MARK: - Helpers temps

    static func minutes(_ hhmm: String) -> Int? {
        let parts = hhmm.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
        return h * 60 + m
    }

    static func calcDuration(_ from: String, _ to: String) -> String {
        guard let f = minutes(from), let t = minutes(to) else { return "" }
        var mins = t - f
        if mins < 0 { mins += 24 * 60 }
        let h = mins / 60
        let m = mins % 60
        if h > 0 { return m > 0 ? "\(h)h\(String(format: "%02d", m))" : "\(h)h" }
        return "\(m) min"
    }

    static func addMinutes(_ hhmm: String, _ add: Int) -> String {
        guard let total0 = minutes(hhmm) else { return hhmm }
        let total = (total0 + add) % (24 * 60)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}

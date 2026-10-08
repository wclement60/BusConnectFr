import Foundation

/// Infos affichées pour un arrêt non desservi (timeline, horaires, widgets).
struct ManualStopSuppressionInfo: Equatable {
    let reason: String
    let description: String?
}

/// Message groupé par course (bandeau « trajet modifié »).
struct TripStopSuppressionMessage: Equatable {
    let reason: String
    let affectedStopsText: String
    let description: String?
}

/// Index `trip_id-stop_id` et `trip_id-stop_id-sequence` → suppression (comme bus-connect).
enum ManualStopSuppressionLookup {
    private struct Row: Decodable {
        let tripId: String
        let stopId: String
        let stopSequence: Int?
        let reason: String
        let description: String?
        let affectedStopsNames: [String]?

        enum CodingKeys: String, CodingKey {
            case tripId = "trip_id"
            case stopId = "stop_id"
            case stopSequence = "stop_sequence"
            case reason, description
            case affectedStopsNames = "affected_stops_names"
        }
    }

    static func load(networkId: String, date: Date) async -> (
        lookup: [String: ManualStopSuppressionInfo],
        messagesByTrip: [String: TripStopSuppressionMessage]
    ) {
        if let cached = SharedSuppressionCache.load(networkId: networkId, date: date) {
            return (cached, [:])
        }

        let dateStr = isoDate(from: date)
        let rows: [Row] = (try? await SupabaseService.shared.fetch(
            from: "manual_stop_suppressions",
            query: [
                "network_id": "eq.\(networkId)",
                "date_from": "lte.\(dateStr)",
                "date_to": "gte.\(dateStr)",
            ],
            select: """
            id,network_id,trip_id,stop_id,stop_sequence,date_from,date_to,reason,description,affected_stops_names
            """
        )) ?? []

        var lookup: [String: ManualStopSuppressionInfo] = [:]
        var messageBuckets: [String: (reason: String, names: Set<String>, descriptions: Set<String>)] = [:]

        for row in rows {
            let info = ManualStopSuppressionInfo(reason: row.reason, description: row.description)
            lookup["\(row.tripId)-\(row.stopId)"] = info
            if let seq = row.stopSequence {
                lookup["\(row.tripId)-\(row.stopId)-\(seq)"] = info
            }

            var names = Set(row.affectedStopsNames ?? [])
            if names.isEmpty, let seq = row.stopSequence {
                names.insert("Arrêt #\(seq)")
            }
            let key = row.tripId
            if var bucket = messageBuckets[key] {
                bucket.names.formUnion(names)
                if let desc = row.description?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
                    bucket.descriptions.insert(desc)
                }
                messageBuckets[key] = bucket
            } else {
                var descriptions: Set<String> = []
                if let desc = row.description?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
                    descriptions.insert(desc)
                }
                messageBuckets[key] = (row.reason, names, descriptions)
            }
        }

        var messagesByTrip: [String: TripStopSuppressionMessage] = [:]
        for (tripId, bucket) in messageBuckets {
            let sortedNames = bucket.names.sorted()
            let affected = sortedNames.joined(separator: ", ")
            let description = bucket.descriptions.sorted().joined(separator: " | ")
            messagesByTrip[tripId] = TripStopSuppressionMessage(
                reason: bucket.reason,
                affectedStopsText: affected,
                description: description.isEmpty ? nil : description
            )
        }

        if !lookup.isEmpty {
            SharedSuppressionCache.save(networkId: networkId, date: date, lookup: lookup)
        }
        return (lookup, messagesByTrip)
    }

    /// Correspondance souple trip_id (horaires vs admin), comme le temps réel véhicule.
    static func tripIdMatches(_ scheduleTripId: String, _ suppressionTripId: String) -> Bool {
        let a = scheduleTripId.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = suppressionTripId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty, !b.isEmpty else { return false }
        return a == b || a.hasSuffix(b) || b.hasSuffix(a)
    }

    private static func parseSuppressionKey(_ key: String) -> (tripId: String, stopId: String)? {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return nil }
        if parts.count >= 3, Int(parts.last!) != nil {
            let stopId = parts[parts.count - 2]
            let tripId = parts.dropLast(2).joined(separator: "-")
            return (tripId, stopId)
        }
        let stopId = parts.last!
        let tripId = parts.dropLast().joined(separator: "-")
        return (tripId, stopId)
    }

    /// Pour le widget : horaire à l'arrêt favori + course supprimée à un quai du hub.
    static func infoForWidgetDeparture(
        in lookup: [String: ManualStopSuppressionInfo],
        tripId: String,
        candidateStopIds: Set<String>,
        stopSequence: Int?
    ) -> ManualStopSuppressionInfo? {
        if let hit = info(in: lookup, tripId: tripId, candidateStopIds: candidateStopIds, stopSequence: stopSequence) {
            return hit
        }
        for (key, info) in lookup {
            guard let parsed = parseSuppressionKey(key) else { continue }
            guard tripIdMatches(tripId, parsed.tripId) else { continue }
            guard candidateStopIds.contains(parsed.stopId) else { continue }
            return info
        }
        return nil
    }

    static func info(
        in lookup: [String: ManualStopSuppressionInfo],
        tripId: String,
        stopId: String,
        stopSequence: Int?
    ) -> ManualStopSuppressionInfo? {
        if let seq = stopSequence, let hit = lookup["\(tripId)-\(stopId)-\(seq)"] {
            return hit
        }
        return lookup["\(tripId)-\(stopId)"]
    }

    /// Cherche une suppression sur l'un des quais candidats (hub / même nom d'arrêt).
    static func info(
        in lookup: [String: ManualStopSuppressionInfo],
        tripId: String,
        candidateStopIds: some Sequence<String>,
        stopSequence: Int?
    ) -> ManualStopSuppressionInfo? {
        let candidates = Set(candidateStopIds)
        for stopId in candidates {
            if let hit = info(in: lookup, tripId: tripId, stopId: stopId, stopSequence: stopSequence) {
                return hit
            }
        }
        for suppressedId in suppressedStopIds(for: tripId, in: lookup) where candidates.contains(suppressedId) {
            if let hit = info(in: lookup, tripId: tripId, stopId: suppressedId, stopSequence: stopSequence) {
                return hit
            }
            if let hit = info(in: lookup, tripId: tripId, stopId: suppressedId, stopSequence: nil) {
                return hit
            }
        }
        return nil
    }

    /// `stop_id` supprimés pour une course (clés `tripId-stopId` / `tripId-stopId-seq`).
    static func stopIds(for tripId: String, in lookup: [String: ManualStopSuppressionInfo]) -> Set<String> {
        suppressedStopIds(for: tripId, in: lookup)
    }

    private static func suppressedStopIds(for tripId: String, in lookup: [String: ManualStopSuppressionInfo]) -> Set<String> {
        let prefix = "\(tripId)-"
        var ids = Set<String>()
        for key in lookup.keys where key.hasPrefix(prefix) {
            let remainder = String(key.dropFirst(prefix.count))
            if let lastHyphen = remainder.lastIndex(of: "-"),
               Int(remainder[remainder.index(after: lastHyphen)...]) != nil {
                ids.insert(String(remainder[..<lastHyphen]))
            } else {
                ids.insert(remainder)
            }
        }
        return ids
    }

    private static func isoDate(from date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

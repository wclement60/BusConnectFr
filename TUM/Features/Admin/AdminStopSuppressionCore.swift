import Foundation

// MARK: - Modèles

struct ManualStopSuppression: Decodable, Identifiable {
    let id: Int
    let networkId: String
    let tripId: String
    let stopId: String
    let stopSequence: Int?
    let dateFrom: String
    let dateTo: String
    let reason: String
    let description: String?
    let affectedStopsNames: [String]?
}

struct GroupedStopSuppression: Identifiable {
    let id: String
    let networkId: String
    let tripId: String
    let dateFrom: String
    let dateTo: String
    let reason: String
    let description: String?
    let stopNames: [String]
    let recordIds: [Int]
}

struct StopSuppressionCreateForm: Equatable {
    var dateFrom = Date()
    var dateTo = Date()
    var reason = "Travaux"
    var description = ""
}

// MARK: - Payloads

private struct StopSuppressionInsert: Encodable {
    let networkId: String
    let tripId: String
    let stopId: String
    let stopSequence: Int?
    let dateFrom: String
    let dateTo: String
    let reason: String
    let description: String?
    let affectedStopsNames: [String]
    let createdBy: String?

    enum CodingKeys: String, CodingKey {
        case tripId = "trip_id"
        case stopId = "stop_id"
        case stopSequence = "stop_sequence"
        case dateFrom = "date_from"
        case dateTo = "date_to"
        case reason, description
        case networkId = "network_id"
        case affectedStopsNames = "affected_stops_names"
        case createdBy = "created_by"
    }
}

// MARK: - Lookup partagé app (timeline, carte, horaires arrêt)

/// Infos affichées pour un arrêt non desservi.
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
    static func load(networkId: String, date: Date) async -> (
        lookup: [String: ManualStopSuppressionInfo],
        messagesByTrip: [String: TripStopSuppressionMessage]
    ) {
        let dateStr = DateFormatter.shortDate.string(from: date)
        let rows: [ManualStopSuppression] = (try? await SupabaseService.shared.fetchPublicTransitDisruptions(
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
                description: description.nilIfEmpty
            )
        }

        if !lookup.isEmpty {
            SharedSuppressionCache.save(networkId: networkId, date: date, lookup: lookup)
        }
        return (lookup, messagesByTrip)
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
}

// MARK: - API

enum AdminStopSuppressionAPI {
    static func loadSuppressions(for date: Date) async throws -> [GroupedStopSuppression] {
        let dateStr = DateFormatter.shortDate.string(from: date)
        let rows: [ManualStopSuppression] = try await SupabaseService.shared.fetch(
            from: "manual_stop_suppressions",
            query: [
                "date_from": "lte.\(dateStr)",
                "date_to": "gte.\(dateStr)",
            ],
            select: """
            id,network_id,trip_id,stop_id,stop_sequence,date_from,date_to,reason,description,affected_stops_names
            """,
            order: "created_at.desc"
        )
        return group(rows)
    }

    static func createSuppressions(
        networkId: String,
        stops: [AdminTripStopRow],
        form: StopSuppressionCreateForm,
        createdBy: String?
    ) async throws {
        let dateFrom = DateFormatter.shortDate.string(from: form.dateFrom)
        let dateTo = DateFormatter.shortDate.string(from: form.dateTo)
        let description = form.description.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty

        let byTrip = Dictionary(grouping: stops) { $0.tripId ?? "" }
        for (tripId, tripStops) in byTrip where !tripId.isEmpty {
            let names = Array(Set(tripStops.compactMap(\.stopName)))
            for stop in tripStops {
                try await SupabaseService.shared.insert(
                    into: "manual_stop_suppressions",
                    values: StopSuppressionInsert(
                        networkId: networkId,
                        tripId: tripId,
                        stopId: stop.stopId,
                        stopSequence: stop.stopSequence,
                        dateFrom: dateFrom,
                        dateTo: dateTo,
                        reason: form.reason,
                        description: description,
                        affectedStopsNames: names,
                        createdBy: createdBy
                    )
                )
            }
        }
    }

    static func deleteSuppression(ids: [Int]) async throws {
        for id in ids {
            try await SupabaseService.shared.delete(
                from: "manual_stop_suppressions",
                query: ["id": "eq.\(id)"]
            )
        }
    }

    private static func group(_ rows: [ManualStopSuppression]) -> [GroupedStopSuppression] {
        var map: [String: GroupedStopSuppression] = [:]
        for row in rows {
            let key = "\(row.networkId)-\(row.tripId)-\(row.dateFrom)-\(row.dateTo)-\(row.reason)"
            var names = row.affectedStopsNames ?? []
            if names.isEmpty, let seq = row.stopSequence {
                names = ["Arrêt #\(seq)"]
            }
            if var existing = map[key] {
                if !existing.recordIds.contains(row.id) {
                    existing = GroupedStopSuppression(
                        id: existing.id,
                        networkId: existing.networkId,
                        tripId: existing.tripId,
                        dateFrom: existing.dateFrom,
                        dateTo: existing.dateTo,
                        reason: existing.reason,
                        description: existing.description,
                        stopNames: Array(Set(existing.stopNames + names)),
                        recordIds: existing.recordIds + [row.id]
                    )
                    map[key] = existing
                }
            } else {
                map[key] = GroupedStopSuppression(
                    id: key,
                    networkId: row.networkId,
                    tripId: row.tripId,
                    dateFrom: row.dateFrom,
                    dateTo: row.dateTo,
                    reason: row.reason,
                    description: row.description,
                    stopNames: Array(Set(names)),
                    recordIds: [row.id]
                )
            }
        }
        return map.values.sorted { $0.tripId < $1.tripId }
    }
}

private extension String {
    var nilIfEmpty: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}

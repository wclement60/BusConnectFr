import Foundation

// MARK: - Modèles RPC (get_exceptional_terminus / get_exceptional_departure)

/// Réponse RPC `get_exceptional_terminus` (décodage via `JSONDecoder.supabase`).
struct ExceptionalTerminusForTrip: Decodable, Equatable {
    let exceptionalTerminusStopId: String
    let exceptionalTerminusName: String?
    let originalTerminusStopId: String
    let originalTerminusName: String?
    let reason: String?
}

/// Réponse RPC `get_exceptional_departure`.
struct ExceptionalDepartureForTrip: Decodable, Equatable {
    let exceptionalDepartureStopId: String
    let exceptionalDepartureName: String?
    let originalDepartureStopId: String
    let originalDepartureName: String?
    let reason: String?
}

private struct ExceptionalTerminusNetworkRow: Decodable {
    let tripId: String
    let exceptionalTerminusStopId: String
    let exceptionalTerminusName: String?
    let originalTerminusStopId: String
    let originalTerminusName: String?
    let reason: String?
}

private struct ExceptionalDepartureNetworkRow: Decodable {
    let tripId: String
    let exceptionalDepartureStopId: String
    let exceptionalDepartureName: String?
    let originalDepartureStopId: String
    let originalDepartureName: String?
    let reason: String?
}

struct TimetableStopExceptionalFlags: Equatable {
    var isExceptionalTerminus = false
    var isExceptionalDeparture = false
    /// Arrêt barré car avant un départ exceptionnel ou après un terminus exceptionnel.
    var isSkippedByExceptional = false
}

// MARK: - Chargement

enum ExceptionalTripsService {
    static func fetchTerminus(networkId: String, tripId: String, date: Date) async -> ExceptionalTerminusForTrip? {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                let rows: [ExceptionalTerminusForTrip] = try await SupabaseService.shared.fetchPublicTransitDisruptions(from: "exceptional_terminus",
                    query: ["network_id": "eq.\(networkId)", "trip_id": "eq.\(tripId)", "effective_date": "eq.\(GTFSAppSource.serviceDateString(on: date))", "is_active": "eq.true"],
                    select: "exceptional_terminus_stop_id,original_terminus_stop_id,reason", limit: 1)
                guard let row = rows.first else { return nil }
                let stops = try await GTFSAppDataService.shared.stops(networkId: networkId)
                return ExceptionalTerminusForTrip(exceptionalTerminusStopId: row.exceptionalTerminusStopId,
                    exceptionalTerminusName: stops.first { $0.stopId == row.exceptionalTerminusStopId }?.stopName,
                    originalTerminusStopId: row.originalTerminusStopId,
                    originalTerminusName: stops.first { $0.stopId == row.originalTerminusStopId }?.stopName, reason: row.reason)
            }
        } catch { return nil }

        let dateStr = DateFormatter.shortDate.string(from: date)
        do {
            let rows: [ExceptionalTerminusForTrip] = try await SupabaseService.shared.rpc(
                "get_exceptional_terminus",
                params: [
                    "p_network_id": networkId,
                    "p_trip_id": tripId,
                    "p_date": dateStr,
                ]
            )
            if let hit = rows.first { return hit }
        } catch {
            print("⚠️ get_exceptional_terminus(\(tripId)): \(error)")
        }
        return await fetchTerminusFromNetworkList(networkId: networkId, tripId: tripId, dateStr: dateStr)
    }

    static func fetchDeparture(networkId: String, tripId: String, date: Date) async -> ExceptionalDepartureForTrip? {
        do {
            if try await GTFSAppSource.resolve(networkId: networkId) {
                let rows: [ExceptionalDepartureForTrip] = try await SupabaseService.shared.fetchPublicTransitDisruptions(from: "exceptional_departures",
                    query: ["network_id": "eq.\(networkId)", "trip_id": "eq.\(tripId)", "effective_date": "eq.\(GTFSAppSource.serviceDateString(on: date))", "is_active": "eq.true"],
                    select: "exceptional_departure_stop_id,original_departure_stop_id,reason", limit: 1)
                guard let row = rows.first else { return nil }
                let stops = try await GTFSAppDataService.shared.stops(networkId: networkId)
                return ExceptionalDepartureForTrip(exceptionalDepartureStopId: row.exceptionalDepartureStopId,
                    exceptionalDepartureName: stops.first { $0.stopId == row.exceptionalDepartureStopId }?.stopName,
                    originalDepartureStopId: row.originalDepartureStopId,
                    originalDepartureName: stops.first { $0.stopId == row.originalDepartureStopId }?.stopName, reason: row.reason)
            }
        } catch { return nil }

        let dateStr = DateFormatter.shortDate.string(from: date)
        do {
            let rows: [ExceptionalDepartureForTrip] = try await SupabaseService.shared.rpc(
                "get_exceptional_departure",
                params: [
                    "p_network_id": networkId,
                    "p_trip_id": tripId,
                    "p_date": dateStr,
                ]
            )
            if let hit = rows.first { return hit }
        } catch {
            print("⚠️ get_exceptional_departure(\(tripId)): \(error)")
        }
        return await fetchDepartureFromNetworkList(networkId: networkId, tripId: tripId, dateStr: dateStr)
    }

    /// Secours si `trip_id` horaires ≠ clé admin (suffixe / préfixe), comme suppressions manuelles.
    private static func fetchTerminusFromNetworkList(
        networkId: String,
        tripId: String,
        dateStr: String
    ) async -> ExceptionalTerminusForTrip? {
        let rows: [ExceptionalTerminusNetworkRow] = (try? await SupabaseService.shared.rpc(
            "get_exceptional_terminus_by_network_date",
            params: ["p_network_id": networkId, "p_date": dateStr]
        )) ?? []
        guard let row = rows.first(where: { tripIdMatches(tripId, $0.tripId) }) else {
            return nil
        }
        return ExceptionalTerminusForTrip(
            exceptionalTerminusStopId: row.exceptionalTerminusStopId,
            exceptionalTerminusName: row.exceptionalTerminusName,
            originalTerminusStopId: row.originalTerminusStopId,
            originalTerminusName: row.originalTerminusName,
            reason: row.reason
        )
    }

    private static func fetchDepartureFromNetworkList(
        networkId: String,
        tripId: String,
        dateStr: String
    ) async -> ExceptionalDepartureForTrip? {
        let rows: [ExceptionalDepartureNetworkRow] = (try? await SupabaseService.shared.rpc(
            "get_exceptional_departures_by_network_date",
            params: ["p_network_id": networkId, "p_date": dateStr]
        )) ?? []
        guard let row = rows.first(where: { tripIdMatches(tripId, $0.tripId) }) else {
            return nil
        }
        return ExceptionalDepartureForTrip(
            exceptionalDepartureStopId: row.exceptionalDepartureStopId,
            exceptionalDepartureName: row.exceptionalDepartureName,
            originalDepartureStopId: row.originalDepartureStopId,
            originalDepartureName: row.originalDepartureName,
            reason: row.reason
        )
    }

    /// Correspondance souple `trip_id` (horaires vs admin), alignée TUMShared.
    private static func tripIdMatches(_ scheduleTripId: String, _ otherTripId: String) -> Bool {
        let a = scheduleTripId.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = otherTripId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty, !b.isEmpty else { return false }
        return a == b || a.hasSuffix(b) || b.hasSuffix(a)
    }
}

// MARK: - Traitement des arrêts (aligné bus-connect Timetable.js)

enum ExceptionalTripStopProcessor {
    static func flags(
        for stops: [StopTimeEntry],
        terminus: ExceptionalTerminusForTrip?,
        departure: ExceptionalDepartureForTrip?
    ) -> [TimetableStopExceptionalFlags] {
        guard terminus != nil || departure != nil else {
            return Array(repeating: TimetableStopExceptionalFlags(), count: stops.count)
        }

        var result = stops.map { _ in TimetableStopExceptionalFlags() }

        if let terminus {
            applyTerminus(terminus, to: stops, flags: &result)
        }
        if let departure {
            applyDeparture(departure, to: stops, flags: &result)
        }
        return result
    }

    private static func applyTerminus(
        _ terminus: ExceptionalTerminusForTrip,
        to stops: [StopTimeEntry],
        flags: inout [TimetableStopExceptionalFlags]
    ) {
        let index = indexOfStop(
            in: stops,
            stopId: terminus.exceptionalTerminusStopId,
            stopName: terminus.exceptionalTerminusName
        )
        guard index >= 0 else { return }

        for i in flags.indices {
            if i == index {
                flags[i].isExceptionalTerminus = true
                flags[i].isSkippedByExceptional = false
            } else if i > index {
                flags[i].isSkippedByExceptional = true
            }
        }
    }

    private static func applyDeparture(
        _ departure: ExceptionalDepartureForTrip,
        to stops: [StopTimeEntry],
        flags: inout [TimetableStopExceptionalFlags]
    ) {
        let index = indexOfStop(
            in: stops,
            stopId: departure.exceptionalDepartureStopId,
            stopName: departure.exceptionalDepartureName
        )
        guard index >= 0 else { return }

        for i in flags.indices {
            if i < index {
                flags[i].isSkippedByExceptional = true
            } else if i == index {
                flags[i].isExceptionalDeparture = true
                flags[i].isSkippedByExceptional = false
            }
        }
    }

    private static func indexOfStop(in stops: [StopTimeEntry], stopId: String, stopName: String?) -> Int {
        if let idx = stops.firstIndex(where: { stopIdsMatch($0.stopId, stopId) || stopIdsMatch($0.stops?.stopId, stopId) }) {
            return idx
        }
        guard let name = stopName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return -1
        }
        let normalizedTarget = normalizeStopName(name)
        if let idx = stops.firstIndex(where: { normalizeStopName($0.displayName) == normalizedTarget }) {
            return idx
        }
        return stops.firstIndex {
            $0.displayName.localizedCaseInsensitiveContains(name)
                || name.localizedCaseInsensitiveContains($0.displayName)
        } ?? -1
    }

    private static func stopIdsMatch(_ lhs: String?, _ rhs: String) -> Bool {
        guard let lhs = lhs?.trimmingCharacters(in: .whitespacesAndNewlines), !lhs.isEmpty else { return false }
        let rhs = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rhs.isEmpty else { return false }
        if lhs == rhs { return true }
        if lhs.hasSuffix(rhs) || rhs.hasSuffix(lhs) { return true }
        let nl = lhs.replacingOccurrences(of: ":", with: "-")
        let nr = rhs.replacingOccurrences(of: ":", with: "-")
        if nl == nr { return true }
        return nl.hasSuffix(nr) || nr.hasSuffix(nl)
    }

    private static func normalizeStopName(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
    }
}

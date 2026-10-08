import Foundation

// MARK: - Arrêts non desservis (API Oise Mobilité → affectedStops)

/// Arrêts à barrer, dérivés des perturbations Oise Mobilité
/// (équivalent React `disruptionSkippedStops` / `disruptionSkipsByRouteDirection`).
struct OiseMobDisruptionSkippedStops: Equatable {
    var skippedNames: Set<String> = []
    var skippedStopIds: Set<String> = []

    static let empty = Self()

    var isEmpty: Bool { skippedNames.isEmpty && skippedStopIds.isEmpty }

    func merged(with other: Self) -> Self {
        Self(
            skippedNames: skippedNames.union(other.skippedNames),
            skippedStopIds: skippedStopIds.union(other.skippedStopIds)
        )
    }

    func isStopSkipped(_ stop: StopTimeEntry) -> Bool {
        matches(stopId: stop.stopId, stopName: stop.displayName)
    }

    /// Matching arrêt (horaire à l'arrêt) par `stop_id` puis par nom.
    func matches(stopId: String?, stopName: String) -> Bool {
        guard !isEmpty else { return false }
        if !skippedStopIds.isEmpty, let stopId {
            let key = OiseMobDisruptionStopMatching.normalizeStopId(stopId)
            if !key.isEmpty, skippedStopIds.contains(key) { return true }
        }
        if !skippedNames.isEmpty {
            let nameKey = OiseMobDisruptionStopMatching.normalizeStopName(stopName)
            if !nameKey.isEmpty, skippedNames.contains(nameKey) { return true }
        }
        return false
    }

    /// Calcule les arrêts non desservis pour un trajet (timeline TimetableView).
    static func compute(
        disruptions: [OiseMobDisruption],
        citywayNetworkId: Int,
        routeShortName: String,
        routeId: String?,
        directionId: Int,
        tripHeadsign: String?,
        stopTimes: [StopTimeEntry],
        referenceDate: Date
    ) -> Self {
        collectForDirection(
            disruptions: disruptions,
            citywayNetworkId: citywayNetworkId,
            routeShortName: routeShortName,
            routeId: routeId,
            directionId: directionId,
            tripHeadsign: tripHeadsign,
            firstStopName: stopTimes.first?.displayName,
            lastStopName: stopTimes.last?.displayName,
            referenceDate: referenceDate
        )
    }

    /// Contexte d'une direction de ligne (horaire à l'arrêt — bus-connect `boundaries`).
    struct RouteDirectionBoundary: Equatable {
        let routeId: String
        let directionId: Int
        let routeShortName: String
        let tripHeadsign: String?
        let firstStopName: String?
        let lastStopName: String?
    }

    /// Map `routeId-directionId` → arrêts barrés (équivalent React `disruptionSkipsByRouteDirection`).
    static func computeByRouteDirection(
        disruptions: [OiseMobDisruption],
        citywayNetworkId: Int,
        boundaries: [RouteDirectionBoundary],
        referenceDate: Date
    ) -> [String: Self] {
        var map: [String: Self] = [:]
        for boundary in boundaries {
            let key = "\(boundary.routeId)-\(boundary.directionId)"
            let chunk = collectForDirection(
                disruptions: disruptions,
                citywayNetworkId: citywayNetworkId,
                routeShortName: boundary.routeShortName,
                routeId: boundary.routeId,
                directionId: boundary.directionId,
                tripHeadsign: boundary.tripHeadsign,
                firstStopName: boundary.firstStopName,
                lastStopName: boundary.lastStopName,
                referenceDate: referenceDate
            )
            guard !chunk.isEmpty else { continue }
            map[key] = map[key]?.merged(with: chunk) ?? chunk
        }
        return map
    }

    private static func collectForDirection(
        disruptions: [OiseMobDisruption],
        citywayNetworkId: Int,
        routeShortName: String,
        routeId: String?,
        directionId: Int,
        tripHeadsign: String?,
        firstStopName: String?,
        lastStopName: String?,
        referenceDate: Date
    ) -> Self {
        let trimmedLine = routeShortName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLine.isEmpty else { return .empty }

        let tripHeadsignNorm = OiseMobDisruptionStopMatching.normalizeStopName(tripHeadsign)
        let firstStopNameNorm = OiseMobDisruptionStopMatching.normalizeStopName(firstStopName)
        let lastStopNameNorm = OiseMobDisruptionStopMatching.normalizeStopName(lastStopName)

        var names = Set<String>()
        var stopIds = Set<String>()

        for disruption in disruptions {
            // Calendrier + plage horaire du texte API (ex. « chaque nuit entre 20h et 6h »).
            guard OiseMobDisruptionFormatting.affectsService(disruption, at: referenceDate) else {
                continue
            }

            for affectedLine in disruption.affectedLines where affectedLine.networkId == citywayNetworkId {
                guard OiseMobDisruptionFormatting.lineMatches(
                    apiLine: affectedLine,
                    routeShortName: trimmedLine,
                    routeId: routeId
                ) else { continue }

                for affectedDirection in affectedLine.affectedDirections ?? [] {
                    let affectedStops = affectedDirection.affectedStops ?? []
                    guard !affectedStops.isEmpty else { continue }

                    let directionNameNorm = OiseMobDisruptionStopMatching.normalizeStopName(affectedDirection.name)
                    var directionMatches = false

                    if !tripHeadsignNorm.isEmpty, directionNameNorm.contains(tripHeadsignNorm) {
                        directionMatches = true
                    }
                    if !directionMatches, !lastStopNameNorm.isEmpty, directionNameNorm.contains(lastStopNameNorm) {
                        directionMatches = true
                    }
                    if !directionMatches {
                        let apiDirectionIds = Set(affectedStops.compactMap(\.directionId))
                        if apiDirectionIds.contains(directionId + 1) {
                            directionMatches = true
                        }
                    }
                    guard directionMatches else { continue }

                    if !firstStopNameNorm.isEmpty,
                       directionNameNorm.contains(firstStopNameNorm),
                       !tripHeadsignNorm.isEmpty,
                       !directionNameNorm.contains(tripHeadsignNorm) {
                        continue
                    }

                    for affectedStop in affectedStops {
                        let nameKey = OiseMobDisruptionStopMatching.normalizeStopName(affectedStop.name)
                        if !nameKey.isEmpty { names.insert(nameKey) }
                        let codeKey = OiseMobDisruptionStopMatching.normalizeStopId(affectedStop.code)
                        if !codeKey.isEmpty { stopIds.insert(codeKey) }
                    }
                }
            }
        }

        return OiseMobDisruptionSkippedStops(skippedNames: names, skippedStopIds: stopIds)
    }
}

enum OiseMobDisruptionStopMatching {
    static func normalizeToken(_ value: String?) -> String {
        normalizeStopName(value)
    }

    static func normalizeStopName(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "" }
        let folded = value
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
            .lowercased()
        let spaced = folded.replacingOccurrences(
            of: "[^a-z0-9]+",
            with: " ",
            options: .regularExpression
        )
        return spaced
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    static func normalizeStopId(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "" }
        return value
            .lowercased()
            .replacingOccurrences(of: "[^a-z0-9]", with: "", options: .regularExpression)
    }
}

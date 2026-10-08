import Foundation
import WidgetKit

// MARK: - Modèles communs

struct AdminRouteOption: Decodable, Identifiable, Hashable {
    let routeId: String
    let routeShortName: String?
    let routeLongName: String?

    var id: String { routeId }

    var label: String {
        if let short = routeShortName, !short.isEmpty { return short }
        return routeLongName ?? routeId
    }
}

struct CancelledTripRecord: Decodable, Identifiable {
    let id: Int
    let networkId: String
    let tripId: String
    let cancellationDate: String
    let reason: String?
}

/// Résultat de recherche par numéro de course (affichage admin).
struct TripSearchPick: Identifiable, Hashable {
    let networkId: String
    let networkName: String
    let tripId: String
    let routeShortName: String?
    let routeLongName: String?

    var id: String { "\(networkId)-\(tripId)" }

    var routeLabel: String {
        if let short = routeShortName, !short.isEmpty { return short }
        return routeLongName ?? "—"
    }
}

/// Résultat recherche `trips` — propriétés en camelCase pour `JSONDecoder.supabase` (convertFromSnakeCase).
struct TripSearchRow: Decodable {
    let tripId: String
    let networkId: String
    let routeId: String
    let routes: NestedRoute?

    struct NestedRoute: Decodable {
        let routeShortName: String?
        let routeLongName: String?
        let routeColor: String?
        let routeTextColor: String?

        init(
            routeShortName: String?,
            routeLongName: String?,
            routeColor: String?,
            routeTextColor: String?
        ) {
            self.routeShortName = routeShortName
            self.routeLongName = routeLongName
            self.routeColor = routeColor
            self.routeTextColor = routeTextColor
        }
    }

    init(tripId: String, networkId: String, routeId: String, routes: NestedRoute?) {
        self.tripId = tripId
        self.networkId = networkId
        self.routeId = routeId
        self.routes = routes
    }
}

struct AdminTripStopRow: Decodable, Identifiable {
    let stopId: String
    let stopSequence: Int?
    let tripId: String?
    let stopName: String?

    var id: String { "\(tripId ?? "")-\(stopId)-\(stopSequence ?? 0)" }

    enum CodingKeys: String, CodingKey {
        case stopId = "stop_id"
        case stopSequence = "stop_sequence"
        case tripId = "trip_id"
        case stopName = "stop_name"
        case nestedStop = "stops"
    }

    enum NestedKeys: String, CodingKey {
        case stopName = "stop_name"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        stopId = try c.decode(String.self, forKey: .stopId)
        stopSequence = try c.decodeIfPresent(Int.self, forKey: .stopSequence)
        tripId = try c.decodeIfPresent(String.self, forKey: .tripId)
        if let nested = try? c.nestedContainer(keyedBy: NestedKeys.self, forKey: .nestedStop) {
            stopName = try nested.decodeIfPresent(String.self, forKey: .stopName)
        } else {
            stopName = try c.decodeIfPresent(String.self, forKey: .stopName)
        }
    }

    init(stopId: String, stopSequence: Int?, tripId: String?, stopName: String?) {
        self.stopId = stopId
        self.stopSequence = stopSequence
        self.tripId = tripId
        self.stopName = stopName
    }
}

// MARK: - API voyages admin

enum AdminTripsAPI {
    static func loadNetworks() async throws -> [BusNetwork] {
        try await GTFSAppSource.includingNetworks(in: SupabaseService.shared.fetch(
            from: "networks", select: "network_id,network_name,region", order: "network_name.asc"
        ))
    }

    static func loadRoutes(networkId: String) async throws -> [AdminRouteOption] {
        if try await GTFSAppSource.resolve(networkId: networkId) {
            return try await GTFSAppDataService.shared.routes(networkId: networkId).map {
                AdminRouteOption(routeId: $0.routeId, routeShortName: $0.routeShortName,
                                 routeLongName: $0.routeLongName)
            }.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        }
        return try await SupabaseService.shared.fetch(
            from: "routes",
            query: ["network_id": "eq.\(networkId)"],
            select: "route_id,route_short_name,route_long_name",
            order: "route_short_name.asc"
        )
    }

    static func loadDirections(networkId: String, routeId: String) async throws -> [RouteDirection] {
        if try await GTFSAppSource.resolve(networkId: networkId) {
            return try await GTFSAppDataService.shared.directions(networkId: networkId, routeId: routeId)
        }
        return try await SupabaseService.shared.rpc(
            "get_route_directions",
            params: [
                "route_id_param": routeId,
                "network_id_param": networkId,
            ]
        )
    }

    static func loadAvailableTrips(
        networkId: String,
        routeId: String,
        directionId: Int,
        date: Date
    ) async throws -> [AvailableTrip] {
        if try await GTFSAppSource.resolve(networkId: networkId) {
            return try await GTFSAppDataService.shared.trips(
                networkId: networkId, routeId: routeId, directionId: directionId, date: date
            ).sorted { $0.departureMinutes < $1.departureMinutes }
        }
        let dateStr = DateFormatter.shortDate.string(from: date)
        let dayOfWeek = Calendar.current.component(.weekday, from: date) - 1
        let trips: [AvailableTrip] = try await SupabaseService.shared.rpc(
            "get_available_trips",
            params: [
                "p_network_id": networkId,
                "p_route_id": routeId,
                "p_direction_id": String(directionId),
                "p_current_date": dateStr,
                "p_day_of_week": String(dayOfWeek),
            ]
        )
        return trips.sorted { $0.departureMinutes < $1.departureMinutes }
    }

    static func loadCancelledTrips(networkId: String, date: Date) async throws -> [CancelledTripRecord] {
        let dateStr = DateFormatter.shortDate.string(from: date)
        return try await SupabaseService.shared.fetch(
            from: "cancelled_trips",
            query: [
                "network_id": "eq.\(networkId)",
                "cancellation_date": "eq.\(dateStr)",
            ],
            select: "id,network_id,trip_id,cancellation_date,reason",
            order: "trip_id.asc"
        )
    }

    static func markTripsCancelled(
        networkId: String,
        tripIds: [String],
        date: Date,
        reason: String
    ) async throws {
        let dateStr = DateFormatter.shortDate.string(from: date)
        for tripId in tripIds {
            try await TripAdminAPI.markTripCancelled(
                networkId: networkId,
                tripId: tripId,
                date: dateStr,
                reason: reason
            )
        }
    }

    static func restoreCancelledTrip(id: Int) async throws {
        try await SupabaseService.shared.delete(
            from: "cancelled_trips",
            query: ["id": "eq.\(id)"]
        )
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func restoreAllCancelledTrips(networkId: String, date: Date) async throws {
        let dateStr = DateFormatter.shortDate.string(from: date)
        try await SupabaseService.shared.delete(
            from: "cancelled_trips",
            query: [
                "network_id": "eq.\(networkId)",
                "cancellation_date": "eq.\(dateStr)",
            ]
        )
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func isTripCancelledOnDate(networkId: String, tripId: String, date: Date) async -> Bool {
        let dateStr = DateFormatter.shortDate.string(from: date)
        let rows: [CancelledTripRecord] = (try? await SupabaseService.shared.fetch(
            from: "cancelled_trips",
            query: [
                "network_id": "eq.\(networkId)",
                "trip_id": "eq.\(tripId)",
                "cancellation_date": "eq.\(dateStr)",
            ],
            select: "id",
            limit: 1
        )) ?? []
        return !rows.isEmpty
    }

    /// Recherche un `trip_id` dans tous les réseaux (import Cityway + recherche admin).
    static func searchTrips(byTripId rawQuery: String) async throws -> [TripSearchRow] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }

        let selectWithRoutes =
            "trip_id,network_id,route_id,routes(route_short_name,route_long_name,route_color,route_text_color)"

        var result: [TripSearchRow] = []
        if Config.gtfsServiceURL != nil {
            let registry = try await GTFSNetworkRegistry.shared.refresh()
            for network in registry.networks {
                if let trip = try await GTFSAppDataService.shared.lookupTrip(networkId: network.networkId, tripId: query) {
                    guard let route = try await GTFSAppDataService.shared.routes(networkId: network.networkId).first(where: { $0.routeId == trip.routeId }) else { throw GTFSAppDataError.inconsistentData }
                    result.append(TripSearchRow(tripId: trip.tripId, networkId: network.networkId, routeId: trip.routeId,
                        routes: TripSearchRow.NestedRoute(routeShortName: route.routeShortName, routeLongName: route.routeLongName, routeColor: route.routeColor, routeTextColor: route.routeTextColor)))
                }
            }
        }

        let rows: [TripSearchRow] = try await SupabaseService.shared.fetch(
            from: "trips",
            query: ["trip_id": "eq.\(query)"],
            select: selectWithRoutes
        )
        return result + rows.filter { !GTFSAppSource.isEnabled(networkId: $0.networkId) }
    }

    static func loadStopsForTrip(networkId: String, tripId: String) async throws -> [AdminTripStopRow] {
        if try await GTFSAppSource.resolve(networkId: networkId) {
            return try await GTFSAppDataService.shared.tripStopTimes(networkId: networkId, tripId: tripId).map { row in
                guard let stopId = row.stopId ?? row.stops?.stopId, !stopId.isEmpty else {
                    throw GTFSAppDataError.inconsistentData
                }
                return AdminTripStopRow(stopId: stopId, stopSequence: row.stopSequence,
                                        tripId: tripId, stopName: row.stops?.stopName)
            }
        }
        struct Row: Decodable {
            let stopId: String
            let stopSequence: Int?
            let stops: Nested?
            struct Nested: Decodable { let stopName: String? }
        }
        let rows: [Row] = try await SupabaseService.shared.fetch(
            from: "stop_times",
            query: [
                "trip_id": "eq.\(tripId)",
                "network_id": "eq.\(networkId)",
            ],
            select: "stop_id,stop_sequence,stops(stop_name)",
            order: "stop_sequence.asc"
        )
        return rows.map {
            AdminTripStopRow(
                stopId: $0.stopId,
                stopSequence: $0.stopSequence,
                tripId: tripId,
                stopName: $0.stops?.stopName
            )
        }
    }
}

enum TripAdminStopReasons {
    static let all = [
        "Travaux",
        "Accident",
        "Déviation",
        "Manifestation",
        "Grève",
        "Conditions météo",
        "Problème technique",
        "Acte d'incivilité",
        "Autre",
    ]
}

// MARK: - Import Cityway (perturbations → annulations / retards)

/// Perturbation brute extraite du texte Cityway (avant résolution BDD).
struct AdminCitywayParsedDisruption: Hashable {
    let tripId: String
    let date: String
    let reason: String
    let isDelay: Bool
    let delayMinutes: Int?
    let title: String
    let description: String?
    let lineNumber: String?
    let lineName: String?
    let networkName: String?
    let disruptionId: String
    let effectiveStartDate: String
    let effectiveEndDate: String
}

/// Résultat de la résolution Cityway → voyages importables.
struct AdminCitywayBuildResult {
    let items: [AdminCitywayImportItem]
    let parsedCount: Int
    let dateFilteredCount: Int
}

/// Perturbation prête à importer (course résolue dans un réseau TUM).
struct AdminCitywayImportItem: Identifiable, Hashable {
    let uniqueId: String
    let parsed: AdminCitywayParsedDisruption
    let networkId: String
    let networkName: String
    let routeShortName: String?
    let routeColor: String?
    let routeTextColor: String?

    var id: String { uniqueId }
}

private struct CitywayExistingTripStatusRow: Decodable {
    let id: Int
}

enum AdminCitywayDisruptionAPI {
    private static let disruptionsURL = URL(
        string: "https://api.oisemob.cityway.fr/disrupt/api/v1/fr/disruptions?IncludeIncomings=true"
    )!

    static func fetchParsedDisruptions() async throws -> [AdminCitywayParsedDisruption] {
        var request = URLRequest(url: disruptionsURL)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 25

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }

        let decoded = try JSONDecoder().decode(OiseMobResponse.self, from: data)
        var parsed: [AdminCitywayParsedDisruption] = []

        for disruption in decoded.data {
            let text = "\(disruption.title) \(disruption.description ?? "")"
            let tripIds = extractTripIds(from: text)
            guard !tripIds.isEmpty else { continue }

            for tripId in tripIds {
                let date = resolveDate(from: disruption) ?? ""
                let (isDelay, delayMinutes) = detectDelay(in: text)
                parsed.append(
                    AdminCitywayParsedDisruption(
                        tripId: tripId,
                        date: date,
                        reason: resolveReason(text: text, disruption: disruption),
                        isDelay: isDelay,
                        delayMinutes: delayMinutes,
                        title: disruption.title,
                        description: disruption.description,
                        lineNumber: disruption.affectedLines.first?.number,
                        lineName: disruption.affectedLines.first?.name,
                        networkName: disruption.affectedLines.first?.networkName,
                        disruptionId: disruption.id,
                        effectiveStartDate: disruption.effectiveStartDate,
                        effectiveEndDate: disruption.effectiveEndDate
                    )
                )
            }
        }
        return parsed
    }

    static func buildImportItems(
        parsed: [AdminCitywayParsedDisruption],
        for selectedDate: Date,
        networks: [BusNetwork]
    ) async -> AdminCitywayBuildResult {
        let dateStr = DateFormatter.shortDate.string(from: selectedDate)
        let filtered = parsed.filter { matchesSelectedDate($0, selectedDate: selectedDate) }
        var items: [AdminCitywayImportItem] = []
        let networkNameById = Dictionary(uniqueKeysWithValues: networks.map { ($0.networkId, $0.networkName) })

        for disruption in filtered {
            let searchResults: [TripSearchRow]
            do {
                searchResults = try await AdminTripsAPI.searchTrips(byTripId: disruption.tripId)
            } catch {
                print("⚠️ Cityway trip \(disruption.tripId):", error.localizedDescription)
                continue
            }
            guard !searchResults.isEmpty else { continue }

            let matching = filterTripsMatchingLine(
                searchResults,
                lineNumber: disruption.lineNumber
            )
            guard !matching.isEmpty else { continue }

            let importDate = disruption.date.isEmpty ? dateStr : disruption.date

            for trip in matching {
                let alreadyCancelled = await isTripCancelled(
                    networkId: trip.networkId,
                    tripId: trip.tripId,
                    date: importDate
                )
                let alreadyDelayed = await isTripDelayed(
                    networkId: trip.networkId,
                    tripId: trip.tripId,
                    date: importDate
                )
                if alreadyCancelled || alreadyDelayed { continue }

                let uniqueId = "\(disruption.disruptionId)-\(disruption.tripId)-\(trip.networkId)"
                let resolvedParsed = AdminCitywayParsedDisruption(
                    tripId: disruption.tripId,
                    date: importDate,
                    reason: disruption.reason,
                    isDelay: disruption.isDelay,
                    delayMinutes: disruption.delayMinutes,
                    title: disruption.title,
                    description: disruption.description,
                    lineNumber: disruption.lineNumber,
                    lineName: disruption.lineName,
                    networkName: disruption.networkName,
                    disruptionId: disruption.disruptionId,
                    effectiveStartDate: disruption.effectiveStartDate,
                    effectiveEndDate: disruption.effectiveEndDate
                )
                items.append(
                    AdminCitywayImportItem(
                        uniqueId: uniqueId,
                        parsed: resolvedParsed,
                        networkId: trip.networkId,
                        networkName: networkNameById[trip.networkId] ?? trip.networkId,
                        routeShortName: trip.routes?.routeShortName,
                        routeColor: trip.routes?.routeColor,
                        routeTextColor: trip.routes?.routeTextColor
                    )
                )
            }
        }
        return AdminCitywayBuildResult(
            items: items,
            parsedCount: parsed.count,
            dateFilteredCount: filtered.count
        )
    }

    static func importItems(_ items: [AdminCitywayImportItem]) async throws -> (cancelled: Int, delayed: Int) {
        var cancelled = 0
        var delayed = 0
        var processed = Set<String>()

        for item in items {
            let key = "\(item.networkId)-\(item.parsed.tripId)-\(item.parsed.date)"
            guard processed.insert(key).inserted else { continue }

            if item.parsed.isDelay {
                try await TripAdminAPI.markTripDelayed(
                    networkId: item.networkId,
                    tripId: item.parsed.tripId,
                    date: item.parsed.date,
                    delayMinutes: item.parsed.delayMinutes ?? 10,
                    reason: item.parsed.reason,
                    replaceExisting: false
                )
                delayed += 1
            } else {
                try await TripAdminAPI.markTripCancelled(
                    networkId: item.networkId,
                    tripId: item.parsed.tripId,
                    date: item.parsed.date,
                    reason: item.parsed.reason
                )
                cancelled += 1
            }
        }
        WidgetCenter.shared.reloadAllTimelines()
        return (cancelled, delayed)
    }

    private static func extractTripIds(from text: String) -> [String] {
        // Ne pas utiliser `(\d+)\s+course` : "LIGNE 6113 COURSE 10775" capturerait 6113 (numéro de ligne).
        let patterns = [
            #"course\s+(\d{4,6})"#,
            #"\bC\s+(\d{4,6})\b"#,
            #"\d{1,4}\s+course\s+(\d{4,6})"#,
        ]
        var ids = Set<String>()
        for pattern in patterns {
            ids.formUnion(text.citywayRegexMatches(pattern: pattern, options: [.caseInsensitive]))
        }
        return Array(ids)
    }

    private static func matchesSelectedDate(
        _ disruption: AdminCitywayParsedDisruption,
        selectedDate: Date
    ) -> Bool {
        let selectedStr = DateFormatter.shortDate.string(from: selectedDate)
        if !disruption.date.isEmpty {
            return disruption.date == selectedStr
        }
        guard let start = OiseMobDisruptionFormatting.parseDate(disruption.effectiveStartDate),
              let end = OiseMobDisruptionFormatting.parseDate(disruption.effectiveEndDate) else {
            return false
        }
        let day = Calendar.current.startOfDay(for: selectedDate)
        let startDay = Calendar.current.startOfDay(for: start)
        let endDay = Calendar.current.startOfDay(for: end)
        return day >= startDay && day <= endDay
    }

    private static func filterTripsMatchingLine(
        _ trips: [TripSearchRow],
        lineNumber: String?
    ) -> [TripSearchRow] {
        let apiLine = lineNumber?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if apiLine.isEmpty { return trips }

        let strict = trips.filter { trip in
            guard let routeShort = trip.routes?.routeShortName else { return false }
            return OiseMobDisruptionFormatting.lineNumberMatches(
                apiLineNumber: apiLine,
                routeShortName: routeShort
            )
        }
        if !strict.isEmpty { return strict }
        if trips.count == 1 { return trips }
        return []
    }

    private static func resolveDate(from disruption: OiseMobDisruption) -> String? {
        let sources = [disruption.title, disruption.description ?? ""]
        for source in sources where !source.isEmpty {
            if let parsed = parseDayMonth(from: source) { return parsed }
        }
        if let start = OiseMobDisruptionFormatting.parseDate(disruption.effectiveStartDate) {
            return DateFormatter.shortDate.string(from: start)
        }
        return nil
    }

    private static func parseDayMonth(from text: String) -> String? {
        let patterns = [
            #"(?:Le|LE)\s+(\d{1,2})/(\d{1,2})"#,
            #"-\s*(\d{1,2})/(\d{1,2})\s*$"#,
            #"\b(\d{1,2})/(\d{1,2})\s*$"#,
        ]
        for pattern in patterns {
            if let groups = text.citywayRegexCaptureGroups(pattern: pattern, options: [.caseInsensitive]),
               groups.count == 2,
               let day = Int(groups[0]),
               let month = Int(groups[1]),
               (1...31).contains(day),
               (1...12).contains(month) {
                let year = Calendar.current.component(.year, from: Date())
                return String(format: "%04d-%02d-%02d", year, month, day)
            }
        }
        return nil
    }

    private static func detectDelay(in text: String) -> (Bool, Int?) {
        let lower = text.lowercased()
        if lower.contains("non assuree") || lower.contains("non assurée") || lower.contains("non assure") {
            return (false, nil)
        }
        guard lower.contains("retard") else { return (false, nil) }

        let patterns = [
            #"retard\s+de\s+(\d+)\s+minutes?"#,
            #"(\d+)\s+minutes?\s+de\s+retard"#,
        ]
        for pattern in patterns {
            if let match = text.citywayRegexMatches(pattern: pattern, options: [.caseInsensitive]).first,
               let minutes = Int(match) {
                return (true, minutes)
            }
        }
        return (true, 10)
    }

    private static func resolveReason(text: String, disruption: OiseMobDisruption) -> String {
        let lower = text.lowercased()
        if lower.contains("absence conducteur") || lower.contains("absence de conducteur") {
            return "Absence conducteur"
        }
        if lower.contains("panne") { return "Panne de bus" }
        if lower.contains("travaux") { return "Travaux" }
        if lower.contains("circulation") { return "Circulation difficile" }
        if lower.contains("accident") { return "Accident" }
        if lower.contains("mouvement social") || lower.contains("grève") { return "Mouvement Social" }
        if lower.contains("intempéries") || lower.contains("météo") { return "Intempéries" }
        if lower.contains("retard") { return "Retard" }
        if let cause = disruption.cause?.description, !cause.isEmpty { return cause }
        return "Non spécifiée"
    }

    private static func isTripCancelled(networkId: String, tripId: String, date: String) async -> Bool {
        let rows: [CitywayExistingTripStatusRow] = (try? await SupabaseService.shared.fetch(
            from: "cancelled_trips",
            query: [
                "network_id": "eq.\(networkId)",
                "trip_id": "eq.\(tripId)",
                "cancellation_date": "eq.\(date)",
            ],
            select: "id",
            limit: 1
        )) ?? []
        return !rows.isEmpty
    }

    private static func isTripDelayed(networkId: String, tripId: String, date: String) async -> Bool {
        let rows: [CitywayExistingTripStatusRow] = (try? await SupabaseService.shared.fetch(
            from: "delayed_trips",
            query: [
                "network_id": "eq.\(networkId)",
                "trip_id": "eq.\(tripId)",
                "delay_date": "eq.\(date)",
            ],
            select: "id",
            limit: 1
        )) ?? []
        return !rows.isEmpty
    }
}

private extension String {
    func citywayRegexMatches(pattern: String, options: NSRegularExpression.Options = []) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let range = NSRange(startIndex..., in: self)
        return regex.matches(in: self, range: range).compactMap { match in
            guard match.numberOfRanges > 1,
                  let capture = Range(match.range(at: 1), in: self) else { return nil }
            return String(self[capture])
        }
    }

    func citywayRegexCaptureGroups(pattern: String, options: NSRegularExpression.Options = []) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let range = NSRange(startIndex..., in: self)
        guard let match = regex.firstMatch(in: self, range: range), match.numberOfRanges > 1 else { return nil }
        var groups: [String] = []
        for index in 1..<match.numberOfRanges {
            guard let capture = Range(match.range(at: index), in: self) else { continue }
            groups.append(String(self[capture]))
        }
        return groups.isEmpty ? nil : groups
    }
}

import Foundation

struct BusRoute: Hashable {
    let routeId: String
    let networkId: String
    let routeShortName: String?
    let routeLongName: String?
    let routeDesc: String?
    let routeType: Int
    let routeColor: String?
    let routeTextColor: String?
    let etat: Int?
    let displayOrder: Int?
    let routeSortOrder: Int?
    var agencyId: String? = nil
    var agencyName: String? = nil
    var displayName: String { routeShortName ?? routeLongName ?? routeId }
}
struct RouteDirection: Decodable, Equatable {
    let directionId: Int
    let terminusNames: [String]
}
enum GTFSAppDataError: Error { case inconsistentData }
// EXTRACTED_ROUTE_MODEL
enum Adapter {
    // EXTRACTED_ROUTE_ADAPTER
}
// EXTRACTED_CATEGORY
enum IDFMTransportSource {
    static let networkId = "IDFM"
    // EXTRACTED_SOURCE
}
// EXTRACTED_INDEX

enum GTFSAppSource {
    static var enabled = false
    static var resolutionError: Error?
    static func isEnabled(networkId: String) -> Bool { enabled }
    static func resolve(networkId: String) async throws -> Bool {
        if let resolutionError { throw resolutionError }
        return enabled
    }
}
@MainActor final class GTFSAppDataService {
    static let shared = GTFSAppDataService()
    var calls: [(String, String)] = []
    var value: [RouteDirection] = []
    var error: Error?
    func directions(networkId: String, routeId: String) async throws -> [RouteDirection] {
        calls.append((networkId, routeId))
        if let error { throw error }
        return value
    }
}
@MainActor final class CitywayLineScheduleService {
    static let shared = CitywayLineScheduleService()
    var calls = 0
    var names = [1: "Ancien aller", 2: "Ancien retour"]
    func directionNames(networkId: String, routeShortName: String, routeId: String) async -> [Int: String] {
        calls += 1
        return names
    }
    func prefetch(networkId: String, routeShortName: String, routeId: String) async { calls += 1 }
}
@MainActor final class SupabaseService {
    static let shared = SupabaseService()
    func rpc<T: Decodable>(_ name: String, params: [String: String]) async throws -> [T] {
        preconditionFailure("IDFM selection must not query legacy SQL")
    }
}
enum InstantSystemNetworkSource { static func source(forTumNetworkId: String) -> Int? { nil } }
enum IleviaTrafficSource { static func matches(tumNetworkId: String) -> Bool { false } }
enum CitywaySDHLineResolver { static func matchesCitywayNetworkType(_ type: String?) -> Bool { type == "CITYWAY" } }
enum DirectionVisibility {
    // EXTRACTED_DIRECTION_VISIBILITY
}
enum IDFMPublishedGTFSRealtime { static let sourceName = "IDFM GTFS-RT" }
// EXTRACTED_SNAPSHOT
// EXTRACTED_TIMELINE_POLICY
struct CitywayScheduleStop {
    let id: Int
    let code: String?
    let name: String
    let locality: String?
    let latitude: Double
    let longitude: Double
}
struct LineScheduleStopLaunch {
    let stopId: String
    let stopName: String
    let city: String?
    let stopLat: Double
    let stopLon: Double
}
final class StopLaunch {
    let route: BusRoute
    var stopScheduleLaunch: LineScheduleStopLaunch?
    init(route: BusRoute) { self.route = route }
    // EXTRACTED_STOP_LAUNCH
}

@MainActor final class Selection {
    let networkId = "IDFM"
    var loadingRouteId: String?
    var error: String?
    var usesCitywayMap: Bool? = true
    var selectedRoute: BusRoute?
    var singleDirection: RouteDirection?
    var goDirectlyToTimetable = false
    var directions: [RouteDirection] = []
    var goToDirections = false
    // EXTRACTED_SELECTION
}

@main @MainActor struct Tests {
    static func main() async throws {
        var checks = 0
        func require(_ value: @autoclosure () -> Bool, _ message: String) {
            checks += 1
            precondition(value(), message)
        }
        func route(_ id: String, short: String, type: Int = 2, description: String = "") throws -> BusRoute {
            let json: [String: Any] = ["route_id": id, "route_short_name": short, "route_long_name": "Destination publiée",
                                      "route_type": type, "route_desc": description, "route_color": "E2231A", "route_text_color": "FFFFFF"]
            let row = try JSONDecoder().decode(GTFSPrototypeRoute.self, from: JSONSerialization.data(withJSONObject: json))
            return try Adapter.appRoute(row, networkId: "IDFM")
        }

        // Use the actual bundled catalogue as the independent identity oracle.
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let catalogue = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let rail = (catalogue["lines"] as! [[String: Any]]).filter { $0["TransportMode"] as? Int == 4 }
        var rerCount = 0, trainCount = 0
        for line in rail {
            let network = (line["Network"] as? [String: Any])?["Name"] as? String
            let expected: IDFMTransportCategory = network == "RER" ? .rer : network == "Transilien" ? .transilien : .other
            let current = try route(line["Code"] as! String, short: line["Number"] as! String)
            require(IDFMTransportSource.category(for: current) == expected,
                    "Static rail with empty route_desc must retain the category of its exact existing line identity")
            if expected == .rer { rerCount += 1 }
            if expected == .transilien { trainCount += 1 }
        }
        require(rerCount == 5 && trainCount == 9, "Exercise all five RER and nine Transilien identities in the bundled snapshot")
        let rer = try route("IDFM:C01742", short: "A")
        let train = try route("IDFM:C01741", short: "U")
        let busA = try route("IDFM:C09999", short: "A", type: 3)
        let unknown = try route("IDFM:C99998", short: "A")
        require(IDFMTransportSource.category(for: busA) == .bus && IDFMTransportSource.category(for: unknown) == .other,
                "Printed letter A does not make a bus or unknown rail line RER")
        let changedMode = try route("IDFM:C01742", short: "A", type: 3)
        require(IDFMTransportSource.category(for: changedMode) == .bus,
                "Published transport mode remains authoritative before any rail enrichment")
        require(IDFMTransportSource.badgeMode(for: rer) == "RER" && IDFMTransportSource.badgeMode(for: train) == "Train",
                "Published rail keeps the current badge mode")
        require(rer.networkId == "IDFM" && rer.routeId == "IDFM:C01742" && rer.routeColor == "E2231A" && rer.routeTextColor == "FFFFFF",
                "The real VPS adapter keeps exact favorite identity and published colors")
        let index = LinesCatalogueIndex(routes: [rer, train, busA], isIDFM: true)
        let sections = index.sections(search: "", selectedCategory: nil, favoriteRouteIds: [rer.routeId])
        require(sections.first?.id == "favorites-rer" && sections.first?.routes == [rer],
                "An existing full-ID favorite remains in the same RER favorites section")
        require(index.sections(search: "Transilien", selectedCategory: nil).flatMap(\.routes) == [train],
                "Transport-mode search survives the empty static route_desc")
        require(index.sections(search: "RER", selectedCategory: .rer).flatMap(\.routes) == [rer],
                "Mode filtering and searching remain consistent")

        let metroJSON: [String: Any] = ["route_id": "IDFM:C01371", "route_short_name": "1", "route_long_name": "1",
                                       "route_display_name": "  Château de Vincennes ↔ La Défense \n", "route_type": 1,
                                       "route_color": "FFCD00", "route_text_color": "000000", "route_sort_order": 1]
        func adapted(_ json: [String: Any], network: String = "IDFM") throws -> BusRoute {
            let row = try JSONDecoder().decode(GTFSPrototypeRoute.self, from: JSONSerialization.data(withJSONObject: json))
            return try Adapter.appRoute(row, networkId: network)
        }
        // Exact agency IDs must cross the published GTFS adapter unchanged.
        // They are only a bus directory key: never a replacement network or line ID.
        for agencyId in ["IDFM:100", "all", "unassigned", " RATP ", "Étoile", ""] {
            var agencyJSON = metroJSON
            agencyJSON["route_type"] = 3
            agencyJSON["agency_id"] = agencyId
            let agencyRoute = try adapted(agencyJSON)
            require(agencyRoute.agencyId == agencyId,
                    "Published agency IDs, including whitespace and reserved-looking strings, cross the adapter unchanged")
            require(agencyRoute.networkId == "IDFM" && agencyRoute.routeId == "IDFM:C01371",
                    "Agency metadata never replaces the network or exact favorite line identity")
            let agencyIndex = LinesCatalogueIndex(routes: [agencyRoute], isIDFM: true)
            let expectedGroup = agencyId.isEmpty ? "unassigned" : "agency:" + agencyId
            require(agencyIndex.busGroups.map(\.id) == [expectedGroup],
                    "Published agency metadata reaches the real bus browsing index")
        }
        var missingAgencyJSON = metroJSON
        missingAgencyJSON["route_type"] = 3
        let missingAgency = try adapted(missingAgencyJSON)
        require(missingAgency.agencyId == nil, "Older published responses without agency_id still decode")
        missingAgencyJSON["agency_id"] = NSNull()
        let nullAgency = try adapted(missingAgencyJSON)
        require(nullAgency.agencyId == nil, "Null agency_id remains optional for older feeds")

        let metro = try adapted(metroJSON)
        require(metro.routeLongName == "Château de Vincennes ↔ La Défense", "The catalogue must show the VPS presentation label instead of the repeated number")
        require(metro.routeId == "IDFM:C01371" && metro.networkId == "IDFM" && metro.routeShortName == "1" && metro.routeSortOrder == 1,
                "Presentation enrichment cannot change the exact favorite identity, badge number or feed ordering")
        require(metro.routeColor == "FFCD00" && metro.routeTextColor == "000000" && IDFMTransportSource.category(for: metro) == .metro && IDFMTransportSource.badgeLabel(for: metro) == "1",
                "The existing metro category and colored number badge must survive enrichment")
        let metroIndex = LinesCatalogueIndex(routes: [metro, rer], isIDFM: true)
        let foundFavorite = metroIndex.sections(search: "defense", selectedCategory: .metro, favoriteRouteIds: ["IDFM:C01371"])
        require(foundFavorite.count == 1 && foundFavorite.first?.id == "favorites-metro" && foundFavorite.first?.routes == [metro],
                "An existing exact-ID favorite must remain findable by its enriched terminus without accents")
        require(metroIndex.sections(search: "vincennes", selectedCategory: .metro).flatMap(\.routes) == [metro],
                "The enriched origin must be searchable without changing route selection")
        for optionalLabel in [nil, "", " \n\t "] as [String?] {
            var legacyJSON = metroJSON
            legacyJSON["route_display_name"] = optionalLabel
            legacyJSON["route_long_name"] = "Nom GTFS conservé"
            let legacyRoute = try adapted(legacyJSON)
            require(legacyRoute.routeLongName == "Nom GTFS conservé", "An absent or blank display label must preserve the original long name")
        }
        var rawOther = metroJSON
        rawOther.removeValue(forKey: "route_display_name")
        let other = try adapted(rawOther, network: "OTHER")
        require(other.networkId == "OTHER" && other.routeLongName == "1", "No local IDFM naming lookup may affect another network or an older response")

        let vps = GTFSAppDataService.shared
        let old = CitywayLineScheduleService.shared
        GTFSAppSource.enabled = true
        require(!LineScheduleSourcePolicy.usesLegacyIDFM(networkId: "IDFM") && LineScheduleSourcePolicy.isPublishedIDFM(networkId: "IDFM"),
                "Published IDFM bypasses Cityway and realtime-derived native static courses")
        let launch = StopLaunch(route: rer)
        let stop = CitywayScheduleStop(id: 1234, code: "IDFM:monomodalStopPlace:4321", name: "Gare",
                                       locality: "Paris", latitude: 48.8, longitude: 2.3)
        launch.openStopSchedule(stop)
        require(launch.stopScheduleLaunch?.stopId == stop.code, "Published timeline opens the VPS board by original GTFS stop ID, not its hashed UI ID")
        vps.value = [.init(directionId: 0, terminusNames: ["Branche publiée 1", "Branche publiée 2"]),
                     .init(directionId: 1, terminusNames: ["Retour publié"])]
        let picker = Selection()
        await picker.selectRoute(rer)
        require(picker.selectedRoute == rer && picker.directions == vps.value && picker.goToDirections,
                "Published IDFM opens actual VPS branches and direction IDs")
        require(vps.calls.count == 1 && vps.calls[0].0 == "IDFM" && vps.calls[0].1 == "IDFM:C01742",
                "Selection requests the original full line identity from the VPS")
        require(old.calls == 0 && picker.usesCitywayMap == false && picker.loadingRouteId == nil,
                "Published selection neither starts Cityway lookups/prefetches nor leaves its loading state")
        require(!DirectionVisibility.hidesGtfsTermini(networkId: "IDFM", networkType: "CITYWAY", isCitywayNetwork: true, hideUntilResolved: true),
                "Published direction labels remain visible despite stale Cityway metadata")

        vps.value = [.init(directionId: 1, terminusNames: ["Branche unique"])]
        let direct = Selection()
        await direct.selectRoute(rer)
        require(direct.goDirectlyToTimetable && direct.singleDirection == vps.value.first && !direct.goToDirections,
                "One published direction opens the same map/timeline destination directly")
        vps.value = []
        let empty = Selection()
        await empty.selectRoute(rer)
        require(empty.directions.map(\.terminusNames) == [["Aller"], ["Retour"]] && old.calls == 0,
                "An empty published direction list retains IDFM labels without legacy fallback")

        vps.error = URLError(.cannotConnectToHost)
        let outage = Selection()
        await outage.selectRoute(rer)
        require(outage.error != nil && outage.selectedRoute == nil && outage.loadingRouteId == nil && old.calls == 0,
                "VPS failure remains actionable and cannot revive Cityway static schedules")
        vps.error = nil
        GTFSAppSource.resolutionError = URLError(.notConnectedToInternet)
        let unresolved = Selection()
        let priorRequests = vps.calls.count
        await unresolved.selectRoute(rer)
        require(unresolved.error != nil && vps.calls.count == priorRequests && old.calls == 0,
                "Unresolved registry source starts neither static provider")
        GTFSAppSource.resolutionError = nil
        GTFSAppSource.enabled = false
        require(LineScheduleSourcePolicy.usesLegacyIDFM(networkId: "IDFM") && !LineScheduleSourcePolicy.isPublishedIDFM(networkId: "IDFM"),
                "IDFM remains on its legacy source until the registry publishes it")
        require(!LineScheduleSourcePolicy.usesLegacyIDFM(networkId: "STAR"), "IDFM routing policy cannot intercept other networks")
        launch.openStopSchedule(stop)
        require(launch.stopScheduleLaunch?.stopId == String(stop.id), "Unmigrated IDFM retains Cityway physical stop identity")
        let legacy = Selection()
        await legacy.selectRoute(rer)
        require(legacy.directions.map(\.terminusNames) == [["Ancien aller"], ["Ancien retour"]] && old.calls >= 1,
                "Networks not yet migrated preserve existing IDFM navigation")
        require(DirectionVisibility.hidesGtfsTermini(networkId: "IDFM", networkType: nil, isCitywayNetwork: nil),
                "Legacy IDFM still waits for its provider's direction labels")

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var forecast = TripRealtimeSnapshot(tripDelayMinutes: nil, delayByStopId: [:], delayByStopSequence: [0: 0],
                                            observedAt: now.addingTimeInterval(-10), sourceName: IDFMPublishedGTFSRealtime.sourceName,
                                            expiresAt: now.addingTimeInterval(30))
        require(LineSchedulePublishedForecast.isFresh(forecast, at: now), "A confirmed zero-minute prediction proves realtime without GPS")
        require(!LineSchedulePublishedForecast.isFresh(forecast, at: now.addingTimeInterval(30)), "The green forecast state expires exactly at provider expiry")
        forecast.observedAt = now.addingTimeInterval(1)
        require(!LineSchedulePublishedForecast.isFresh(forecast, at: now), "A future provider timestamp is rejected")
        forecast.observedAt = now.addingTimeInterval(-10)
        forecast.expiresAt = nil
        require(!LineSchedulePublishedForecast.isFresh(forecast, at: now), "A published IDFM prediction without expiry is not trusted")
        forecast.expiresAt = now.addingTimeInterval(30)
        forecast.sourceName = nil
        require(!LineSchedulePublishedForecast.isFresh(forecast, at: now), "A manual overlay alone is not a live provider forecast")
        let cancelled = TripRealtimeSnapshot(tripDelayMinutes: nil, delayByStopId: [:], delayByStopSequence: [:], tripCanceled: true,
                                             observedAt: now, sourceName: IDFMPublishedGTFSRealtime.sourceName, expiresAt: now.addingTimeInterval(30))
        require(LineSchedulePublishedForecast.isFresh(cancelled, at: now), "Fresh provider cancellations remain visible without a delay or position")

        print("PASS: \(checks) IDFM VPS catalogue/navigation checks; no HTTP or SQL calls")
    }
}

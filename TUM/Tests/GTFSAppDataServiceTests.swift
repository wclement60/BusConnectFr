import Foundation
import CoreLocation

private final class AdapterFixtures: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    private var version = "version-1"
    private var registryOffline = false
    private var registryEnabled = true
    private var agencyMode = "normal"
    func setAgencyMode(_ value: String) { lock.withLock { agencyMode = value } }
    func registryState(offline: Bool = false, enabled: Bool = true) { lock.withLock { registryOffline = offline; registryEnabled = enabled } }

    func publish(_ value: String) { lock.withLock { version = value } }
    var recorded: [URLRequest] { lock.withLock { requests } }

    func response(_ request: URLRequest) -> (Int, String) {
        lock.withLock {
            requests.append(request)
            let url = request.url!
            let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems ?? []
            let query = Dictionary(queryItems.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
            let endpoint = url.lastPathComponent
            let networkID = url.pathComponents.count > 3 ? url.pathComponents[3] : "STAR"
            if endpoint == "networks" {
                if registryOffline { return (503, #"{"error":{"code":"unavailable"}}"#) }
                let networks = registryEnabled ? #"[{"networkId":"\#(networkID)","name":"STAR","version":"\#(version)","generatedAt":"2026-10-05T12:00:00Z","timezone":"Europe/Paris","counts":{}},{"networkId":"NEW-REGISTRY-TEST","name":"New","version":"v1","generatedAt":"2026-10-05T12:00:00Z","timezone":"Europe/Paris","counts":{}}]"# : "[]"
                return (200, #"{"schemaVersion":1,"managedNetworkIds":["STAR","NEW-REGISTRY-TEST"],"networks":\#(networks)}"#)
            }
            if endpoint == "manifest" {
                return (200, #"{"schemaVersion":1,"networkId":"\#(networkID)","version":"\#(version)","generatedAt":"2026-10-05T12:00:00Z","timezone":"Europe/Paris","counts":{"routes":3}}"#)
            }
            let pinned = query["version"] ?? "MISSING-PIN"
            func list(_ items: String, more: Bool = false, version: String? = nil) -> (Int, String) {
                (200, #"{"networkId":"\#(networkID)","version":"\#(version ?? pinned)","items":\#(items),"hasMore":\#(more)}"#)
            }
            let routeId = query["route_id"] ?? ""
            if networkID == "IDFM" {
                let metro = #"[{"route_id":"IDFM:C01371","agency_id":"IDFM:Operator_100","route_short_name":"1","route_long_name":"1","route_display_name":"Château de Vincennes ↔ La Défense","route_type":1,"route_color":"FFCD00","route_text_color":"000000"}]"#
                if endpoint == "routes" { return list(metro) }
                if endpoint == "agencies" {
                    if agencyMode == "offline" { return (503, #"{"error":{"code":"unavailable"}}"#) }
                    if agencyMode == "cancelled" { return (-999, "") }
                    if agencyMode == "duplicate" {
                        return list(#"[{"agency_id":"IDFM:Operator_100","agency_name":"Wrong"},{"agency_id":"IDFM:Operator_100","agency_name":"RATP"}]"#)
                    }
                    let name = pinned == "version-2" ? "RATP actualisé" : " RATP "
                    let agency = #"[{"agency_id":"IDFM:Operator_100","agency_name":"\#(name)"}]"#
                    if agencyMode == "wrong-version" { return list(agency, version: "unrelated-version") }
                    if agencyMode == "paged" && query["offset"] == "0" {
                        return list(#"[{"agency_id":"IDFM:1048","agency_name":"Vexin"}]"#, more: true)
                    }
                    return list(agency)
                }
                if endpoint == "directions" { return list(#"[{"direction_id":0,"terminus_names":["EADO","EAGE"],"display_terminus_names":["Aéroport Charles de Gaulle 2"]},{"direction_id":1,"terminus_names":["Retour"],"display_terminus_names":[]}]"#) }
                if endpoint == "trips" { return list(#"[{"trip_id":"IDFM:mission","route_id":"IDFM:C01371","service_id":"WK","direction_id":0,"trip_headsign":"EADO","trip_display_headsign":"Aéroport Charles de Gaulle 2","first_departure_time":"25:10:00"}]"#) }

                if endpoint == "stop-routes-batch" {
                    return list(#"[{"stop_id":"IDFM:monomodalStopPlace:4321","routes":\#(metro)}]"#)
                }
                if endpoint == "route-shape-index" { return list("[]") }
                let city = pinned == "version-2" ? "Vincennes" : "Paris"
                let stop = #"{"stop_id":"IDFM:monomodalStopPlace:4321","stop_name":"Pont de Neuilly - Avenue","stop_city":" \#(city) ","stop_desc":"Quai direction est","stop_lat":48.8,"stop_lon":2.3,"stop_sequence":0}"#
                if ["stops", "route-stops", "stop-search"].contains(endpoint) { return list("[" + stop + "]") }
                if endpoint == "trip" {
                    return (200, #"{"networkId":"IDFM","version":"\#(pinned)","trip":{"trip_id":"IDFM:trip-city","route_id":"IDFM:C01371","service_id":"WK"},"stopTimes":[\#(stop)]}"#)
                }
            }
            switch endpoint {
            case "stop-search":
                return list(#"[{"stop_id":"raw:/é?x=%25","stop_name":"École","stop_desc":"Rennes","stop_code":"A_%","location_type":0,"stop_lat":48.1,"stop_lon":-1.6}]"#, more: true)
            case "stops":
                if query["offset"] == "0" {
                    return list(#"[{"stop_id":"PARENT","stop_name":"Gare","location_type":1,"stop_lat":48.1,"stop_lon":-1.6},{"stop_id":"S/1","stop_name":"Gare","parent_station":"PARENT","location_type":0,"stop_lat":48.1,"stop_lon":-1.6}]"#, more: true)
                }
                return list(#"[{"stop_id":"S/2","stop_name":"Gare","parent_station":"PARENT","location_type":0,"stop_lat":48.1001,"stop_lon":-1.6001}]"#)
            case "departures":
                let stopId = query["stop_id"] ?? ""
                let day = query["service_date"] ?? ""
                if stopId == "BAD-DAY" {
                    return list(#"[{"trip_id":"night/0","route_id":"001/blue","stop_id":"BAD-DAY","service_date":"2026-10-03","departure_time":"25:10:00","stop_sequence":0}]"#)
                }
                if stopId == "S/1" && query["offset"] == "0" {
                    return list(#"[{"trip_id":"night/0","route_id":"001/blue","stop_id":"S/1","service_id":"WK","service_date":"\#(day)","departure_time":"25:10:00","stop_sequence":0,"route_short_name":"1","route_type":3,"route_color":"123456","trip_headsign":"Gare"}]"#, more: true)
                }
                if stopId == "S/1" {
                    return list(#"[{"trip_id":"night/0","route_id":"001/blue","stop_id":"S/1","service_date":"\#(day)","departure_time":"25:30:00","stop_sequence":2,"route_type":3}]"#)
                }
                return list(#"[{"trip_id":"night+1","route_id":"001/blue","stop_id":"\#(stopId)","service_date":"\#(day)","departure_time":"26:00:00","stop_sequence":0,"route_type":3}]"#)
            case "routes":
                if query["offset"] == "0" {
                    return list(#"[{"route_id":"001/blue","route_short_name":"1","route_long_name":"Bleue","route_type":3,"route_sort_order":"2","route_desc":"Bus"},{"route_id":"001/red","route_short_name":"1","route_type":1}]"#, more: true)
                }
                if query["offset"] == "2" { return list(#"[{"route_id":"003","route_short_name":"3","route_type":3}]"#) }
            case "directions":
                return list(#"[{"direction_id":"1","terminus_names":["République"]},{"direction_id":0,"terminus_names":["Gare"]}]"#)
            case "trips":
                if routeId == "BAD-VERSION" { return list("[]", version: "version-2") }
                if routeId == "NO-PROGRESS" { return list("[]", more: true) }
                if routeId == "UNAVAILABLE" { return (503, #"{"error":{"code":"unavailable","message":"offline"}}"#) }
                if query["offset"] == "0" {
                    return list(#"[{"trip_id":"trip/0","route_id":"001/blue","service_id":"WK","direction_id":null,"first_departure_time":"25:10:00","last_arrival_time":"26:00:00"}]"#, more: true)
                }
                return list(#"[{"trip_id":"trip+1","route_id":"001/blue","service_id":"WK","direction_id":0,"first_departure_time":"26:10:00","last_arrival_time":"27:00:00"}]"#)
            case "trip":
                if query["trip_id"] == "MISSING" { return (404, #"{"error":{"code":"trip_not_found","message":"Unknown trip_id"}}"#) }
                if query["trip_id"] == "VERSION-GONE" { return (404, #"{"error":{"code":"version_unavailable","message":"Unavailable version"}}"#) }
                if query["trip_id"] == "BROKEN-ENDPOINT" { return (404, #"{"error":{"code":"not_found","message":"Unknown endpoint"}}"#) }
                return (200, #"{"networkId":"\#(networkID)","version":"\#(pinned)","trip":{"trip_id":"trip/0","route_id":"001/blue","service_id":"WK","shape_id":"shape/01"},"stopTimes":[{"trip_id":"trip/0","stop_id":"S/1","stop_sequence":1,"departure_time":"25:20:00","stop_name":"Gare","stop_desc":" Rennes ","stop_lat":48.1,"stop_lon":-1.6},{"trip_id":"trip/0","stop_id":"S/1","stop_sequence":0,"departure_time":"25:10:00","stop_name":"Gare","stop_desc":" Rennes ","stop_lat":48.1,"stop_lon":-1.6}]}"#)
            case "route-stops":
                return list(#"[{"stop_id":"S/1","stop_name":"Gare","stop_desc":" Rennes ","stop_sequence":0,"stop_lat":"48.1","stop_lon":"-1.6"}]"#)
            case "stop-routes-batch":
                let ids = queryItems.filter { $0.name == "stop_id" }.compactMap(\.value)
                let firstPage = query["offset"] == "0"
                let more = ids.contains("BATCH-PAGE") && firstPage || ids.contains("BATCH-DUPLICATE") && firstPage || ids.contains("BATCH-NO-PROGRESS")
                let groups: [[String: Any]] = ids.map { id in
                    let routeID = id == "BATCH-PAGE" && !firstPage ? "001/red" : "001/blue"
                    let empty = id == "BATCH-EMPTY" || id == "BATCH-NO-PROGRESS"
                    let routes: [[String: Any]] = empty ? [] : [["route_id": routeID, "route_short_name": "1", "route_type": 3]]
                    return ["stop_id": id == "BATCH-WRONG-GROUP" ? "unrequested" : id, "routes": routes]
                }
                return list(String(data: try! JSONSerialization.data(withJSONObject: groups), encoding: .utf8)!, more: more)
            case "stop-routes":
                return list(#"[{"route_id":"001/blue","route_short_name":"1","route_type":3}]"#)
            case "route-shapes":
                if query["offset"] == "0" {
                    return list(#"[{"shape_id":"B","shape_pt_sequence":2,"shape_pt_lat":48.2,"shape_pt_lon":-1.2},{"shape_id":"A","shape_pt_sequence":0,"shape_pt_lat":48.0,"shape_pt_lon":-1.0}]"#, more: true)
                }
                return list(#"[{"shape_id":"B","shape_pt_sequence":0,"shape_pt_lat":48.1,"shape_pt_lon":-1.1}]"#)
            case "shape":
                return list(#"[{"shape_id":"shape/01","shape_pt_sequence":"0","shape_pt_lat":"48.1","shape_pt_lon":"-1.6"},{"shape_id":"shape/01","shape_pt_sequence":2,"shape_pt_lat":48.2,"shape_pt_lon":-1.7}]"#)
            default: break
            }
            return (400, #"{"error":{"code":"unexpected_request","message":"Unknown fixture"}}"#)
        }
    }
}

private final class AdapterURLProtocol: URLProtocol, @unchecked Sendable {
    static let fixtures = AdapterFixtures()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, body) = Self.fixtures.response(request)
        if status == -999 {
            client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main
private enum GTFSAppDataServiceTests {
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        precondition(condition(), message)
    }

    static func selectedDay(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: 0))!
    }

    static func utc(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }

    static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AdapterURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = try GTFSPrototypeClient(baseURL: URL(string: "http://127.0.0.1:8787")!, session: session)
        let service = GTFSAppDataService(client: client)
        let fixtures = AdapterURLProtocol.fixtures

        check(GTFSAppSource.isEnabled(networkId: "STAR"), "STAR should be explicitly enabled by test Config")
        check(!GTFSAppSource.isEnabled(networkId: "star") && !GTFSAppSource.isEnabled(networkId: "OTHER"), "Unconfigured network was enabled")
        let routes = try await service.routes(networkId: "STAR")
        check(routes.count == 3 && routes[0].routeId == "001/blue" && routes[1].routeId == "001/red", "Routes lost pages or confused same-number agencies")
        check(routes[0].networkId == "STAR" && routes[0].routeSortOrder == 2 && routes[0].routeDesc == "Bus", "Route mapping lost GTFS fields")
        check(routes[0].routeLongName == "Bleue", "An older catalogue without display labels must keep its original long name")
        check(routes[1].routeType == 1, "Metro was mapped to bus")
        check(!fixtures.recorded.contains { $0.url?.lastPathComponent == "agencies" }, "Other networks must not load the IDFM operator catalogue")
        GTFSNetworkSelection.shared.merge(["IDFM"])
        let metroRoutes = try await service.routes(networkId: "IDFM")
        check(metroRoutes.count == 1 && metroRoutes[0].routeId == "IDFM:C01371" && metroRoutes[0].routeLongName == "Château de Vincennes ↔ La Défense",
              "Published IDFM must expose the enriched long name through the shared route adapter")
        check(metroRoutes[0].agencyId == "IDFM:Operator_100" && metroRoutes[0].agencyName == "RATP",
              "Agency names must be joined by the exact producer ID and trimmed without changing route identity")
        let agencyRequests = fixtures.recorded.filter { $0.url?.lastPathComponent == "agencies" }
        check(agencyRequests.count == 1 && URLComponents(url: agencyRequests[0].url!, resolvingAgainstBaseURL: false)?.queryItems?.contains(URLQueryItem(name: "version", value: "version-1")) == true,
              "The operator catalogue must use one version-pinned HTTP request")
        let beforeMetroCache = fixtures.recorded.count
        let cachedMetroRoutes = try await service.routes(networkId: "IDFM")
        check(cachedMetroRoutes[0].routeLongName == metroRoutes[0].routeLongName && cachedMetroRoutes[0].agencyName == "RATP" && fixtures.recorded.count == beforeMetroCache,
              "Versioned route cache must retain presentation labels without extra requests")
        let metroConnections = try await service.stopRoutes(networkId: "IDFM", stopId: "IDFM:monomodalStopPlace:4321")
        check(metroConnections.first?.routeId == "IDFM:C01371" && metroConnections.first?.routeLongName == metroRoutes[0].routeLongName,
              "Stop connections must use the same enriched route presentation")
        let beforeMetroConnectionCache = fixtures.recorded.count
        let cachedMetroConnections = try await service.stopRoutes(networkId: "IDFM", stopId: "IDFM:monomodalStopPlace:4321")
        check(cachedMetroConnections.first?.routeLongName == metroRoutes[0].routeLongName && fixtures.recorded.count == beforeMetroConnectionCache,
              "Cached stop connections must preserve presentation without a metadata lookup")
        let metroMap = try await service.networkMapData(networkId: "IDFM")
        check(metroMap.routes.first?.routeId == "IDFM:C01371" && metroMap.routes.first?.routeLongName == metroRoutes[0].routeLongName,
              "The network map must reuse the same enriched route names")
        let beforeMetroMapCache = fixtures.recorded.count
        let cachedMetroMap = try await service.networkMapData(networkId: "IDFM")
        check(cachedMetroMap.routes.first?.routeLongName == metroRoutes[0].routeLongName && fixtures.recorded.count == beforeMetroMapCache,
              "The mapped network cache must retain presentation labels without another request")
        check(metroMap.stops.first?.city == "Paris" && cachedMetroMap.stops.first?.city == "Paris", "Network map lost the published municipality")
        let metroDirections = try await service.directions(networkId: "IDFM", routeId: "IDFM:C01371")
        check(metroDirections[0].terminusNames == ["Aéroport Charles de Gaulle 2"] && metroDirections[1].terminusNames.isEmpty,
              "Direction adapter must use display labels, including explicit unknown direction lists")
        let missionTrips = try await service.trips(networkId: "IDFM", routeId: "IDFM:C01371", directionId: 0, date: selectedDay(2026, 10, 5))
        check(missionTrips[0].tripHeadsign == "EADO" && missionTrips[0].displayHeadsign == "Aéroport Charles de Gaulle 2" && missionTrips[0].tripId == "IDFM:mission" && missionTrips[0].firstDepartureTime == "25:10:00",
              "Trip adapter must preserve mission identity while exposing its destination")
        let beforeDestinationCache = fixtures.recorded.count
        _ = try await service.directions(networkId: "IDFM", routeId: "IDFM:C01371")
        let cachedMissions = try await service.trips(networkId: "IDFM", routeId: "IDFM:C01371", directionId: 0, date: selectedDay(2026, 10, 5))
        check(cachedMissions[0].displayHeadsign == missionTrips[0].displayHeadsign && fixtures.recorded.count == beforeDestinationCache,
              "Presentation enrichment must reuse the existing route and trip caches")
        let metroStops = try await service.tripStopTimes(networkId: "IDFM", tripId: "IDFM:trip-city")
        let metroLayout = try await service.routeStops(networkId: "IDFM", routeId: "IDFM:C01371")
        let metroBusStops = try await service.busStops(networkId: "IDFM")
        let metroSearch = try await service.searchStops(networkId: "IDFM", query: "Paris")
        check(metroStops.first?.stops?.city == "Paris" && metroLayout.first?.stops?.city == "Paris" && metroBusStops.first?.city == "Paris" && metroSearch.first?.stopCity == " Paris ",
              "Every published stop representation must preserve the explicit municipality")
        check(metroStops.first?.stopId == "IDFM:monomodalStopPlace:4321" && metroStops.first?.stopSequence == 0 && metroStops.first?.stops?.stopDesc == "Quai direction est" && metroStops.first?.stops?.stopDescIsCity == false,
              "City enrichment cannot change raw identity, sequence zero, description or its free-text semantics")
        check(TimelineStopMapping().stop(from: metroStops[0], order: 1, lastIndex: 0)?.displaySubtitle == "Paris",
              "Published timeline must receive its municipality through the common adapter")
        let beforeCityCache = fixtures.recorded.count
        let cachedCityStops = try await service.tripStopTimes(networkId: "IDFM", tripId: "IDFM:trip-city")
        _ = try await service.routeStops(networkId: "IDFM", routeId: "IDFM:C01371")
        _ = try await service.busStops(networkId: "IDFM")
        _ = try await service.searchStops(networkId: "IDFM", query: "Paris")
        check(cachedCityStops.first?.stops?.city == "Paris" && fixtures.recorded.count == beforeCityCache,
              "City metadata must reuse existing versioned caches without a per-stop lookup")

        // Optional agency presentation must never hide valid schedules, nor
        // permanently poison a route-cache entry when the metadata recovers.
        for failure in ["offline", "wrong-version", "duplicate"] {
            let retryService = GTFSAppDataService(client: client)
            fixtures.setAgencyMode(failure)
            let beforeFailure = fixtures.recorded.count
            let unnamed = try await retryService.routes(networkId: "IDFM")
            check(unnamed.count == 1 && unnamed[0].routeId == "IDFM:C01371" && unnamed[0].agencyId == "IDFM:Operator_100" && unnamed[0].agencyName == nil && unnamed[0].routeLongName == metroRoutes[0].routeLongName,
                  "Invalid agency metadata (\(failure)) must preserve lines without mixing or guessing a name")
            fixtures.setAgencyMode("normal")
            let recovered = try await retryService.routes(networkId: "IDFM")
            check(recovered[0].agencyName == "RATP" && recovered[0].routeId == unnamed[0].routeId,
                  "A cached line must hydrate its agency name when \(failure) recovers")
            let requests = Array(fixtures.recorded.dropFirst(beforeFailure))
            check(requests.filter { $0.url?.lastPathComponent == "routes" }.count == 1 && requests.filter { $0.url?.lastPathComponent == "agencies" }.count == 2,
                  "Recovery must only retry the small failed agency catalogue")
            let beforeRecoveredCache = fixtures.recorded.count
            _ = try await retryService.routes(networkId: "IDFM")
            check(fixtures.recorded.count == beforeRecoveredCache, "Recovered names must then be cached")
        }
        fixtures.setAgencyMode("paged")
        let pagedAgencyService = GTFSAppDataService(client: client)
        let beforePagedAgencies = fixtures.recorded.count
        let pagedAgencyRoutes = try await pagedAgencyService.routes(networkId: "IDFM")
        let pagedAgencyRequests = fixtures.recorded.dropFirst(beforePagedAgencies).filter { $0.url?.lastPathComponent == "agencies" }
        check(pagedAgencyRoutes[0].agencyName == "RATP" && pagedAgencyRequests.count == 2,
              "An operator on a later page must be joined after the complete bounded catalogue")
        let agencyOffsets = pagedAgencyRequests.compactMap { URLComponents(url: $0.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "offset" }?.value }
        check(agencyOffsets == ["0", "1"], "Agency pagination must advance by received rows")
        fixtures.setAgencyMode("cancelled")
        let cancelledAgencyService = GTFSAppDataService(client: client)
        do {
            _ = try await cancelledAgencyService.routes(networkId: "IDFM")
            preconditionFailure("Agency cancellation was swallowed as optional metadata failure")
        } catch is CancellationError { }
        fixtures.setAgencyMode("normal")
        let afterCancelledAgencies = try await cancelledAgencyService.routes(networkId: "IDFM")
        check(afterCancelledAgencies[0].agencyName == "RATP", "Cancellation must not cache an incomplete agency catalogue")

        fixtures.publish("version-2")
        let beforeCache = fixtures.recorded.count
        _ = try await service.routes(networkId: "STAR")
        check(fixtures.recorded.count == beforeCache, "Routes cache made another request")
        let manifest = try await service.manifest(networkId: "STAR")
        check(manifest.version == "version-1", "Publication switched the in-use session version")

        let directions = try await service.directions(networkId: "STAR", routeId: "001/blue")
        check(directions.map(\.directionId) == [0, 1] && directions[1].terminusNames == ["République"], "Directions mapping changed meaning")
        let day = selectedDay(2026, 10, 5)
        let trips = try await service.trips(networkId: "STAR", routeId: "001/blue", directionId: 0, date: day)
        check(trips.count == 2 && trips[0].tripId == "trip/0" && trips[1].tripId == "trip+1", "Trips lost pagination or exact IDs")
        check(trips[0].firstDepartureTime == "25:10:00" && trips[0].directionId == 0, "Overnight/default direction mapping failed")
        let stopTimes = try await service.tripStopTimes(networkId: "STAR", tripId: "trip/0")
        check(stopTimes.count == 2 && stopTimes.map(\.stopSequence) == [0, 1], "Repeated stop visits or GTFS sequence zero were lost")
        check(stopTimes[0].departureTime == "25:10:00" && stopTimes[0].stops?.stopName == "Gare", "Timeline data changed")
        let layout = try await service.routeStops(networkId: "STAR", routeId: "001/blue")
        check(layout[0].stopSequence == 0 && layout[0].stops?.stopDesc == " Rennes " && layout[0].departureTime == nil, "Route layout invented time or lost metadata")
        check(stopTimes[0].stops?.city == "Rennes" && stopTimes[0].stops?.stopDesc == " Rennes " && stopTimes[0].stops?.stopDescIsCity == false,
              "STAR timeline must retain raw description and expose its documented municipality")
        check(layout[0].stops?.city == "Rennes" && layout[0].stops?.stopDescIsCity == false,
              "Route layout must expose the same STAR municipality")
        let mapping = TimelineStopMapping()
        check(mapping.stop(from: stopTimes[0], order: 1, lastIndex: 1)?.displaySubtitle == "Rennes",
              "GtfsLineScheduleService lost municipality on the timeline model")
        check(mapping.stop(from: layout[0], order: 1, lastIndex: 0)?.displaySubtitle == "Rennes",
              "GtfsLineScheduleService lost municipality on the map layout")
        check(TimetableStopCity.directCity(for: stopTimes[0]) == "Rennes", "Timetable and RouteMap city label changed")
        check(GTFSAppSource.stopCity(networkId: "STAR", stopDescription: "  ") == nil &&
              GTFSAppSource.stopCity(networkId: "STAR", stopDescription: nil) == nil,
              "Missing or blank producer description cannot invent a city")
        check(GTFSAppSource.stopCity(networkId: "STAR", stopDescription: "Rennes", explicitCity: " Cesson-Sévigné ") == "Cesson-Sévigné",
              "Explicit geographic municipality takes priority over the documented STAR fallback")
        check(GTFSAppSource.stopCity(networkId: "STAR", stopDescription: "Rennes", explicitCity: " \n ") == "Rennes" &&
              GTFSAppSource.stopCity(networkId: "OTHER", stopDescription: "Quai", explicitCity: " \n ") == nil &&
              GTFSAppSource.stopCity(networkId: "OTHER", stopDescription: "Quai", explicitCity: "Bordeaux") == "Bordeaux",
              "Blank municipality keeps only the documented producer fallback; new feeds accept explicit cities")
        GTFSNetworkSelection.shared.merge(["DESCRIPTION-TEST"])
        let otherStops = try await service.tripStopTimes(networkId: "DESCRIPTION-TEST", tripId: "trip/0")
        let otherLayout = try await service.routeStops(networkId: "DESCRIPTION-TEST", routeId: "001/blue")
        for row in [otherStops[0], otherLayout[0]] {
            check(row.stops?.city == nil && row.stops?.stopDesc == " Rennes " && row.stops?.stopDescIsCity == false,
                  "Other feeds must preserve free-form descriptions without interpreting them as cities")
            check(TimetableStopCity.directCity(for: row) == nil && mapping.stop(from: row, order: 1, lastIndex: 0)?.displaySubtitle == nil,
                  "Timeline/RouteMap must not display another feed description as a municipality")
        }
        let oldInfo = try JSONDecoder().decode(StopInfo.self, from: Data(#"{"stopId":"L","stopName":"Gare","stopDesc":"Ville historique"}"#.utf8))
        check(oldInfo.stopDescIsCity == nil, "Legacy stop payload must decode without the optional flag")
        let legacy = StopTimeEntry(stopId: "L", arrivalTime: nil, departureTime: nil, stopSequence: 1, stops: oldInfo)
        check(TimetableStopCity.directCity(for: legacy) == "Ville historique", "Legacy city inference must remain compatible")
        let explicit = StopTimeEntry(stopId: "E", arrivalTime: nil, departureTime: nil, stopSequence: 1,
            stops: StopInfo(stopId: "E", stopName: "Gare", city: "Ville explicite", stopDesc: "Informations voyageurs",
                            stopLat: nil, stopLon: nil, stopDescIsCity: false))
        check(TimetableStopCity.directCity(for: explicit) == "Ville explicite", "Explicit city must retain priority over the description flag")
        let connections = try await service.stopRoutes(networkId: "STAR", stopId: "S/1")
        check(connections.count == 1 && connections[0].routeId == "001/blue", "Stop-to-route mapping failed")

        func batchRequests() -> [URLRequest] { fixtures.recorded.filter { $0.url!.lastPathComponent == "stop-routes-batch" } }
        let c1Stops = (0..<41).map { "C1/stop+\($0)" }
        let beforeC1 = batchRequests().count
        let c1Connections = try await service.stopRoutes(networkId: "STAR", stopIds: c1Stops + [c1Stops[0]])
        check(c1Connections.count == 41 && c1Connections.values.allSatisfy { $0.count == 1 }, "Batch lost stop groups or exact repeated IDs")
        check(batchRequests().count == beforeC1 + 1, "41 C1 stops must require one connection request")
        _ = try await service.stopRoutes(networkId: "STAR", stopIds: c1Stops.reversed())
        check(batchRequests().count == beforeC1 + 1, "Batch results were not cached per stop")
        _ = try await service.stopRoutes(networkId: "STAR", stopIds: [c1Stops[0], "C1/new"])
        let missingItems = URLComponents(url: batchRequests().last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        check(missingItems.filter { $0.name == "stop_id" }.compactMap(\.value) == ["C1/new"], "Overlapping batches must fetch only cache misses")
        let emptyConnections = try await service.stopRoutes(networkId: "STAR", stopId: "BATCH-EMPTY")
        let afterEmpty = batchRequests().count
        let emptyCached = try await service.stopRoutes(networkId: "STAR", stopId: "BATCH-EMPTY")
        check(emptyConnections.isEmpty && emptyCached.isEmpty && batchRequests().count == afterEmpty, "Complete empty groups must be cached")
        let beforeLarge = batchRequests().count
        let largeBatch = try await service.stopRoutes(networkId: "STAR", stopIds: (0..<101).map { "LARGE/\($0)" })
        check(largeBatch.count == 101 && batchRequests().count == beforeLarge + 2, "More than 100 stops must be chunked without dropping stops")
        let longIDs = (0..<4).map { "LONG-\($0)-" + String(repeating: "é/+", count: 190) }
        let beforeLong = batchRequests().count
        let longBatch = try await service.stopRoutes(networkId: "STAR", stopIds: longIDs)
        check(longBatch.count == 4 && batchRequests().count > beforeLong + 1, "Encoded URL budget must split long Unicode IDs")
        check(batchRequests().suffix(from: beforeLong).allSatisfy { $0.url!.absoluteString.utf8.count < 8192 }, "Batched URL exceeded service size bound")
        let beforePages = batchRequests().count
        let pagedConnections = try await service.stopRoutes(networkId: "STAR", stopId: "BATCH-PAGE")
        check(pagedConnections.map(\.routeId) == ["001/blue", "001/red"] && batchRequests().count == beforePages + 2, "Association pagination lost same-number distinct agency routes")
        let secondPage = URLComponents(url: batchRequests().last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        check(secondPage.first { $0.name == "offset" }?.value == "1", "Batch offset must count associations rather than requested groups")
        for invalid in ["BATCH-NO-PROGRESS", "BATCH-DUPLICATE", "BATCH-WRONG-GROUP"] {
            let beforeFailure = batchRequests().count
            for _ in 0..<2 {
                do {
                    _ = try await service.stopRoutes(networkId: "STAR", stopId: invalid)
                    preconditionFailure("Malformed batch was accepted or cached")
                } catch GTFSAppDataError.inconsistentData {}
            }
            check(batchRequests().count >= beforeFailure + 2, "Failed batch became cached empty connections")
        }
        let cancelledConnections = Task { try await service.stopRoutes(networkId: "STAR", stopIds: c1Stops) }
        cancelledConnections.cancel()
        do { _ = try await cancelledConnections.value; preconditionFailure("Cached connection cancellation was swallowed") }
        catch is CancellationError {}

        let shapes = try await service.routeShapes(networkId: "STAR", routeId: "001/blue")
        check(shapes.count == 2 && shapes[0].count == 1 && shapes[1].count == 2, "Shape grouping crossed shape IDs or missed a page")
        check(shapes[1][0].latitude == 48.1 && shapes[1][1].latitude == 48.2, "Shape sequence ordering failed")
        let detailCallsBefore = fixtures.recorded.filter { $0.url!.lastPathComponent == "trip" }.count
        let tripShapes = try await service.tripShapes(networkId: "STAR", tripId: "trip/0")
        check(tripShapes.count == 1 && tripShapes[0].count == 2, "Exact trip shape failed")
        check(fixtures.recorded.filter { $0.url!.lastPathComponent == "trip" }.count == detailCallsBefore, "Trip shape did not reuse versioned details")
        let existingTrip = try await service.lookupTrip(networkId: "STAR", tripId: "trip/0")
        check(existingTrip?.routeId == "001/blue", "Exact trip lookup lost route identity")
        let missingTrip = try await service.lookupTrip(networkId: "STAR", tripId: "MISSING")
        check(missingTrip == nil, "Explicitly missing trip was not represented as no result")
        for id in ["VERSION-GONE", "BROKEN-ENDPOINT"] {
            do {
                _ = try await service.lookupTrip(networkId: "STAR", tripId: id)
                preconditionFailure("Unknown endpoint/version was hidden as a missing trip")
            } catch GTFSAppDataError.unavailableVersion {}
        }

        let catalogue = try await service.stops(networkId: "STAR")
        check(catalogue.count == 3 && catalogue[0].locationType == 1, "Stop catalogue missed a page or location type")
        check(catalogue[1].stopId == "S/1" && catalogue[1].parentStation == "PARENT", "Quay/parent identity was lost")
        let beforeCatalogueCache = fixtures.recorded.count
        _ = try await service.stops(networkId: "STAR")
        check(fixtures.recorded.count == beforeCatalogueCache, "Stop catalogue was not cached")
        let departures = try await service.departures(networkId: "STAR", stopIds: ["S/2", "S/1", "S/1"], serviceDate: "2026-10-05", from: "24:00:00")
        check(departures.map(\.departureTime) == ["25:10:00", "25:30:00", "26:00:00"], "Multi-quay departures missed a page or chronological sort")
        check(departures[0].tripId == departures[1].tripId && departures[0].stopSequence == 0 && departures[1].stopSequence == 2,
              "A repeated stop visit was collapsed by trip ID")
        check(departures[0].routeColor == "123456" && departures[0].tripHeadsign == "Gare", "Departure route metadata lost")
        check(departures.allSatisfy { $0.serviceDate == "2026-10-05" }, "Departure service date was lost")
        let countBeforeDepartureCache = fixtures.recorded.count
        _ = try await service.departures(networkId: "STAR", stopIds: ["S/1", "S/2"], serviceDate: "2026-10-05", from: "24:00:00")
        check(fixtures.recorded.count == countBeforeDepartureCache, "Per-stop version/day/from cache missed identical query")
        let previousDay = try await service.departures(networkId: "STAR", stopIds: ["S/1"], serviceDate: "2026-10-04", from: "24:00:00")
        check(previousDay.count == 2 && previousDay.allSatisfy { $0.serviceDate == "2026-10-04" }, "Previous service day was replaced by civil day/cache")
        check(previousDay[0].tripId == departures[0].tripId && previousDay[0].departureTime == "25:10:00", "Same trip on consecutive service days was altered")
        _ = try await service.departures(networkId: "STAR", stopIds: ["S/1"], serviceDate: "2026-10-04", from: "00:00:00")
        check(fixtures.recorded.count > countBeforeDepartureCache, "A new service day/from reused an incompatible cache entry")

        let requests = fixtures.recorded.filter { $0.url!.pathComponents[3] == "STAR" }
        check(requests.filter { $0.url!.lastPathComponent == "manifest" }.count == 1, "Manifest was fetched again during pinned session")
        for request in requests where request.url!.lastPathComponent != "manifest" {
            check(request.httpMethod == "GET" && request.url!.host == "127.0.0.1", "Adapter touched a write endpoint or non-test server")
            let query = Dictionary(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
            check(query["version"] == "version-1", "A request mixed versions after publication")
            if request.url!.lastPathComponent != "trip" { check(query["limit"] == "1000", "Adapter did not request explicit pages") }
            if request.url!.lastPathComponent == "trips" { check(query["service_date"] == "2026-10-05", "Date picker shifted to another civil day") }
        }

        let beforeSearch = fixtures.recorded.count
        let suggestions = try await service.searchStops(networkId: "STAR", query: "École Rennes")
        check(suggestions.count == 1 && suggestions[0].stopId == "raw:/é?x=%25" && suggestions[0].stopDesc == "Rennes", "Search lost exact stop IDs/cities")
        let searchRequest = fixtures.recorded.last!
        let searchQuery = Dictionary(URLComponents(url: searchRequest.url!, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        check(searchRequest.url!.lastPathComponent == "stop-search" && searchQuery["limit"] == "200" && searchQuery["offset"] == "0" && searchQuery["mode"] == "map", "Search downloaded a catalogue instead of a bounded suggestion page")
        check(fixtures.recorded.count == beforeSearch + 1, "Search followed hasMore and downloaded all suggestions")
        _ = try await service.searchStops(networkId: "STAR", query: "  École Rennes  ")
        check(fixtures.recorded.count == beforeSearch + 1, "Identical search was not cached")
        _ = try await service.searchStops(networkId: "STAR", query: "École Rennes", mode: "name")
        check(fixtures.recorded.count == beforeSearch + 2, "Itinerary search reused incompatible map mode cache")
        let emptySearch = try await service.searchStops(networkId: "STAR", query: " \n ")
        check(emptySearch.isEmpty && fixtures.recorded.count == beforeSearch + 2, "Empty query reached server")
        do { _ = try await service.searchStops(networkId: "STAR", query: String(repeating: "x", count: 257)); preconditionFailure("Long search accepted") }
        catch GTFSAppDataError.rejectedRequest {}

        do {
            _ = try await service.departures(networkId: "STAR", stopIds: ["BAD-DAY"], serviceDate: "2026-10-05", from: "24:00:00")
            preconditionFailure("Departure with wrong service day was accepted")
        } catch GTFSAppDataError.inconsistentData {}

        for route in ["BAD-VERSION", "NO-PROGRESS", "UNAVAILABLE"] {
            do {
                _ = try await service.trips(networkId: "STAR", routeId: route, directionId: nil, date: day)
                preconditionFailure("Invalid response was silently accepted")
            } catch let error as GTFSAppDataError {
                check(error.errorDescription?.isEmpty == false, "Error was not localized")
            }
        }
        let beforeDisabled = fixtures.recorded.count
        do {
            _ = try await service.routes(networkId: "OTHER")
            preconditionFailure("Disabled network made a request")
        } catch GTFSAppDataError.disabled {}
        check(fixtures.recorded.count == beforeDisabled, "Disabled network reached HTTP")
        let cancelled = Task { try await service.routes(networkId: "STAR") }
        cancelled.cancel()
        do { _ = try await cancelled.value; preconditionFailure("Cancellation was swallowed") }
        catch is CancellationError {}
        let cancelledDepartures = Task {
            try await service.departures(networkId: "STAR", stopIds: ["S/1", "S/2"], serviceDate: "2026-10-05")
        }
        cancelledDepartures.cancel()
        do { _ = try await cancelledDepartures.value; preconditionFailure("Departure cancellation was swallowed") }
        catch is CancellationError {}

        check(GTFSAppSource.serviceDateString(on: selectedDay(2026, 10, 5)) == "2026-10-05", "Civil date encoding changed timezone")
        check(GTFSAppSource.dateFromGTFS("25:10:00", on: selectedDay(2026, 10, 4)) == utc("2026-10-04T23:10:00Z"), "25h wrapped onto the wrong day")
        check(GTFSAppSource.dateFromGTFS("00:00:00", on: selectedDay(2026, 3, 29)) == utc("2026-03-28T22:00:00Z"), "Spring DST GTFS origin is not noon minus 12 hours")
        check(GTFSAppSource.dateFromGTFS("25:00:00", on: selectedDay(2026, 3, 29)) == utc("2026-03-29T23:00:00Z"), "Spring DST next-day trip was shifted")
        check(GTFSAppSource.dateFromGTFS("00:00:00", on: selectedDay(2026, 10, 25)) == utc("2026-10-24T23:00:00Z"), "Autumn DST GTFS origin is not noon minus 12 hours")
        check(GTFSAppSource.dateFromGTFS("25:00:00", on: selectedDay(2026, 10, 25)) == utc("2026-10-26T00:00:00Z"), "Autumn DST next-day trip was shifted")
        check(GTFSAppSource.dateFromGTFS("1:02", on: selectedDay(2026, 10, 4)) != nil, "App HH:mm input stopped working")
        for raw in ["-1:00:00", "25:60:00", "25:00:60", "abc", "1::00", "1:02:03:04"] {
            check(GTFSAppSource.dateFromGTFS(raw, on: day) == nil, "Invalid time accepted: \(raw)")
        }
        check(GTFSAppSource.dateFromGTFS("12:00:00", on: day, timeZone: "Not/AZone") == nil, "Unknown feed timezone accepted")
        let civilDay = selectedDay(2026, 10, 8), priorDay = selectedDay(2026, 10, 7)
        let n12 = AvailableTrip(tripId: "IDFM:N12", networkId: "IDFM", routeId: "IDFM:C01420", directionId: 0,
            firstDepartureTime: "25:37:00", lastArrivalTime: "26:30:00", tripHeadsign: "Romainville")
        let night = GTFSCivilServiceDay.trips([n12], serviceDate: priorDay, selectedDate: civilDay,
            dayOffset: -1, timeZone: "Europe/Paris")
        check(night.count == 1 && night[0].gtfsServiceDate == priorDay && night[0].firstDepartureTime == "25:37:00"
            && night[0].civilDepartureMinutes == 97, "N12 retains yesterday's operating day and raw clocks while selecting 01:37")
        check(GTFSCivilServiceDay.trips([n12], serviceDate: civilDay, selectedDate: civilDay,
            dayOffset: 0, timeZone: "Europe/Paris").isEmpty, "Tomorrow at 01:37 is not displayed as tonight's N12")
        let crossing = AvailableTrip(tripId: "same-recurring-trip", networkId: "IDFM", routeId: "IDFM:C01420", directionId: 0,
            firstDepartureTime: "23:45:00", lastArrivalTime: "25:00:00", tripHeadsign: "Terminal")
        let both = GTFSCivilServiceDay.trips([crossing], serviceDate: priorDay, selectedDate: civilDay,
            dayOffset: -1, timeZone: "Europe/Paris") + GTFSCivilServiceDay.trips([crossing], serviceDate: civilDay,
            selectedDate: civilDay, dayOffset: 0, timeZone: "Europe/Paris")
        check(both.count == 2 && Set(both.map(\.tripId)).count == 1 && Set(both.map(\.scheduleIdentity)).count == 2,
              "A recurring trip crossing midnight has two independent dated identities within one civil day")
        let ended = AvailableTrip(tripId: "finished", networkId: "IDFM", routeId: "IDFM:C01420", directionId: 0,
            firstDepartureTime: "22:00:00", lastArrivalTime: "23:59:59", tripHeadsign: "Terminal")
        check(GTFSCivilServiceDay.trips([ended], serviceDate: priorDay, selectedDate: civilDay,
            dayOffset: -1, timeZone: "Europe/Paris").isEmpty, "Yesterday's completed trips do not enter today's list")
        for (date, hours) in [(selectedDay(2026, 3, 29), 23), (selectedDay(2026, 10, 25), 25)] {
            let bounds = GTFSCivilServiceDay.window(on: date, timeZone: "Europe/Paris")!
            check(bounds.upperBound.timeIntervalSince(bounds.lowerBound) == Double(hours * 3600),
                  "Civil window follows the actual \(hours)-hour DST day in the feed timezone")
        }
        let beforeCivil = fixtures.recorded.count
        let civilLoaded = try await service.civilTrips(networkId: "STAR", routeId: "001/blue", directionId: nil, date: civilDay)
        check(civilLoaded.count == 2 && civilLoaded.allSatisfy { $0.gtfsServiceDate.map(GTFSAppSource.serviceDateString) == "2026-10-07" },
              "The real adapter keeps only previous-day 25-hour courses for the selected civil date")
        let requestedDays = Set(fixtures.recorded.dropFirst(beforeCivil).filter { $0.url?.lastPathComponent == "trips" }
            .compactMap { URLComponents(url: $0.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "service_date" }?.value })
        check(requestedDays == ["2026-10-07", "2026-10-08"], "Civil loading uses exactly two dated calendars and no stop lookup")
        let afterCivil = fixtures.recorded.count
        _ = try await service.civilTrips(networkId: "STAR", routeId: "001/blue", directionId: nil, date: civilDay)
        check(fixtures.recorded.count == afterCivil, "Civil loading reuses both immutable calendar caches")
        let exactCalendar = try await service.trips(networkId: "STAR", routeId: "001/blue", directionId: nil, date: civilDay)
        check(exactCalendar.count == 2 && exactCalendar.allSatisfy { $0.gtfsServiceDate == nil },
              "Exact operating-day calendar semantics remain unchanged for realtime validation")
        // A publication is adopted only through the authoritative registry.
        await service.applyPublishedNetworks(["STAR", "IDFM"].map { GTFSPublishedNetwork(networkId: $0, name: $0, version: "version-2", generatedAt: "2026-10-05T12:00:00Z", timezone: "Europe/Paris", counts: [:], serviceStart: nil, serviceEnd: nil) })
        let movedMetroStops = try await service.tripStopTimes(networkId: "IDFM", tripId: "IDFM:trip-city")
        let movedMetroMap = try await service.networkMapData(networkId: "IDFM")
        check(movedMetroStops.first?.stops?.city == "Vincennes" && movedMetroMap.stops.first?.city == "Vincennes", "A new snapshot cannot reuse the former municipality for a moved stop")
        let movedMetroRoutes = try await service.routes(networkId: "IDFM")
        check(movedMetroRoutes[0].agencyName == "RATP actualisé" && movedMetroRoutes[0].agencyId == "IDFM:Operator_100",
              "A new snapshot must refresh an agency name while keeping its exact GTFS identity")
        let beforeUpdatedAgencyCache = fixtures.recorded.count
        _ = try await service.routes(networkId: "IDFM")
        check(fixtures.recorded.count == beforeUpdatedAgencyCache, "The updated agency catalogue is also cached by version")
        check(fixtures.recorded.filter { $0.url?.lastPathComponent == "agencies" }.allSatisfy { $0.url?.path.contains("/IDFM/agencies") == true },
              "Operator-name hydration must not add requests on other networks")
        let updated = try await service.manifest(networkId: "STAR")
        check(updated.version == "version-2", "Publication did not replace the pinned manifest")
        let cacheBeforeNewVersion = fixtures.recorded.count
        _ = try await service.routes(networkId: "STAR")
        check(fixtures.recorded.count > cacheBeforeNewVersion, "New publication reused obsolete route cache")
        let beforeNewConnections = batchRequests().count
        _ = try await service.stopRoutes(networkId: "STAR", stopIds: c1Stops)
        check(batchRequests().count == beforeNewConnections + 1, "New publication reused obsolete per-stop connections")
        let beforeNewSearch = fixtures.recorded.count
        _ = try await service.searchStops(networkId: "STAR", query: "École Rennes")
        check(fixtures.recorded.count == beforeNewSearch + 1, "New publication reused obsolete search suggestions")
        let registry = GTFSNetworkRegistry(client: client)
        async let first = registry.refresh(force: true)
        async let second = registry.refresh(force: true)
        _ = try await (first, second)
        check(GTFSAppSource.isEnabled(networkId: "NEW-REGISTRY-TEST"), "Newly activated network did not route to the API")
        fixtures.registryState(enabled: false)
        _ = try await registry.refresh(force: true)
        check(GTFSAppSource.isEnabled(networkId: "NEW-REGISTRY-TEST"), "Disabling a network revived SQL schedules")
        fixtures.registryState(offline: true)
        let coldRegistry = GTFSNetworkRegistry(client: client)
        do {
            _ = try await coldRegistry.resolve(networkId: "UNKNOWN-" + UUID().uuidString)
            preconditionFailure("Unknown source silently chose SQL during registry outage")
        } catch {}
        let stillManaged = try await coldRegistry.resolve(networkId: "NEW-REGISTRY-TEST")
        check(stillManaged, "Known managed network reverted during outage")

        print("GTFSAppDataService: mapping, complete pagination, pinned caches, stop catalogue, multi-quay service days, exact IDs, shapes, cancellation and civil-day/DST dates passed (\(TimeZone.current.identifier)).")
    }
}

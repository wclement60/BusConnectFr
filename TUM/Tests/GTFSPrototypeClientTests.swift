import Foundation

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

private func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw TestFailure(description: message) }
}

private struct Stub: Sendable {
    var status = 200
    var headers: [String: String] = ["Content-Type": "application/json"]
    var body: Data
    var neverFinish = false
    init(_ json: String, status: Int = 200) {
        self.status = status
        body = Data(json.utf8)
    }
}

private final class StubState: @unchecked Sendable {
    private let lock = NSLock()
    private var stubs: [Stub] = []
    private var requests: [URLRequest] = []
    private var stopped = 0

    func enqueue(_ stub: Stub) { lock.withLock { stubs.append(stub) } }
    func next(_ request: URLRequest) -> Stub? {
        lock.withLock {
            requests.append(request)
            return stubs.isEmpty ? nil : stubs.removeFirst()
        }
    }
    func stop() { lock.withLock { stopped += 1 } }
    var requestCount: Int { lock.withLock { requests.count } }
    var stopCount: Int { lock.withLock { stopped } }
    var lastRequest: URLRequest? { lock.withLock { requests.last } }
}

private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    static let state = StubState()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let stub = Self.state.next(request), let url = request.url else {
            client?.urlProtocol(self, didFailWithError: TestFailure(description: "Unexpected network request"))
            return
        }
        if stub.neverFinish { return }
        let response = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: stub.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { Self.state.stop() }
}

@main
private enum GTFSPrototypeClientTests {
    static let state = MockURLProtocol.state
    static let version = String(repeating: "a", count: 64)
    static let tripID = "raw:a/7?x=1#é%2F"

    static func expectError(_ expected: GTFSPrototypeError, _ operation: @Sendable () async throws -> Void) async throws {
        do {
            try await operation()
            throw TestFailure(description: "Expected \(expected)")
        } catch let error as GTFSPrototypeError {
            try check(error == expected, "Wrong error: \(error), expected \(expected)")
        }
    }

    static func list(_ items: String, network: String = "STAR", version: String = version, hasMore: Bool = false) -> String {
        #"{"networkId":"\#(network)","version":"\#(version)","items":\#(items),"hasMore":\#(hasMore)}"#
    }

    static func query() -> [String: String] {
        let components = URLComponents(url: state.lastRequest!.url!, resolvingAgainstBaseURL: false)!
        return Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = try GTFSPrototypeClient(baseURL: URL(string: "http://127.0.0.1:9999/prototype/")!, session: session)

        let manifestJSON = #"{"schemaVersion":1,"version":"\#(version)","networkId":"STAR","generatedAt":"2026-10-04T12:00:00Z","timezone":"Europe/Paris","counts":{"routes":2,"stop_times":6},"serviceStart":"2026-10-01","serviceEnd":"2026-12-31"}"#
        state.enqueue(Stub(manifestJSON))
        let manifest = try await client.manifest(networkId: "STAR")
        try check(manifest.timezone == "Europe/Paris" && manifest.counts["stop_times"] == 6, "Manifest fields lost")
        try check(state.lastRequest?.url?.path == "/prototype/v1/networks/STAR/manifest", "API base prefix was not preserved")
        try check(state.lastRequest?.timeoutInterval == 20, "Request timeout missing")

        state.enqueue(Stub(#"{"schemaVersion":1,"networks":[],"managedNetworkIds":[],"networkStatuses":[]}"#))
        _ = try await client.networks()
        try check(query()["idfm_static"] == "1", "Client must explicitly opt in to IDFM static GTFS")

        state.enqueue(Stub(list(#"[{"route_id":"001/blue","agency_id":"001","route_short_name":"1","route_type":"3"}]"#, hasMore: true)))
        let routes = try await client.routes(networkId: "STAR", limit: 50, offset: 100, version: version)
        try check(routes.items[0].routeId == "001/blue" && routes.items[0].agencyId == "001", "GTFS identifiers were normalized")
        try check(routes.items[0].routeType == 3 && query()["version"] == version, "Route type/version pin missing")
        try check(routes.hasMore == true && query()["limit"] == "50" && query()["offset"] == "100", "Routes pagination lost")
        try check(routes.items[0].routeDisplayName == nil, "An older server without a presentation label must remain compatible")

        let labeledRoute = #"[{"route_id":"IDFM:C01371","agency_id":"IDFM:Operator_100","route_short_name":"1","route_long_name":"1","route_display_name":"Château de Vincennes ↔ La Défense","route_type":1}]"#
        state.enqueue(Stub(list(labeledRoute, network: "IDFM")))
        let labeledRoutes = try await client.routes(networkId: "IDFM", version: version)
        try check(labeledRoutes.items[0].routeDisplayName == "Château de Vincennes ↔ La Défense" && labeledRoutes.items[0].routeLongName == "1",
                  "Presentation enrichment must preserve the original GTFS long name in the transport model")
        let nullLabel = try JSONDecoder().decode(GTFSPrototypeRoute.self, from: Data(#"{"route_id":"legacy","route_display_name":null}"#.utf8))
        try check(nullLabel.routeDisplayName == nil, "An explicit null presentation label must remain compatible")

        state.enqueue(Stub(list(#"[{"stop_id":"A/B","stop_name":"République","stop_city":"Rennes","stop_lat":"48.109","stop_lon":-1.678,"location_type":"0"}]"#, hasMore: true)))
        let stops = try await client.stops(networkId: "STAR", query: "Rép + / & #", limit: 2, offset: 3, version: version)
        try check(stops.items[0].stopLat == 48.109 && stops.hasMore == true, "Stops decoding/pagination failed")
        try check(stops.items[0].stopCity == "Rennes", "Published stop municipality was lost")
        for payload in [#"{"stop_id":"old"}"#, #"{"stop_id":"old","stop_city":null}"#] {
            let legacyStop = try JSONDecoder().decode(GTFSPrototypeStop.self, from: Data(payload.utf8))
            let legacyTime = try JSONDecoder().decode(GTFSPrototypeStopTime.self, from: Data(payload.utf8))
            try check(legacyStop.stopCity == nil && legacyTime.stopCity == nil, "Older/null municipality fields must remain compatible")
        }
        let stopTimeCity = try JSONDecoder().decode(GTFSPrototypeStopTime.self, from: Data(#"{"stop_id":"IDFM:monomodalStopPlace:4321","stop_city":"Paris"}"#.utf8))
        try check(stopTimeCity.stopCity == "Paris", "Trip visits must decode the published municipality")
        try check(query()["query"] == "Rép + / & #" && query()["offset"] == "3", "Search query was altered")
        try check(state.lastRequest!.url!.absoluteString.contains("%2B"), "Literal plus would become a space in Node URLSearchParams")

        let departure = #"[{"trip_id":"raw:a/7","route_id":"001","stop_id":"A/B","departure_time":"25:10:00","arrival_time":"25:09:00","stop_sequence":"2","service_date":"2026-10-25","direction_id":"1","route_type":3}]"#
        state.enqueue(Stub(list(departure, hasMore: true)))
        let departures = try await client.departures(networkId: "STAR", stopId: "A/B", serviceDate: "2026-10-25", from: "24:30:00", limit: 30, offset: 60, version: version)
        try check(departures.items[0].departureTime == "25:10:00", "Overnight GTFS time was altered")
        try check(departures.items[0].serviceDate == "2026-10-25", "Service date shifted around DST")
        try check(query()["service_date"] == "2026-10-25" && query()["from"] == "24:30:00" && query()["stop_id"] == "A/B", "Departure parameters changed")
        try check(departures.hasMore == true && query()["limit"] == "30" && query()["offset"] == "60", "Departures pagination lost")

        for (display, expected) in [("null", "EADO"), ("\"Aéroport Charles de Gaulle 2\"", "Aéroport Charles de Gaulle 2"), ("\"\"", "")] {
            let tripJSON = #"{"trip_id":"raw:/mission","route_id":"IDFM:C01743","service_id":"WK","trip_headsign":"EADO","trip_short_name":"EADO","trip_display_headsign":\#(display)}"#
            let decoded = try JSONDecoder().decode(GTFSPrototypeTrip.self, from: Data(tripJSON.utf8))
            try check(decoded.displayHeadsign == expected && decoded.tripHeadsign == "EADO" && decoded.tripShortName == "EADO" && decoded.tripId == "raw:/mission",
                      "Destination presentation must not rewrite raw mission or identity; empty explicitly suppresses an unknown mission")
            try check(decoded.matchesHeadsign("eado"), "Previously saved mission labels remain matchable")
            if !expected.isEmpty { try check(decoded.matchesHeadsign(expected), "Displayed destinations remain matchable") }
            try check(!decoded.matchesHeadsign("Other branch") && !decoded.matchesHeadsign(" "), "Unrelated or empty destination must not match a candidate")
            let departureJSON = #"{"trip_id":"raw:/mission","route_id":"IDFM:C01743","stop_id":"raw:stop","departure_time":"25:10:00","trip_headsign":"EADO","trip_display_headsign":\#(display)}"#
            let decodedDeparture = try JSONDecoder().decode(GTFSPrototypeDeparture.self, from: Data(departureJSON.utf8))
            try check(decodedDeparture.displayHeadsign == expected && decodedDeparture.tripHeadsign == "EADO" && decodedDeparture.departureTime == "25:10:00",
                      "Departure destination and identity must remain independent")
        }
        for (display, expected) in [("null", ["EADO", "EAGE"]), (#"["Aéroport Charles de Gaulle 2"]"#, ["Aéroport Charles de Gaulle 2"]), ("[]", [])] {
            let json = #"{"direction_id":0,"terminus_names":["EADO","EAGE"],"display_terminus_names":\#(display)}"#
            let decoded = try JSONDecoder().decode(GTFSPrototypeDirection.self, from: Data(json.utf8))
            try check(decoded.directionId == 0 && decoded.terminusNames == ["EADO", "EAGE"] && decoded.displayedTermini == expected,
                      "Directions must use destination labels without rewriting raw missions or direction IDs")
        }

        let trip = #"{"trip_id":"\#(tripID)","route_id":"001","service_id":"WK","direction_id":0,"first_departure_time":"25:10:00"}"#
        state.enqueue(Stub(list("[" + trip + "]", hasMore: true)))
        let trips = try await client.trips(networkId: "STAR", routeId: "001", serviceDate: "2026-10-25", directionId: 0, limit: 1000, offset: 10_000_000, version: version)
        try check(trips.items[0].tripId == tripID && trips.items[0].firstDepartureTime == "25:10:00", "Trip identity/time changed")
        try check(query()["direction_id"] == "0" && query()["route_id"] == "001", "Trip query incorrect")
        try check(trips.hasMore == true && query()["limit"] == "1000" && query()["offset"] == "10000000", "Trips pagination lost")

        state.enqueue(Stub(#"{"networkId":"STAR","version":"\#(version)","trip":\#(trip),"stopTimes":[{"stop_id":"A/B","departure_time":"25:10:00","stop_sequence":2,"stop_name":"République","stop_desc":" Rennes ","stop_lat":48.109,"stop_lon":"-1.678"}]}"#))
        let detail = try await client.tripDetails(networkId: "STAR", tripId: tripID, version: version)
        try check(detail.trip.tripId == tripID && detail.stopTimes[0].stopName == "République", "Trip detail decode failed")
        try check(detail.stopTimes[0].stopDesc == " Rennes ", "Trip description was lost or normalized by transport")
        let oldDetail = try JSONDecoder().decode(GTFSPrototypeStopTime.self,
            from: Data(#"{"stop_id":"old-server","stop_name":"Gare"}"#.utf8))
        try check(oldDetail.stopDesc == nil, "Older API without stop_desc must remain compatible")
        let path = URLComponents(url: state.lastRequest!.url!, resolvingAgainstBaseURL: false)!.percentEncodedPath
        try check(path == "/prototype/v1/networks/STAR/trip", "Trip ID changed the endpoint path: \(path)")
        try check(query().count == 2 && query()["version"] == version && query()["trip_id"] == tripID, "Trip ID or pin changed in query")
        try check(state.lastRequest!.url!.fragment == nil, "Trip ID escaped into fragment")

        for dotID in [".", ".."] {
            let dotTrip = #"{"trip_id":"\#(dotID)","route_id":"001","service_id":"WK"}"#
            state.enqueue(Stub(#"{"networkId":"STAR","version":"\#(version)","trip":\#(dotTrip),"stopTimes":[]}"#))
            let dotDetail = try await client.tripDetails(networkId: "STAR", tripId: dotID, version: version)
            try check(dotDetail.trip.tripId == dotID && query()["trip_id"] == dotID, "Dot trip ID was normalized")
            try check(state.lastRequest!.url!.path == "/prototype/v1/networks/STAR/trip", "Dot trip ID changed path hierarchy")
        }

        let itineraryJSON = #"{"networkId":"STAR","version":"\#(version)","generatedAt":"2026-10-05T00:00:00Z","windowSeconds":21600,"items":[{"segments":[{"trip_id":"\#(tripID)","route_id":"R","service_date":"2026-10-05","from_stop_id":"A/B","to_stop_id":"C+2","departure_time":"25:10:00","arrival_time":"25:20:00","from_sequence":0,"to_sequence":2}],"transfers":[]}]}"#
        state.enqueue(Stub(itineraryJSON))
        let journeys = try await client.itineraries(networkId: "STAR", originStopIds: ["A/B", "P+1"], destinationStopIds: ["C+2"],
            serviceDate: "2026-10-05", from: "24:00:00", version: version)
        try check(journeys.items[0].segments[0].tripId == tripID && journeys.items[0].segments[0].fromSequence == 0, "Itinerary raw trip identity/zero stop sequence changed")
        try check(journeys.items[0].segments[0].serviceDate == "2026-10-05", "Itinerary service day was lost")
        let itineraryQuery = URLComponents(url: state.lastRequest!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        try check(itineraryQuery.filter { $0.name == "origin_stop_id" }.compactMap(\.value) == ["A/B", "P+1"], "Repeated origin stop IDs were not preserved")
        try check(itineraryQuery.first { $0.name == "version" }?.value == version, "Itinerary version is not pinned")
        state.enqueue(Stub(itineraryJSON.replacingOccurrences(of: "\"networkId\":\"STAR\"", with: "\"networkId\":\"OTHER\"")))
        try await expectError(.networkMismatch(expected: "STAR", actual: "OTHER")) {
            _ = try await client.itineraries(networkId: "STAR", originStopIds: ["A/B"], destinationStopIds: ["C+2"], serviceDate: "2026-10-05", from: "24:00:00", version: version)
        }
        state.enqueue(Stub(itineraryJSON.replacingOccurrences(of: "\"service_date\":\"2026-10-05\"", with: "\"service_date\":\"2026-10-06\"")))
        try await expectError(.invalidJSON) {
            _ = try await client.itineraries(networkId: "STAR", originStopIds: ["A/B"], destinationStopIds: ["C+2"], serviceDate: "2026-10-05", from: "24:00:00", version: version)
        }
        state.enqueue(Stub(#"{"error":{"code":"search_too_large","message":"Search exceeds limit"}}"#, status: 422))
        try await expectError(.http(status: 422, code: "search_too_large", message: "Search exceeds limit")) {
            _ = try await client.itineraries(networkId: "STAR", originStopIds: ["A/B"], destinationStopIds: ["C+2"], serviceDate: "2026-10-05", from: "24:00:00", version: version)
        }

        state.enqueue(Stub(list("[]", network: "STAR/metro")))
        _ = try await client.routes(networkId: "STAR/metro")
        let networkPath = URLComponents(url: state.lastRequest!.url!, resolvingAgainstBaseURL: false)!.percentEncodedPath
        try check(networkPath.contains("/STAR%2Fmetro/routes"), "Network ID slash became a path separator")

        state.enqueue(Stub(list("[]", network: "OTHER")))
        try await expectError(.networkMismatch(expected: "STAR", actual: "OTHER")) { _ = try await client.routes(networkId: "STAR") }
        state.enqueue(Stub(list("[]", version: "wrong")))
        try await expectError(.versionMismatch(expected: version, actual: "wrong")) { _ = try await client.routes(networkId: "STAR", version: version) }
        state.enqueue(Stub(list("[]", version: "")))
        try await expectError(.missingVersion) { _ = try await client.routes(networkId: "STAR") }
        state.enqueue(Stub(manifestJSON.replacingOccurrences(of: "\"schemaVersion\":1", with: "\"schemaVersion\":2")))
        try await expectError(.unsupportedSchema(2)) { _ = try await client.manifest(networkId: "STAR") }
        state.enqueue(Stub("not JSON"))
        try await expectError(.invalidJSON) { _ = try await client.routes(networkId: "STAR") }
        state.enqueue(Stub(list(#"[{"route_id":123}]"#)))
        try await expectError(.invalidJSON) { _ = try await client.routes(networkId: "STAR") }
        state.enqueue(Stub(#"{"error":{"code":"version_not_found","message":"Unknown dataset version"}}"#, status: 404))
        try await expectError(.http(status: 404, code: "version_not_found", message: "Unknown dataset version")) {
            _ = try await client.routes(networkId: "STAR", version: "missing")
        }
        state.enqueue(Stub("temporary failure", status: 503))
        try await expectError(.http(status: 503, code: nil, message: nil)) { _ = try await client.routes(networkId: "STAR") }

        let countBeforeInvalid = state.requestCount
        try await expectError(.invalidParameter("stopIds")) {
            _ = try await client.stopRoutesBatch(networkId: "STAR", stopIds: [], version: version)
        }
        try await expectError(.invalidParameter("stopIds")) {
            _ = try await client.stopRoutesBatch(networkId: "STAR", stopIds: Array(repeating: "x", count: 101), version: version)
        }
        try await expectError(.invalidParameter("serviceDate (YYYY-MM-DD)")) {
            _ = try await client.trips(networkId: "STAR", routeId: "001", serviceDate: "25/10/2026")
        }
        try await expectError(.invalidParameter("pagination")) { _ = try await client.stops(networkId: "STAR", limit: 0) }
        try await expectError(.invalidParameter("pagination")) { _ = try await client.routes(networkId: "STAR", limit: 1001) }
        try await expectError(.invalidParameter("pagination")) { _ = try await client.stops(networkId: "STAR", offset: -1) }
        try await expectError(.invalidParameter("pagination")) {
            _ = try await client.departures(networkId: "STAR", stopId: "A/B", serviceDate: "2026-10-25", offset: 10_000_001)
        }
        try await expectError(.invalidParameter("pagination")) {
            _ = try await client.trips(networkId: "STAR", routeId: "001", serviceDate: "2026-10-25", limit: 0)
        }
        try await expectError(.invalidParameter("directionId (0 or 1)")) {
            _ = try await client.trips(networkId: "STAR", routeId: "001", serviceDate: "2026-10-25", directionId: 2)
        }
        try check(state.requestCount == countBeforeInvalid, "Invalid parameters made an HTTP request")

        state.enqueue(Stub(list(#"[{"stop_id":"A/B","routes":[{"route_id":"C1","route_short_name":"C1"}]},{"stop_id":"+é","routes":[]}]"#, hasMore: true)))
        let grouped = try await client.stopRoutesBatch(networkId: "STAR", stopIds: ["A/B", "+é", "A/B"], limit: 1, offset: 20, version: version)
        try check(grouped.items.count == 2 && grouped.hasMore == true, "Batched stop groups/pagination lost")
        let batchQuery = URLComponents(url: state.lastRequest!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        try check(batchQuery.filter { $0.name == "stop_id" }.compactMap(\.value) == ["+é", "A/B"], "Batch IDs not canonical/exact")
        try check(state.lastRequest!.url!.absoluteString.contains("%2B"), "Batch plus escaping lost")
        try check(batchQuery.first { $0.name == "offset" }?.value == "20", "Association offset lost")
        for invalid in [
            list(#"[{"stop_id":"wrong","routes":[]}]"#),
            list(#"[{"stop_id":"A","routes":[]},{"stop_id":"A","routes":[]}]"#),
            list(#"[{"stop_id":"A","routes":[{"route_id":"1"},{"route_id":"1"}]}]"#),
            list(#"[{"stop_id":"A","routes":[{"route_id":"1"},{"route_id":"2"}]}]"#)
        ] {
            state.enqueue(Stub(invalid))
            try await expectError(.invalidJSON) {
                _ = try await client.stopRoutesBatch(networkId: "STAR", stopIds: ["A"], limit: 1, version: version)
            }
        }

        let boundsJSON = #"{"networkId":"STAR","version":"\#(version)","count":2,"minLat":48,"maxLat":49,"minLon":-2,"maxLon":-1,"centerLat":48.5,"centerLon":-1.5}"#
        state.enqueue(Stub(boundsJSON))
        let bounds = try await client.stopBounds(networkId: "STAR", version: version)
        try check(bounds.count == 2 && bounds.centerLat == 48.5, "Bounds aggregate changed")
        try check(state.lastRequest!.url!.path.hasSuffix("/stop-bounds"), "Bounds endpoint incorrect")
        state.enqueue(Stub(#"{"networkId":"STAR","version":"\#(version)","count":0}"#))
        let emptyBounds = try await client.stopBounds(networkId: "STAR", version: version)
        try check(emptyBounds.minLat == nil, "Empty bounds invented coordinates")
        for invalid in [boundsJSON.replacingOccurrences(of: "\"count\":2", with: "\"count\":-1"),
                        boundsJSON.replacingOccurrences(of: "\"count\":2", with: "\"count\":0"),
                        boundsJSON.replacingOccurrences(of: "\"minLat\":48", with: "\"minLat\":50"),
                        boundsJSON.replacingOccurrences(of: "\"centerLat\":48.5", with: "\"centerLat\":90") ] {
            state.enqueue(Stub(invalid))
            try await expectError(.invalidJSON) { _ = try await client.stopBounds(networkId: "STAR", version: version) }
        }
        state.enqueue(Stub(list(#"[{"stop_id":"A/1","stop_name":"République","stop_desc":"Rennes","stop_lat":48.1,"stop_lon":-1.6}]"#, hasMore: true)))
        let suggestions = try await client.stopSearch(networkId: "STAR", query: "  Rép + Rennes  ", mode: "map", limit: 200, version: version)
        try check(suggestions.items[0].stopDesc == "Rennes" && suggestions.hasMore == true, "Bounded search fields lost")
        try check(query()["query"] == "Rép + Rennes" && query()["mode"] == "map", "Search query/mode changed")
        let beforeInvalidSearch = state.requestCount
        try await expectError(.invalidParameter("stopSearch")) {
            _ = try await client.stopSearch(networkId: "STAR", query: "x", limit: 201, version: version)
        }
        try await expectError(.invalidParameter("stopSearch")) {
            _ = try await client.stopSearch(networkId: "STAR", query: "x", mode: "other", version: version)
        }
        try await expectError(.invalidParameter("stopSearch")) {
            _ = try await client.stopSearch(networkId: "STAR", query: String(repeating: "x", count: 257), version: version)
        }
        try check(state.requestCount == beforeInvalidSearch, "Invalid search sent a request")
        do {
            _ = try GTFSPrototypeClient(baseURL: URL(string: "file:///tmp/data")!)
            throw TestFailure(description: "Non-HTTP URL accepted")
        } catch GTFSPrototypeError.invalidBaseURL {}

        var oversizedHeader = Stub("{}")
        oversizedHeader.headers["Content-Length"] = String(GTFSPrototypeClient.maximumResponseBytes + 1)
        state.enqueue(oversizedHeader)
        try await expectError(.responseTooLarge(maximumBytes: GTFSPrototypeClient.maximumResponseBytes)) { _ = try await client.routes(networkId: "STAR") }
        var oversizedBody = Stub("")
        oversizedBody.body = Data(repeating: 32, count: GTFSPrototypeClient.maximumResponseBytes + 1)
        state.enqueue(oversizedBody)
        try await expectError(.responseTooLarge(maximumBytes: GTFSPrototypeClient.maximumResponseBytes)) { _ = try await client.routes(networkId: "STAR") }

        let started = state.requestCount
        let stopped = state.stopCount
        var hanging = Stub("")
        hanging.neverFinish = true
        state.enqueue(hanging)
        let task = Task { try await client.routes(networkId: "STAR") }
        for _ in 0..<200 {
            if state.requestCount > started { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try check(state.requestCount > started, "Cancellation test never started")
        task.cancel()
        do {
            _ = try await task.value
            throw TestFailure(description: "Cancelled request succeeded")
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {}
        // A cancelled waiter returns immediately; URLSession delivers its
        // underlying cancellation callback asynchronously on a separate queue.
        for _ in 0..<200 {
            if state.stopCount > stopped { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try check(state.stopCount > stopped, "Cancellation did not stop the URL request")

        print("GTFSPrototypeClient: 6 endpoints, pagination, IDs, overnight/DST dates, pins, validation, bounded responses and cancellation passed.")
    }
}

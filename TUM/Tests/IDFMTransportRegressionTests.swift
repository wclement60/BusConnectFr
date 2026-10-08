import Foundation

// Compile the real API provider without UI, Supabase, or a device simulator.
struct BusNetwork: Hashable {
    let networkId: String
    let networkName: String
    let networkDescription: String?
    let region: String?
    let logoUrl: String?
    var agencyName = "Inconnu"
    var networkType: String?
}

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
}

struct CitywaySDHResolvedLine: Sendable {
    let lineId: Int
    let baseURL: String
    let networkId: String
    let routeId: String
    let lineNumber: String?
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_790_000_000)

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func advance(_ interval: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        value = value.addingTimeInterval(interval)
    }
}

private actor Transport {
    var body: Data
    var offline = false
    var httpStatus = 200
    var delay: UInt64 = 0
    var requests: [URLRequest] = []

    init(_ body: Data) { self.body = body }
    func configure(body: Data? = nil, offline: Bool = false, httpStatus: Int = 200, delay: UInt64 = 0) {
        if let body { self.body = body }
        self.offline = offline
        self.httpStatus = httpStatus
        self.delay = delay
    }

    func load(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        if offline { throw URLError(.notConnectedToInternet) }
        return (body, HTTPURLResponse(url: request.url!, statusCode: httpStatus,
                                     httpVersion: nil, headerFields: nil)!)
    }
}

private actor SeedTransport {
    let catalogue: Data
    let details: Data
    let failCatalogue: Bool
    let failDetails: Bool
    var requests: [URLRequest] = []

    init(catalogue: Data, details: Data, failCatalogue: Bool = false, failDetails: Bool = false) {
        self.catalogue = catalogue
        self.details = details
        self.failCatalogue = failCatalogue
        self.failDetails = failDetails
    }

    func load(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let isDetails = request.url!.path.contains("GetLinesDetails")
        if isDetails {
            try await Task.sleep(nanoseconds: 20_000_000)
            if failDetails { throw URLError(.notConnectedToInternet) }
        } else if failCatalogue {
            throw URLError(.timedOut)
        }
        return (isDetails ? details : catalogue,
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

private actor StopDetailsTransport {
    var requests: [URLRequest] = []
    var active = 0
    var maximumActive = 0
    func load(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        active += 1
        maximumActive = max(maximumActive, active)
        defer { active -= 1 }
        try await Task.sleep(nanoseconds: 5_000_000)
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
        let ids = query.first { $0.name == "StopIds" }!.value!.split(separator: "|").compactMap { Int($0) }
        let stops = ids.map { id -> [String: Any] in
            ["Id": id, "Code": "IDFM:\(id)", "OperatorId": 47, "Name": "Arrêt \(id)", "Locality": ["Name": "Paris"]]
        }
        return (payload(stops), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

private func line(_ code: String, id: Int, number: String, mode: Int, network: String,
                  published: Bool = true, deleted: Bool = false,
                  name: String? = nil, directions: [[String: Any]] = []) -> [String: Any] {
    ["Id": id, "Code": code, "Number": number, "Name": name ?? number,
     "Color": "FFCC00", "TextColor": "000000", "TransportMode": mode,
     "Network": ["Name": network], "IsPublished": published, "IsDeleted": deleted,
     "LineDirections": directions]
}

private func payload(_ lines: [[String: Any]], status: Int = 200) -> Data {
    try! JSONSerialization.data(withJSONObject: ["Data": lines, "StatusCode": status])
}

private func fixture(metroId: Int = 101) -> Data {
    payload([
        line("IDFM:Cbus1", id: 201, number: "1", mode: 0, network: "Mantois"),
        line("IDFM:Cbus2", id: 202, number: "1", mode: 0, network: "RATP"),
        line("IDFM:Cmetro10", id: 110, number: "10", mode: 3, network: "RATP"),
        line("IDFM:Cmetro1", id: metroId, number: "1", mode: 3, network: "RATP", directions: [
            ["Direction": 1, "Name": "Château de Vincennes"], ["Direction": 2, "Name": "La Défense"]
        ]),
        line("IDFM:Cmetro2", id: 102, number: "2", mode: 3, network: "RATP"),
        line("IDFM:CrerA", id: 301, number: "A", mode: 4, network: "RER"),
        line("IDFM:CtrainH", id: 401, number: "H", mode: 4, network: "Transilien"),
        line("IDFM:Ctram1", id: 501, number: "T1", mode: 2, network: "RATP"),
        line("IDFM:Cter", id: 601, number: "TER", mode: 4, network: "TER"),
        line("IDFM:Cfun", id: 701, number: "FUN", mode: 21, network: "RATP"),
        line("IDFM:Cfuture", id: 801, number: "NEW", mode: 99, network: "Future"),
        line("IDFM:Chidden", id: 901, number: "9", mode: 0, network: "RATP", published: false),
        line("IDFM:Cdeleted", id: 902, number: "9", mode: 0, network: "RATP", deleted: true),
        line("OTHER:wrong", id: 903, number: "1", mode: 3, network: "RATP"),
        line("", id: 904, number: "1", mode: 0, network: "RATP"),
        line("IDFM:Cconflict", id: 905, number: "1", mode: 0, network: "RATP"),
        line("IDFM:Cconflict", id: 906, number: "1", mode: 0, network: "RATP"),
        line("IDFM:Cconflict", id: 907, number: "1", mode: 0, network: "RATP")
    ])
}

private func stopHourNormalizationChecks() throws -> Int {
    var checks = 0
    func require(_ condition: Bool, _ message: String) {
        precondition(condition, message)
        checks += 1
    }
    func serialized(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
    }
    func hours(_ row: [String: Any]) -> [[String: Any]] { row["hours"] as? [[String: Any]] ?? [] }
    func journey(_ hour: [String: Any]) -> Int? {
        (hour["destination"] as? [String: Any])?["vehicleJourneyId"] as? Int
    }
    func passage(_ rows: [[String: Any]], stopId: Int, journeyId: Int) -> [String: Any]? {
        let row = rows.first { ($0["stop"] as? [String: Any])?["id"] as? Int == stopId }
        return row.flatMap { hours($0).first { journey($0) == journeyId } }
    }

    let fixtureURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/cityway-idfm-metro4-2026-09-27-direction2-sample.json")
    let payload = try JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as! [String: Any]
    let raw = payload["stopHours"] as! [[String: Any]]
    let normalized = IDFMStopHours.normalized(raw)
    require(raw.count == 56 && normalized.count == 29, "The real metro 4 grid has 29 station visits, not 56 arrival/departure rows")
    require(Set(raw.flatMap(hours).compactMap(journey)) == Set(normalized.flatMap(hours).compactMap(journey)),
            "Keep all three fixture journeys while collapsing only duplicate station events")
    require(Set(normalized.flatMap(hours).compactMap(journey)).count == payload["totalVehicleJourneys"] as? Int,
            "Normalization preserves the API's published journey total")
    let simplon = passage(normalized, stopId: 32149, journeyId: 126604017)!
    require(simplon["dateTime"] as? String == "2026-09-27T09:38:00"
            && simplon["arrivalDateTime"] as? String == "2026-09-27T09:37:00",
            "The screenshot journey has one Simplon stop: arrival 09:37, departure 09:38")
    let marcadet = passage(normalized, stopId: 51605, journeyId: 126604017)!
    require(marcadet["dateTime"] as? String == "2026-09-27T09:39:00"
            && marcadet["arrivalDateTime"] as? String == "2026-09-27T09:38:00",
            "Retain Marcadet's arrival and departure rather than dropping one time")
    require(normalized[1]["order"] as? Int == 2, "Use the first order as the stable station occurrence key")
    let sparse = passage(normalized, stopId: 32149, journeyId: 126603880)!
    require(sparse["dateTime"] as? String == "2026-09-27T11:30:00"
            && sparse["arrivalDateTime"] as? String == "2026-09-27T11:30:00",
            "A journey absent from the arrival row keeps its own sole published passage")
    require(try serialized(normalized.first!) == serialized(raw.first!)
            && serialized(normalized.last!) == serialized(raw.last!), "Singleton origin and terminus rows remain untouched")
    require(try serialized(IDFMStopHours.normalized(normalized)) == serialized(normalized),
            "Normalization is idempotent and never loses an already preserved arrival")
    require(try serialized(IDFMStopHours.normalized(Array(raw.reversed()))) == serialized(normalized),
            "Use published order rather than HTTP array order")

    let stop: [String: Any] = ["id": 10, "logicalId": 100, "code": "IDFM:10", "name": "Station",
                                "latitude": 48.0, "longitude": 2.0, "isFirst": true, "isLast": false]
    func hour(_ journey: Int, _ time: String, arrival: String? = nil) -> [String: Any] {
        var value: [String: Any] = ["dateTime": "2026-09-27T\(time):00",
                                   "destination": ["vehicleJourneyId": journey, "id": 999, "name": "Terminus"]]
        if let arrival { value["arrivalDateTime"] = "2026-09-27T\(arrival):00" }
        return value
    }
    func row(_ order: Int, _ stop: [String: Any], _ hours: [[String: Any]]) -> [String: Any] {
        ["order": order, "stop": stop, "hours": hours]
    }
    var lastFlags = stop
    lastFlags["isFirst"] = false
    lastFlags["isLast"] = true
    var otherPlatform = stop
    otherPlatform["id"] = 11
    var differentCode = stop
    differentCode["code"] = "IDFM:11"
    var differentLogical = stop
    differentLogical["logicalId"] = 101
    var differentCoordinates = stop
    differentCoordinates["latitude"] = 48.1
    let sample = [
        row(1, stop, [hour(1, "10:00"), hour(2, "10:01")]),
        row(2, lastFlags, [hour(1, "10:03", arrival: "09:59"), hour(3, "10:02")]),
        row(3, otherPlatform, [hour(1, "10:04")]),
        row(4, stop, [hour(1, "10:10")]),
        row(5, differentCode, [hour(1, "10:11")]),
        row(6, differentLogical, [hour(1, "10:12")]),
        row(7, differentCoordinates, [hour(1, "10:13")]),
    ]
    let collapsed = IDFMStopHours.normalized(sample)
    require(collapsed.count == 6, "Merge only adjacent exact stop identities, not names, platforms or later loop visits")
    require(hours(collapsed[0]).count == 3, "Different journeys remain separate even when destination.id is shared")
    let firstPassage = hours(collapsed[0]).first { journey($0) == 1 }!
    require(firstPassage["dateTime"] as? String == "2026-09-27T10:03:00"
            && firstPassage["arrivalDateTime"] as? String == "2026-09-27T09:59:00",
            "Keep latest departure and earliest explicitly preserved arrival")
    let mergedStop = collapsed[0]["stop"] as! [String: Any]
    require(mergedStop["isFirst"] as? Bool == true && mergedStop["isLast"] as? Bool == true,
            "Union endpoint flags when the repeated stop rows carry different flags")
    require(collapsed[2]["order"] as? Int == 4
            && hours(collapsed[2])[0]["dateTime"] as? String == "2026-09-27T10:10:00",
            "A return to the same physical station after another stop remains a separate visit")
    var unknownOrder = sample[2]
    unknownOrder.removeValue(forKey: "order")
    let ambiguous = [sample[0], unknownOrder, row(2, stop, [hour(1, "10:10")])]
    require(try serialized(IDFMStopHours.normalized(ambiguous)) == serialized(ambiguous),
            "An unknown order is a barrier, never moved away to collapse a possible loop")
    return checks
}

private func stopMetadataChecks() async throws -> Int {
    var checks = 0
    func require(_ condition: Bool, _ message: String) {
        precondition(condition, message)
        checks += 1
    }
    let fixtureURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/cityway-idfm-stop-metadata.json")
    let fixture = try Data(contentsOf: fixtureURL)
    let clock = Clock()
    let transport = Transport(fixture)
    await transport.configure(delay: 30_000_000)
    let service = IDFMTransportService(cacheURL: nil, seedURL: nil, now: { clock.now() }, loader: { try await transport.load($0) })
    async let first = service.stopMetadata(ids: ["32121", "32149"])
    async let second = service.stopMetadata(ids: ["32149", "32121", "32121"])
    let (metadata, duplicate) = await (first, second)
    require(metadata == duplicate && metadata.count == 2, "Concurrent favourite enrichment shares exact physical-stop metadata")
    require(metadata["32121"] == IDFMStopMetadata(stopId: "32121", stopName: "Bérault", city: "Vincennes", primQuayRef: "STIF:StopPoint:Q:22105:"),
            "Decode the real Bérault stop name and locality from GetStopsDetails")
    require(metadata["32149"]?.city == "Paris 18e Arrondissement", "Keep the locality published for the requested physical platform")
    var requests = await transport.requests
    let query = URLComponents(url: requests[0].url!, resolvingAgainstBaseURL: false)!.queryItems!
    require(requests.count == 1 && requests[0].url!.path.hasSuffix("/stop/GetStopsDetails/json")
            && query == [URLQueryItem(name: "StopIds", value: "32121|32149")],
            "Use the validated pipe-separated API format and coalesce duplicate batches")
    require(requests[0].timeoutInterval == 4 && (requests[0].httpMethod ?? "GET") == "GET",
            "Optional metadata uses a short read-only request")
    let single = await service.stopMetadata(id: "32121")
    let invalid = await service.stopMetadata(ids: ["IDFM:22105", "-1", "0", "32121&OperatorIds=1", "", " 32121"])
    requests = await transport.requests
    require(single == metadata["32121"] && invalid.isEmpty && requests.count == 1,
            "Cache repeat lookups and never reinterpret codes, logical ids, or malformed strings as physical ids")
    clock.advance(86_401)
    await transport.configure(offline: true)
    let stale = await service.stopMetadata(ids: ["32121", "32149"])
    let stalePrimIdentity = await service.primStopMetadata(id: "32121")
    _ = await service.stopMetadata(id: "32121")
    requests = await transport.requests
    require(stale == metadata && requests.count == 2, "Keep recent presentation labels offline and back off after a failed refresh")
    require(stalePrimIdentity == nil, "Offline label fallback must not select an expired live PRIM monitoring point")
    clock.advance(8 * 86_400)
    let expired = await service.stopMetadata(id: "32121")
    require(expired == nil, "An old unverifiable physical-stop label falls back to the stored favourite")

    let fixtureJSON = try JSONSerialization.jsonObject(with: fixture) as! [String: Any]
    let realStops = fixtureJSON["Data"] as! [[String: Any]]
    var officialIdentity = realStops[0]
    officialIdentity["TransportMode"] = 4
    officialIdentity["LogicalId"] = 76030
    officialIdentity["Amenities"] = [["Key": "source", "Value": "FR::Quay:22105:FR1"],
                                      ["Key": "netex_monomodal_stopplace", "Value": "monomodalStopPlace:42318"]]
    let identityTransport = Transport(payload([officialIdentity]))
    let identityService = IDFMTransportService(cacheURL: nil, seedURL: nil, loader: { try await identityTransport.load($0) })
    let identity = await identityService.primStopMetadata(id: "32121")
    require(identity?.primQuayRef == "STIF:StopPoint:Q:22105:" && identity?.primStopAreaRef == "STIF:StopArea:SP:42318:"
            && identity?.transportMode == 4, "Resolve official quay and stop-area refs from published Cityway codes/attributes, never LogicalId")
    officialIdentity["Amenities"] = [["Key": "source", "Value": "FR::Quay:99999:FR1"]]
    let conflictTransport = Transport(payload([officialIdentity]))
    let conflictService = IDFMTransportService(cacheURL: nil, seedURL: nil, loader: { try await conflictTransport.load($0) })
    let conflictingIdentity = await conflictService.primStopMetadata(id: "32121")
    require(conflictingIdentity?.primQuayRef == nil && conflictingIdentity?.primStopAreaRef == nil,
            "Conflicting source-quay and Code identities do not manufacture a PRIM reference")
    let railURL = fixtureURL.deletingLastPathComponent().appendingPathComponent("cityway-rera-stop-metadata.json")
    let railData = try Data(contentsOf: railURL)
    let railTransport = Transport(railData)
    let railService = IDFMTransportService(cacheURL: nil, seedURL: nil, loader: { try await railTransport.load($0) })
    let rail = await railService.primStopMetadata(id: "59078")
    require(rail?.primStopAreaRef == "STIF:StopArea:SP:43169:" && rail?.primQuayRef == nil && rail?.transportMode == 4,
            "The actual RER stop's monomodalStopPlace Code identifies its published area, without inventing a quay")
    var railRow = (try JSONSerialization.jsonObject(with: railData) as! [String: Any])["Data"] as! [[String: Any]]
    for conflictingAmenities in [
        [["Key": "source", "Value": "FR::monomodalStopPlace:999:FR1"]],
        [["Key": "netex_monomodal_stopplace", "Value": "monomodalStopPlace:999"]]
    ] {
        railRow[0]["Amenities"] = conflictingAmenities
        let transport = Transport(payload(railRow))
        let service = IDFMTransportService(cacheURL: nil, seedURL: nil, loader: { try await transport.load($0) })
        let invalid = await service.primStopMetadata(id: "59078")
        require(invalid?.primStopAreaRef == nil && invalid?.primQuayRef == nil,
                "Conflicting official area metadata never silently selects a different station")
    }
    func stop(_ id: Int, code: String = "IDFM:22105", operatorId: Int = 47) -> [String: Any] {
        ["Id": id, "Code": code, "OperatorId": operatorId, "Name": " Station ", "Locality": ["Name": " Ville "]]
    }
    var unpublished = stop(3)
    unpublished["IsPublished"] = false
    var deleted = stop(4)
    deleted["IsDeleted"] = true
    let mixed = Transport(payload([stop(1), stop(2, operatorId: 1), unpublished, deleted,
                                   stop(5, code: "OTHER:5"), stop(6), stop(6), stop(7), realStops[0]]))
    let filtered = IDFMTransportService(cacheURL: nil, seedURL: nil, loader: { try await mixed.load($0) })
    let safe = await filtered.stopMetadata(ids: ["1", "2", "3", "4", "5", "6"])
    require(safe == ["1": IDFMStopMetadata(stopId: "1", stopName: "Station", city: "Ville", primQuayRef: "STIF:StopPoint:Q:22105:")],
            "Reject non-IDFM, unpublished, deleted, duplicate, and unrequested identities rather than matching by name")
    for (body, status) in [(fixture, 503), (payload(realStops, status: 400), 200), (Data("oops".utf8), 200)] {
        let bad = Transport(body)
        await bad.configure(httpStatus: status)
        let optional = IDFMTransportService(cacheURL: nil, seedURL: nil, loader: { try await bad.load($0) })
        let result = await optional.stopMetadata(id: "32121")
        require(result == nil, "HTTP, API-envelope, and JSON failures only omit optional enrichment")
    }

    let boundedTransport = StopDetailsTransport()
    let bounded = IDFMTransportService(cacheURL: nil, seedURL: nil, loader: { try await boundedTransport.load($0) })
    let ids = (1...45).map(String.init)
    let all = await bounded.stopMetadata(ids: ids)
    let batches = await boundedTransport.requests
    let maximum = await boundedTransport.maximumActive
    require(all.count == ids.count && batches.count == 3 && maximum == 1,
            "Large favourite lists use complete batches of twenty with globally bounded concurrency")
    require(batches.allSatisfy { request in
        URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems![0].value!.split(separator: "|").count <= 20
    }, "Never construct an unbounded stop-details URL")
    return checks
}

@main
private struct IDFMTransportTests {
    static func main() async throws {
        var checks = try stopHourNormalizationChecks()
        checks += try await stopMetadataChecks()
        func require(_ condition: Bool, _ message: String) {
            precondition(condition, message)
            checks += 1
        }

        let other = BusNetwork(networkId: "TOHM", networkName: "AXO", networkDescription: nil,
                               region: "Hauts-de-France", logoUrl: nil)
        let networks = IDFMTransportSource.includingNetwork(in: [other])
        require(networks.map(\.networkId) == ["TOHM", "IDFM"], "Register IDFM locally alongside existing networks")
        require(IDFMTransportSource.includingNetwork(in: networks) == networks, "No duplicate network on refresh")
        require(IDFMTransportSource.matches(" idfm "), "Case-insensitive network matching")
        require(!IDFMTransportSource.matches("IDF"), "Do not divert a different network identifier")
        require(IDFMTransportSource.network.networkType == "Multimodal", "Present the passenger-facing network type")
        var administered = BusNetwork(networkId: " idfm ", networkName: "Nom administré",
                                      networkDescription: "Description administrée", region: "Région administrée",
                                      logoUrl: "https://example.com/idfm-admin.png")
        administered.agencyName = "Agence administrée"
        administered.networkType = "Type administré"
        let configured = IDFMTransportSource.includingNetwork(in: [other, administered])
        require(configured.count == 2 && configured[0] == other && configured[1].networkId == "IDFM",
                "Keep administered IDFM in place with its canonical API-provider identity")
        require(configured[1].networkName == administered.networkName
                && configured[1].networkDescription == administered.networkDescription
                && configured[1].region == administered.region && configured[1].logoUrl == administered.logoUrl,
                "Local API registration preserves the administration's name, description, region, and remote logo")
        require(configured[1].agencyName == administered.agencyName && configured[1].networkType == administered.networkType,
                "Administrative presentation metadata does not decide whether IDFM uses GTFS")
        require(IDFMTransportSource.includingNetwork(in: configured) == configured,
                "Metadata merging is idempotent across successive network loads")
        let incomplete = BusNetwork(networkId: "IDFM", networkName: " ", networkDescription: "\n", region: nil, logoUrl: "")
        require(IDFMTransportSource.configuredNetwork(from: incomplete) == IDFMTransportSource.network,
                "Blank or missing administrative metadata retains the API network's usable local defaults")
        require(IDFMTransportSource.configuredNetwork(from: nil) == IDFMTransportSource.network,
                "The app can still browse the local API network before a metadata row is registered")
        for (id, type, mode) in [("IDFM:C01371", 1, "Métro"), ("IDFM:C01742", 2, "RER"),
                                 ("IDFM:C01741", 2, "Train"), ("IDFM:C01389", 0, "Tram"),
                                 ("IDFM:C09999", 3, "Bus")] {
            require(IDFMTransportSource.badgeMode(networkId: "IDFM", routeId: id, routeType: type) == mode,
                    "Published departure identity retains its \(mode) badge without route_desc or a cached catalogue")
        }
        require(IDFMTransportSource.badgeMode(networkId: "STAR", routeId: "IDFM:C01742", routeType: 2) == nil,
                "A different network cannot inherit an IDFM presentation badge")
        require(IDFMTransportSource.badgeMode(networkId: "IDFM", routeId: "IDFM:C01742", routeType: 3) == "Bus",
                "A published route type takes precedence over the rail identity enrichment")
        require(IDFMTransportSource.badgeMode(networkId: "IDFM", routeId: "IDFM:C99998", routeType: 2) == "Train",
                "An unknown rail line has a generic train badge rather than an invented RER category")

        let clock = Clock()
        let transport = Transport(fixture())
        await transport.configure(delay: 30_000_000)
        let service = IDFMTransportService(cacheURL: nil, now: { clock.now() }, loader: { try await transport.load($0) })
        async let first = service.routes()
        async let second = service.routes()
        let (routes, secondRoutes) = try await (first, second)
        require(routes == secondRoutes && routes.count == 11, "Coalesced callers receive the same filtered catalogue")
        var requests = await transport.requests
        require(requests.count == 1, "Only one catalogue download for concurrent callers")
        require(requests[0].url?.absoluteString == IDFMTransportService.catalogueURL.absoluteString,
                "Restrict catalogue to operator 47")
        require(routes.prefix(3).map(\.routeShortName) == ["1", "2", "10"], "Sort line labels numerically within each mode")
        require(routes.filter { $0.routeShortName == "1" }.count == 3, "Keep homonymous metro and bus lines separate")
        require(routes.allSatisfy { $0.networkId == "IDFM" && $0.etat == 1 }, "API routes have local network identity")
        let byId = Dictionary(uniqueKeysWithValues: routes.map { ($0.routeId, $0) })
        for (id, category) in [("IDFM:Cmetro1", IDFMTransportCategory.metro), ("IDFM:CrerA", .rer),
                               ("IDFM:CtrainH", .transilien), ("IDFM:Ctram1", .tram), ("IDFM:Cbus1", .bus),
                               ("IDFM:Cter", .other), ("IDFM:Cfun", .other), ("IDFM:Cfuture", .other)] {
            require(IDFMTransportSource.category(for: byId[id]!) == category, "Classify \(id) using mode and API network")
        }
        require(byId["IDFM:Cmetro1"]?.routeColor == "FFCC00", "Preserve official line colours")
        require(byId["IDFM:Cbus1"]?.routeDesc == "Mantois", "Preserve network label to disambiguate bus numbers")
        require(byId["IDFM:Cmetro1"]?.routeLongName == "Château de Vincennes ↔ La Défense",
                "Name equal to Number is replaced by published human termini")
        require(byId["IDFM:Cmetro2"]?.routeLongName == "Métro 2",
                "A partial catalogue without directions never presents the number alone as its long name")
        let directionNames = try await service.directionNames(routeId: "IDFM:Cmetro1")
        require(directionNames == [1: "Château de Vincennes", 2: "La Défense"],
                "Expose catalogue direction names using Cityway numbering without another API request")
        let shortDirectionLookup = try await service.directionNames(routeId: "1")
        require(shortDirectionLookup.isEmpty, "Direction lookup also requires the complete stable route code")
        let metro = try await service.resolvedLine(routeId: "IDFM:Cmetro1")
        let bus = try await service.resolvedLine(routeId: "IDFM:Cbus1")
        require(metro?.lineId == 101 && bus?.lineId == 201, "Resolve full codes without confusing identical numbers")
        require(metro?.routeId == "IDFM:Cmetro1" && metro?.networkId == "IDFM", "Keep stable favourite identity")
        let numberLookup = try await service.resolvedLine(routeId: "1")
        let numericLookup = try await service.route(id: "101")
        let ambiguousLookup = try await service.route(id: "IDFM:Cconflict")
        require(numberLookup == nil && numericLookup == nil && ambiguousLookup == nil,
                "Never guess by display number, numeric API id, or conflicting code")
        requests = await transport.requests
        require(requests.count == 1, "Repeated lookups reuse the in-memory catalogue")

        clock.advance(6 * 3600 + 1)
        await transport.configure(body: fixture(metroId: 10001))
        let changedMetro = try await service.resolvedLine(routeId: "IDFM:Cmetro1")
        require(changedMetro?.lineId == 10001 && changedMetro?.routeId == metro?.routeId,
                "API numeric id may change without changing favourite identity")
        requests = await transport.requests
        require(requests.count == 3 && requests[1].url!.path.contains("GetLinesDetails")
                && requests[2].url!.path.contains("GetLines/json"),
                "A reassigned numeric id triggers targeted validation followed by one full refresh")

        let branchesTransport = Transport(payload([
            line("IDFM:Cbranches", id: 1201, number: "A", mode: 4, network: "RER", directions: [
                ["Direction": 1, "Name": "Poissy / Saint-Germain-en-Laye / Poissy"],
                ["Direction": 2, "Name": "Marne-la-Vallée - Chessy / POISSY"]
            ]),
            line("IDFM:Cnamed", id: 1202, number: "TER", mode: 4, network: "TER", name: "TER Bourgogne - Franche-Comté",
                 directions: [["Direction": 1, "Name": "Paris"], ["Direction": 2, "Name": "Dijon"]]),
            line("IDFM:Cnumeric", id: 1203, number: "20", mode: 0, network: "RATP", directions: [
                ["Direction": 1, "Name": "12345 / Gare du Nord / Gare du Nord"],
                ["Direction": 2, "Name": "20 / Retour / Direction 2 / Porte des Lilas"]
            ]),
        ]))
        let branchesService = IDFMTransportService(cacheURL: nil, loader: { try await branchesTransport.load($0) })
        let branches = try await branchesService.route(id: "IDFM:Cbranches")
        require(branches?.routeLongName == "Poissy / Saint-Germain-en-Laye / Marne-la-Vallée - Chessy",
                "Deduplicate branched termini without implying an invented two-endpoint route")
        let branchDirections = try await branchesService.directionNames(routeId: "IDFM:Cbranches")
        require(branchDirections[1] == "Poissy / Saint-Germain-en-Laye"
                && branchDirections[2] == "Marne-la-Vallée - Chessy / POISSY",
                "Preserve each direction's actual destinations while removing repeated labels")
        let named = try await branchesService.route(id: "IDFM:Cnamed")
        require(named?.routeLongName == "TER Bourgogne - Franche-Comté · Paris ↔ Dijon",
                "Keep a descriptive API Name alongside its termini")
        let numeric = try await branchesService.route(id: "IDFM:Cnumeric")
        require(numeric?.routeLongName == "Gare du Nord ↔ Porte des Lilas",
                "Discard numeric and generic placeholders without dropping real stop names")

        let stopTransport = Transport(payload([line("IDFM:Cmetro1", id: 10001, number: "1", mode: 3, network: "RATP")]))
        let stopService = IDFMTransportService(cacheURL: nil, now: { clock.now() }, loader: { try await stopTransport.load($0) })
        let serving = try await stopService.routes(servingStopId: "1234")
        require(serving.map(\.routeId) == ["IDFM:Cmetro1"], "Stop favourites resolve their serving API lines")
        let invalidStop = try await stopService.routes(servingStopId: "1234&OperatorIds=1")
        require(invalidStop.isEmpty, "Reject malformed stop identity")
        _ = try await stopService.routes(servingStopId: "1234")
        let stopRequests = await stopTransport.requests
        let queryItems = URLComponents(url: stopRequests[0].url!, resolvingAgainstBaseURL: false)!.queryItems!
        require(stopRequests.count == 1 && queryItems.contains(URLQueryItem(name: "OperatorIds", value: "47"))
                && queryItems.contains(URLQueryItem(name: "StopIds", value: "1234")),
                "Cache stop lookup and constrain both operator and stop")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cacheURL = directory.appendingPathComponent("catalogue.json")
        let diskTransport = Transport(fixture())
        let saved = IDFMTransportService(cacheURL: cacheURL, now: { clock.now() }, loader: { try await diskTransport.load($0) })
        _ = try await saved.routes()
        require(FileManager.default.fileExists(atPath: cacheURL.path), "Persist catalogue to local cache only")
        let offline = Transport(Data())
        await offline.configure(offline: true)
        let reopened = IDFMTransportService(cacheURL: cacheURL, now: { clock.now() }, loader: { try await offline.load($0) })
        let diskRoutes = try await reopened.routes()
        let offlineCalls = await offline.requests.count
        require(diskRoutes.count == 11 && offlineCalls == 0, "Fresh disk cache survives relaunch without a network request")
        let diskDirections = try await reopened.directionNames(routeId: "IDFM:Cmetro1")
        require(diskRoutes.first?.routeLongName == "Château de Vincennes ↔ La Défense"
                && diskDirections == directionNames, "Persist human names and directions across offline relaunches")
        let legacyURL = directory.appendingPathComponent("legacy.json")
        var legacy = try JSONSerialization.jsonObject(with: Data(contentsOf: cacheURL)) as! [String: Any]
        legacy["version"] = 1
        legacy["lines"] = (legacy["lines"] as! [[String: Any]]).map { value in
            var line = value
            line.removeValue(forKey: "LineDirections")
            return line
        }
        try JSONSerialization.data(withJSONObject: legacy).write(to: legacyURL)
        let migrationTransport = Transport(fixture())
        let migrated = IDFMTransportService(cacheURL: legacyURL, now: { clock.now() },
                                            loader: { try await migrationTransport.load($0) })
        let migratedNames = try await migrated.directionNames(routeId: "IDFM:Cmetro1")
        let migrationCalls = await migrationTransport.requests.count
        require(migrationCalls == 1 && migratedNames == directionNames,
                "Refresh a legacy v1 cache that omitted the human direction fields")
        clock.advance(7 * 3600)
        let staleRoutes = try await reopened.routes()
        require(staleRoutes.count == 11, "Offline browse retains a recently expired catalogue")
        do {
            _ = try await reopened.resolvedLine(routeId: "IDFM:Cmetro1")
            fatalError("Expired numeric identity must not be reused for schedules")
        } catch is URLError { checks += 1 }
        let retryCalls = await offline.requests.count
        require(retryCalls == 2, "A failed global refresh permits one independent targeted identity check")
        await offline.configure(body: fixture(metroId: 12001))
        clock.advance(61)
        let recovered = try await reopened.resolvedLine(routeId: "IDFM:Cmetro1")
        require(recovered?.lineId == 12001, "Recover automatically once network access returns")
        await offline.configure(offline: true)
        clock.advance(8 * 24 * 3600)
        do {
            _ = try await reopened.routes()
            fatalError("An ancient catalogue must not be presented as current")
        } catch is URLError { checks += 1 }

        for (body, status) in [(fixture(), 503), (payload([], status: 500), 200), (payload([]), 200), (Data("oops".utf8), 200)] {
            let badTransport = Transport(body)
            await badTransport.configure(httpStatus: status)
            let bad = IDFMTransportService(cacheURL: nil, loader: { try await badTransport.load($0) })
            do {
                _ = try await bad.routes()
                fatalError("Do not accept HTTP/API errors, empty catalogues, or malformed JSON")
            } catch { checks += 1 }
        }

        let seedURL = directory.appendingPathComponent("seed.json")
        let oldDate = clock.now().addingTimeInterval(-60 * 24 * 3600)
        let seedLines = (try JSONSerialization.jsonObject(with: fixture()) as! [String: Any])["Data"]!
        try JSONSerialization.data(withJSONObject: ["version": 2, "fetchedAt": oldDate.timeIntervalSinceReferenceDate,
                                                     "lines": seedLines]).write(to: seedURL)
        let updatedDetails = payload([line("IDFM:Cmetro1", id: 101, number: "1", mode: 3, network: "RATP", directions: [
            ["Direction": 1, "Name": "Nouveau terminus"], ["Direction": 2, "Name": "La Défense"]
        ])])
        let seedTransport = SeedTransport(catalogue: fixture(), details: updatedDetails, failCatalogue: true)
        let seeded = IDFMTransportService(cacheURL: nil, seedURL: seedURL, now: { clock.now() },
                                          loader: { try await seedTransport.load($0) })
        let seedRoutes = await seeded.cachedRoutes()
        let beforeRefreshRequests = await seedTransport.requests
        require(seedRoutes?.count == 11 && beforeRefreshRequests.isEmpty,
                "A first-launch bundled snapshot displays without any HTTP request even after sixty days")
        do {
            _ = try await seeded.routes()
            fatalError("An expired bundle must not receive a fake fresh timestamp")
        } catch is URLError { checks += 1 }
        async let targetedFirst = seeded.resolvedLine(routeId: "IDFM:Cmetro1")
        async let targetedSecond = seeded.resolvedLine(routeId: "IDFM:Cmetro1")
        let (targeted, duplicate) = try await (targetedFirst, targetedSecond)
        let targetedRequests = await seedTransport.requests
        require(targeted?.lineId == 101 && duplicate?.lineId == 101,
                "A fresh exact per-line validation allows schedules despite a failed full-catalogue refresh")
        require(targetedRequests.count == 2 && targetedRequests[1].url!.absoluteString.hasSuffix("GetLinesDetails/json?LineIds=101"),
                "Coalesce concurrent targeted checks without downloading the full catalogue again")
        let targetedNames = try await seeded.directionNames(routeId: "IDFM:Cmetro1")
        let targetedRoute = try await seeded.route(id: "IDFM:Cmetro1")
        require(targetedNames[1] == "Nouveau terminus" && targetedRoute?.routeLongName == "Nouveau terminus ↔ La Défense",
                "Fresh per-line metadata supersedes older snapshot labels")
        _ = try await seeded.resolvedLine(routeId: "IDFM:Cmetro1")
        let afterTargetedRequests = await seedTransport.requests
        require(afterTargetedRequests.count == 2, "Reuse the separately validated identity and metadata")
        let stillSeeded = await seeded.cachedRoutes()
        require(stillSeeded?.first?.routeLongName == "Château de Vincennes ↔ La Défense",
                "Validating one line does not replace or mark the whole snapshot fresh")

        let wrongCodeDetails = payload([line("IDFM:Cother", id: 101, number: "1", mode: 3, network: "RATP")])
        let reassignedTransport = SeedTransport(catalogue: fixture(metroId: 90001), details: wrongCodeDetails)
        let reassigned = IDFMTransportService(cacheURL: nil, seedURL: seedURL, now: { clock.now() },
                                              loader: { try await reassignedTransport.load($0) })
        let corrected = try await reassigned.resolvedLine(routeId: "IDFM:Cmetro1")
        require(corrected?.lineId == 90001 && corrected?.routeId == "IDFM:Cmetro1",
                "Never trust a seeded numeric id now assigned to a different stable code with the same line number")
        let reassignedRequests = await reassignedTransport.requests
        require(reassignedRequests.count == 2 && reassignedRequests[0].url!.path.contains("GetLinesDetails")
                && reassignedRequests[1].url!.path.contains("GetLines/json"),
                "A mismatched identity must be resolved from a fresh complete catalogue")

        let unavailableTransport = SeedTransport(catalogue: fixture(), details: updatedDetails, failCatalogue: true, failDetails: true)
        let unavailable = IDFMTransportService(cacheURL: nil, seedURL: seedURL, now: { clock.now() },
                                               loader: { try await unavailableTransport.load($0) })
        let offlineSeed = await unavailable.cachedRoutes()
        require(offlineSeed?.count == 11, "An offline first launch can still browse the bundled catalogue")
        do {
            _ = try await unavailable.resolvedLine(routeId: "IDFM:Cmetro1")
            fatalError("Never request schedules using an unvalidated expired seeded numeric id")
        } catch is URLError { checks += 1 }

        if CommandLine.arguments.count > 1 {
            let liveFixture = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
            let liveTransport = Transport(liveFixture)
            let live = IDFMTransportService(cacheURL: nil, loader: { try await liveTransport.load($0) })
            let liveRoutes = try await live.routes()
            let counts = Dictionary(grouping: liveRoutes, by: IDFMTransportSource.category).mapValues(\.count)
            require(liveRoutes.count > 1000 && counts[.metro] != nil && counts[.rer] != nil && counts[.bus] != nil,
                    "Decode the actual Oise Mobilité catalogue")
            let liveMetro = try await live.route(id: "IDFM:C01371")
            let liveDirections = try await live.directionNames(routeId: "IDFM:C01371")
            require(liveMetro?.routeLongName == "Château de Vincennes ↔ La Défense"
                    && liveDirections == [1: "Château de Vincennes", 2: "La Défense"],
                    "Use official human catalogue labels for the actual Paris metro 1")
            require(liveRoutes.allSatisfy { $0.routeLongName != $0.routeShortName },
                    "The actual catalogue has no bare display-number long names")
            print("Live fixture: \(liveRoutes.count) routes; \(counts)")
        }
        print("IDFM transport: \(checks) regression checks passed")
    }
}

import Foundation

private struct Failure: Error { let message: String }
private var checks = 0
private func check(_ condition: Bool, _ message: String) throws {
    checks += 1
    if !condition { throw Failure(message: message) }
}
private func fails(_ operation: () async throws -> Void) async throws {
    do { try await operation() }
    catch { checks += 1; return }
    throw Failure(message: "Expected failure")
}

enum Config { static let gtfsServiceURL: String? = "https://gtfs.example" }
enum GTFSAppDataError: Error { case invalidConfiguration, rejectedRequest, unavailableVersion }
enum GTFSAppSource {
    static func isEnabled(networkId: String) -> Bool { ["STAR", "PARIS", "LYON", "EMPTY"].contains(networkId) }
}
struct BusStop: Sendable {
    let networkId: String
    let stopId: String
    let stopLat: Double
    let stopLon: Double
}

private final class HTTPState: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URL] = []
    private var errors: Set<String> = []
    func count() -> Int { lock.withLock { requests.count } }
    func setError(_ id: String, _ enabled: Bool) { lock.withLock {
        if enabled { errors.insert(id) } else { errors.remove(id) }
    } }
    func response(_ url: URL) -> (Int, Data) { lock.withLock {
        requests.append(url)
        let id = url.pathComponents[3]
        let version = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "version" }!.value!
        if errors.contains(id) { return (503, Data(#"{"error":{"code":"unavailable"}}"#.utf8)) }
        let stops = sampleStops(id)
        let nilValue = NSNull()
        let json: [String: Any] = ["networkId": id, "version": version, "count": stops.count,
            "minLat": stops.map(\.stopLat).min() as Any? ?? nilValue,
            "maxLat": stops.map(\.stopLat).max() as Any? ?? nilValue,
            "minLon": stops.map(\.stopLon).min() as Any? ?? nilValue,
            "maxLon": stops.map(\.stopLon).max() as Any? ?? nilValue,
            "centerLat": stops.isEmpty ? nilValue : stops.reduce(0) { $0 + $1.stopLat } / Double(stops.count),
            "centerLon": stops.isEmpty ? nilValue : stops.reduce(0) { $0 + $1.stopLon } / Double(stops.count)]
        return (200, try! JSONSerialization.data(withJSONObject: json))
    } }
}
private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    static let state = HTTPState()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let (status, data) = Self.state.response(url)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
private let testClient: GTFSPrototypeClient = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockURLProtocol.self]
    return try! GTFSPrototypeClient(baseURL: URL(string: Config.gtfsServiceURL!)!, session: URLSession(configuration: configuration))
}()

private func sampleStops(_ id: String) -> [BusStop] {
    let coordinates: [(Double, Double)]
    switch id {
    case "STAR": coordinates = [(48, -1.7), (48.2, -1.5)]
    case "PARIS": coordinates = [(48.8, 2.3), (48.9, 2.4)]
    case "LYON": coordinates = [(45.7, 4.8)]
    case "EMPTY": coordinates = []
    default: coordinates = [(0, 0)]
    }
    return coordinates.enumerated().map { BusStop(networkId: id, stopId: "\($0.offset)", stopLat: $0.element.0, stopLon: $0.element.1) }
}
private func catalogue(_ ids: [String], version: String = "v1") -> GTFSPublishedNetworks {
    GTFSPublishedNetworks(schemaVersion: 1, networks: ids.map {
        GTFSPublishedNetwork(networkId: $0, name: $0, version: version, generatedAt: "2026-10-05", timezone: "Europe/Paris", counts: [:], serviceStart: nil, serviceEnd: nil)
    }, managedNetworkIds: ids)
}
actor GTFSNetworkRegistry {
    static let shared = GTFSNetworkRegistry()
    var value = catalogue(["STAR", "PARIS", "LYON", "EMPTY"])
    var refreshes = 0
    var replaceOnFinalRefresh = false
    func refresh() throws -> GTFSPublishedNetworks {
        refreshes += 1
        if replaceOnFinalRefresh && refreshes == 2 { value = catalogue(["STAR"], version: "changed") }
        return value
    }
    func install(_ value: GTFSPublishedNetworks, changeDuringRead: Bool = false) {
        self.value = value; refreshes = 0; replaceOnFinalRefresh = changeDuringRead
    }
}
actor GTFSAppDataService {
    static let shared = GTFSAppDataService()
    var calls: [String] = []
    func busStops(networkId: String) throws -> [BusStop] { calls.append(networkId); return sampleStops(networkId) }
    func reset() { calls = [] }
}

// PRODUCTION_HELPERS

actor TestService {
    // PRODUCTION_METHODS
    func rpc<T>(_ name: String, params: [String: String]) async throws -> [T] {
        [NetworkMapSummaryRow(networkId: "LEGACY", stopCount: 1, centroidLat: 43, centroidLon: 0),
         NetworkMapSummaryRow(networkId: "STAR", stopCount: 999, centroidLat: 0, centroidLon: 0)] as! [T]
    }
}

@main private enum GeographyTests {
    static func main() async throws {
        let service = TestService()
        let http = MockURLProtocol.state
        let first = try await service.publishedBusStops(minLat: 47, maxLat: 49, minLon: -2, maxLon: -1)
        try check(first.count == 2 && first.allSatisfy { $0.networkId == "STAR" }, "Rennes map result")
        try check(await GTFSAppDataService.shared.calls == ["STAR"], "Distant catalogues were downloaded")
        try check(http.count() == 4, "Expected only one tiny bounds response per network")
        _ = try await service.publishedBusStops(minLat: 47.5, maxLat: 48.5, minLon: -2, maxLon: -1)
        try check(http.count() == 4, "Repeating viewport should reuse all bounds")
        _ = try await service.publishedBusStops(minLat: 48.8, maxLat: 48.9, minLon: 2.3, maxLon: 2.4)
        try check(await GTFSAppDataService.shared.calls == ["STAR", "STAR", "PARIS"], "Only nearby catalogue should load")

        await GTFSAppDataService.shared.reset()
        let summaries = try await service.fetchNetworkMapSummaries()
        try check(await GTFSAppDataService.shared.calls.isEmpty, "Summaries must never fetch complete stop catalogues")
        try check(summaries.count == 4 && summaries.first?.networkId == "LEGACY", "Legacy summaries retained, migrated SQL excluded, empty omitted")
        let star = summaries.first { $0.networkId == "STAR" }!
        try check(star.stopCount == 2 && abs(star.centroidLat - 48.1) < 1e-10 && abs(star.centroidLon + 1.6) < 1e-10, "Published count/mean preserve old semantics")
        try check(http.count() == 4, "Summary reuses existing tiny bounds")

        await GTFSNetworkRegistry.shared.install(catalogue(["STAR", "PARIS", "LYON", "EMPTY"], version: "v2"))
        _ = try await service.fetchNetworkMapSummaries()
        try check(http.count() == 8, "Publication change must load new bounds")
        await GTFSNetworkRegistry.shared.install(catalogue([]))
        try check(try await service.publishedBusStops(minLat: -90, maxLat: 90, minLon: -180, maxLon: 180).isEmpty, "Disabled network must not be served from bounds cache")
        try check(http.count() == 8, "Disabled catalogue triggers no metadata calls")

        await GTFSNetworkRegistry.shared.install(catalogue(["BROKEN"]))
        http.setError("BROKEN", true)
        try await fails { _ = try await service.publishedBusStops(minLat: -90, maxLat: 90, minLon: -180, maxLon: 180) }
        http.setError("BROKEN", false)
        let retry = try await service.publishedBusStops(minLat: -90, maxLat: 90, minLon: -180, maxLon: 180)
        try check(retry.count == 1, "Metadata error must not become cached empty data")

        await GTFSNetworkRegistry.shared.install(catalogue(["STAR"]), changeDuringRead: true)
        try await fails { _ = try await service.publishedBusStops(minLat: 47, maxLat: 49, minLon: -2, maxLon: -1) }
        await GTFSNetworkRegistry.shared.install(catalogue(["STAR"]), changeDuringRead: true)
        try await fails { _ = try await service.fetchNetworkMapSummaries() }
        try await fails { _ = try await service.publishedBusStops(minLat: .nan, maxLat: 90, minLon: -180, maxLon: 180) }
        try await fails { _ = try await service.publishedBusStops(minLat: 90, maxLat: -90, minLon: -180, maxLon: 180) }

        let polar = GTFSPrototypeStopBounds(networkId: "POLAR", version: "v1", count: 2, minLat: 89, maxLat: 90, minLon: -179, maxLon: 179, centerLat: 89.5, centerLon: 0)
        try check(PublishedGTFSGeography.intersects(polar, minLat: 90, maxLat: 92, minLon: 179, maxLon: 181), "Inclusive pole/date line boundary must remain visible")
        try check(PublishedGTFSGeography.intersects(polar, minLat: 88, maxLat: 91, minLon: -181, maxLon: -179), "Western date line boundary")
        try check(!PublishedGTFSGeography.intersects(polar, minLat: -10, maxLat: 10, minLon: -180, maxLon: 180), "Latitude excludes distant network")
        let empty = GTFSPrototypeStopBounds(networkId: "EMPTY", version: "v1", count: 0, minLat: nil, maxLat: nil, minLon: nil, maxLon: nil, centerLat: nil, centerLon: nil)
        try check(!PublishedGTFSGeography.intersects(empty, minLat: -90, maxLat: 90, minLon: -180, maxLon: 180), "Empty network must not load stop catalogue")

        let cache = PublishedGTFSNetworkBounds(client: testClient)
        let initialCount = http.count()
        for number in 0..<101 { _ = try await cache.bounds(networkId: "N\(number)", version: "v1") }
        _ = try await cache.bounds(networkId: "N100", version: "v1")
        try check(http.count() == initialCount + 101, "Recently used bounds must remain cached")
        _ = try await cache.bounds(networkId: "N0", version: "v1")
        try check(http.count() == initialCount + 102, "Bounds cache must have finite capacity")
        print("GTFS geography: \(checks) checks PASS")
    }
}

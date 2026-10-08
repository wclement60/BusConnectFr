import Foundation

private final class ForecastHTTP: URLProtocol {
    enum Mode { case valid, failure, invalidJSON, stale, duplicateDirection }
    private static let lock = NSLock()
    private static var mode = Mode.valid
    private static var count = 0
    static func configure(_ next: Mode) { lock.lock(); defer { lock.unlock() }; mode = next; count = 0 }
    static func requestCount() -> Int { lock.lock(); defer { lock.unlock() }; return count }
    private static func begin() -> Mode { lock.lock(); defer { lock.unlock() }; count += 1; return mode }
    static let json = """
    {"stopHours":[
      {"order":10,"stop":{"id":1,"name":"Seuris"},"hours":[
        {"destination":{"vehicleJourneyId":55},"dateTime":"2026-09-25T15:30:00","realDateTime":"2026-09-25T15:33:00","isCanceled":false},
        {"destination":{"vehicleJourneyId":66},"dateTime":"2026-09-25T16:30:00","realDateTime":"2026-09-25T16:32:00"}]},
      {"order":30,"stop":{"id":2,"name":"Collège Aubrac"},"hours":[
        {"destination":{"vehicleJourneyId":55},"dateTime":"2026-09-25T15:40:00","realDateTime":"2026-09-25T15:43:00"}]},
      {"order":50,"stop":{"id":1,"name":"Seuris"},"hours":[
        {"destination":{"vehicleJourneyId":55},"dateTime":"2026-09-25T16:00:00","realDateTime":null}]},
      {"order":60,"stop":{"id":3,"name":"Arrêt supprimé"},"hours":[
        {"destination":{"vehicleJourneyId":55},"dateTime":"2026-09-25T16:10:00","isCancelled":true}]},
      {"order":70,"stop":{"id":4,"name":"Sans identité"},"hours":[
        {"dateTime":"2026-09-25T16:20:00","realDateTime":"2026-09-25T16:23:00"}]}]}
    """
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let mode = Self.begin()
        precondition(request.cachePolicy == .reloadIgnoringLocalCacheData)
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(items.contains { $0.name == "realTime" && $0.value == "true" })
        let first = items.contains { $0.name == "direction" && $0.value == "1" }
        let body = mode == .invalidJSON ? "{\"error\":true}" : ((first || mode == .duplicateDirection) ? Self.json : "{\"stopHours\":[]}")
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: mode == .failure ? 503 : 200,
                                                            httpVersion: nil, headerFields: mode == .stale ? ["Age": "300"] : [:])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main struct FavoriteTripRealtimeTests {
    static func main() async throws {
        var checks = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
        let day = FavoriteTripCreationClock.parseLocalISO("2026-09-25T00:00:00")!
        let aimed = FavoriteTripCreationClock.parseLocalISO("2026-09-25T15:30:00")!
        let parsed = try FavoriteTripRealtimeService.parse(data: Data(ForecastHTTP.json.utf8), directionId: 0, serviceDate: day)
        let batch = FavoriteTripCitywayRealtimeBatch(fetchedAt: Date(), callsByJourney: Dictionary(grouping: parsed, by: \.journeyID))
        let departure = batch.call(journeyID: 55, stopIDs: [1], stopOrder: 10, aimedDate: aimed, stopName: "Seuris")!
        check(departure.expectedDate?.timeIntervalSince(aimed) == 180, "Real operator prediction reproduces Seuris 15:30 -> 15:33 without GPS")
        check(batch.call(journeyID: 55, stopIDs: [1], stopOrder: nil, aimedDate: nil, stopName: "Seuris") == nil, "Repeated stop requires a unique passage")
        check(batch.call(journeyID: 55, stopIDs: [1], stopOrder: nil, aimedDate: aimed, stopName: "Seuris")?.stopOrder == 10, "Exact aimed date disambiguates loop")
        check(batch.call(journeyID: 55, stopIDs: [1], stopOrder: 50, aimedDate: nil, stopName: "Seuris")?.expectedDate == nil, "Missing realDateTime never becomes a theoretical ETA")
        check(batch.call(journeyID: 55, stopIDs: [], stopOrder: nil, aimedDate: aimed, stopName: "  SÉURIS  ")?.stopOrder == 10, "Unknown ID requires unique exact folded name and date")
        check(batch.call(journeyID: 55, stopIDs: [], stopOrder: nil, aimedDate: nil, stopName: "Seuris") == nil, "Name alone cannot select a prediction")
        check(batch.call(journeyID: 55, stopIDs: [], stopOrder: nil, aimedDate: aimed.addingTimeInterval(60), stopName: "Seuris") == nil, "Neighbor minute cannot select a prediction")
        check(batch.call(journeyID: 55, stopIDs: [999], stopOrder: nil, aimedDate: aimed, stopName: "Seuris") == nil, "Known unmatched ID cannot be replaced by name")
        check(batch.call(journeyID: 999, stopIDs: [1], stopOrder: 10, aimedDate: aimed, stopName: "Seuris") == nil, "Unknown journey cannot borrow another course ETA")
        check(parsed.filter { $0.stopID == 4 }.isEmpty, "Single hour without journey identity is ignored")
        check(batch.call(journeyID: 55, stopIDs: [3], stopOrder: nil, aimedDate: nil, stopName: "")?.isCancelled == true, "Published cancellation retained without ETA")
        check(departure.isCancelled == false, "Explicit cancellation false retained separately from missing status")
        let absurd = ForecastHTTP.json.replacingOccurrences(of: "2026-09-25T15:33:00", with: "2026-09-25T20:33:00")
        let bad = try FavoriteTripRealtimeService.parse(data: Data(absurd.utf8), directionId: 0, serviceDate: day)
        check(bad.first { $0.journeyID == 55 && $0.stopOrder == 10 }?.expectedDate == nil, "Aberrant prediction discarded without inventing another time")
        // Réponse réelle Schedules/Line/76551, sens 1, 25/09/2026 : la
        // prévision explicite égale au théorique reste bien une prévision.
        // `stop.isTimeout` concerne la grille, pas l'absence de realDateTime.
        let actualA2 = """
        {"stopHours":[
          {"order":8,"stop":{"id":64441,"logicalId":70805,"name":"Marie Bray","isTimeout":true},"hours":[
            {"dateTime":"2026-09-25T16:10:00","realDateTime":"2026-09-25T16:10:00","destination":{"id":10065667,"vehicleJourneyId":126785654,"name":"Collège Aubrac"},"isCanceled":false,"isTimeout":false}]},
          {"order":12,"stop":{"id":64451,"logicalId":77864,"name":"Collège Aubrac","isTimeout":true},"hours":[
            {"dateTime":"2026-09-25T16:14:00","realDateTime":"2026-09-25T16:14:00","destination":{"id":10065667,"vehicleJourneyId":126785654,"name":"Collège Aubrac"},"isCanceled":false,"isTimeout":false}]}]}
        """
        let actualCalls = try FavoriteTripRealtimeService.parse(data: Data(actualA2.utf8), directionId: 0, serviceDate: day)
        check(actualCalls.count == 2 && Set(actualCalls.map(\.journeyID)) == [126785654], "Real A2 response uses vehicleJourneyId rather than shared destination.id")
        let actualBatch = FavoriteTripCitywayRealtimeBatch(fetchedAt: Date(), callsByJourney: Dictionary(grouping: actualCalls, by: \.journeyID))
        for (id, order, name, clock): (Int, Int, String, String) in [
            (64441, 8, "Marie Bray", "16:10:00"), (64451, 12, "Collège Aubrac", "16:14:00")
        ] {
            let planned = FavoriteTripCreationClock.parseLocalISO("2026-09-25T\(clock)")!
            for ids: Set<Int> in [[id], []] {
                let actual = actualBatch.call(journeyID: 126785654, stopIDs: ids, stopOrder: order, aimedDate: planned, stopName: name)
                check(actual?.stopID == id && actual?.expectedDate == planned,
                      "Real A2 passage retains explicit on-time prediction with exact ID or name+clock matching")
            }
        }
        let wrongDay = FavoriteTripCreationClock.calendar.date(byAdding: .day, value: 1, to: day)!
        check(try FavoriteTripRealtimeService.parse(data: Data(ForecastHTTP.json.utf8), directionId: 0, serviceDate: wrongDay).isEmpty, "Previous service day calls excluded")
        let collision = ForecastHTTP.json.replacingOccurrences(of: "\"order\":50", with: "\"order\":10")
        do { _ = try FavoriteTripRealtimeService.parse(data: Data(collision.utf8), directionId: 0, serviceDate: day); fatalError("Conflicting sequence accepted") }
        catch FavoriteTripRealtimeError.ambiguousIdentity { checks += 1 }

        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ForecastHTTP.self]
        func service() -> FavoriteTripRealtimeService { .init(session: URLSession(configuration: config)) }
        ForecastHTTP.configure(.valid)
        do {
            _ = try await service().citywayPredictions(
                route: BusRoute(networkId: "IDFM", routeId: "IDFM:C01371", routeShortName: "1"), date: day
            )
            fatalError("IDFM realtime must remain disabled")
        } catch FavoriteTripRealtimeError.unsupported { checks += 1 }
        check(ForecastHTTP.requestCount() == 0, "IDFM never requests realtime data even when called directly")
        let route = BusRoute(networkId: "TOHM", routeId: "A1", routeShortName: "A1")
        ForecastHTTP.configure(.valid)
        let shared = service()
        async let first = shared.citywayPredictions(route: route, date: day)
        async let second = shared.citywayPredictions(route: route, date: day)
        let pair = try await (first, second)
        check(ForecastHTTP.requestCount() == 2 && pair.0.callsByJourney.count == 2 && pair.1.callsByJourney.count == 2, "Two concurrent favorites share one request per direction")
        _ = try await shared.citywayPredictions(route: route, date: day.addingTimeInterval(3600))
        check(ForecastHTTP.requestCount() == 2, "Short memory cache avoids additional polling within 30 seconds")
        _ = try await shared.citywayPredictions(route: route, date: wrongDay)
        check(ForecastHTTP.requestCount() == 4, "Service day participates in forecast cache key")
        check(pair.0.fetchedAt <= Date(), "Forecast carries retrieval time, independent of GPS measurements")
        for index in 0..<9 {
            _ = try await shared.citywayPredictions(route: BusRoute(networkId: "TOHM", routeId: "R\(index)", routeShortName: "R\(index)"), date: day)
        }
        let beforeEvicted = ForecastHTTP.requestCount()
        _ = try await shared.citywayPredictions(route: route, date: day)
        check(ForecastHTTP.requestCount() == beforeEvicted + 2, "Cache retains at most eight line/day entries")

        ForecastHTTP.configure(.failure)
        let failed = service()
        do { _ = try await failed.citywayPredictions(route: route, date: day); fatalError("HTTP failure accepted") }
        catch FavoriteTripRealtimeError.http(503) { checks += 1 }
        ForecastHTTP.configure(.valid)
        _ = try await failed.citywayPredictions(route: route, date: day)
        check(ForecastHTTP.requestCount() == 2, "Failed HTTP response does not become a cached empty forecast")
        ForecastHTTP.configure(.invalidJSON)
        do { _ = try await service().citywayPredictions(route: route, date: day); fatalError("Malformed source accepted") }
        catch FavoriteTripRealtimeError.invalidResponse { checks += 1 }
        ForecastHTTP.configure(.stale)
        do { _ = try await service().citywayPredictions(route: route, date: day); fatalError("Stale cached HTTP response accepted") }
        catch FavoriteTripRealtimeError.invalidResponse { checks += 1 }
        ForecastHTTP.configure(.duplicateDirection)
        do { _ = try await service().citywayPredictions(route: route, date: day); fatalError("Ambiguous direction accepted") }
        catch FavoriteTripRealtimeError.ambiguousIdentity { checks += 1 }
        print("Favorite trip realtime: \(checks) regression checks passed")
    }
}

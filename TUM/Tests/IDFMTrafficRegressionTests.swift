import Foundation

private var checks = 0
private func expect(_ condition: Bool, _ message: String) {
    checks += 1
    guard condition else { fatalError(message) }
}
private let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
private func iso(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
private func route(_ id: String, _ short: String, _ type: Int = 3) -> BusRoute {
    BusRoute(routeId: id, networkId: "IDFM", routeShortName: short, routeLongName: "Terminus de \(id)", routeType: type, routeColor: "ABCDEF")
}
private let routes = [route("IDFM:C00001", "1", 1), route("IDFM:C00002", "1"), route("IDFM:C01420", "N12"), route("IDFM:C00710", "71")]
private func alert(_ id: String = "A", entities: [[String: Any]] = [["routeId": "IDFM:C01420"]], periods: [[String: Any]] = []) -> [String: Any] {
    ["id": id, "title": "<p>Bus N12 &#201;v&#233;nement</p>", "description": "Arr&#234;t &amp; travaux<br/>D&#233;viation", "effect": 6, "cause": 10, "activePeriods": periods, "informedEntities": entities]
}
private func envelope(_ alerts: [[String: Any]], now: Date = fixedNow, overriding: [String: Any] = [:]) throws -> Data {
    var json: [String: Any] = ["source":"idfm-gtfs-alerts", "fetchedAt":iso(now),"expiresAt":iso(now.addingTimeInterval(120)),"feedTimestamp":iso(now.addingTimeInterval(-30)),"alerts":alerts]
    json.merge(overriding) { _, value in value }
    return try JSONSerialization.data(withJSONObject: json)
}
private func mapped(_ alerts: [[String: Any]]) throws -> [OiseMobDisruption] {
    IDFMTrafficService.disruptions(try IDFMTrafficService.decode(envelope(alerts), at: fixedNow), routes: routes, at: fixedNow)
}
private final class Clock: @unchecked Sendable {
    let lock = NSLock(); private var value = fixedNow
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return value }
    func advance(_ seconds: TimeInterval) { lock.lock(); defer { lock.unlock() }; value.addTimeInterval(seconds) }
}
private actor Fetcher {
    var count = 0; var failing = false; let clock: Clock
    init(_ clock: Clock) { self.clock = clock }
    func setFailing() { failing = true }
    func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        count += 1
        try await Task.sleep(nanoseconds: 30_000_000)
        if failing { throw URLError(.notConnectedToInternet) }
        return (try envelope([alert()], now: clock.now()), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

@main struct TrafficTests {
    static func main() async throws {
        let fixtureData = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let fixtureJSON = try JSONSerialization.jsonObject(with: fixtureData) as! [String: Any]
        let fixtureDate = OiseMobDisruptionFormatting.parseDate(fixtureJSON["fetchedAt"] as! String)!
        let fixture = try IDFMTrafficService.decode(fixtureData, at: fixtureDate)
        let realN12 = IDFMTrafficService.disruptions(fixture, routes: routes, at: fixtureDate)
        expect(realN12.count == 1 && realN12[0].affectedLines[0].id == "IDFM:C01420", "published real N12 alert joins exact catalogue ID")
        expect(realN12[0].sourceActivePeriods == fixture.alerts[0].activePeriods, "real periods preserved")
        expect(realN12[0].affectedLines[0].affectedDirections == nil, "real route alert cannot infer closed stops")
        expect(!OiseMobDisruptionFormatting.isRelevant(realN12[0], at: fixture.expiresAt), "real snapshot expires")
        let sharedFixture = try IDFMTrafficService.decode(Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])), at: fixtureDate)
        let actualN12 = IDFMTrafficService.disruptions(sharedFixture, routes: routes, at: fixtureDate)
            .filter { $0.affectedLines.contains { $0.id == "IDFM:C01420" } }
        expect(actualN12.count == 3 && actualN12.allSatisfy { $0.title.hasPrefix("Bus N12") }, "real shared-stop feed excludes unrelated bus alerts from N12")
        let legacy = OiseMobDisruption(id:"oise", type:"Travaux", title:"Travaux", description:nil,
            effectiveStartDate:iso(fixedNow), effectiveEndDate:iso(fixedNow.addingTimeInterval(30)),
            isMajor:false, isPublished:true, affectedLines:[], attachments:[], cause:nil, effect:nil)
        expect(OiseMobDisruptionFormatting.isCurrentlyActive(legacy, at:fixedNow.addingTimeInterval(30)), "legacy inclusive end preserved")
        expect(!OiseMobDisruptionFormatting.isRelevant(legacy, at:fixedNow.addingTimeInterval(31)), "legacy ended alert hidden")
        let oldLine = OiseMobLine(id:"old", name:"Legacy", number:"NAM1", code:nil, color:nil,
            transportMode:"BUS", networkId:80, networkName:"Amétis", affectedDirections:nil)
        expect(OiseMobDisruptionFormatting.lineMatches(apiLine:oldLine, routeShortName:"M1"), "legacy line aliases preserved")
        let sample = try mapped([alert()])[0]
        expect(sample.affectedLines.map(\.id) == ["IDFM:C01420"], "exact N12 id")
        expect(sample.affectedLines[0].name == "Terminus de IDFM:C01420", "published label")
        expect(sample.affectedLines[0].color == "ABCDEF", "published colour")
        expect(sample.affectedLines[0].affectedDirections == nil, "never infer closed stops from description")
        expect(sample.title == "Bus N12 Événement", "French numeric entities")
        expect(sample.description == "Arrêt & travaux\nDéviation", "plain HTML with line break")
        expect(sample.type == "Travaux", "numeric cause enum")
        expect(OiseMobDisruptionFormatting.periodLabel(sample) == nil, "unbounded dates hidden")
        let openStart = try mapped([alert(periods:[["start":iso(fixedNow)]])])[0]
        let openEnd = try mapped([alert(periods:[["end":iso(fixedNow.addingTimeInterval(20))]])])[0]
        expect(OiseMobDisruptionFormatting.periodLabel(openStart)?.hasPrefix("À partir du ") == true, "open end date label")
        expect(OiseMobDisruptionFormatting.periodLabel(openEnd)?.hasPrefix("Jusqu’au ") == true, "open start date label")
        expect(OiseMobDisruptionFormatting.isRelevant(sample, at: fixedNow), "unbounded fresh active")
        expect(!OiseMobDisruptionFormatting.isRelevant(sample, at: fixedNow.addingTimeInterval(120)), "expiry exclusive")
        var metroAlert = alert(entities:[["routeId":"IDFM:C00001"]]); metroAlert["title"] = "Travaux sur le réseau"
        let metro = try mapped([metroAlert])[0]
        expect(!OiseMobDisruptionFormatting.lineMatches(apiLine: metro.affectedLines[0], routeShortName: "1", routeId: "IDFM:C00002"), "homonymous bus must not match metro")
        expect(!OiseMobDisruptionFormatting.lineMatches(apiLine: metro.affectedLines[0], routeShortName: "1"), "missing id not inferred")
        expect(OiseMobDisruptionFormatting.lineMatches(apiLine: metro.affectedLines[0], routeShortName: "wrong", routeId:"IDFM:C00001"), "identity wins over printed number")
        for entities in [[["routeId":"IDFM:C99999"]], [["agencyId":"IDFM:1"]], [["stopId":"IDFM:S1"]], [["tripId":"IDFM:T1"]], [["routeId":"IDFM:C00001", "routeType":3]], [["routeId":"IDFM:C00001", "directionId":4]]] as [[[String:Any]]] {
            expect(try mapped(entities.map { alert(entities:[$0]) }).isEmpty, "unknown or incompatible scopes not broadened")
        }
        let periods = [["start":iso(fixedNow.addingTimeInterval(-100)),"end":iso(fixedNow.addingTimeInterval(-10))],["start":iso(fixedNow.addingTimeInterval(10)),"end":iso(fixedNow.addingTimeInterval(60))]]
        let gap = try mapped([alert(periods:periods)])[0]
        expect(OiseMobDisruptionFormatting.isRelevant(gap, at: fixedNow), "future next interval visible")
        expect(OiseMobDisruptionFormatting.periodLabel(gap)?.hasPrefix("Du ") == true, "bounded period label")
        expect(OiseMobDisruptionFormatting.statusOf(gap, at: fixedNow) == .upcoming, "gap is upcoming")
        expect(!OiseMobDisruptionFormatting.isCurrentlyActive(gap, at: fixedNow, observedAt:fixedNow), "no bridge across gap")
        expect(OiseMobDisruptionFormatting.isCurrentlyActive(gap, at: fixedNow.addingTimeInterval(10), observedAt:fixedNow), "period start inclusive")
        expect(!OiseMobDisruptionFormatting.isCurrentlyActive(gap, at: fixedNow.addingTimeInterval(60), observedAt:fixedNow), "period end exclusive")
        expect(!OiseMobDisruptionFormatting.isRelevant(gap, at: fixedNow.addingTimeInterval(61)), "all periods ended")
        expect(!OiseMobDisruptionFormatting.isCurrentlyActive(gap, at: fixedNow.addingTimeInterval(20), observedAt:fixedNow.addingTimeInterval(121)), "selected date cannot revive stale feed")
        expect(try mapped([alert(periods:[["end":iso(fixedNow)]])]).isEmpty, "ended-only hidden")
        expect(try mapped([alert(periods:[["start":iso(fixedNow.addingTimeInterval(20))]])]).count == 1, "open end future")
        for change in [["source":"wrong"],["expiresAt":iso(fixedNow)],["feedTimestamp":iso(fixedNow.addingTimeInterval(-601))],["feedTimestamp":iso(fixedNow.addingTimeInterval(2))],["expiresAt":iso(fixedNow.addingTimeInterval(301))],["fetchedAt":"nonsense"]] {
            do { _ = try IDFMTrafficService.decode(envelope([alert()], overriding:change), at:fixedNow); fatalError("invalid envelope accepted") } catch { checks += 1 }
        }
        do { _ = try IDFMTrafficService.decode(envelope([alert(), alert()]),at:fixedNow); fatalError("duplicate IDs") } catch { checks += 1 }
        do { _ = try IDFMTrafficService.decode(Data(count:4*1024*1024+1),at:fixedNow); fatalError("oversized") } catch { checks += 1 }
        for url in ["javascript:alert(1)","https://user:pass@example.com"] {
            var a = alert(); a["url"]=url
            expect(try mapped([a])[0].attachments.isEmpty, "unsafe URL discarded")
        }
        var link = alert(); link["url"]="https://example.com/traffic"
        expect(try mapped([link])[0].attachments.count == 1, "public https attachment")
        var sharedStopAlert = alert(entities:[["routeId":"IDFM:C01420"],["routeId":"IDFM:C00710"]])
        sharedStopAlert["title"] = "Bus 71 : Travaux - Arrêt(s) non desservi(s)"
        expect(try mapped([sharedStopAlert])[0].affectedLines.map(\.id) == ["IDFM:C00710"], "shared stop must not leak bus 71 notice to N12")
        sharedStopAlert["title"] = "Bus N12 - Travaux"
        expect(try mapped([sharedStopAlert])[0].affectedLines.map(\.id) == ["IDFM:C01420"], "unique dash bus heading narrows supplied IDs")
        sharedStopAlert["title"] = "Bus N12 : Travaux"
        sharedStopAlert["informedEntities"] = [["routeId":"IDFM:C00710"]]
        expect(try mapped([sharedStopAlert]).isEmpty, "title must never add missing route association")
        sharedStopAlert["title"] = "Bus 1 : Travaux"
        sharedStopAlert["informedEntities"] = [["routeId":"IDFM:C00001"],["routeId":"IDFM:C00002"]]
        expect(try mapped([sharedStopAlert])[0].affectedLines.map(\.id) == ["IDFM:C00002"], "bus 1 title must not attach to metro 1")
        for title in ["Travaux", "Bus N12 et 71 : Travaux", "Bus N12 / 71 : Travaux", "Bus N12 - 71 : Travaux", "Bus N12, 71 : Travaux"] {
            expect(IDFMTrafficService.singleBusNumber(in:title) == nil, "general or multi-line title is not narrowed")
        }
        sharedStopAlert["title"] = "Bus N12 et 71 : Travaux"
        sharedStopAlert["informedEntities"] = [["routeId":"IDFM:C01420"],["routeId":"IDFM:C00710"]]
        expect(try mapped([sharedStopAlert])[0].affectedLines.count == 2, "multi-line selector associations preserved")
        let clock=Clock()
        let sharedFetcher=Fetcher(clock)
        let service=IDFMTrafficService(loader:{ try await sharedFetcher.fetch($0) }, catalogue:{ routes }, now:{ clock.now() })
        async let first=service.fetchDisruptions(); async let second=service.fetchDisruptions()
        let values=try await(first,second)
        expect(values.0.count == 1 && values.1.count == 1, "coalesced readers receive data")
        expect(await service.refreshDelay() == 120, "max two-minute refresh")
        let count1=await sharedFetcher.count; expect(count1 == 1, "one shared request")
        _ = try await service.fetchDisruptions()
        let count2=await sharedFetcher.count; expect(count2 == 1, "fresh cache reused")
        let ids=await service.disruptedRouteIds(); expect(ids == ["IDFM:C01420"], "badge keys exact raw ids")
        expect(await service.disruptionsForLine(routeId:"IDFM:C00001", activeOnlyAt:nil).isEmpty, "line filter exact")
        clock.advance(121); await sharedFetcher.setFailing()
        do { _ = try await service.fetchDisruptions(); fatalError("stale served") } catch { checks += 1 }
        expect(await service.freshExpiry() == nil, "failed refresh clears freshness")
        do { _ = try await service.fetchDisruptions(); fatalError("cooldown served") } catch { checks += 1 }
        let count3=await sharedFetcher.count; expect(count3 == 2, "bounded retry cooldown")
        print("IDFM traffic: \(checks) checks PASS")
    }
}

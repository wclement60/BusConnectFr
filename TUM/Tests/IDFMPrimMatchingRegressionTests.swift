import Foundation

// Both production parsers and the matcher are compiled whole. Only external
// dependencies and HTTP are replaced; the service parses the captured raw grid.
enum SupabaseService { static func normalizedNetworkId(_ id: String) -> String { id.uppercased() } }
enum IDFMTransportSource {
    static let networkId = "IDFM"
    static func matches(_ id: String) -> Bool { id.uppercased() == "IDFM" }
}
struct IDFMStopMetadata {
    let stopId: String
    let primQuayRef: String?
    let primStopAreaRef: String?
    let transportMode: Int?
}
actor IDFMTransportService {
    static let shared = IDFMTransportService()
    func primStopMetadata(id: String) async -> IDFMStopMetadata? { nil }
    func directionNames(routeId: String) async throws -> [Int: String] { [1: "Cergy", 2: "Torcy"] }
}
struct CitywaySDHResolvedLine {
    let lineId: Int; let baseURL: String; let networkId: String; let routeId: String; let lineNumber: String?
}
enum CitywaySDHLineResolver {
    static func resolve(networkId: String, routeShortName: String, routeId: String) async -> CitywaySDHResolvedLine? {
        CitywaySDHResolvedLine(lineId: routeId == "IDFM:C01680" ? 15436 : 15492, baseURL: "https://idfm-fixture.invalid", networkId: networkId,
                               routeId: routeId, lineNumber: routeShortName)
    }
}

private let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
private final class FixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "idfm-fixture.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let data: Data
        if url.path.contains("Schedules/Line"), query["date"] == "2026-09-27_00-00" {
            precondition(query["realTime"] == "false" && query["nbItems"] == "2000")
            if url.path.hasSuffix("/15436"), query["direction"] == "2" {
                data = try! Data(contentsOf: fixtures.appendingPathComponent("cityway-bus35-2026-09-27-direction2-sample.json"))
            } else if url.path.hasSuffix("/15436") {
                data = Data("{\"stopHours\":[],\"totalVehicleJourneys\":0}".utf8)
            } else if let full = ProcessInfo.processInfo.environment["IDFM_MATCHING_FULL_GRID_DIR"] {
                data = try! Data(contentsOf: URL(fileURLWithPath: full).appendingPathComponent("tum-cityway-rera-2026-09-27-dir\(query["direction"]!).json"))
            } else if query["direction"] == "2" {
                data = try! Data(contentsOf: fixtures.appendingPathComponent("cityway-rera-2026-09-27-direction2-sample.json"))
            } else { data = Data("{\"stopHours\":[],\"totalVehicleJourneys\":0}".utf8) }
        } else if url.path.contains("Schedules/Line") {
            data = Data("{\"stopHours\":[],\"totalVehicleJourneys\":0}".utf8)
        } else { data = Data("{\"Data\":[]}".utf8) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main private struct Tests {
    static func main() async throws {
        var checks = 0
        func require(_ condition: Bool, _ reason: String) { precondition(condition, reason); checks += 1 }
        let data = try Data(contentsOf: fixtures.appendingPathComponent("prim-rera-matching-2026-09-27.json"))
        let now = IDFMPrimParser.date("2026-09-27T03:11:57Z")!
        let snapshot = try IDFMPrimParser.snapshot(data: data, now: now)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        let service = CitywayLineScheduleService(session: URLSession(configuration: config), now: { now })
        let bundle = try await service.load(networkId: "IDFM", routeShortName: "A", routeId: "IDFM:C01742", date: now)
        let schedules = Array(bundle.schedules.values)
        let grid = bundle.schedules[2]!
        let trip = 126665940
        let nanterre = grid.stops.first { $0.id == 59078 }!
        let nanterreCell = grid.cell(stop: nanterre, tripId: trip)!
        require(nanterre.code == "IDFM:monomodalStopPlace:43169" && nanterreCell.displayTime == "05:14",
                "Captured screenshot course and official station identity are present in the actual parsed grid")
        require(nanterreCell.arrivalDate == IDFMPrimParser.date("2026-09-27T03:12:00Z"),
                "Production normalization retains the separately published arrival")
        let start = Date()
        let matched = IDFMPrimMatcher.matches(snapshot: snapshot, routeId: "IDFM:C01742", schedules: schedules, at: now)
        let elapsed = Date().timeIntervalSince(start)
        print("RER A matcher: \(schedules.reduce(0) { $0 + $1.trips.count }) trips, \(snapshot.calls.count) calls, \(matched.count) matches, \(String(format: "%.4f", elapsed))s")
        if ProcessInfo.processInfo.environment["IDFM_MATCHING_BENCHMARK_ONLY"] == "1" { return }
        require(matched.count == 1 && matched[0].tripId == trip && matched[0].direction == 2,
                "The actual fresh PRIM OPPE course identifies only screenshot course126665940, not later OPPE/QURI neighbours")
        require(matched[0].journeyRef.contains("2b5400b2") && matched[0].callsByStopOrder.count == 16,
                "All sixteen remaining published station events support the unique correspondence")
        let forecast = matched[0].callsByStopOrder[nanterre.order]!
        require(forecast.aimedDeparture == IDFMPrimParser.date("2026-09-27T03:14:10Z")
                && forecast.expectedDeparture == IDFMPrimParser.date("2026-09-27T03:11:44Z"),
                "Preserve precise official aimed and expected times after matching minute-resolution schedule")

        var cells = grid.cells
        for (order, row) in grid.cells {
            if let cell = row[trip] { cells[order]?[999] = cell }
        }
        let duplicate = CitywayScheduleTrip(id: 999, destination: "Torcy", firstDate: grid.trips.first { $0.id == trip }!.firstDate)
        let ambiguous = CitywayLineSchedule(direction: grid.direction, directionName: grid.directionName,
            stops: grid.stops, trips: grid.trips + [duplicate], cells: cells)
        require(IDFMPrimMatcher.matches(snapshot: snapshot, routeId: "IDFM:C01742", schedules: [ambiguous], at: now).isEmpty,
                "Two courses with the same multi-station minute signature are ambiguous, never nearest-selected")
        var conflictCalls = snapshot.freshCalls(at: now)
        let index = conflictCalls.firstIndex { $0.stopRef == "STIF:StopArea:SP:43169:" }!
        conflictCalls[index].aimedDeparture = conflictCalls[index].aimedDeparture!.addingTimeInterval(60)
        let conflict = IDFMPrimSnapshot(calls: conflictCalls, fetchedAt: snapshot.fetchedAt, expiresAt: snapshot.expiresAt)
        require(IDFMPrimMatcher.matches(snapshot: conflict, routeId: "IDFM:C01742", schedules: schedules, at: now).isEmpty,
                "One contradictory station invalidates the candidate even when fifteen other stations agree")
        let single = IDFMPrimSnapshot(calls: [forecast], fetchedAt: snapshot.fetchedAt, expiresAt: snapshot.expiresAt)
        require(IDFMPrimMatcher.matches(snapshot: single, routeId: "IDFM:C01742", schedules: schedules, at: now).isEmpty,
                "One minute-resolution station never identifies a course")
        require(IDFMPrimMatcher.matches(snapshot: snapshot, routeId: "IDFM:C01742", schedules: schedules,
                at: now.addingTimeInterval(121)).isEmpty, "Matching never relaxes source freshness or proxy expiry")

        // The bus visible in the 16:11 screenshot has an estimated map marker,
        // but the real line response publishes forecasts without any aimed
        // clock or Cityway course reference. Never label a neighbouring bus as
        // this timetable course merely because their expected minutes are close.
        let busNow = IDFMPrimParser.date("2026-09-27T14:12:47.608Z")!
        let busData = try Data(contentsOf: fixtures.appendingPathComponent("prim-bus35-line-2026-09-27.json"))
        let busSnapshot = try IDFMPrimParser.snapshot(data: busData, now: busNow)
        let busBundle = try await service.load(networkId: "IDFM", routeShortName: "35", routeId: "IDFM:C01680", date: busNow)
        let busGrid = busBundle.schedules[2]!
        let chapelle = busGrid.stops.first { $0.code == "IDFM:27889" }!
        require(busGrid.cell(stop: chapelle, tripId: 126646123)?.displayTime == "16:12",
                "The captured bus 35 course retains its actual 16:12 timetable at Place de la Chapelle")
        require(busSnapshot.calls.count == 60 && busSnapshot.freshCalls(at: busNow).count == 47,
                "The bus API is available; only 47 of its 60 forecasts are fresh")
        require(busSnapshot.calls.allSatisfy { $0.aimedArrival == nil && $0.aimedDeparture == nil },
                "The actual bus response supplies no theoretical reference for computing delay")
        require(busSnapshot.freshCalls(at: busNow).contains {
            $0.stopRef == "STIF:StopPoint:Q:27889:" && ($0.expectedDeparture ?? .distantPast) > busNow
        }, "Future forecasts at the exact selected-course stop exist independently of its identity")
        require(IDFMPrimMatcher.matches(snapshot: busSnapshot, routeId: "IDFM:C01680",
                schedules: Array(busBundle.schedules.values), at: busNow).isEmpty,
                "Expected-only bus journeys cannot silently replace the selected Cityway course")
        print("IDFM real RER matching: \(checks) regression checks passed")
    }
}

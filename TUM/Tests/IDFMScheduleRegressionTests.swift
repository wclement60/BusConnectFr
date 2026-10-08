import Foundation

// The runner compiles the entire production schedule service. Only dependencies
// outside that file are replaced, and every HTTP response comes through URLProtocol.
enum SupabaseService {
    static func normalizedNetworkId(_ id: String) -> String { id.uppercased() }
}

enum IDFMTransportSource {
    static let networkId = "IDFM"
    static func matches(_ id: String) -> Bool { id.uppercased() == "IDFM" }
}

actor IDFMTransportService {
    static let shared = IDFMTransportService()
    func directionNames(routeId: String) async throws -> [Int: String] {
        if routeId == "IDFM:15974" { return [2: "Les Vignes"] }
        if routeId == "IDFM:15171" {
            return [1: "Porte de Clignancourt", 2: "Bagneux - Lucie Aubrac"]
        }
        return [1: routeId == "IDFM:800" ? "Château de Vincennes / Noisy-le-Grand" : "Château de Vincennes", 2: "La Défense"]
    }
}

struct CitywaySDHResolvedLine: Sendable {
    let lineId: Int
    let baseURL: String
    let networkId: String
    let routeId: String
    let lineNumber: String?
}

enum CitywaySDHLineResolver {
    static func resolve(networkId: String, routeShortName: String,
                        routeId: String) async -> CitywaySDHResolvedLine? {
        guard let lineId = Int(routeId.split(separator: ":").last ?? "") else { return nil }
        return CitywaySDHResolvedLine(lineId: lineId, baseURL: "https://idf-schedules.invalid",
                                      networkId: networkId, routeId: routeId, lineNumber: routeShortName)
    }
}

private let parisFormatter: DateFormatter = {
    let value = DateFormatter()
    value.locale = Locale(identifier: "en_US_POSIX")
    value.timeZone = TimeZone(identifier: "Europe/Paris")!
    value.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
    return value
}()

private func date(_ value: String) -> Date { parisFormatter.date(from: value)! }

private final class CacheClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date()
    func now() -> Date { lock.lock(); defer { lock.unlock() }; return value }
    func advance(_ seconds: TimeInterval) { lock.lock(); defer { lock.unlock() }; value.addTimeInterval(seconds) }
}

private let metro4FixtureURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("Fixtures/cityway-idfm-metro4-2026-09-27-direction2-sample.json")

private let busUFixtureURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("Fixtures/cityway-idfm-u-2026-09-27-direction2.json")

private final class ScheduleProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var recorded: [URLRequest] = []

    static func requests() -> [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "idf-schedules.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.recorded.append(request)
        // Build fixtures under the same lock because Foundation formatters are shared.
        let response = Self.response(for: request)
        Self.lock.unlock()
        let http = HTTPURLResponse(url: request.url!, statusCode: response.status,
                                   httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func response(for request: URLRequest) -> (status: Int, data: Data) {
        let url = request.url!
        let items = query(request)
        var json: [String: Any]
        if url.path.contains("GetLinesDetails") {
            json = ["Data": [["LineDirections": [
                ["Direction": 1, "Name": "12345"],
                ["Direction": 2, "Name": "67890"],
            ]]]]
        } else if url.path.contains("GetLinesShapes") {
            json = ["Data": [["LineDirection": 1, "Shape": "MULTILINESTRING((2.28 48.86,2.43 48.84))"]]]
        } else if url.path.contains("Schedules/Line/") {
            let lineId = Int(url.lastPathComponent)!
            let direction = Int(items["direction"] ?? "1")!
            let targetDay = (items["date"] ?? "").hasPrefix("2026-09-27")
            if lineId == 204 { return (204, Data()) }
            if lineId == 205 { return (200, Data()) }
            if lineId == 404 { return (404, Data("{}".utf8)) }
            if lineId == 500 { return (503, Data("{}".utf8)) }
            if lineId == 600 { return (200, Data("{\"totalVehicleJourneys\":1}".utf8)) }
            if lineId == 15974 {
                if targetDay && direction == 2 {
                    return (200, try! Data(contentsOf: busUFixtureURL))
                }
                // Faithful U failure case: the unpublished first direction has
                // no body and HTTP 204, even while direction 2 has eleven trips.
                return (204, Data())
            }
            if lineId == 206 {
                if targetDay && direction == 1 && items["nbItems"] == "2000" {
                    let truncated = schedule([(901, "2026-09-27T08:00:00", "2026-09-27T08:20:00")], total: 2001)
                    return (200, try! JSONSerialization.data(withJSONObject: truncated))
                }
                return (204, Data())
            }
            if lineId == 15171 {
                if targetDay && direction == 2 {
                    return (200, try! Data(contentsOf: metro4FixtureURL))
                }
                json = ["stopHours": [], "totalVehicleJourneys": 0]
            } else if lineId == 15172 && targetDay && direction == 1 {
                json = loopWithAdjacentDwell()
            } else if direction != 1 || lineId == 700 {
                json = ["stopHours": [], "totalVehicleJourneys": 0]
            } else if !targetDay {
                if lineId == 100 && (items["date"] ?? "").hasPrefix("2026-09-26") {
                    json = schedule([
                        (9001, "2026-09-26T04:00:00", "2026-09-26T04:20:00"),
                        (9002, "2026-09-26T23:50:00", "2026-09-27T00:10:00"),
                        (9003, "2026-09-27T00:30:00", "2026-09-27T00:50:00"),
                    ], total: 3)
                } else {
                    json = ["stopHours": [], "totalVehicleJourneys": 0]
                }
            } else {
                let count: Int
                let total: Int
                switch lineId {
                case 100: count = 333; total = 333
                case 101: count = 1; total = 1
                case 200: count = 199; total = 333
                case 300: count = min(Int(items["nbItems"] ?? "200")!, 2001); total = 2001
                case 400: count = 1; total = 10001
                case 800: count = 2; total = 2
                default: count = 0; total = 0
                }
                let start = date("2026-09-27T05:30:00")
                let interval: TimeInterval = lineId == 300 ? 25 : 120
                let journeys = (0..<count).map { index -> (Int, String, String) in
                    let first = start.addingTimeInterval(TimeInterval(index) * interval)
                    let last = first.addingTimeInterval(20 * 60)
                    return (10_000 + index, parisFormatter.string(from: first), parisFormatter.string(from: last))
                }
                json = schedule(journeys, total: total)
                if lineId == 800 {
                    var rows = json["stopHours"] as! [[String: Any]]
                    let hour = (rows[1]["hours"] as! [[String: Any]])[1]
                    rows.append(["order": 3, "stop": ["id": 3333, "name": "Noisy-le-Grand", "latitude": 48.8, "longitude": 2.5], "hours": [hour]])
                    json["stopHours"] = rows
                }
            }
        } else {
            return (404, Data("{}".utf8))
        }
        return (200, try! JSONSerialization.data(withJSONObject: json))
    }

    private static func schedule(_ journeys: [(Int, String, String)], total: Int) -> [String: Any] {
        let rows = (0..<2).map { index -> [String: Any] in
            let hours = journeys.map { id, first, last -> [String: Any] in
                ["dateTime": index == 0 ? first : last,
                 // Deliberately include RT fields even for theoretical requests.
                 "realDateTime": "2026-09-27T10:42:00", "isCanceled": true, "isDisrupted": true,
                 "destination": ["vehicleJourneyId": id, "name": id % 2 == 0 ? "NEGE" : "123456"]]
            }
            return ["order": index + 1,
                    "stop": ["id": index == 0 ? 1111 : 2222, "logicalId": index == 0 ? 11 : 22,
                             "name": index == 0 ? "La Défense" : "Château de Vincennes",
                             "latitude": 48.86, "longitude": 2.28 + Double(index) * 0.15,
                             "isFirst": index == 0, "isLast": index == 1],
                    "hours": hours]
        }
        return ["stopHours": rows, "totalVehicleJourneys": total]
    }

    private static func loopWithAdjacentDwell() -> [String: Any] {
        let visits: [(id: Int, name: String, time: String)] = [
            (7, "Gare", "08:00:00"),
            (8, "Centre", "08:05:00"),
            (8, "Centre", "08:06:00"),
            (7, "Gare", "08:12:00"),
            (70, "Gare", "08:13:00"),
            (9, "Terminus", "08:20:00"),
        ]
        return ["totalVehicleJourneys": 1, "stopHours": visits.enumerated().map { index, visit -> [String: Any] in
            ["order": index + 1,
             "stop": ["id": visit.id, "name": visit.name, "latitude": 48.85, "longitude": 2.35,
                      "isFirst": index == 0, "isLast": index == visits.count - 1],
             "hours": [["dateTime": "2026-09-27T\(visit.time)",
                        "destination": ["vehicleJourneyId": 901, "name": "Terminus"]]]]
        }]
    }
}

private func query(_ request: URLRequest) -> [String: String] {
    let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return Dictionary(uniqueKeysWithValues: items.compactMap { item in
        item.value.map { (item.name, $0) }
    })
}

@main
private struct IDFMScheduleRegressionTests {
    static func main() async throws {
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0, diskPath: nil)
        precondition(URLProtocol.registerClass(ScheduleProtocol.self))
        defer { URLProtocol.unregisterClass(ScheduleProtocol.self) }
        var checks = 0
        func require(_ condition: Bool, _ message: String) {
            precondition(condition, message)
            checks += 1
        }

        // At 00:15 in Paris it is still the previous day in the second runner timezone.
        // A French timetable must retain its service day when the phone is abroad.
        let requested = date("2026-09-27T00:15:00")
        let service = CitywayLineScheduleService.shared
        let names = await service.directionNames(networkId: "IDFM", routeShortName: "A", routeId: "IDFM:800")
        require(names == [1: "Château de Vincennes / Noisy-le-Grand", 2: "La Défense"] && ScheduleProtocol.requests().isEmpty,
                "IDFM direction preloading uses cached human catalogue labels without per-line HTTP")
        require(CitywayDirectionNamesMemory.peek(networkId: "IDFM", routeId: "IDFM:800") == names,
                "Direction labels are ready for the first frame")
        let offlineNames = await service.directionNames(networkId: "IDFM", routeShortName: "A", routeId: "IDFM:stale-numeric-id")
        require(offlineNames[1] == "Château de Vincennes", "Catalogue direction names do not require a current numeric line id")
        let bundle = try await service.load(networkId: "IDFM", routeShortName: "1", routeId: "IDFM:100", date: requested)
        let schedule = bundle.schedules[1]!
        require(schedule.trips.count == 335, "333 daily journeys plus 2 true overnight journeys survive the full load")
        require(schedule.trips.contains { $0.id == 10332 }, "The last journey beyond the old 200-column limit is retained")
        require(!schedule.trips.contains { $0.id == 9001 }, "Yesterday's early morning is never shifted onto today")
        require(schedule.trips.first?.id == 9002 && schedule.trips.first?.firstDate == date("2026-09-26T23:50:00"),
                "A crossing-midnight trip retains its previous-evening departure date")
        require(schedule.cells[2]?[9002]?.date == date("2026-09-27T00:10:00"), "Retain today's arrival after midnight")
        require(schedule.cells[1]?[9003]?.displayTime == "00:30", "Retain post-midnight departures published the day before")
        require(schedule.cells[1]?[10000]?.date == date("2026-09-27T05:30:00"),
                "Timezone-free Cityway dates mean Europe/Paris regardless of the device timezone")
        require(schedule.cells[1]?[10000]?.displayTime == "05:30", "Display official Paris time")
        require(schedule.cells.values.flatMap { $0.values }.allSatisfy {
            $0.realDate == nil && !$0.isCanceled && !$0.isDisrupted
        }, "Theoretical IDFM cells ignore unsolicited real-time fields")
        require(schedule.directionName == "Château de Vincennes" && bundle.directionNames[2] == "La Défense",
                "Published direction names survive the schedule load")
        require(schedule.trips.allSatisfy { $0.destination == "Château de Vincennes" },
                "IDFM mission and numeric codes become the actual served terminus in map and stop headsigns")
        require(schedule.stops.map(\.id) == [1111, 2222] && bundle.geometries[1]?.polylines.first?.count == 2,
                "API stops and geometry work without GTFS")
        let timetableRequests = ScheduleProtocol.requests().filter { $0.url!.path.contains("Schedules/Line/") }
        require(timetableRequests.count == 4, "Fetch both directions for today and yesterday")
        require(timetableRequests.allSatisfy { query($0)["realTime"] == "false" && query($0)["nbItems"] == "2000" },
                "Every IDFM request is theoretical with a full-day initial bound")
        require(Set(timetableRequests.compactMap { query($0)["date"] }) == ["2026-09-26_00-00", "2026-09-27_00-00"],
                "Use the two Paris service days with midnight query boundaries")
        let countBeforeCache = ScheduleProtocol.requests().count
        let cached = try await service.load(networkId: "IDFM", routeShortName: "1", routeId: "IDFM:100", date: requested)
        require(cached.schedules[1]?.trips.count == 335 && ScheduleProtocol.requests().count == countBeforeCache,
                "Reopening a loaded favourite reuses the complete bundle")
        require(!ScheduleProtocol.requests().contains { $0.url!.path.contains("GetLinesDetails") },
                "IDFM bundles use the shared catalogue instead of overriding it with per-line numeric names")
        let branches = try await service.load(networkId: "IDFM", routeShortName: "A", routeId: "IDFM:800", date: requested)
        require(branches.schedules[1]?.trips.map(\.destination) == ["Château de Vincennes", "Noisy-le-Grand"],
                "Each branch or short working keeps its own final served stop")
        require(branches.directionNames[1] == "Château de Vincennes / Noisy-le-Grand",
                "A direction retains all catalogue termini instead of a single trip's destination")

        let metro4 = try await service.load(networkId: "IDFM", routeShortName: "4", routeId: "IDFM:15171", date: requested)
        let metro4Schedule = metro4.schedules[2]!
        require(metro4Schedule.stops.count == 29, "The captured métro 4 arrival/departure pairs become 29 physical visits instead of 56 rows")
        require(Set(metro4Schedule.trips.map(\.id)) == [126603880, 126603881, 126604017],
                "All three captured journeys survive normalization")
        let simplonStops = metro4Schedule.stops.filter { $0.id == 32149 }
        require(simplonStops.count == 1 && simplonStops[0].order == 2,
                "Simplon appears once and retains the first sequence position")
        let simplon = metro4Schedule.cell(stop: simplonStops[0], tripId: 126604017)
        require(simplon?.date == date("2026-09-27T09:38:00") && simplon?.displayTime == "09:38",
                "The timetable and departure board use the departure time, not the 09:37 arrival")
        require(simplon?.arrivalDate == date("2026-09-27T09:37:00"),
                "The real 09:37 arrival remains available separately from the 09:38 departure")
        let gareEst = metro4Schedule.stops.first { $0.id == 32164 }!
        require(metro4Schedule.cell(stop: gareEst, tripId: 126604017)?.date == date("2026-09-27T09:44:00"),
                "A pair with an empty arrival row still retains its published departure")
        require(metro4Schedule.stops.first?.id == 51705 && metro4Schedule.stops.last?.id == 54500,
                "The original first and final stations remain in order")

        let loop = try await service.load(networkId: "IDFM", routeShortName: "1", routeId: "IDFM:15172", date: requested)
        let loopSchedule = loop.schedules[1]!
        require(loopSchedule.stops.map(\.id) == [7, 8, 7, 70, 9],
                "Collapse only adjacent equal identities: retain loops and neighboring platforms with the same name")
        let repeated = loopSchedule.stops.filter { $0.id == 7 }
        require(repeated.map(\.order) == [1, 4] && repeated.compactMap {
            loopSchedule.cell(stop: $0, tripId: 901)?.displayTime
        } == ["08:00", "08:12"], "Separate loop visits retain their own cells and timetable times")
        let centre = loopSchedule.stops.first { $0.id == 8 }!
        require(loopSchedule.cell(stop: centre, tripId: 901)?.date == date("2026-09-27T08:06:00")
                && loopSchedule.cell(stop: centre, tripId: 901)?.arrivalDate == date("2026-09-27T08:05:00"),
                "Collapsing a dwell still preserves its arrival and departure times")

        let busU = try await service.load(networkId: "IDFM", routeShortName: "U", routeId: "IDFM:15974", date: requested)
        require(busU.directionNames == [2: "Les Vignes"] && Set(busU.schedules.keys) == [2],
                "An absent direction returning HTTP 204 must not fail the published U direction")
        let busUSchedule = busU.schedules[2]!
        require(busUSchedule.trips.count == 11 && busUSchedule.stops.count == 12,
                "Load all eleven captured U journeys and all twelve loop visits")
        require(busUSchedule.stops.first?.id == 76672 && busUSchedule.stops.last?.id == 76672,
                "U retains its distinct departure and arrival visits at Les Vignes")
        require(busUSchedule.cells[1]?[126701739]?.date == date("2026-09-27T08:00:00")
                && busUSchedule.cells[12]?[126701739]?.date == date("2026-09-27T08:13:00"),
                "The captured U loop keeps its original departure and arrival times")
        let busURequests = ScheduleProtocol.requests().filter { $0.url?.path.contains("Schedules/Line/15974") == true }
        require(busURequests.count == 4 && Set(busURequests.compactMap { query($0)["direction"] }) == ["1", "2"],
                "Probe both API directions even when the catalogue labels only direction 2")
        require(Set(busURequests.compactMap { query($0)["date"] }) == ["2026-09-26_00-00", "2026-09-27_00-00"],
                "An empty prior service day must not discard today's U schedule")
        let requestsBeforeUReopen = ScheduleProtocol.requests().count
        let reopenedU = try await service.load(networkId: "IDFM", routeShortName: "U", routeId: "IDFM:15974", date: requested)
        require(reopenedU.schedules[2]?.trips.count == 11 && ScheduleProtocol.requests().count == requestsBeforeUReopen,
                "Cache and reopen the complete U bundle despite its unused direction returning 204")
        let nextU = await service.nextServiceDate(
            networkId: "IDFM", routeShortName: "U", routeId: "IDFM:15974",
            from: date("2026-09-26T00:00:00"), preferredDirection: 2
        )
        require(nextU == date("2026-09-27T00:00:00"), "Find the next operating day when the other direction returns 204")

        let noContent = try await service.load(networkId: "IDFM", routeShortName: "1", routeId: "IDFM:204", date: requested)
        require(noContent.schedules.values.allSatisfy { $0.trips.isEmpty } && !noContent.directionNames.isEmpty,
                "HTTP 204 for all initial direction/day requests is a valid day with no service")
        let requestsBeforeNoContentReopen = ScheduleProtocol.requests().count
        _ = try await service.load(networkId: "IDFM", routeShortName: "1", routeId: "IDFM:204", date: requested)
        require(ScheduleProtocol.requests().count == requestsBeforeNoContentReopen,
                "A legitimate 204 empty day can be cached without repeated failing requests")

        let expanded = try await service.load(networkId: "IDFM", routeShortName: "2", routeId: "IDFM:300", date: requested)
        require(expanded.schedules[1]?.trips.count == 2001, "Fetch every published journey when the API reports more than 2000")
        let expandedRequests = ScheduleProtocol.requests().filter { request in
            request.url?.lastPathComponent == "300" && query(request)["direction"] == "1"
                && query(request)["date"] == "2026-09-27_00-00"
        }
        require(expandedRequests.map { query($0)["nbItems"] } == ["2000", "2001"],
                "Retry with the declared total instead of silently accepting truncation")

        for lineId in [200, 205, 206, 400, 404, 500, 600] {
            do {
                _ = try await service.load(networkId: "IDFM", routeShortName: "1", routeId: "IDFM:\(lineId)", date: requested)
                fatalError("Incomplete, excessive or failed response must not become an empty timetable: \(lineId)")
            } catch CitywayLineScheduleError.unavailable { checks += 1 }
            let failedCache = await service.cachedIfFresh(networkId: "IDFM", routeId: "IDFM:\(lineId)", date: requested)
            require(failedCache == nil, "Never cache a failed schedule bundle")
        }
        require(!ScheduleProtocol.requests().contains { query($0)["nbItems"] == "10001" },
                "Keep oversized full-day requests bounded")
        let failedExpansion = ScheduleProtocol.requests().filter {
            $0.url?.lastPathComponent == "206" && query($0)["direction"] == "1"
                && query($0)["date"] == "2026-09-27_00-00"
        }
        require(failedExpansion.map { query($0)["nbItems"] } == ["2000", "2001"],
                "A 204 after the API promised 2001 journeys remains an unavailable result, never an empty success")

        let empty = try await service.load(networkId: "IDFM", routeShortName: "7", routeId: "IDFM:700", date: requested)
        require(empty.schedules.values.allSatisfy { $0.trips.isEmpty } && !empty.directionNames.isEmpty,
                "A successful zero-service response retains directions without fabricating trips")

        let theoretical = try await service.load(networkId: "IDFM", routeShortName: "1", routeId: "IDFM:101", date: requested)
        let realtime = try await service.load(networkId: "TOHM", routeShortName: "1", routeId: "TOHM:101", date: requested)
        let theoreticalCell = theoretical.schedules[1]?.cells[1]?[10000]
        let liveCell = realtime.schedules[1]?.cells[1]?[10000]
        require(theoreticalCell?.realDate == nil && theoreticalCell?.isCanceled == false,
                "Theoretical identity has no live state")
        require(liveCell?.realDate != nil && liveCell?.isCanceled == true && liveCell?.isDisrupted == true,
                "An existing realtime network retains its behaviour and cannot inherit the IDFM cache")
        require(realtime.schedules[1]?.trips.first?.destination == "NEGE", "Other networks retain source trip destinations")
        let otherRequests = ScheduleProtocol.requests().filter {
            $0.url?.lastPathComponent == "101" && query($0)["realTime"] == "true"
        }
        require(otherRequests.count == 4 && otherRequests.allSatisfy { query($0)["nbItems"] == "200" },
                "Other networks continue requesting their existing realtime endpoint")

        let cacheClock = CacheClock()
        let fastService = CitywayLineScheduleService(now: { cacheClock.now() })
        _ = try await fastService.load(networkId: "IDFM", routeShortName: "U", routeId: "IDFM:15974", date: requested)
        _ = try await fastService.load(networkId: "TOHM", routeShortName: "1", routeId: "TOHM:101", date: requested)
        cacheClock.advance(120)
        let beforeReturn = ScheduleProtocol.requests().count
        let reopened = try await fastService.load(networkId: "IDFM", routeShortName: "U", routeId: "IDFM:15974", date: requested)
        require(reopened.schedules[2]?.trips.count == 11 && ScheduleProtocol.requests().count == beforeReturn,
                "Returning to IDFM after two minutes reuses its theoretical grid without any network request")
        require(await fastService.cachedIfFresh(networkId: "TOHM", routeId: "TOHM:101", date: requested) == nil,
                "Other networks retain the existing 90-second freshness rule")
        _ = try await fastService.load(networkId: "IDFM", routeShortName: "U", routeId: "IDFM:15974", date: requested, force: true)
        let forcedRequests = Array(ScheduleProtocol.requests().dropFirst(beforeReturn))
        require(forcedRequests.filter { $0.url!.path.contains("Schedules/Line/") }.count == 4,
                "Explicit refresh bypasses every IDFM day/direction cache")
        cacheClock.advance(901)
        require(await fastService.cachedIfFresh(networkId: "IDFM", routeId: "IDFM:15974", date: requested) == nil,
                "An IDFM grid older than fifteen minutes requires refresh")
        let beforeExpiry = ScheduleProtocol.requests().count
        _ = try await fastService.load(networkId: "IDFM", routeShortName: "U", routeId: "IDFM:15974", date: requested)
        require(ScheduleProtocol.requests().count > beforeExpiry, "Expired theoretical schedules are refreshed")
        _ = try await fastService.load(networkId: "TOHM", routeShortName: "1", routeId: "TOHM:101", date: requested)
        for line in 701...709 {
            cacheClock.advance(1)
            _ = try await fastService.load(networkId: "IDFM", routeShortName: "Test", routeId: "IDFM:\(line)", date: requested)
        }
        require(await fastService.cachedIfFresh(networkId: "IDFM", routeId: "IDFM:15974", date: requested) == nil,
                "Only eight recent complete IDFM line/day bundles remain in memory")
        require(await fastService.cachedIfFresh(networkId: "TOHM", routeId: "TOHM:101", date: requested) != nil,
                "Bounding IDFM memory does not evict another network")
        print("IDFM schedules: \(checks) regression checks passed (device timezone \(TimeZone.current.identifier))")
    }
}

#!/usr/bin/env python3
"""Compile the production dated GTFS lookup against deterministic REST fixtures."""
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(os.environ.get('TUM_ROOT', str(Path(__file__).resolve().parents[1])))
source = (root / 'TUM/Core/Supabase/SupabaseService.swift').read_text()
lookup = source[source.index('    func lookupTripId(\n'):source.index('    private func lookupTripIdFromStorage(\n')]
clocks = source[source.index('    private static func clockLikePatterns('):source.index('    /// `needle` apparaît')]

fixture = r'''
import Foundation

struct AvailableTrip: Decodable {
    let tripId: String
    let networkId: String?
    let routeId: String?
    let directionId: Int?
    let tripHeadsign: String?
}
actor BusScheduleService {
    static let shared = BusScheduleService()
    func supportsStorage(networkId: String) -> Bool { true }
}
actor SupabaseService {
    var stops = Data("[]".utf8)
    var active: [String: Data] = [:]
    var failRPC = false
    var rpcCalls: [[String: String]] = []
    var stopQueries: [[String: String]] = []
    var storageCalls = 0
    func configure(stops: String, active: [String: String], failRPC: Bool = false) {
        self.stops = Data(stops.utf8)
        self.active = active.mapValues { Data($0.utf8) }
        self.failRPC = failRPC
        tripIdentityCandidatesCache = [:]
    }
    func fetch<T: Decodable>(from: String, query: [String: String], select: String, limit: Int) async throws -> [T] {
        precondition(from == "stop_times", "Dated lookup must not use unscoped trip metadata")
        stopQueries.append(query)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([T].self, from: stops)
    }
    func rpc<T: Decodable>(_ name: String, params: [String: Any], order: String? = nil) async throws -> [T] {
        precondition(name == "get_available_trips")
        let values = params.mapValues { String(describing: $0) }
        rpcCalls.append(values)
        // Suspend so two simultaneous lookups must share the actor's pending task.
        try await Task.sleep(nanoseconds: 1_000_000)
        if failRPC { throw NSError(domain: "offline", code: 1) }
        let key = values["p_current_date"]! + "|" + values["p_direction_id"]!
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([T].self, from: active[key] ?? Data("[]".utf8))
    }
    private func lookupTripIdFromStorage(networkId: String, routeId: String, stopId: String, clock: String, headsign: String?) async -> String? {
        storageCalls += 1
        return "legacy-storage"
    }
    private static func routeIdsMatch(_ a: String, _ b: String) -> Bool { a == b }
__PRODUCTION_LOOKUP__
__PRODUCTION_CLOCKS__
}

@main struct Tests {
    static func require(_ condition: Bool, _ message: String) {
        precondition(condition, message)
    }
    static func resolve(_ service: SupabaseService, date: Date?, direction: Int? = 1, headsign: String? = "Hôpital", clock: String = "15:10") async -> String? {
        await service.lookupTripId(networkId: "01-COROBVS", routeId: "C2", stopId: "BDELI5", clock: clock, directionId: direction, headsign: headsign, serviceDate: date)
    }
    static func main() async {
        let day = Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 11, hour: 12))!
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        let bothStops = #"[{"trip_id":"12090","departure_time":"15:10:00","arrival_time":"15:10:00"},{"trip_id":"12092","departure_time":"15:10:00","arrival_time":"15:10:00"}]"#
        let oneActive = #"[{"trip_id":"12092","network_id":"01-COROBVS","route_id":"C2","direction_id":1,"trip_headsign":"Hôpital"}]"#
        let bothActive = #"[{"trip_id":"12090","network_id":"01-COROBVS","route_id":"C2","direction_id":1,"trip_headsign":"Hôpital"},{"trip_id":"12092","network_id":"01-COROBVS","route_id":"C2","direction_id":1,"trip_headsign":"Hôpital"}]"#
        let service = SupabaseService()
        await service.configure(stops: bothStops, active: ["20260911|1": oneActive, "20260912|1": bothActive])
        require(await resolve(service, date: day) == "12092", "C2 must select active 12092 instead of inactive 12090")
        require(await service.storageCalls == 0, "Dated requests must bypass unfiltered storage")
        require(await resolve(service, date: tomorrow) == nil, "Another service day with two active candidates is ambiguous")
        let calls = await service.rpcCalls
        require(calls[0]["p_current_date"] == "20260911" && calls[0]["p_day_of_week"] == "5", "RPC must use the requested local service date")
        require(calls[0]["p_direction_id"] == "1" && calls[0]["p_route_id"] == "C2", "RPC must constrain direction and route")
        require(await resolve(service, date: nil) == "legacy-storage", "Existing undated callers retain storage behavior")

        let wrongMetadata = #"[{"trip_id":"12090","network_id":"OTHER","route_id":"C2","direction_id":1},{"trip_id":"12092","network_id":"01-COROBVS","route_id":"OTHER","direction_id":1},{"trip_id":"12092","network_id":"01-COROBVS","route_id":"C2","direction_id":0}]"#
        await service.configure(stops: bothStops, active: ["20260911|1": wrongMetadata])
        require(await resolve(service, date: day) == nil, "Other network/route/direction rows cannot identify the trip")

        let headed = #"[{"trip_id":"12090","route_id":"C2","direction_id":1,"trip_headsign":"Université"},{"trip_id":"12092","route_id":"C2","direction_id":1,"trip_headsign":"HOPITAL"}]"#
        await service.configure(stops: bothStops, active: ["20260911|1": headed])
        require(await resolve(service, date: day) == "12092", "An exact normalized headsign may disambiguate")
        require(await resolve(service, date: day, headsign: "Mairie") == nil, "An unknown headsign must not pick the first candidate")

        let concurrent = SupabaseService()
        await concurrent.configure(stops: bothStops, active: ["20260911|1": oneActive])
        async let first = resolve(concurrent, date: day)
        async let second = resolve(concurrent, date: day)
        let (a, b) = await (first, second)
        require(a == "12092" && b == "12092", "Concurrent callers must resolve consistently")
        require(await concurrent.rpcCalls.count == 1, "Concurrent lookups share active candidates")
        _ = await resolve(concurrent, date: day)
        require(await concurrent.rpcCalls.count == 1, "Adjacent trip lookups reuse the active-day candidates")

        let unavailable = SupabaseService()
        await unavailable.configure(stops: bothStops, active: [:])
        require(await resolve(unavailable, date: day) == nil, "No active candidates means no identity")
        _ = await resolve(unavailable, date: day)
        require(await unavailable.rpcCalls.count == 2, "Empty active results must remain retryable")
        await unavailable.configure(stops: bothStops, active: [:], failRPC: true)
        require(await resolve(unavailable, date: day) == nil, "RPC errors must fail closed")
        _ = await resolve(unavailable, date: day)
        require(await unavailable.rpcCalls.count == 4, "RPC failures must remain retryable")

        let night = SupabaseService()
        let nightStops = #"[{"trip_id":"12092","departure_time":"24:30:00","arrival_time":"24:30:00"}]"#
        await night.configure(stops: nightStops, active: ["20260911|1": oneActive])
        require(await resolve(night, date: day, clock: "00:30") == "12092", "GTFS times after midnight retain the service day")
        require(await night.stopQueries.last?["or"]?.contains("24:30:*") == true, "The stop-time query must include the extended GTFS clock")
        require(await resolve(night, date: day, clock: "48:30") == nil, "Invalid clocks are rejected")

        let truncated = SupabaseService()
        let repeated = Array(repeating: #"{"trip_id":"12092","departure_time":"15:10:00","arrival_time":"15:10:00"}"#, count: 201).joined(separator: ",")
        await truncated.configure(stops: "[" + repeated + "]", active: ["20260911|1": oneActive])
        require(await resolve(truncated, date: day) == nil, "Truncated stop-time results cannot prove uniqueness")
        print("PASS: production dated trip identity, calendar, direction, headsign, storage bypass, ambiguity, cache, retries, midnight, truncation")
    }
}
'''.replace('__PRODUCTION_LOOKUP__', lookup).replace('__PRODUCTION_CLOCKS__', clocks)

with tempfile.TemporaryDirectory(prefix='tum-trip-identity-') as temp:
    directory = Path(temp)
    swift = directory / 'TripIdentityTests.swift'
    swift.write_text(fixture)
    executable = directory / 'tests'
    subprocess.run(['xcrun', 'swiftc', '-module-cache-path', str(directory / 'module-cache'), '-parse-as-library', str(swift), '-o', str(executable)], check=True)
    subprocess.run([str(executable)], check=True)

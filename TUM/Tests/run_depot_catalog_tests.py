#!/usr/bin/env python3
"""Verify shared depot lookup, persistence, pagination and offline behavior."""
from pathlib import Path
import subprocess
import tempfile


def block(source, marker):
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    opening = source.index('{', start)
    depth = 0
    for index in range(opening, len(source)):
        if source[index] == '{':
            depth += 1
        elif source[index] == '}':
            depth -= 1
            if depth == 0:
                return source[start:index + 1]
    raise AssertionError(marker)


root = Path(__file__).resolve().parents[1]
source = (root / 'Core/Cityway/CitywaySDHVehicleService.swift').read_text()
fixture = r'''
import Foundation
import CoreLocation
import Combine

// IMPLEMENTATION

private actor SupabaseService {
    static let shared = SupabaseService()
    func fetch(from: String, select: String, order: String, limit: Int, offset: Int) async throws -> [CitywayDepotDestination.Record] { [] }
}
private enum Offline: Error { case disconnected }

@main
private struct Tests {
    @MainActor
    static func main() async throws {
        var count = 0
        func check(_ condition: Bool, _ message: String) {
            precondition(condition, message)
            count += 1
        }
        typealias Record = CitywayDepotDestination.Record
        func row(_ id: String = "1", network: String? = nil, active: Bool = true, latitude: Double = 49.1) -> Record {
            Record(id: id, name: "DEPOT TEST", networkId: network, city: "Test", latitude: latitude, longitude: 2.4, isActive: active)
        }
        let global = row()
        let local = row("2", network: "TOHM", latitude: 49.2)
        func location(_ rows: [Record]?, network: String = "TOHM", name: String = "Vers DÉPÔT  TEST") -> CitywayDepotDestination.Location? {
            CitywayDepotDestination.location(for: name, networkId: network, catalog: rows)
        }
        check(location([global])?.coordinate.latitude == 49.1, "Normalize accents, prefix and whitespace")
        check(location([global, local])?.coordinate.latitude == 49.2, "Network-specific overrides global")
        check(location([local], network: "OTHER") == nil, "Never borrow a depot from another network")
        check(location([global, row("2", network: "TOHM", active: false)]) == nil, "Disabled local depot overrides global")
        check(location([row(active: false)]) == nil, "Disabled global depot has no coordinate")
        check(location([row(latitude: 95)]) == nil, "Invalid cached coordinates stay off the map")
        check(location(nil, name: "DEPOT CREIL RD") != nil, "Keep Creil before first server response")
        check(location([], name: "DEPOT CREIL RD") == nil, "Successful empty catalog is authoritative")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let decoded = try decoder.decode(Record.self, from: Data(#"{"id":"1","name":"DEPOT TEST","network_id":"TOHM","city":"Test","latitude":49.1,"longitude":2.4,"is_active":true}"#.utf8))
        check(decoded.networkId == "TOHM" && decoded.isActive, "Supabase snake_case decodes correctly")

        let suite = "depot-catalog-tests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var shouldFail = true
        var remote = [global]
        var calls = 0
        let catalog = CitywayDepotCatalog(preferences: defaults) { _, _ in
            calls += 1
            if shouldFail { throw Offline.disconnected }
            try await Task.sleep(nanoseconds: 10_000_000)
            return remote
        }
        await catalog.refresh(force: true)
        check(catalog.records == nil, "First failed load preserves bundled fallback")
        shouldFail = false
        await catalog.refresh(force: true)
        check(catalog.records == [global] && catalog.revision == 1, "Publish successful remote catalog")
        let remembered = CitywayDepotCatalog(preferences: defaults) { _, _ in throw Offline.disconnected }
        check(remembered.records == [global], "Restore last complete catalog offline")
        shouldFail = true
        await catalog.refresh(force: true)
        check(catalog.records == [global], "Network failure does not erase depot coordinates")
        shouldFail = false
        remote = []
        await catalog.refresh(force: true)
        check(catalog.records == [], "Removal replaces old local entries")
        let emptyRemembered = CitywayDepotCatalog(preferences: defaults) { _, _ in throw Offline.disconnected }
        check(emptyRemembered.location(for: "DEPOT CREIL RD", networkId: "TOHM") == nil,
              "Empty catalog survives restart without resurrecting Creil")
        let callsBefore = calls
        async let a: Void = catalog.refresh(force: true)
        async let b: Void = catalog.refresh(force: true)
        _ = await (a, b)
        check(calls == callsBefore + 1, "Concurrent screens share one download")
        await catalog.refresh()
        check(calls == callsBefore + 1, "Ordinary refresh respects the TTL")
        var offsets: [Int] = []
        let fullPage = (0..<500).map { row(String($0)) }
        let paginated = CitywayDepotCatalog(preferences: defaults) { offset, size in
            offsets.append(offset)
            return offset == 0 ? fullPage : [local]
        }
        await paginated.refresh(force: true)
        check(paginated.records?.count == 501 && offsets == [0, 500], "Fetch catalog beyond one PostgREST page")
        let partial = CitywayDepotCatalog(preferences: defaults) { offset, _ in
            if offset > 0 { throw Offline.disconnected }
            return fullPage
        }
        await partial.refresh(force: true)
        check(partial.records?.count == 501, "Failed later page preserves last complete snapshot")
        print("Depot catalog regression tests passed: \(count) checks")
    }
}
'''
fixture = fixture.replace('// IMPLEMENTATION', block(source, 'enum CitywayDepotDestination {') + '\n@MainActor\n' + block(source, 'final class CitywayDepotCatalog:'))
with tempfile.TemporaryDirectory(prefix='tum-depot-catalog-tests-') as directory:
    temp = Path(directory)
    swift = temp / 'DepotCatalogTests.swift'
    executable = temp / 'depot-catalog-tests'
    swift.write_text(fixture)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'), str(swift), '-o', str(executable)], check=True, timeout=60)
    subprocess.run([str(executable)], check=True, timeout=30)

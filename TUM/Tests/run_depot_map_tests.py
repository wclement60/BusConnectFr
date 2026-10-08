#!/usr/bin/env python3
"""Exercise depot routing/caching and map identity without live network calls."""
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
shapes = (root / 'Core/Maps/ManualNetworkShapes.swift').read_text()
screen = (root / 'Features/Lines/LineScheduleMapView.swift').read_text()
fixture = r'''
import Foundation
import CoreLocation

// MAP_MODELS

private enum RoutingFixture {
    static var response: [CLLocationCoordinate2D] = []
    static var requests: [[CLLocationCoordinate2D]] = []
    private static let lock = NSLock()
    private static let cacheDuration: TimeInterval = 3600
    private static var cache: [String: (shapes: [[CLLocationCoordinate2D]], timestamp: Date)] = [:]
    private static func fetchMapboxRoute(for batch: [CLLocationCoordinate2D]) async -> [CLLocationCoordinate2D] {
        requests.append(batch)
        return response
    }
    // ROUTING
    // SIGNATURE
}

@main
private struct Tests {
    static func main() async {
        var count = 0
        func check(_ condition: Bool, _ message: String) {
            precondition(condition, message)
            count += 1
        }
        let origin = CLLocationCoordinate2D(latitude: 49.30, longitude: 2.50)
        let depot = CLLocationCoordinate2D(latitude: 49.272421, longitude: 2.495467)
        let bend = CLLocationCoordinate2D(latitude: 49.29, longitude: 2.48)
        RoutingFixture.response = [origin, bend, depot]
        let first = await RoutingFixture.generateDepotLeg(from: origin, to: depot)
        check(first.count == 3 && first[1].longitude == bend.longitude, "Use Directions geometry, not a straight connector")
        check(RoutingFixture.requests[0].count == 2 && RoutingFixture.requests[0][0].latitude == origin.latitude
              && RoutingFixture.requests[0][1].latitude == depot.latitude, "Route in terminus-to-depot order")
        _ = await RoutingFixture.generateDepotLeg(from: origin, to: depot)
        check(RoutingFixture.requests.count == 1, "Cache by endpoints")
        let alternate = CLLocationCoordinate2D(latitude: 49.31, longitude: 2.51)
        RoutingFixture.response = []
        let failed = await RoutingFixture.generateDepotLeg(from: alternate, to: depot)
        check(failed.isEmpty, "Failed API leaves no invented straight shape")
        RoutingFixture.response = [alternate, bend, depot]
        _ = await RoutingFixture.generateDepotLeg(from: alternate, to: depot)
        check(RoutingFixture.requests.count == 3, "Do not cache failures")
        let invalid = await RoutingFixture.generateDepotLeg(from: CLLocationCoordinate2D(latitude: .nan, longitude: 0), to: depot)
        check(invalid.isEmpty && RoutingFixture.requests.count == 3, "Reject invalid endpoints before network")
        RoutingFixture.response = [origin, CLLocationCoordinate2D(latitude: 95, longitude: 0)]
        let malformed = await RoutingFixture.generateDepotLeg(from: depot, to: origin)
        check(malformed.isEmpty, "Reject invalid route geometry")
        RoutingFixture.response = [depot, bend, origin]
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await RoutingFixture.generateDepotLeg(from: depot, to: origin)
        }.value
        check(cancelled.isEmpty, "Do not publish a cancelled request")
        let endpoint = LineScheduleDepotMapEndpoint(name: "DEPOT CREIL RD", city: "Creil", latitude: depot.latitude, longitude: depot.longitude)
        let request = LineScheduleDepotRouteRequest(networkId: "TOHM", routeId: "DIM", originLatitude: origin.latitude,
            originLongitude: origin.longitude, destination: endpoint)
        let changed = LineScheduleDepotRouteRequest(networkId: "TOHM", routeId: "DIM", originLatitude: alternate.latitude,
            originLongitude: alternate.longitude, destination: endpoint)
        check(request != changed, "A different terminus invalidates an in-flight response")
        check(endpoint.coordinate.latitude == depot.latitude, "Marker uses supplied depot coordinate")
        check(RoutingFixture.polylineSignature([[origin, depot]]) != RoutingFixture.polylineSignature([[alternate, depot]]),
              "Same-count route replacements still redraw overlays")
        print("Depot map regression tests passed: \(count) checks")
    }
}
'''
fixture = fixture.replace('// MAP_MODELS', '\n'.join(block(screen, marker) for marker in [
    'private struct LineScheduleDepotMapEndpoint:', 'private struct LineScheduleDepotRouteRequest:',
]))
fixture = fixture.replace('// ROUTING', '\n'.join(block(shapes, marker) for marker in [
    'static func generateDepotLeg(', 'private static func cachedShapes(', 'private static func storeCache(',
]))
fixture = fixture.replace('// SIGNATURE', block(screen, 'static func polylineSignature('))
with tempfile.TemporaryDirectory(prefix='tum-depot-map-tests-') as directory:
    temp = Path(directory)
    source = temp / 'DepotMapTests.swift'
    executable = temp / 'depot-map-tests'
    source.write_text(fixture)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'), str(source), '-o', str(executable)], check=True, timeout=60)
    subprocess.run([str(executable)], check=True, timeout=30)

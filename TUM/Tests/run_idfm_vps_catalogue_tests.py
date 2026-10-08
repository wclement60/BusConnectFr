#!/usr/bin/env python3
"""Test published IDFM navigation and presentation without HTTP, SQL or SwiftUI."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]


def block(source, marker):
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    depth = 0
    for end in range(source.index("{", start), len(source)):
        depth += (source[end] == "{") - (source[end] == "}")
        if depth == 0:
            return source[start:end + 1].replace("private ", "")
    raise AssertionError(marker)


lines = (root / "Features/Lines/LinesView.swift").read_text()
direction = (root / "Features/Lines/DirectionView.swift").read_text()
provider = (root / "Core/Cityway/IDFMTransportSource.swift").read_text()
client = (root / "Core/GTFS/GTFSPrototypeClient.swift").read_text()
adapter = (root / "Core/GTFS/GTFSAppDataService.swift").read_text()
timeline = (root / "Features/Lines/LineScheduleMapView.swift").read_text()
realtime = (root / "Core/Supabase/SupabaseService.swift").read_text()
snapshot = block(realtime, "struct TripRealtimeSnapshot {")
fixture = (root / "Tests/IDFMVPSCatalogueRegressionTests.swift").read_text()
parts = {
    "// EXTRACTED_SOURCE": "\n".join(block(provider, marker) for marker in [
        "static func matches(_ networkId:", "static func category(for route:",
        "static func badgeMode(for route:", "static func badgeLabel(for route:",
    ]),
    "// EXTRACTED_CATEGORY": block(provider, "enum IDFMTransportCategory:"),
    "// EXTRACTED_INDEX": "\n".join(block(lines, marker) for marker in [
        "struct LinesRouteSection:", "struct LinesCatalogueIndex {",
    ]),
    "// EXTRACTED_SELECTION": block(lines, "func selectRoute(_ route:"),
    "// EXTRACTED_DIRECTION_VISIBILITY": block(direction, "static func hidesGtfsTermini("),
    "// EXTRACTED_ROUTE_MODEL": block(client, "struct GTFSPrototypeRoute:") + "\n" + block(client, "private extension KeyedDecodingContainer"),
    "// EXTRACTED_ROUTE_ADAPTER": block(adapter, "private static func appRoute("),
    "// EXTRACTED_TIMELINE_POLICY": block(timeline, "enum LineScheduleSourcePolicy {") + "\n" + block(timeline, "enum LineSchedulePublishedForecast {"),
    "// EXTRACTED_STOP_LAUNCH": block(timeline, "private func openStopSchedule("),
    "// EXTRACTED_SNAPSHOT": "struct TripRealtimeSnapshot {\n" + "\n".join(
        line for line in snapshot.splitlines() if line.startswith(("    let ", "    var ")) and "{" not in line
    ) + "\n" + block(snapshot, "func isFresh(") + "\n}",
}
for marker, content in parts.items():
    assert fixture.count(marker) == 1, marker
    fixture = fixture.replace(marker, content)

# SwiftUI's lifecycle cannot be compiled by this Foundation fixture. Its early
# return must precede any Cityway catalogue or direction lookup.
assert ".task {\n            // Published IDFM schedules" in direction
lifecycle = direction.split(".task {\n            // Published IDFM schedules", 1)[1].split(".onChange", 1)[0]
published_marker = "if IDFMTransportSource.matches(route.networkId), GTFSAppSource.isEnabled(networkId: route.networkId) {"
published_branch = block(lifecycle, published_marker)
assert "applyCitywayTerminiIfNeeded" not in published_branch
assert published_branch.rsplit("}", 1)[0].rstrip().endswith("return")
assert lifecycle.index(published_branch) < lifecycle.index("await applyCitywayTerminiIfNeeded()")

with tempfile.TemporaryDirectory(prefix="idfm-vps-catalogue-tests-") as directory:
    temp = Path(directory)
    swift = temp / "IDFMVPSCatalogueTests.swift"
    binary = temp / "tests"
    swift.write_text(fixture)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                    "-module-cache-path", str(temp / "modules"), str(swift), "-o", str(binary)],
                   check=True, timeout=90)
    subprocess.run([str(binary), str(root / "Data/idfm-lines.json")], check=True, timeout=20)

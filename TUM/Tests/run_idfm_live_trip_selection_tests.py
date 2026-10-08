#!/usr/bin/env python3
"""Exercise actual IDFM trip selection, terminal freshness, manual locks and polling."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]


def block(source, marker):
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    opening = source.index("{", start)
    depth = 0
    for end in range(opening, len(source)):
        depth += (source[end] == "{") - (source[end] == "}")
        if depth == 0:
            return source[start:end + 1]
    raise AssertionError(marker)


line = (root / "Features/Lines/LineScheduleMapView.swift").read_text()
cityway = (root / "Core/Cityway/CitywayLineScheduleService.swift").read_text()
prim = (root / "Core/IDFM/IDFMPrimService.swift").read_text()
fixture = (root / "Tests/IDFMLiveTripSelectionTests.swift").read_text()
groups = {
    "MODELS": (cityway, ["struct CitywayScheduleStop:", "struct CitywayScheduleTrip:",
                          "struct CitywayScheduleCell:", "struct CitywayTripRealtimeHour:",
                          "struct CitywayLineSchedule:"]),
    "PRIM": (prim, ["enum IDFMPrimIdentity", "enum IDFMRealtimeSource", "struct IDFMPrimCall:", "struct IDFMPrimSnapshot:",
                    "struct IDFMPrimMatchedJourney", "enum IDFMPrimDisplay", "enum IDFMPrimMatcher"]),
    "PRESENTATION": (line, ["private enum IDFMLineRealtimeOverlay", "private enum IDFMLineRealtimeStatus"]),
    "SELECTION": (line, ["var isLiveClock: Bool", "private func availableTrips(in direction:", "func tripPickReferenceDate()", "func liveTripId()",
                         "func liveTripId(in direction:", "private func tripIsRunning(",
                         "private func adoptLiveTripIfNeeded()", "func selectTrip(at index:",
                         "private var currentIDFMPrimCalls:", "private func startIDFMRealtime()"]),
}
for marker, (source, items) in groups.items():
    fixture = fixture.replace("// EXTRACTED_" + marker, "\n\n".join(block(source, item) for item in items))
fixture = block(line, "enum LineScheduleSourcePolicy {") + "\n" + fixture
fixture = "enum GTFSAppSource { static func isEnabled(networkId: String) -> Bool { false } }\n" + fixture
assert "// EXTRACTED_" not in fixture

with tempfile.TemporaryDirectory(prefix="tum-idfm-live-selection-") as directory:
    temp = Path(directory)
    swift = temp / "LiveSelectionTests.swift"
    binary = temp / "live-selection-tests"
    swift.write_text(fixture)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                    "-module-cache-path", str(temp / "module-cache"), str(swift),
                    str(root / "Core/IDFM/IDFMGTFSNativeSchedule.swift"), "-o", str(binary)],
                   check=True, timeout=60)
    for timezone in ["Europe/Paris", "America/Los_Angeles"]:
        subprocess.run([str(binary)], check=True, timeout=30, env={**os.environ, "TZ": timezone})

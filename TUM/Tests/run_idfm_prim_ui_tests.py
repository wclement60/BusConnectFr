#!/usr/bin/env python3
"""Offline regression coverage of the actual PRIM board/line presentation code."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]


def block(source: str, marker: str) -> str:
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    opening = source.index("{", start)
    depth = 0
    for end in range(opening, len(source)):
        depth += (source[end] == "{") - (source[end] == "}")
        if depth == 0:
            return source[start:end + 1]
    raise AssertionError(marker)


stop = (root / "Features/Timetable/StopScheduleView.swift").read_text()
line = (root / "Features/Lines/LineScheduleMapView.swift").read_text()
provider = (root / "Core/IDFM/IDFMPrimService.swift").read_text()
cityway = (root / "Core/Cityway/CitywayLineScheduleService.swift").read_text()
fixture = (root / "Tests/IDFMPrimUIRegressionTests.swift").read_text()
sources = {
    "CITYWAY": (cityway, ["struct CitywayScheduleStop:", "struct CitywayScheduleTrip:",
                          "struct CitywayScheduleCell:", "struct CitywayTripRealtimeHour:",
                          "struct CitywayLineSchedule:"]),
    "PRIM": (provider, ["enum IDFMPrimIdentity", "enum IDFMPrimDisplay", "enum IDFMRealtimeSource", "struct IDFMPrimCall:",
                        "struct IDFMPrimSnapshot:", "struct IDFMPrimMatchedJourney",
                        "enum IDFMPrimMatcher"]),
    "STOP": (stop, ["private enum RTState:", "private struct StopDeparture:",
                    "private enum IDFMStopDepartureBuilder", "private enum IDFMStopRealtimeBoard"]),
    "LINE": (line, ["private enum IDFMLineRealtimeOverlay", "private enum IDFMLineRealtimeStatus"]),
    "BOARD_SELECTION": (stop, ["private var usesLegacyIDFMSchedule:", "private var boardDepartures: [StopDeparture]"]),
    "POLL_TASK": (line, ["private func startIDFMRealtime()", "private func clearIDFMRealtime()",
                         "private func restartIDFMRealtimeForSelection()",
                         "private func acceptIDFMRealtimeSnapshot(", "private func updateIDFMRealtimeMatches()"]),
}
for key, (source, markers) in sources.items():
    fixture = fixture.replace("// EXTRACTED_" + key, "\n\n".join(block(source, marker) for marker in markers))
fixture = block(line, "enum LineScheduleSourcePolicy {") + "\n" + fixture
fixture = "enum GTFSAppSource { static func isEnabled(networkId: String) -> Bool { false } }\n" + fixture
assert "// EXTRACTED_" not in fixture

with tempfile.TemporaryDirectory(prefix="tum-idfm-prim-ui-") as directory:
    temp = Path(directory)
    swift = temp / "IDFMPrimUITests.swift"
    binary = temp / "idfm-prim-ui-tests"
    swift.write_text(fixture)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                    "-module-cache-path", str(temp / "module-cache"), str(swift), str(root / "Core/IDFM/IDFMGTFSNativeSchedule.swift"), "-o", str(binary)],
                   check=True, timeout=60)
    for timezone in ["Europe/Paris", "America/Los_Angeles"]:
        subprocess.run([str(binary)], check=True, timeout=30, env={**os.environ, "TZ": timezone})

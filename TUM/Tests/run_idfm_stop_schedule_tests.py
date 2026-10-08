#!/usr/bin/env python3
"""Exercise the production stop-board conversion and bounded schedule loader offline."""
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
        if source[end] == "{":
            depth += 1
        elif source[end] == "}":
            depth -= 1
            if depth == 0:
                return source[start:end + 1]
    raise AssertionError(marker)


view = (root / "Features/Timetable/StopScheduleView.swift").read_text()
map_view = (root / "Features/Lines/LineScheduleMapView.swift").read_text()
service = (root / "Core/Cityway/CitywayLineScheduleService.swift").read_text()
fixture = (root / "Tests/IDFMStopScheduleRegressionTests.swift").read_text()
fixture = fixture.replace("// EXTRACTED_STOP_BOARD", "\n\n".join(
    block(view, marker) for marker in [
        "private enum RTState:", "private struct StopDeparture:",
        "private enum IDFMStopDepartureBuilder",
    ]
))
fixture = fixture.replace("// EXTRACTED_CITYWAY_MODELS", "\n\n".join(
    block(service, marker) for marker in [
        "struct CitywayScheduleStop:", "struct CitywayScheduleTrip:",
        "struct CitywayScheduleCell:", "struct CitywayTripRealtimeHour:",
        "struct CitywayLineSchedule:",
    ]
))
fixture = fixture.replace("// EXTRACTED_BOUNDED_LOADER", block(
    view, "let departures = try await withThrowingTaskGroup(of: [StopDeparture].self)"
))
fixture = fixture.replace("// EXTRACTED_MAP_LAUNCH", block(map_view, "private struct LineScheduleStopLaunch:"))
fixture = fixture.replace("// EXTRACTED_SOURCE_POLICY", block(map_view, "enum LineScheduleSourcePolicy"))
fixture = fixture.replace("// EXTRACTED_OPEN_STOP", block(map_view, "private func openStopSchedule(_ stop: CitywayScheduleStop)"))
fixture = fixture.replace("// EXTRACTED_DOUBLE_TAP", block(map_view, "private func handleTimelineStopTap(_ stopId: Int)"))
assert "// EXTRACTED_" not in fixture

with tempfile.TemporaryDirectory(prefix="tum-idfm-stop-schedule-") as directory:
    temp = Path(directory)
    swift = temp / "IDFMStopScheduleTests.swift"
    binary = temp / "idfm-stop-schedule-tests"
    swift.write_text(fixture)
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
        "-module-cache-path", str(temp / "module-cache"), str(swift), "-o", str(binary),
    ], check=True, timeout=60)
    for timezone in ["Europe/Paris", "America/Los_Angeles"]:
        subprocess.run([str(binary)], check=True, timeout=30,
                       env={**os.environ, "TZ": timezone})

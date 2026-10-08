#!/usr/bin/env python3
"""Exercise actual StopSchedule ordering/display logic without SwiftUI or network."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
view = (root / "Features/Timetable/StopScheduleView.swift").read_text()
fixture = (root / "Tests/StopScheduleOrderingRegressionTests.swift").read_text()


def block(source, marker):
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    opening = source.index("{", start)
    depth = 0
    for index in range(opening, len(source)):
        if source[index] == "{":
            depth += 1
        elif source[index] == "}":
            depth -= 1
            if depth == 0:
                return source[start:index + 1].replace("private ", "")
    raise AssertionError(marker)


parts = {
    "// EXTRACTED_MODELS": "\n".join(block(view, marker) for marker in [
        "private enum RTState:", "private struct StopDeparture:",
        "private struct DepartureDisplayContext:",
    ]),
    "// EXTRACTED_LOGIC": "\n".join(block(view, marker) for marker in [
        "private var filteredDepartureEntries:", "private func departureSortKey(",
        "private func effectiveSecondsUntilDeparture(",
        "private func effectiveMinutesUntilDeparture(",
        "private func effectiveDelayMinutes(for", "private func effectiveRTState(for",
        "private func isVehicleConnected(for", "private func isDepartureLive(",
    ]) + "\n" + block(view, "private func departureDisplayContext(for").replace(
        "func departureDisplayContext(for", "func resolvedDepartureDisplayContext(for", 1
    ),
}
for marker, text in parts.items():
    assert fixture.count(marker) == 1, marker
    fixture = fixture.replace(marker, text)

with tempfile.TemporaryDirectory(prefix="stop-schedule-ordering-tests-") as directory:
    temp = Path(directory)
    source = temp / "StopScheduleOrderingTests.swift"
    binary = temp / "tests"
    source.write_text(fixture)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                    "-module-cache-path", str(temp / "modules"), str(source), "-o", str(binary)],
                   check=True, timeout=90)
    for timezone in ["Europe/Paris", "America/Los_Angeles"]:
        subprocess.run([str(binary)], env={**os.environ, "TZ": timezone}, check=True, timeout=30)

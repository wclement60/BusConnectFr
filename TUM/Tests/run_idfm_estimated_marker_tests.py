#!/usr/bin/env python3
"""Exercise production estimated-marker updates without an iOS view hierarchy."""
from pathlib import Path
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
fixture = (root / "Tests/IDFMEstimatedMarkerTests.swift").read_text()
fixture = fixture.replace("// EXTRACTED_BASIS", block(
    (root / "Core/IDFM/IDFMVehicleProgress.swift").read_text(), "enum IDFMVehiclePositionBasis"))
fixture = fixture.replace("// EXTRACTED_POSITION", block(
    (root / "Core/IDFM/IDFMEstimatedVehicleJourney.swift").read_text(), "struct IDFMEstimatedVehiclePosition"))
fixture = fixture.replace("// EXTRACTED_ANNOTATION", block(line, "private final class LineScheduleEstimatedVehicleAnnotation:"))
fixture = fixture.replace("// EXTRACTED_MOTION", block(line, "private enum IDFMEstimatedMarkerMotion"))
fixture = fixture.replace("// EXTRACTED_GLIDE", block(
    (root / "Core/IDFM/IDFMEstimatedVehicleJourney.swift").read_text(), "struct IDFMEstimatedVehicleGlide"))
fixture = fixture.replace("// EXTRACTED_UPDATES", "\n\n".join(block(line, marker) for marker in [
    "func syncEstimatedJourney(", "private func stopEstimatedVehicleAnimation()",
    "private func removeEstimatedVehicleAnnotation()", "private func updateEstimatedVehicle(at",
    "private func startEstimatedVehicleGlide(", "private func stopEstimatedVehicleGlide()",
    "private func tickEstimatedVehicleFrame(", "private func advanceEstimatedVehicleGlide(at",
    "private func applyEstimatedVehiclePosition(",
]))
assert "// EXTRACTED_" not in fixture
assert "Timer(timeInterval: 1," in block(line, "func refreshEstimatedVehicleLifecycle()")

with tempfile.TemporaryDirectory(prefix="tum-idfm-estimated-marker-") as directory:
    temp = Path(directory)
    swift = temp / "EstimatedMarkerTests.swift"
    binary = temp / "estimated-marker-tests"
    swift.write_text(fixture)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                    "-module-cache-path", str(temp / "module-cache"), str(swift),
                    str(root / "Features/Timetable/TripShapeMatcher.swift"), "-o", str(binary)],
                   check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=30)

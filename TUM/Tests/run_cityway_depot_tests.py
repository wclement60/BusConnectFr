#!/usr/bin/env python3
"""Exercise the production depot catalogue, GPS projection and timeline state."""
from pathlib import Path
import subprocess
import tempfile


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
                return source[start:index + 1]
    raise AssertionError(marker)


root = Path(__file__).resolve().parents[1]
service = (root / "Core/Cityway/CitywaySDHVehicleService.swift").read_text()
screen = (root / "Features/Lines/LineScheduleMapView.swift").read_text()
fixture = Path(__file__).with_name("CitywayDepotRegressionTests.swift").read_text()
fixture = fixture.replace("// EXTRACTED_DEPOT", "\n\n".join(
    block(service, marker) for marker in [
        "enum CitywayDepotDestination {", "enum CitywayDepotLegProgress {",
    ]
))
fixture = fixture.replace("// EXTRACTED_PROGRESS", "\n\n".join(
    block(screen, marker) for marker in [
        "var selectedDepotLocation:", "private var depotLegContext:",
        "var selectedDepotLegProgress:", "private func updateDepotLegProgress()",
    ]
))
fixture = fixture.replace("// EXTRACTED_BUS_POINT", block(screen, "private var busPoint: CGPoint?"))
with tempfile.TemporaryDirectory(prefix="tum-depot-tests-") as directory:
    temp = Path(directory)
    source = temp / "DepotTests.swift"
    executable = temp / "depot-tests"
    source.write_text(fixture)
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
        "-module-cache-path", str(temp / "module-cache"), str(source), "-o", str(executable),
    ], check=True, timeout=60)
    subprocess.run([str(executable)], check=True, timeout=30)

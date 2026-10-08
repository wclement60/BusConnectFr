#!/usr/bin/env python3
"""Test production direct-search navigation and direction naming without SQL or UI."""
from pathlib import Path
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


source = (root / "Features/Lines/DirectionView.swift").read_text()
direct = block(source, "struct DirectRouteFlowView:")
fixture = (root / "Tests/IDFMDirectRouteRegressionTests.swift").read_text()
fixture = fixture.replace("// EXTRACTED_DIRECTION_NAMING", block(source, "enum CitywayDirectionTermini"))
fixture = fixture.replace("// EXTRACTED_PHASE", block(direct, "private enum Phase").replace("private enum", "enum", 1))
fixture = fixture.replace("// EXTRACTED_LOAD", block(direct, "private func loadDirections() async").replace("private func", "func", 1))
assert "// EXTRACTED_" not in fixture

with tempfile.TemporaryDirectory(prefix="tum-idfm-direct-route-") as directory:
    temp = Path(directory)
    swift = temp / "IDFMDirectRouteTests.swift"
    binary = temp / "idfm-direct-route-tests"
    swift.write_text(fixture)
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
        "-module-cache-path", str(temp / "module-cache"), str(swift), "-o", str(binary),
    ], check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=20)

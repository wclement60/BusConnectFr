#!/usr/bin/env python3
"""Test the production IDFM directory index without SwiftUI or network loaders."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]


def block(source: str, marker: str) -> str:
    assert source.count(marker) == 1, f"Production declaration missing or ambiguous: {marker}"
    start = source.index(marker)
    opening = source.index("{", start)
    depth = 0
    for end in range(opening, len(source)):
        depth += (source[end] == "{") - (source[end] == "}")
        if depth == 0:
            return source[start:end + 1]
    raise AssertionError(f"Unclosed production declaration: {marker}")


view = (root / "Features/Lines/LinesView.swift").read_text()
provider = (root / "Core/Cityway/IDFMTransportSource.swift").read_text()
fixture = (root / "Tests/IDFMBusCatalogueGroupingRegressionTests.swift").read_text()
fixture = fixture.replace("// EXTRACTED_INDEX", "\n\n".join(
    block(view, marker) for marker in ["struct LinesRouteSection:", "struct LinesCatalogueIndex {"]
))
fixture = fixture.replace("// EXTRACTED_CATEGORY", block(provider, "enum IDFMTransportCategory:"))
fixture = fixture.replace("// EXTRACTED_CLASSIFICATION", block(provider, "static func category(for route: BusRoute)"))
assert "// EXTRACTED_" not in fixture

with tempfile.TemporaryDirectory(prefix="tum-idfm-bus-catalogue-") as directory:
    temp = Path(directory)
    swift = temp / "IDFMBusCatalogueGroupingTests.swift"
    binary = temp / "idfm-bus-catalogue-tests"
    swift.write_text(fixture)
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5", "-O", "-parse-as-library",
        "-module-cache-path", str(temp / "module-cache"), str(swift), "-o", str(binary),
    ], check=True, timeout=90)
    subprocess.run([str(binary)], check=True, timeout=20)

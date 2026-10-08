#!/usr/bin/env python3
"""Exercise the actual IDFM catalogue presentation index and report its local cost."""
from pathlib import Path
import subprocess
import re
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


view = (root / "Features/Lines/LinesView.swift").read_text()
provider = (root / "Core/Cityway/IDFMTransportSource.swift").read_text()
fixture = (root / "Tests/IDFMCataloguePresentationRegressionTests.swift").read_text()
fixture = fixture.replace("// EXTRACTED_INDEX", "\n\n".join(
    block(view, marker) for marker in ["struct LinesRouteSection:", "struct LinesCatalogueIndex {"]
))
fixture = fixture.replace("// EXTRACTED_CATEGORY", block(provider, "enum IDFMTransportCategory:"))
fixture = fixture.replace("// EXTRACTED_CLASSIFICATION", block(provider, "static func category(for route: BusRoute)"))
model = view[view.index("final class LinesViewModel:"):]
fixture = fixture.replace("// EXTRACTED_LOADER", "\n\n".join(
    block(model, marker) for marker in [
        "func load(force: Bool = false) async {", "private func syncIDFMFavoritesIfNeeded() async {",
        "var showsInitialLoading: Bool {",
        "func syncFavoritesFromAccount() async {",
    ]
))
# The initial state is extracted too: a reverted default must fail before load().
state = []
for name in ["isLoading", "hasLoadedRoutes", "routeLoadGeneration"]:
    declarations = re.findall(r"^    (?:@Published )?(?:private(?:\(set\))? )?var " + name + r" = [^\n]+$", model, re.M)
    assert len(declarations) == 1, name
    state.append(declarations[0].replace("@Published ", ""))
fixture = fixture.replace("// EXTRACTED_INITIAL_STATE", "\n".join(state))
assert "// EXTRACTED_" not in fixture

with tempfile.TemporaryDirectory(prefix="tum-idfm-catalogue-presentation-") as directory:
    temp = Path(directory)
    swift = temp / "IDFMCataloguePresentationTests.swift"
    binary = temp / "idfm-catalogue-presentation-tests"
    swift.write_text(fixture)
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5", "-O", "-parse-as-library",
        "-module-cache-path", str(temp / "module-cache"), str(swift), "-o", str(binary),
    ], check=True, timeout=90)
    subprocess.run([str(binary)], check=True, timeout=20)

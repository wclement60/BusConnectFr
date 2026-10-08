#!/usr/bin/env python3
"""Exercise the real profile favorites loader and mode presentation offline."""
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
        depth += (source[end] == "{") - (source[end] == "}")
        if depth == 0:
            return source[start:end + 1]
    raise AssertionError(marker)


profile = (root / "Features/Profile/ProfileView.swift").read_text()
model = block(profile, "private final class FavoritesManagementViewModel:")
declarations = model[:model.index("    func transportCategory(")]
methods = ["func transportCategory(", "func sortedLines(", "func favoriteLineCount(", "func metadata(for networkId:",
           "func load() async {", "private func fetchNetworksWithAgency()"]
model = "@MainActor\n" + declarations + "\n\n".join(block(model, name) for name in methods) + "\n}"
provider = (root / "Core/Cityway/IDFMTransportSource.swift").read_text()
fixture = (root / "Tests/IDFMProfileFavoritesRegressionTests.swift").read_text()
fixture = fixture.replace("// EXTRACTED_MODEL", model)
fixture = fixture.replace("// EXTRACTED_CATEGORY", block(provider, "enum IDFMTransportCategory:"))
fixture = fixture.replace("// EXTRACTED_SOURCE", block(provider, "enum IDFMTransportSource {"))
assert "// EXTRACTED_" not in fixture

with tempfile.TemporaryDirectory(prefix="tum-idfm-profile-favorites-") as directory:
    temp = Path(directory)
    swift = temp / "IDFMProfileFavoritesTests.swift"
    binary = temp / "idfm-profile-favorites-tests"
    swift.write_text(fixture)
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
        "-module-cache-path", str(temp / "module-cache"), str(swift), "-o", str(binary),
    ], check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=20)

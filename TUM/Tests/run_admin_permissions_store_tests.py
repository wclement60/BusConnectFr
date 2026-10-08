#!/usr/bin/env python3
"""Exercise the production permission store with isolated, delayed RPC fixtures."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
production = (root / "Core/AdminPermissionsStore.swift").read_text()
service = (root / "Core/Supabase/SupabaseService.swift").read_text()
fixture = (root / "Tests/AdminPermissionsStoreRegressionTests.swift").read_text()


def block(source: str, marker: str) -> str:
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


fixture = fixture.replace("// EXTRACTED_SNAPSHOT", block(service, "struct SupabaseAdminAccessSnapshot:"))
fixture = fixture.replace("// EXTRACTED_STORE", "@MainActor\n" + block(production, "final class AdminPermissionsStore:"))
assert "// EXTRACTED_" not in fixture

with tempfile.TemporaryDirectory(prefix="busconnect-admin-permissions-") as directory:
    path = Path(directory)
    source = path / "AdminPermissionsTests.swift"
    executable = path / "tests"
    source.write_text(fixture)
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
        "-module-cache-path", str(path / "cache"), str(source), "-o", str(executable),
    ], check=True, timeout=90)
    subprocess.run([str(executable)], check=True, timeout=30)

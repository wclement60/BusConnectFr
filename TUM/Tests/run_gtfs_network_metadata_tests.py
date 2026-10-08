#!/usr/bin/env python3
"""Exercise real Home metadata enrichment and the legacy timetable boundary offline."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def block(source, marker):
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    depth = 0
    for end in range(source.index("{", start), len(source)):
        depth += (source[end] == "{") - (source[end] == "}")
        if depth == 0:
            return source[start:end + 1].replace("private ", "")
    raise AssertionError(marker)


def main():
    service = (ROOT / "Core/Supabase/SupabaseService.swift").read_text()
    home = (ROOT / "Features/Home/HomeViewModel.swift").read_text()
    cityway = (ROOT / "Core/Cityway/CitywayScheduleMapStore.swift").read_text()
    fixture = (ROOT / "Tests/GTFSNetworkMetadataRegressionTests.swift").read_text()
    boundary = block(service, "private func legacyGTFSQuery(")
    actual = fixture.replace("// ACTUAL_LEGACY_BOUNDARY", boundary).replace(
        "// ACTUAL_HOME_FETCH", block(home, "func fetchNetworksWithAgency(")).replace(
        "// ACTUAL_CITYWAY_SOURCE", block(cityway, "static func usesCitywaySchedule("))

    with tempfile.TemporaryDirectory(prefix="gtfs-network-metadata-") as directory:
        temp = Path(directory)

        def compile_and_run(source, name):
            path = temp / (name + ".swift")
            binary = temp / name
            path.write_text(source)
            subprocess.run([
                "xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                "-module-cache-path", str(temp / "modules"), str(path), "-o", str(binary),
            ], check=True, timeout=90)
            return subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)

        result = compile_and_run(actual, "metadata")
        print(result.stdout, end="")
        if result.returncode:
            raise RuntimeError(result.stderr)

        # Prove the test catches the original regression: restoring the blanket
        # agency exclusion must lose the configured Home subtitle.
        anchor = '"calendar_dates", "shapes"'
        assert anchor in boundary, "Update the mutation anchor after changing the timetable guard"
        mutated = boundary.replace(anchor, anchor + ', "agency"', 1)
        assert mutated != boundary
        result = compile_and_run(actual.replace(boundary, mutated), "old-agency-filter")
        assert result.returncode != 0 and "configured STAR subtitle" in result.stderr, result.stdout + result.stderr
        print("GTFS network metadata: original agency-filter mutation rejected")

        guard = "if GTFSAppSource.isEnabled(networkId: networkId) { return false }"
        assert actual.count(guard) == 1
        result = compile_and_run(actual.replace(guard, "", 1), "old-cityway-preference")
        assert result.returncode != 0 and "cached Cityway preference" in result.stderr, result.stdout + result.stderr
        print("GTFS network metadata: stale Cityway preference mutation rejected")


if __name__ == "__main__":
    main()

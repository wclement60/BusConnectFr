#!/usr/bin/env python3
"""Exercise production admin trip resolution with isolated Swift transport fixtures."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
production = (root / "Features/Lines/LineScheduleMapView.swift").read_text()
models = (root / "Core/Models/Models.swift").read_text()
fixture = (root / "Tests/LineScheduleAdminIdentityRegressionTests.swift").read_text()


def block(source: str, marker: str) -> str:
    assert source.count(marker) == 1, f"Missing or duplicate declaration: {marker}"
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
    raise AssertionError(f"Unbalanced declaration: {marker}")


extractions = {
    "// EXTRACTED_SERVICE_DATE": block(production, "var currentServiceDate:"),
    "// EXTRACTED_MODELS": "\n\n".join(block(models, marker) for marker in [
        "struct CancelledTrip:", "struct DelayedTrip:",
    ]),
    "// EXTRACTED_RESOLVER": "\n\n".join(block(production, marker) for marker in [
        "private struct GtfsTripLookupRequest",
        "func resolvedFavoriteTripId()", "private func resolvedFavoriteTripId(for",
        "func resolvedFavoriteCitywayJourneyId(",
        "func resolvedAdminTripId()", "private func adminTripExists(",
        "private func gtfsTripLookupRequest(for", "private func matchGtfsTripIdFromSchedule(",
    ]),
    "// EXTRACTED_ADMIN": "\n\n".join(block(production, marker) for marker in [
        "private var adminTripKey:", "private func refreshAdminTripContext()",
    ]),
}
for marker, extracted in extractions.items():
    assert fixture.count(marker) == 1
    fixture = fixture.replace(marker, extracted)

fixture = block(production, "enum LineScheduleSourcePolicy {") + "\n" + fixture

with tempfile.TemporaryDirectory(prefix="tum-admin-trip-tests-") as directory:
    temporary = Path(directory)
    source = temporary / "LineScheduleAdminIdentityTests.swift"
    executable = temporary / "line-schedule-admin-identity-tests"
    source.write_text(fixture)
    subprocess.run(
        ["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
         "-module-cache-path", str(temporary / "module-cache"), str(source), "-o", str(executable)],
        check=True, timeout=60,
    )
    for timezone in ["Europe/Paris", "America/Los_Angeles"]:
        subprocess.run([str(executable)], check=True, timeout=30,
                       env={**os.environ, "TZ": timezone})

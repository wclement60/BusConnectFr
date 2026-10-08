#!/usr/bin/env python3
"""Exercise production cancellation writes with isolated Swift transport fixtures."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
production = (root / "Features/Timetable/TripAdminCore.swift").read_text()
models = (root / "Core/Models/Models.swift").read_text()
service = (root / "Core/Supabase/SupabaseService.swift").read_text()
fixture = (root / "Tests/TripCancellationRegressionTests.swift").read_text()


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
    "// EXTRACTED_MODELS": "\n\n".join([
        block(production, "private struct CancelledTripInsert:"),
        block(models, "struct CancelledTrip:"),
    ]),
    "// EXTRACTED_ERRORS": block(service, "enum SupabaseError: LocalizedError"),
    "// EXTRACTED_CANCELLATION": block(production, "static func markTripCancelled("),
}
for marker, extracted in extractions.items():
    assert fixture.count(marker) == 1
    fixture = fixture.replace(marker, extracted)

with tempfile.TemporaryDirectory(prefix="tum-trip-cancellation-") as directory:
    temporary = Path(directory)
    source = temporary / "TripCancellationTests.swift"
    executable = temporary / "trip-cancellation-tests"
    source.write_text(fixture)
    subprocess.run(
        ["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
         "-module-cache-path", str(temporary / "module-cache"), str(source), "-o", str(executable)],
        check=True, timeout=60,
    )
    subprocess.run([str(executable)], check=True, timeout=30)

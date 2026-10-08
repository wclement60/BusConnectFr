#!/usr/bin/env python3
"""Exercise production Cityway overnight merging with dated Swift fixtures."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile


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


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument(
    "--source-root", type=Path,
    default=Path(os.environ.get("TUM_ROOT", Path(__file__).resolve().parents[1])),
    help="TUM source directory containing Core (or its parent repository)",
)
root = parser.parse_args().source_root.resolve()
if not (root / "Core").is_dir() and (root / "TUM/Core").is_dir():
    root = root / "TUM"
production = (root / "Core/Cityway/CitywayLineScheduleService.swift").read_text()
fixture = Path(__file__).with_name("CitywayOvernightRegressionTests.swift").read_text()
extractions = {
    "// EXTRACTED_MODELS": "\n\n".join(block(production, marker) for marker in [
        "struct CitywayScheduleStop:", "struct CitywayScheduleTrip:",
        "struct CitywayScheduleCell:", "struct CitywayTripRealtimeHour:",
        "struct CitywayLineSchedule:",
    ]),
    "// EXTRACTED_MERGE": block(production, "func mergingOvernight("),
}
for marker, extracted in extractions.items():
    assert fixture.count(marker) == 1
    fixture = fixture.replace(marker, extracted)

with tempfile.TemporaryDirectory(prefix="tum-cityway-overnight-tests-") as directory:
    temporary = Path(directory)
    source = temporary / "CitywayOvernightRegressionTests.swift"
    executable = temporary / "cityway-overnight-tests"
    source.write_text(fixture)
    subprocess.run(
        ["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
         "-module-cache-path", str(temporary / "module-cache"), str(source), "-o", str(executable)],
        check=True, timeout=60,
    )
    subprocess.run([str(executable)], check=True, timeout=30,
                   env={**os.environ, "TZ": "Europe/Paris"})

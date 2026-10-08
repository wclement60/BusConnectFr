#!/usr/bin/env python3
"""Exercise the real admin catalogue routing with isolated, recorded transports."""
from pathlib import Path
import os
import subprocess
import tempfile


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


root = Path(__file__).resolve().parents[1]
production = (root / "Features/Admin/AdminTripsCore.swift").read_text()
models = (root / "Core/Models/Models.swift").read_text()
fixture = (root / "Tests/GTFSAdminCatalogueTests.swift").read_text()
extracted = "\n\n".join(block(production, marker) for marker in [
    "struct AdminRouteOption:", "struct CancelledTripRecord:", "struct TripSearchRow:",
    "struct AdminTripStopRow:", "enum AdminTripsAPI {",
]) + "\n" + "\n\n".join(block(models, marker) for marker in [
    "struct RouteDirection:", "struct AvailableTrip:", "struct StopTimeEntry:", "struct StopInfo:",
])
assert fixture.count("// EXTRACTED_PRODUCTION") == 1
fixture = fixture.replace("// EXTRACTED_PRODUCTION", extracted)
with tempfile.TemporaryDirectory(prefix="tum-gtfs-admin-tests-") as directory:
    temporary = Path(directory)
    source = temporary / "GTFSAdminCatalogueTests.swift"
    binary = temporary / "gtfs-admin-tests"
    source.write_text(fixture)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                    "-module-cache-path", str(temporary / "module-cache"), str(source),
                    "-o", str(binary)], check=True, timeout=90)
    subprocess.run([str(binary)], check=True, timeout=30,
                   env={**os.environ, "TZ": "Europe/Paris"})

#!/usr/bin/env python3
"""Run city-label regressions against the actual model helpers, without UI stubs."""
from pathlib import Path
import os
import subprocess
import tempfile


def block(source, marker):
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    depth = 0
    for end in range(source.index("{", start), len(source)):
        depth += (source[end] == "{") - (source[end] == "}")
        if depth == 0:
            return source[start:end + 1]
    raise AssertionError(marker)


def main():
    root = Path(__file__).resolve().parent.parent
    models = (root / "Core/Models/Models.swift").read_text()
    service = (root / "Core/Supabase/SupabaseService.swift").read_text()
    plan = (root / "Features/Map/InteractivePlanView.swift").read_text()
    support = "\n".join([
        "import Foundation\nimport CoreLocation",
        block(models, "struct StopInfo:"),
        block(models, "struct StopTimeEntry:"),
        block(service, "struct MapStopItem:"),
        block(models, "struct BusStop:"),
        block(models, "struct NetworkMapStop:"),
        block(models, "enum TimetableStopCity {"),
        block(plan, "struct InteractivePlanSearchResult:"),
        block(models, "struct VehicleStopRow:"),
        "enum GTFSAppSource { static func isEnabled(networkId: String) -> Bool { networkId == \"IDFM\" } }",
        "struct VehicleCitySelection { struct Vehicle { let networkId: String? }; let vehicle: Vehicle }",
        "struct VehicleCityHarness { var selectedVehicle: VehicleCitySelection?\n" +
            block(plan, "private func mapStopsFromVehicleRows(").replace("private func", "func", 1) + "\n}",
    ])
    with tempfile.TemporaryDirectory(prefix="gtfs-stop-city-") as directory:
        temp = Path(directory)
        source = temp / "ProductionModels.swift"
        source.write_text(support)
        binary = temp / "GTFSStopCityTests"
        subprocess.run([
            "swiftc", "-swift-version", "6", "-parse-as-library", "-O",
            "-module-cache-path", str(temp / "module-cache"), str(source),
            str(root / "Tests/GTFSStopCityRegressionTests.swift"), "-o", str(binary),
        ], check=True, timeout=120)
        for zone in ("Europe/Paris", "America/Los_Angeles"):
            subprocess.run([str(binary)], check=True, timeout=30,
                           env={**os.environ, "TZ": zone})


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Test the adapter with real app-model stored fields and URLProtocol fixtures.

Extracting the actual model fields catches memberwise initializer mismatches
without compiling unrelated SwiftUI views, authentication or production services.
"""
from pathlib import Path
import os
import re
import subprocess
import tempfile


def main():
    root = Path(__file__).resolve().parent.parent
    models = (root / "Core/Models/Models.swift").read_text()
    support = [
        'import Foundation\nimport CoreLocation\n'
        'enum Config { static let gtfsServiceURL: String? = "http://127.0.0.1:8787" }'
    ]
    def block(source, marker):
        assert source.count(marker) == 1, marker
        start = source.index(marker)
        depth = 0
        for end in range(source.index('{', start), len(source)):
            depth += (source[end] == '{') - (source[end] == '}')
            if depth == 0:
                return source[start:end + 1]
        raise AssertionError(marker)

    # A correct bounded adapter does not save traffic if a screen accidentally
    # keeps calling the exhaustive catalogue. Guard the two suggestion entry
    # points as well as the actual HTTP request-count checks below.
    for path, marker in (
        ('Features/Map/InteractivePlanView.swift', 'private func searchStopsRemote('),
        ('Features/Itinerary/ItineraryService.swift', 'private static func publishedSearchStops('),
    ):
        search = block((root / path).read_text(), marker)
        assert 'GTFSAppDataService.shared.stops(' not in search, f'{path} downloads full catalogues for suggestions'
        assert 'GTFSAppDataService.shared.searchStops(' in search, f'{path} bypasses bounded published search'

    for name in ("BusNetwork", "BusRoute", "RouteDirection", "AvailableTrip", "StopTimeEntry", "StopInfo", "BusStop", "NetworkMapData", "NetworkMapRoute", "NetworkMapStop", "NetworkMapRouteShape"):
        if name == "AvailableTrip":
            support.append(block(models, 'struct AvailableTrip:').replace(': Decodable', ': Decodable, Sendable', 1))
            continue
        if name == "StopInfo":
            support.append(block(models, 'struct StopInfo:').replace(': Decodable', ': Decodable, Sendable', 1))
            continue
        body = models.split("struct " + name + ":", 1)[1].split("\n}", 1)[0]
        fields = [line for line in body.splitlines()[1:]
                  if re.match(r"    (?:let|var) \w+:", line) and "{" not in line]
        if not fields:
            raise RuntimeError("No stored fields found for " + name)
        support.append("struct " + name + ": Sendable {\n" + "\n".join(fields) + "\n}")

    support.append('extension StopTimeEntry { ' + block(models, 'var displayName: String { stops?.stopName') + ' }')
    support.append('enum TimetableStopCity { ' + block(models, 'static func directCity(for stop: StopTimeEntry)') + ' }')
    line_models = (root / 'Core/Cityway/CitywayLineScheduleService.swift').read_text()
    line_service = (root / 'Core/Cityway/GtfsLineScheduleService.swift').read_text()
    support.append(block(line_models, 'struct CitywayScheduleStop:'))
    support.append('struct TimelineStopMapping { ' +
                   block(line_service, 'private func stop(from row: StopTimeEntry').replace('private func', 'func', 1) + '\n' +
                   block(line_service, 'static func stableId(_ raw: String)') + ' }')

    with tempfile.TemporaryDirectory(prefix="gtfs-app-data-") as directory:
        temp = Path(directory)
        support_path = temp / "ModelFields.swift"
        support_path.write_text("\n".join(support))
        binary = temp / "GTFSAppDataServiceTests"
        subprocess.run([
            "swiftc", "-swift-version", "6", "-parse-as-library", "-O",
            "-module-cache-path", str(temp / "module-cache"), str(support_path),
            str(root / "Core/GTFS/GTFSPrototypeClient.swift"),
            str(root / "Core/GTFS/GTFSAppDataService.swift"),
            str(root / "Core/GTFS/GTFSNetworkRegistry.swift"),
            str(root / "Tests/GTFSAppDataServiceTests.swift"), "-o", str(binary),
        ], check=True, timeout=120)
        for timezone in ("Europe/Paris", "America/Los_Angeles"):
            subprocess.run([str(binary)], check=True, timeout=60,
                           env={**os.environ, "TZ": timezone})

        # Compile the real Config in both build modes. Never print its unrelated
        # configuration values; only assert this opt-in source URL.
        clean_env = {key: value for key, value in os.environ.items()
                     if key not in ("BUSCONNECT_GTFS_URL", "BUSCONNECT_GTFS_ENABLED")}
        public_url = "https://gtfs.busconnect.fr"
        override = "http://127.0.0.1:9898"
        for mode, flags in (("release", []), ("debug", ["-D", "DEBUG"])):
            config_binary = temp / ("config-" + mode)
            subprocess.run([
                "swiftc", "-swift-version", "6", "-parse-as-library", *flags,
                "-module-cache-path", str(temp / "module-cache"),
                str(root / "Core/Config.swift"), str(root / "Tests/GTFSAppConfigTests.swift"),
                "-o", str(config_binary),
            ], check=True, timeout=60)
            cases = [
                ({}, public_url),
                ({"BUSCONNECT_GTFS_URL": override}, override),
                ({"BUSCONNECT_GTFS_URL": "  " + override + "  "}, override),
                ({"BUSCONNECT_GTFS_URL": " \t "}, public_url),
                ({"BUSCONNECT_GTFS_ENABLED": "0"}, "nil"),
                ({"BUSCONNECT_GTFS_URL": override, "BUSCONNECT_GTFS_ENABLED": "0"}, "nil"),
            ]
            for environment, expected_debug in cases:
                expected = expected_debug if mode == "debug" else public_url
                subprocess.run([str(config_binary), expected], check=True, timeout=15,
                               env={**clean_env, **environment})


if __name__ == "__main__":
    main()

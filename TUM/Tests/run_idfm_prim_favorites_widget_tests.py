#!/usr/bin/env python3
"""Exercise production favorite-course matching and widget prediction expiry."""
from pathlib import Path
import os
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


main = (root / "Features/MainTabView.swift").read_text()
provider = (root / "Core/IDFM/IDFMPrimService.swift").read_text()
batch = (root / "Core/Favorites/FavoriteTripIDFMRealtimeService.swift").read_text()
native = (root / "Core/IDFM/IDFMGTFSNativeSchedule.swift").read_text()
cityway = (root / "Core/Cityway/CitywayLineScheduleService.swift").read_text()
widget = (root.parent / "TUMShared/WidgetScheduleFetcher.swift").read_text()
fixture = (root / "Tests/IDFMPrimFavoritesWidgetRegressionTests.swift").read_text()
sources = {
    "CITYWAY": (cityway, ["struct CitywayScheduleStop:", "struct CitywayScheduleTrip:",
                          "struct CitywayScheduleCell:", "struct CitywayTripRealtimeHour:", "struct CitywayLineSchedule:"]),
    "PRIM": (provider, ["enum IDFMPrimIdentity", "enum IDFMRealtimeSource:", "struct IDFMPrimCall:", "struct IDFMPrimSnapshot:",
                        "struct IDFMPrimMatchedJourney", "enum IDFMPrimMatcher"]),
    "BATCH": (batch, ["struct FavoriteTripIDFMRealtimeBatch", "enum FavoriteTripIDFMNativeRealtime"]),
    "NATIVE_CODEC": (native, ["struct StoredIdentity:", "struct StoredStop:", "static func favoriteID(",
                              "static func parseFavoriteID(", "static func favoriteStopID(", "static func parseFavoriteStopID(",
                              "private static func validJourney(", "private static func validDay("]),
    "FAVORITE_MODELS": (main, ["enum FavoriteTripTrackingPolicy", "struct FavoriteTripPrediction",
                               "private struct FavoriteTripTrackingInfo", "private struct FavoriteTripDetail"]),
    "APPLY": (main, ["private nonisolated static func applyIDFMPrimPredictions",
                     "private nonisolated static func applyIDFMNativePredictions"]),
    "RECEIVE": (main, ["private func receiveIDFMPrimPredictions"]),
    "WIDGET": (widget, ["enum WidgetTimeDisplay:", "struct WidgetDeparture:"]),
    "WIDGET_FETCH": (widget, ["private static func fetchIDFMDepartures(stopId: String, limit: Int)"]),
}
for key, (source, markers) in sorted(sources.items(), key=lambda item: -len(item[0])):
    fixture = fixture.replace("// EXTRACTED_" + key, "\n\n".join(block(source, marker) for marker in markers))
assert "// EXTRACTED_" not in fixture
gtfs = (root / "Core/GTFS/GTFSAppDataService.swift").read_text()
fixture += '\nenum GTFSAppSource {\n' + '\n'.join(block(gtfs, marker) for marker in [
    'static func dateFromGTFS(', 'static func secondsFromGTFS(',
]) + '\n}\n'

with tempfile.TemporaryDirectory(prefix="tum-idfm-prim-favorites-widget-") as directory:
    temp = Path(directory)
    swift = temp / "IDFMPrimFavoritesWidgetTests.swift"
    binary = temp / "idfm-prim-favorites-widget-tests"
    swift.write_text(fixture)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                    "-module-cache-path", str(temp / "module-cache"), str(swift), "-o", str(binary)],
                   check=True, timeout=60)
    for timezone in ["Europe/Paris", "America/Los_Angeles"]:
        subprocess.run([str(binary), str(root / "Tests/Fixtures")], check=True, timeout=30,
                       env={**os.environ, "TZ": timezone})

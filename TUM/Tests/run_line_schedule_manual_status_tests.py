#!/usr/bin/env python3
"""Compile actual line-map status methods against isolated Swift transport fixtures."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
production = (root / "Features/Lines/LineScheduleMapView.swift").read_text()
models = (root / "Core/Models/Models.swift").read_text()
fixture = (root / "Tests/LineScheduleManualStatusRegressionTests.swift").read_text()


def block(source: str, marker: str) -> str:
    """Extract the original balanced declaration; fail if its anchor drifts."""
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


def line(marker: str) -> str:
    assert production.count(marker) == 1, f"Missing or duplicate property: {marker}"
    return production[production.index(marker):].splitlines()[0]


properties = [
    "private var manualStatusVersion =", "private var manualStatusGeneration =",
    "private var tripIdentityGeneration =", "private var manualSuppressionTripIds:",
    "@Published private(set) var resolvedGtfsTripId:", "private var resolvedGtfsTripSourceId:",
    "private var cachedCancellation:", "private var cachedCancellationKey:",
    "private var cachedManualDelay:", "private var cachedManualDelayKey:",
    "private var cachedSuppressionTripIdsKey:", "private var cachedTripIdAliases:",
    "private var cachedTripIdAliasesKey:", "private var cachedAnchorIndexKey:",
    "private var cachedAtStopIndexKey:", "private var cachedCitywayAnnouncedLimitKey:",
    "private var cachedTripWideDelayKey:", "private var cachedCurrentTripVehicleKey:",
    "private var cachedMapVehiclesKey:", "private var cachedMapPassedStopIdsKey:",
    "private var cachedMapDisruptedStopIds:", "private var cachedMapDisruptedStopIdsKey:",
    "private var gtfsTripIdByInt:", "private var scheduleVersion =", "private var sourceVersion =",
]
declarations = [
    "@Published var selectedDate = Date() {",
    "@Published private(set) var cancelledTrips:",
    "@Published private(set) var delayedTrips:",
    "@Published private(set) var manualStopSuppressionLookup:",
    "private var cachedTimelineRowSignature:",
    "private var scheduleKey:", "private var tripKey:",
    "private func invalidateDerivedCaches()", "private func invalidateManualStatus()",
    "private var manualStatusKey:", "var currentTripCancelled:", "var cancellationReason:",
    "private var cancellationReasonIfCancelled:", "var isCurrentTripManuallyDelayed:",
    "var currentTripManualDelayInfo:", "var currentTripManualDelayMinutes:",
    "func refreshResolvedGtfsTripId()", "private func resetResolvedGtfsTripId(for",
    "private func setResolvedGtfsTripId(", "func refreshManualTripStatus()",
    "private var currentTripIdAliases:", "private func lookupManualValue<T>",
    "func isTimelineStopCanceled(", "var mapDisruptedStopIds:",
    "private func updateGtfsDirection(for", "private static func score(directionName:",
    "private static func normalize(_ raw:",
]
extracted = "\n\n".join([line(marker) for marker in properties] +
                         [block(production, marker) for marker in declarations])
model_types = "\n\n".join(block(models, marker) for marker in [
    "struct CancelledTrip:", "struct DelayedTrip:", "struct RouteDirection:",
    "extension Array where Element == CancelledTrip",
    "extension Array where Element == DelayedTrip",
])
assert fixture.count("// EXTRACTED_PRODUCTION_DECLARATIONS") == 1
assert fixture.count("// EXTRACTED_PRODUCTION_MODELS") == 1
source = fixture.replace("// EXTRACTED_PRODUCTION_DECLARATIONS", extracted)
source = source.replace("// EXTRACTED_PRODUCTION_MODELS", model_types)

with tempfile.TemporaryDirectory(prefix="tum-line-status-tests-") as directory:
    temporary = Path(directory)
    swift = temporary / "LineScheduleManualStatusTests.swift"
    executable = temporary / "line-schedule-manual-status-tests"
    swift.write_text(source)
    subprocess.run(
        ["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
         "-module-cache-path", str(temporary / "module-cache"), str(swift), "-o", str(executable)],
        check=True, timeout=60,
    )
    subprocess.run([str(executable)], check=True, timeout=30)

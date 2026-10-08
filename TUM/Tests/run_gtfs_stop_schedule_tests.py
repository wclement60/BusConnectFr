#!/usr/bin/env python3
"""Run extracted StopSchedule production logic without network or app storage."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
view = (root / "Features/Timetable/StopScheduleView.swift").read_text()
adapter = (root / "Core/GTFS/GTFSAppDataService.swift").read_text()
client = (root / "Core/GTFS/GTFSPrototypeClient.swift").read_text()
models = (root / "Core/Models/Models.swift").read_text()
admin = (root / "Features/Admin/AdminStopSuppressionCore.swift").read_text()
idfm = (root / "Core/Cityway/IDFMTransportSource.swift").read_text()
realtime = (root / "Core/Supabase/SupabaseService.swift").read_text()
fixture = (root / "Tests/GTFSStopScheduleRegressionTests.swift").read_text()


def block(source, marker):
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    opening = source.index("{", start)
    depth = 0
    for i in range(opening, len(source)):
        if source[i] == "{":
            depth += 1
        elif source[i] == "}":
            depth -= 1
            if depth == 0:
                return source[start:i + 1].replace("private ", "")
    raise AssertionError(marker)


parts = {
    "// EXTRACTED_SNAPSHOT_IDENTITY": block(realtime, "enum FavoriteTripRealtimeIdentity"),
    "// EXTRACTED_SNAPSHOT_LOGIC": "\n".join(block(realtime, marker) for marker in [
        "func isFresh(at now:", "func isStopSkipped(stopId:",
    ]),
    "// EXTRACTED_IDFM_PRESENTATION": "\n".join([
        block(models, "struct BusRoute:"), block(idfm, "enum IDFMTransportCategory:"),
        "enum IDFMTransportSource {\nstatic let networkId = \"IDFM\"\n" + "\n".join(
            block(idfm, marker) for marker in ["static func matches(", "static func category(for route:",
                "static func badgeMode(networkId:", "static func badgeMode(for route:"]
        ) + "\n}",
    ]),
    "// EXTRACTED_MODELS": "\n".join([
        block(view, "private enum RTState:"), block(view, "private struct StopDeparture:"),
        "enum GTFSAppSource {\n" + "\n".join(block(adapter, marker) for marker in ["static func serviceDateString(", "static func dateFromGTFS(", "static func secondsFromGTFS("]) + "\nstatic func isEnabled(networkId: String) -> Bool { networkId == \"STAR\" }\n}", block(client, "struct GTFSPrototypeDeparture:"),
        block(client, "private extension KeyedDecodingContainer"),
        block(models, "struct CancelledTrip:"), block(models, "struct DelayedTrip:"),
        block(models, "extension Array where Element == CancelledTrip"),
        block(models, "extension Array where Element == DelayedTrip"),
        block(admin, "struct ManualStopSuppression:"), block(admin, "struct ManualStopSuppressionInfo:"),
    ]),
    "// EXTRACTED_LOGIC": "\n".join(block(view, marker) for marker in [
        "private struct GTFSAdminFlags", "private struct GTFSStopSuppressionKey:",
        "private enum GTFSStopScheduleError:", "private func fetchPrototypeDepartures(",
        "private func prototypeCivilThreshold(", "private func ambiguousRealtimeTrips(",
        "private func permitsRealtime(", "private func fetchPrototypeAdminFlags(",
        "private func prototypeSequenceRelation(",
        "private func isRepeatedGTFSStop(", "private func snapshotSkipsDeparture(", "private func snapshotDelay(",
        "private func realtimeSnapshot(for", "private func applySnapshotSuppression(", "private func expirePublishedRealtime()",
        "private func prototypeAdminFlags(", "private func manualDelay(",
        "private func dedupeStopDepartures(", "private func dedupeMergedCollocatedDepartures(",
        "private func tripCacheKey(", "private func refreshManualStopSuppressions()",
        "private func manualSuppressionInfo(", "private func applyTripAdminFlags(",
        "private func realtimeMergeKey(", "private func mergeRT(",
    ]),
}
for marker, text in parts.items():
    assert fixture.count(marker) == 1
    fixture = fixture.replace(marker, text)

with tempfile.TemporaryDirectory(prefix="gtfs-stop-schedule-tests-") as directory:
    temp = Path(directory)
    source = temp / "StopScheduleTests.swift"
    binary = temp / "tests"
    source.write_text(fixture)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                    "-module-cache-path", str(temp / "modules"), str(source), "-o", str(binary)], check=True, timeout=90)
    for timezone in ["Europe/Paris", "America/Los_Angeles"]:
        subprocess.run([str(binary)], env={**os.environ, "TZ": timezone}, check=True, timeout=30)

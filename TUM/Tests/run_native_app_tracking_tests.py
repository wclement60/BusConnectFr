#!/usr/bin/env python3
"""Run the production presence tracker with a deterministic clock and fake transport."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
production = (root / "Core/NativeAppTrackingStore.swift").read_text()
# The SwiftUI modifier is unchanged; the actual tracking service and screen routes run below.
production = production.split("// MARK: - SwiftUI", 1)[0].replace("import SwiftUI\n", "")
tests = (root / "Tests/NativeAppTrackingRegressionTests.swift").read_text()

shared = tests.split("@main", 1)[0]
suites = [tests, shared + "\n" + (root / "Tests/NativeAppLivePresenceRegressionTests.swift").read_text()]

for suite in suites:
    with tempfile.TemporaryDirectory(prefix="tum-native-presence-tests-") as directory:
        temporary = Path(directory)
        source = temporary / "NativeAppTrackingTests.swift"
        binary = temporary / "native-presence-regression-tests"
        source.write_text(production + "\n" + suite)
        subprocess.run(
            ["swiftc", "-parse-as-library", "-module-cache-path", str(temporary / "module-cache"),
             str(source), "-o", str(binary)], check=True, timeout=60,
        )
        subprocess.run([str(binary)], check=True, timeout=20)

# Keep an actor-isolated JWT dependency in the compile checks (the app service is an actor).
with tempfile.TemporaryDirectory(prefix="tum-native-presence-actor-check-") as directory:
    temporary = Path(directory)
    source = temporary / "NativeAppTrackingActorCheck.swift"
    source.write_text((root / "Core/NativeAppTrackingStore.swift").read_text() + "\n" +
                      (root / "Tests/NativeAppTrackingActorTypecheck.swift").read_text())
    subprocess.run(["swiftc", "-typecheck", "-parse-as-library", "-module-cache-path",
                    str(temporary / "module-cache"), str(source)], check=True, timeout=60)
print("NativeAppTracking actor-isolated JWT compile check passed.")

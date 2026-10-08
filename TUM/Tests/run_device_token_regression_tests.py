#!/usr/bin/env python3
"""Run production DeviceTokenService logic against isolated platform/transport fakes."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
production = (root / "Notifications/DeviceTokenService.swift").read_text()
production = production.replace("import UIKit\n", "").replace("import UserNotifications\n", "")
tests = (root / "Tests/DeviceTokenServiceRegressionTests.swift").read_text()

with tempfile.TemporaryDirectory(prefix="tum-device-token-tests-") as directory:
    temporary = Path(directory)
    source = temporary / "DeviceTokenServiceTests.swift"
    binary = temporary / "device-token-regression-tests"
    # The Swift fixture also replaces UserDefaults with an in-memory store.
    source.write_text(production + "\n" + tests)
    subprocess.run(
        ["swiftc", "-parse-as-library", "-module-cache-path", str(temporary / "module-cache"),
         str(source), "-o", str(binary)], check=True, timeout=60,
    )
    subprocess.run([str(binary)], check=True, timeout=20)

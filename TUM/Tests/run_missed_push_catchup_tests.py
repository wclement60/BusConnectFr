#!/usr/bin/env python3
"""Exercise the real catch-up source with an in-memory notification center."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
production = (root / "Notifications/MissedPushCatchUp.swift").read_text()
production = production.replace("import UserNotifications\n", "")
fixture = (root / "Tests/MissedPushCatchUpRegressionTests.swift").read_text()

with tempfile.TemporaryDirectory(prefix="tum-catchup-tests-") as directory:
    temporary = Path(directory)
    source = temporary / "CatchUpTests.swift"
    executable = temporary / "catchup-tests"
    source.write_text(production + "\n" + fixture)
    subprocess.run(
        ["swiftc", "-parse-as-library", "-module-cache-path", str(temporary / "module-cache"),
         str(source), "-o", str(executable)], check=True, timeout=60,
    )
    subprocess.run([str(executable)], check=True, timeout=20)

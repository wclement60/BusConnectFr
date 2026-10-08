#!/usr/bin/env python3
"""Compile the production IDFM API provider with isolated Foundation model stubs."""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="tum-idfm-transport-") as directory:
    temp = Path(directory)
    binary = temp / "idfm-transport-tests"
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
        "-module-cache-path", str(temp / "module-cache"),
        str(root / "Core/Cityway/IDFMTransportSource.swift"),
        str(root / "Tests/IDFMTransportRegressionTests.swift"),
        "-o", str(binary),
    ], check=True, timeout=60)
    subprocess.run([str(binary), *sys.argv[1:]], check=True, timeout=30)

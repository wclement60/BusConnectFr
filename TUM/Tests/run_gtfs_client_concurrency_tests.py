#!/usr/bin/env python3
"""Exercise the real Swift transport with held URLProtocol responses, no network."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parent.parent
with tempfile.TemporaryDirectory(prefix="gtfs-client-concurrency-") as directory:
    temp = Path(directory)
    binary = temp / "tests"
    subprocess.run([
        "swiftc", "-swift-version", "6", "-parse-as-library", "-O",
        "-module-cache-path", str(temp / "module-cache"),
        str(root / "Core/GTFS/GTFSPrototypeClient.swift"),
        str(root / "Tests/GTFSClientConcurrencyTests.swift"), "-o", str(binary)
    ], check=True, timeout=120)
    subprocess.run([str(binary)], check=True, timeout=30)

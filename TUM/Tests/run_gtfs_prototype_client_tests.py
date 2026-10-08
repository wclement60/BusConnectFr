#!/usr/bin/env python3
"""Compile Foundation-only prototype tests; URLProtocol fixtures prevent network I/O."""
from pathlib import Path
import subprocess
import tempfile


def main():
    root = Path(__file__).resolve().parent.parent
    with tempfile.TemporaryDirectory(prefix="gtfs-prototype-client-") as directory:
        temp = Path(directory)
        binary = temp / "GTFSPrototypeClientTests"
        subprocess.run(
            [
                "swiftc", "-swift-version", "6", "-parse-as-library", "-O",
                "-module-cache-path", str(temp / "module-cache"),
                str(root / "Core/GTFS/GTFSPrototypeClient.swift"),
                str(root / "Tests/GTFSPrototypeClientTests.swift"),
                "-o", str(binary),
            ],
            check=True, timeout=120,
        )
        subprocess.run([str(binary)], check=True, timeout=60)


if __name__ == "__main__":
    main()

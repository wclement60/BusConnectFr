#!/usr/bin/env python3
"""Compile the real Cityway schedule actor and intercept every request with URLProtocol."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]


def block(source: str, marker: str) -> str:
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    opening = source.index('{', start)
    depth = 0
    for end in range(opening, len(source)):
        depth += (source[end] == '{') - (source[end] == '}')
        if depth == 0:
            return source[start:end + 1]
    raise AssertionError(marker)


with tempfile.TemporaryDirectory(prefix="tum-idfm-schedules-") as directory:
    temp = Path(directory)
    binary = temp / "idfm-schedule-tests"
    helper = temp / "IDFMStopHours.swift"
    helper.write_text('import Foundation\n' + block(
        (root / 'Core/Cityway/IDFMTransportSource.swift').read_text(), 'enum IDFMStopHours {'))
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
        "-module-cache-path", str(temp / "module-cache"),
        str(root / "Core/Cityway/CitywayLineScheduleService.swift"),
        str(helper),
        str(root / "Tests/IDFMScheduleRegressionTests.swift"),
        "-o", str(binary),
    ], check=True, timeout=60)
    for timezone in ["Europe/Paris", "America/Los_Angeles"]:
        subprocess.run([str(binary)], check=True, timeout=45,
                       env={**os.environ, "TZ": timezone})

#!/usr/bin/env python3
"""Compile the production temporal engine, PRIM freshness and transport source."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
models = (root / 'Tests/IDFMPrimRegressionTests.swift').read_text().split('private final class Clock:')[0]
with tempfile.TemporaryDirectory(prefix='tum-idfm-progress-') as directory:
    temp = Path(directory)
    support = temp / 'ExternalModels.swift'
    support.write_text(models)
    binary = temp / 'progress-tests'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'),
                    str(root / 'Core/Cityway/IDFMTransportSource.swift'),
                    str(root / 'Core/IDFM/IDFMPrimService.swift'),
                    str(root / 'Core/IDFM/IDFMVehicleProgress.swift'), str(support),
                    str(root / 'Tests/IDFMVehicleProgressRegressionTests.swift'), '-o', str(binary)],
                   check=True, timeout=60)
    for timezone in ['Europe/Paris', 'America/Los_Angeles']:
        subprocess.run([str(binary)], check=True, timeout=30, env={**os.environ, 'TZ': timezone})

#!/usr/bin/env python3
"""Test the actual PRIM parser and exact-stop next-passage selector without HTTP."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
models = (root / 'Tests/IDFMPrimRegressionTests.swift').read_text().split('private final class Clock:')[0]
with tempfile.TemporaryDirectory(prefix='tum-idfm-next-passages-') as directory:
    temp = Path(directory)
    support = temp / 'ExternalModels.swift'
    support.write_text(models)
    binary = temp / 'next-passages-tests'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'),
                    str(root / 'Core/Cityway/IDFMTransportSource.swift'),
                    str(root / 'Core/IDFM/IDFMPrimService.swift'), str(support),
                    str(root / 'Tests/IDFMPrimNextPassagesRegressionTests.swift'), '-o', str(binary)],
                   check=True, timeout=60)
    for timezone in ['Europe/Paris', 'America/Los_Angeles']:
        subprocess.run([str(binary)], check=True, timeout=30, env={**os.environ, 'TZ': timezone})

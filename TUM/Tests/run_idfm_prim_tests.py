#!/usr/bin/env python3
"""Compile the production PRIM client, parser and identity matcher with value-model stubs."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix='tum-idfm-prim-') as directory:
    temp = Path(directory)
    binary = temp / 'prim-tests'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'),
                    str(root / 'Core/Cityway/IDFMTransportSource.swift'),
                    str(root / 'Core/IDFM/IDFMPrimService.swift'),
                    str(root / 'Tests/IDFMPrimRegressionTests.swift'), '-o', str(binary)],
                   check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=30)

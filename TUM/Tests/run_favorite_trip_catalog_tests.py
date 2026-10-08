#!/usr/bin/env python3
"""Compile the real catalogue actor against in-memory dependencies; no network."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix='tum-favorite-catalog-') as directory:
    temp = Path(directory)
    binary = temp / 'favorite-catalog-tests'
    subprocess.run([
        'xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
        '-module-cache-path', str(temp / 'module-cache'),
        str(root / 'Core/Favorites/FavoriteTripCatalogService.swift'),
        str(root / 'Tests/FavoriteTripCatalogRegressionTests.swift'),
        '-o', str(binary),
    ], check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=30)

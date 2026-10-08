#!/usr/bin/env python3
"""Compile production shape sampling and IDFM estimation, without app/network dependencies."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
prim = (root / 'Core/IDFM/IDFMPrimService.swift').read_text()


def block(source, marker):
    assert source.count(marker) == 1, marker
    start = source.index(marker)
    opening = source.index('{', start)
    depth = 0
    for end in range(opening, len(source)):
        depth += (source[end] == '{') - (source[end] == '}')
        if depth == 0:
            return source[start:end + 1]
    raise AssertionError(marker)


with tempfile.TemporaryDirectory(prefix='tum-idfm-estimated-geometry-') as directory:
    temp = Path(directory)
    models = temp / 'PrimModels.swift'
    models.write_text('import Foundation\n\n' + '\n\n'.join(block(prim, marker) for marker in [
        'enum IDFMRealtimeSource', 'struct IDFMPrimCall:', 'struct IDFMPrimSnapshot:',
    ]) + '\n\n' + block((root / 'Core/Cityway/IDFMTransportSource.swift').read_text(), 'enum IDFMStopHours'))
    binary = temp / 'geometry-tests'
    subprocess.run(['xcrun', 'swiftc', '-O', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'), str(models),
                    str(root / 'Features/Timetable/TripShapeMatcher.swift'),
                    str(root / 'Core/IDFM/IDFMVehicleProgress.swift'),
                    str(root / 'Core/IDFM/IDFMEstimatedVehicleJourney.swift'),
                    str(root / 'Core/IDFM/IDFMTimelineVehicleProgress.swift'),
                    str(root / 'Tests/IDFMEstimatedVehicleGeometryTests.swift'),
                    '-o', str(binary)], check=True, timeout=60)
    for timezone in ['Europe/Paris', 'America/Los_Angeles']:
        subprocess.run([str(binary), str(root / 'Tests/Fixtures')], check=True, timeout=30, env={**os.environ, 'TZ': timezone})

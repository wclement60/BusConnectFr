#!/usr/bin/env python3
"""Exercise the production shared map/rail estimator and forecast freshness."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
prim = (root / 'Core/IDFM/IDFMPrimService.swift').read_text()
line = (root / 'Features/Lines/LineScheduleMapView.swift').read_text()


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


with tempfile.TemporaryDirectory(prefix='tum-idfm-timeline-progress-') as directory:
    temp = Path(directory)
    models = temp / 'PrimModels.swift'
    models.write_text('import Foundation\n\n' + '\n\n'.join(block(prim, marker) for marker in [
        'enum IDFMRealtimeSource', 'struct IDFMPrimCall:', 'struct IDFMPrimSnapshot:',
    ]))
    fixture = (root / 'Tests/IDFMTimelineVehicleProgressTests.swift').read_text()
    fixture = fixture.replace('// EXTRACTED_MOTION', block(line, 'private enum IDFMEstimatedMarkerMotion'))
    fixture = fixture.replace('// EXTRACTED_RAIL', '\n\n'.join(block(line, marker) for marker in [
        'var idfmTimelineLayoutKey:', 'func refreshIDFMTimelineRail(', 'func clearIDFMTimelineRail()',
        'func focusTimelineOnUpcomingStop()']))
    fixture = block(line, "enum LineScheduleSourcePolicy {") + "\n" + fixture
    fixture = "enum GTFSAppSource { static func isEnabled(networkId: String) -> Bool { false } }\n" + fixture
    assert '// EXTRACTED_' not in fixture
    swift = temp / 'TimelineTests.swift'
    swift.write_text(fixture)
    binary = temp / 'timeline-tests'
    files = ['Features/Timetable/TripShapeMatcher.swift', 'Core/IDFM/IDFMVehicleProgress.swift',
             'Core/IDFM/IDFMEstimatedVehicleJourney.swift', 'Core/IDFM/IDFMTimelineVehicleProgress.swift']
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'), str(models),
                    *[str(root / file) for file in files], str(swift), '-o', str(binary)], check=True, timeout=60)
    for timezone in ['Europe/Paris', 'America/Los_Angeles']:
        subprocess.run([str(binary)], check=True, timeout=30, env={**os.environ, 'TZ': timezone})

#!/usr/bin/env python3
"""Run real Cityway and PRIM parsers plus matcher against the captured RER A course."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / 'Core/Cityway/IDFMTransportSource.swift').read_text()
start = source.index('enum IDFMStopHours {')
end = source.index('/// Local network registration.', start)
with tempfile.TemporaryDirectory(prefix='tum-idfm-prim-matching-') as directory:
    temp = Path(directory)
    helper = temp / 'IDFMStopHours.swift'
    helper.write_text('import Foundation\n' + source[start:end])
    binary = temp / 'matching-tests'
    prim = os.environ.get('IDFM_MATCHING_SERVICE_SOURCE', str(root / 'Core/IDFM/IDFMPrimService.swift'))
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'),
                    str(root / 'Core/Cityway/CitywayLineScheduleService.swift'),
                    str(helper), prim, str(root / 'Tests/IDFMPrimMatchingRegressionTests.swift'),
                    '-o', str(binary)], check=True, timeout=60)
    for timezone in ['Europe/Paris', 'America/Los_Angeles']:
        subprocess.run([str(binary)], check=True, timeout=60, env={**os.environ, 'TZ': timezone})

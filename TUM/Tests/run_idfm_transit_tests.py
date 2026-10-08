#!/usr/bin/env python3
"""Production Transit client/parser/pipeline and Cityway parser, offline fixtures."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
models = (root / 'Tests/IDFMPrimMatchingRegressionTests.swift').read_text().split('private let fixtures =')[0]
source = (root / 'Core/Cityway/IDFMTransportSource.swift').read_text()
start = source.index('enum IDFMStopHours {')
end = source.index('/// Local network registration.', start)
with tempfile.TemporaryDirectory(prefix='tum-idfm-transit-') as directory:
    temp = Path(directory)
    support = temp / 'ExternalModels.swift'
    support.write_text(models + '\n' + source[start:end])
    binary = temp / 'transit-tests'
    sources = ['Core/Cityway/CitywayLineScheduleService.swift', 'Core/IDFM/IDFMPrimService.swift',
               'Core/IDFM/IDFMTransitService.swift', 'Core/IDFM/IDFMGTFSService.swift', 'Core/IDFM/IDFMTransitJourneyResolver.swift', 'Core/IDFM/IDFMRealtimeService.swift', 'Core/IDFM/IDFMGTFSNativeSchedule.swift',
               'Tests/IDFMTransitRegressionTests.swift']
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'), str(support),
                    *[str(root / file) for file in sources], '-o', str(binary)], check=True, timeout=90)
    for timezone in ['Europe/Paris', 'America/Los_Angeles']:
        subprocess.run([str(binary)], check=True, timeout=60, env={**os.environ, 'TZ': timezone})

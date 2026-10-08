#!/usr/bin/env python3
"""Compile native producer adapter, real models and parsers with isolated external services."""
from pathlib import Path
import os
import subprocess
import tempfile

root=Path(__file__).resolve().parents[1]
models=(root/'Tests/IDFMPrimMatchingRegressionTests.swift').read_text().split('private let fixtures =')[0]
source=(root/'Core/Cityway/IDFMTransportSource.swift').read_text()
start=source.index('enum IDFMStopHours {'); end=source.index('/// Local network registration.',start)
with tempfile.TemporaryDirectory(prefix='tum-idfm-native-') as directory:
    temp=Path(directory)
    support=temp/'Support.swift'; support.write_text(models+'\n'+source[start:end])
    files=['Core/Cityway/CitywayLineScheduleService.swift','Core/IDFM/IDFMPrimService.swift',
           'Core/IDFM/IDFMGTFSService.swift','Core/IDFM/IDFMGTFSNativeSchedule.swift','Tests/IDFMGTFSNativeScheduleTests.swift']
    binary=temp/'native-tests'
    subprocess.run(['xcrun','swiftc','-swift-version','5','-parse-as-library','-module-cache-path',str(temp/'module-cache'),
                    str(support),*[str(root/f) for f in files],'-o',str(binary)],check=True,timeout=90)
    for timezone in ['Europe/Paris','America/Los_Angeles']:
        subprocess.run([str(binary),str(root/'Tests/Fixtures/idfm-native-five-modes-2026-09-28.json')],check=True,timeout=30,env={**os.environ,'TZ':timezone})

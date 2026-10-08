#!/usr/bin/env python3
"""Compile the real PRIM client; --run explicitly opts into two public proxy GETs."""
from pathlib import Path
import argparse
import subprocess

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument('--run', action='store_true', help='Perform the authorized public read-only checks after compilation')
parser.add_argument('--endpoint', default='https://bus-connect-idfm-api.vercel.app/api/idfm/realtime')
args = parser.parse_args()
temp = Path('/tmp/tum-idfm-prim-live-check')
temp.mkdir(exist_ok=True)
stubs = (root / 'Tests/IDFMPrimRegressionTests.swift').read_text().split('private final class Clock:')[0]
source = stubs + (root / 'Tests/IDFMPrimLiveCheck.swift').read_text()
swift = temp / 'LiveCheck.swift'
binary = temp / 'prim-live-check'
swift.write_text(source)
subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                '-module-cache-path', str(temp / 'module-cache'),
                str(root / 'Core/Cityway/IDFMTransportSource.swift'),
                str(root / 'Core/IDFM/IDFMPrimService.swift'), str(swift), '-o', str(binary)],
               check=True, timeout=60)
if args.run:
    subprocess.run([str(binary), args.endpoint], check=True, timeout=35)
else:
    print(f'Compiled {binary}; no network requests were sent. Run with --run only after endpoint confirmation.')

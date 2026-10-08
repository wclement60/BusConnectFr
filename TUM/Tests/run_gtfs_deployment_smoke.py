"""Opt-in read-only integration test against the published GTFS service."""
from pathlib import Path
import argparse,os,re,subprocess,tempfile
parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument('--base',default='https://gtfs.busconnect.fr',help='GTFS API origin to check without changing the app configuration')
args=parser.parse_args()
root=Path(__file__).resolve().parent.parent
models=(root/'Core/Models/Models.swift').read_text()
support=['import Foundation\nimport CoreLocation\nenum Config { static let gtfsServiceURL: String? = ProcessInfo.processInfo.environment["GTFS_SMOKE_BASE_URL"] }']
for name in ('BusNetwork','BusRoute','RouteDirection','AvailableTrip','StopTimeEntry','StopInfo','BusStop','NetworkMapData','NetworkMapRoute','NetworkMapStop','NetworkMapRouteShape'):
 body=models.split('struct '+name+':',1)[1].split('\n}',1)[0]
 fields=[line for line in body.splitlines()[1:] if re.match(r'    (?:let|var) \w+:',line) and '{' not in line]
 support.append('struct '+name+': Sendable {\n'+'\n'.join(fields)+'\n}')
with tempfile.TemporaryDirectory(prefix='gtfs-deployment-smoke-') as directory:
 tmp=Path(directory);(tmp/'Models.swift').write_text('\n'.join(support))
 subprocess.run(['swiftc','-swift-version','6','-parse-as-library','-O','-module-cache-path',str(tmp/'module-cache'),str(tmp/'Models.swift'),*[str(root/'Core/GTFS'/name) for name in ('GTFSPrototypeClient.swift','GTFSAppDataService.swift','GTFSNetworkRegistry.swift')],str(root/'Tests/GTFSDeploymentSmoke.swift'),'-o',str(tmp/'smoke')],check=True,timeout=120)
 subprocess.run([str(tmp/'smoke')],check=True,timeout=180,env={**os.environ,'TZ':'Europe/Paris','GTFS_SMOKE_BASE_URL':args.base})

#!/usr/bin/env python3
"""Run the real public disruption transport against URLProtocol, without any credentials/network."""
from pathlib import Path
import subprocess,tempfile
root=Path(__file__).resolve().parents[1]
source=(root/'Core/Supabase/SupabaseService.swift').read_text()
def block(marker):
 assert source.count(marker)==1,marker
 a=source.index(marker);depth=0
 for b in range(source.index('{',a),len(source)):
  depth+=(source[b]=='{')-(source[b]=='}')
  if depth==0:return source[a:b+1]
 raise AssertionError(marker)
method=block('    func fetchPublicTransitDisruptions<T: Decodable>(')
# Account reads/writes keep the authenticated request path.
assert 'performRequest(request)' in block('    func fetch<T: Decodable>(')
assert 'performRequest(request)' in block('    private func patchFavoriteTrip<T: Encodable>(')
fixture=(root/'Tests/PublicTransitDisruptionsRegressionTests.swift').read_text().replace('// METHOD',method)
with tempfile.TemporaryDirectory(prefix='public-transit-disruptions-') as directory:
 p=Path(directory);sw=p/'test.swift';sw.write_text(fixture);exe=p/'tests'
 subprocess.run(['xcrun','swiftc','-swift-version','5','-parse-as-library','-module-cache-path',str(p/'cache'),str(sw),'-o',str(exe)],check=True,timeout=90)
 subprocess.run([str(exe)],check=True,timeout=30)

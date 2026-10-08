#!/usr/bin/env python3
"""Exercise administered IDFM metadata and social loaders without database writes."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]


def block(source, marker):
    start = source.index(marker)
    opening = source.index('{', start)
    depth = 0
    for end in range(opening, len(source)):
        depth += (source[end] == '{') - (source[end] == '}')
        if depth == 0:
            return source[start:end + 1]
    raise ValueError(marker)


provider = (root / 'Core/Cityway/IDFMTransportSource.swift').read_text()
models = (root / 'Core/Models/Models.swift').read_text()
public = (root / 'Features/MouvementSocial/MouvementSocialService.swift').read_text()
admin = (root / 'Features/Admin/AdminMouvementSocialCore.swift').read_text()
alerts = (root / 'Features/Admin/AdminNetworkBannerAlertsCore.swift').read_text()
source = (root / 'Tests/IDFMAdminMetadataRegressionTests.swift').read_text()
replacements = {
    '// EXTRACTED_NETWORK': block(models, 'struct BusNetwork:'),
    '// EXTRACTED_SOURCE': block(provider, 'enum IDFMTransportSource {'),
    '// EXTRACTED_CATEGORY': block(provider, 'enum IDFMTransportCategory:'),
    '// EXTRACTED_PUBLIC_ITEM': block(public, 'struct MSPublicNetworkItem:'),
    '// EXTRACTED_PUBLIC_AGENCY': block(public, 'private struct MSPublicAgencyRow:'),
    '// EXTRACTED_PUBLIC_LOAD': block(public, 'static func loadNetworks(eventId: String)'),
    '// EXTRACTED_ADMIN_LOAD': block(admin, 'static func loadNetworks(eventId: String?)'),
    '// EXTRACTED_ALERT_LOAD': block(alerts[alerts.index('enum NetworkBannerAlertsService {'):], 'static func loadActive(networkId:'),
    '// EXTRACTED_SOCIAL_MODELS': '\n'.join(block(admin, marker) for marker in [
        'struct MouvementSocialRow:', 'struct MSAgencyRow:', 'struct MouvementSocialEntry:', 'struct MSNetworkItem:'
    ]),
}
for marker, value in replacements.items():
    source = source.replace(marker, value)
with tempfile.TemporaryDirectory(prefix='tum-idfm-admin-metadata-') as directory:
    temp = Path(directory)
    swift = temp / 'AdminMetadata.swift'
    binary = temp / 'admin-metadata-tests'
    swift.write_text(source)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'), str(swift), '-o', str(binary)],
                   check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=20)

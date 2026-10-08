#!/usr/bin/env python3
"""Run the real favourite metadata methods against isolated API/DB dependencies."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
production = (root / 'Core/Supabase/SupabaseService.swift').read_text()


def extract(marker, text=production):
    start = text.index(marker)
    opening = text.index('{', start)
    depth = 0
    for end in range(opening, len(text)):
        depth += (text[end] == '{') - (text[end] == '}')
        if depth == 0:
            return text[start:end + 1]
    raise ValueError(marker)


markers = [
    'private struct FavoriteLineDetailsRow:',
    'private struct RouteFavoriteEnrichmentRow:',
    'private struct RouteFavoriteEnrichment {',
    'struct FavoriteStopRow:',
    'struct FavoriteStopMeta {',
    'func fetchCitiesForFavoriteStops(',
    'func fetchFavoriteLines(',
    'private func enrichFavoriteLinesWithRouteLongNames(',
    'private static func nonEmpty(',
]
fixture = (root / 'Tests/IDFMFavoriteMetadataRegressionTests.swift').read_text()
source = fixture.replace('// EXTRACTED_METADATA_METHODS', '\n'.join(extract(marker) for marker in markers))
source = source.replace('// EXTRACTED_STOP_CITY', extract('static func stopCity(',
    (root / 'Core/GTFS/GTFSAppDataService.swift').read_text()))
with tempfile.TemporaryDirectory(prefix='tum-idfm-favorite-metadata-') as directory:
    temp = Path(directory)
    swift = temp / 'FavoriteMetadata.swift'
    binary = temp / 'favorite-metadata-tests'
    swift.write_text(source)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'), str(swift), '-o', str(binary)],
                   check=True, timeout=60)
    subprocess.run([str(binary)], check=True, timeout=20)

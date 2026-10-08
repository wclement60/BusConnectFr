#!/bin/bash
set -euo pipefail
repo_dir="$(cd "$(dirname "$0")/../.." && pwd)"
test_dir="$repo_dir/scripts/contests"
build_dir="$(mktemp -d "${TMPDIR:-/tmp}/busconnect-contests.XXXXXX")"
trap 'rm -rf "$build_dir"' EXIT

# The actor extension needs the same-file private helpers, so combine it with
# isolated session fixtures. The production extension itself is never copied.
python3 - "$repo_dir" "$build_dir" <<'PY'
from pathlib import Path
import sys
repo, build = map(Path, sys.argv[1:])
source = (repo / 'TUM/Core/Supabase/SupabaseService.swift').read_text()
marker = '// MARK: - Contests: reuse the shared session without logging private response bodies'
assert source.count(marker) == 1, 'Missing or duplicate contest session extension'
extension = source[source.index(marker):]
fixture = (repo / 'scripts/contests/SessionFixture.swift').read_text()
(build / 'SessionFixture.swift').write_text(fixture + '\n' + extension)
PY

xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$build_dir/module-cache" \
    "$repo_dir/TUM/Core/Contests/ContestModels.swift" \
    "$repo_dir/TUM/Core/Contests/ContestService.swift" \
    "$repo_dir/TUM/Core/Contests/ContestStore.swift" \
    "$repo_dir/TUM/Core/Contests/ContestRouter.swift" \
    "$build_dir/SessionFixture.swift" \
    "$test_dir/ContestTests.swift" -o "$build_dir/contest-tests"
"$build_dir/contest-tests"

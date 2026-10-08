#!/usr/bin/env python3
"""Exercise production refresh coordination with fake tokens and no network/user session."""
from pathlib import Path
import subprocess
import tempfile
import time
import uuid

root = Path(__file__).resolve().parents[1]
production = (root / 'Core/Supabase/SupabaseService.swift').read_text()
fixture = (root / 'Tests/AuthRefreshConcurrencyTests.swift').read_text()


def block(marker):
    assert production.count(marker) == 1, marker
    start = production.index(marker)
    opening = production.index('{', start)
    depth = 0
    for i in range(opening, len(production)):
        depth += (production[i] == '{') - (production[i] == '}')
        if depth == 0:
            return production[start:i + 1]
    raise AssertionError(marker)


methods = [
    'func signOut() async {', 'func refreshSessionAfterReconnect()',
    'private func refreshAccessTokenIfPossible(', 'private func performRefreshAccessToken()',
    'private func adoptNewerSessionFromStorageIfAvailable(',
    'private var isTokenExpiredOrExpiringSoon:', 'private var isAccessTokenActuallyExpired:',
    'private func shouldInvalidateSessionOnRefreshError(', 'private func persistSession(',
    'private func clearSessionUnderLock()', 'private func clearLocalSessionCredentials()', 'private func commitNewAuthSession(',
    'private static func parseExpiryDate(', 'private static func readStoredExpiry()',
]
fixture = fixture.replace('// EXTRACTED_REFRESH', '\n\n'.join(block(m) for m in methods)
                          .replace('UserDefaults.standard', 'Self.localDefaults'))
fixture = fixture.replace('// EXTRACTED_LOCK', block('private final class SupabaseRefreshFileLock:'))
fixture = fixture.replace('// EXTRACTED_ERRORS', block('enum SupabaseError: LocalizedError'))
assert '// EXTRACTED_' not in fixture
# The removed UserDefaults lease must never become a refresh fallback.
assert 'waitForSharedRefreshLockIfNeeded' not in production
assert 'acquireSharedRefreshLock()' not in production
assert 'retryRefresh(with:' not in production
assert 'rejectedAccessToken: requestToken' in production
assert 'rejectedAccessToken: token' in production

with tempfile.TemporaryDirectory(prefix='tum-auth-refresh-') as directory:
    temp = Path(directory)
    source = temp / 'AuthRefreshTests.swift'
    binary = temp / 'auth-refresh-tests'
    source.write_text(fixture)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    '-module-cache-path', str(temp / 'module-cache'), str(source), '-o', str(binary)],
                   check=True, timeout=60)
    suite = 'com.busconnect.tests.auth.' + uuid.uuid4().hex
    args = [str(binary), str(temp), suite]
    subprocess.run(args + ['unit'], check=True, timeout=30)
    subprocess.run(args + ['seed'], check=True, timeout=10)
    try:
        # Two independent processes start with the same old token. The first request
        # lasts longer than the removed 1.2 s lease wait. Only one fake POST is legal.
        first = subprocess.Popen(args + ['worker', '2.0'])
        deadline = time.monotonic() + 5
        while not (temp / 'fake-post-count').exists():
            assert time.monotonic() < deadline, 'First fake POST did not start'
            time.sleep(0.02)
        second = subprocess.Popen(args + ['worker', '0.0'])
        assert first.wait(timeout=15) == 0
        assert second.wait(timeout=15) == 0
        assert (temp / 'fake-post-count').read_text() == '1', 'Both processes reused the old token'
        print('Cross-process refresh: 1 fake POST, both processes adopted the same rotation')
        for mutation in ['logout', 'login']:
            subprocess.run(args + ['seed'], check=True, timeout=10)
            (temp / 'fake-post-count').unlink()
            refresh = subprocess.Popen(args + ['worker', '1.5'])
            deadline = time.monotonic() + 5
            while not (temp / 'fake-post-count').exists():
                assert time.monotonic() < deadline
                time.sleep(0.02)
            mutator = subprocess.Popen(args + ['mutation', mutation])
            assert refresh.wait(timeout=15) == 0
            assert mutator.wait(timeout=15) == 0
            subprocess.run(args + ['inspect', mutation], check=True, timeout=10)
            assert (temp / 'fake-post-count').read_text() == '1'
            print('Cross-process ' + mutation + ': late refresh cannot overwrite session mutation')
        holder = subprocess.Popen(args + ['hold'])
        deadline = time.monotonic() + 5
        while not (temp / 'lock-held').exists():
            assert time.monotonic() < deadline
            time.sleep(0.02)
        holder.kill()
        holder.wait(timeout=5)
        subprocess.run(args + ['check-lock'], check=True, timeout=10)
        print('Cross-process crash: kernel released the abandoned lock')
    finally:
        subprocess.run(args + ['cleanup'], check=True, timeout=10)

import { fork } from 'node:child_process';
import { createHash } from 'node:crypto';
import { constants, createWriteStream } from 'node:fs';
import { lstat, mkdir, mkdtemp, open, rm } from 'node:fs/promises';
import path from 'node:path';
import { Readable, Transform } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { fileURLToPath } from 'node:url';
import { isDeepStrictEqual } from 'node:util';
import { NETWORK_PATTERN, validateCloudManifest } from './cloud-store.mjs';
import { snapshotVersion } from './importer.mjs';

const CHILD_PATH = fileURLToPath(new URL('./snapshot-identity-child.mjs', import.meta.url));
const SAFE_CODES = new Set(['snapshot_integrity', 'snapshot_too_large', 'ENOSPC', 'EACCES', 'ENOENT', 'ERR_SQLITE_ERROR']);
const failure = (code, message) => Object.assign(new Error(message), { code });
const integrity = () => failure('snapshot_integrity', 'Snapshot verification failed');

function stopStream(stream) {
  if (typeof stream?.destroy === 'function') stream.destroy();
  else if (typeof stream?.cancel === 'function') void stream.cancel().catch(() => {});
}

async function transformInChild(options, { signal, maxOldSpaceSizeMb, killGraceMs, forkProcess }) {
  signal.throwIfAborted();
  const child = forkProcess(CHILD_PATH, [], {
    execArgv: [`--max-old-space-size=${maxOldSpaceSizeMb}`],
    env: { PATH: process.env.PATH ?? '', LANG: 'C.UTF-8', TZ: 'UTC', TMPDIR: options.directory },
    cwd: options.directory, stdio: ['ignore', 'ignore', 'ignore', 'ipc'], serialization: 'json',
  });
  return new Promise((resolve, reject) => {
    let error, result, killTimer, ended = false;
    function fail(reason) {
      if (ended || error) return;
      error = reason;
      child.kill('SIGTERM');
      killTimer = setTimeout(() => child.kill('SIGKILL'), killGraceMs);
      killTimer.unref?.();
    }
    const abort = () => fail(signal.reason);
    signal.addEventListener('abort', abort, { once: true });
    child.on('message', message => {
      if (ended || error) return;
      if (message?.type === 'result' && !result) { result = message.manifest; return; }
      if (message?.type === 'failed') {
        fail(failure(SAFE_CODES.has(message.code) ? message.code : 'snapshot_clone_failed', 'Snapshot reassignment failed'));
      } else fail(integrity());
    });
    child.once('error', () => fail(failure('worker_start_failed', 'Snapshot process could not start')));
    child.once('close', (code, exitSignal) => {
      ended = true; clearTimeout(killTimer); signal.removeEventListener('abort', abort);
      if (error) return reject(error);
      if (code !== 0 || exitSignal || !result) return reject(failure('worker_interrupted', 'Snapshot process ended without a result'));
      resolve(result);
    });
    child.send({ type: 'start', options }, reason => { if (reason) fail(failure('worker_ipc_failed', 'Snapshot communication failed')); });
    if (signal.aborted) abort();
  });
}

/** Create immutable target artifacts only; the manager owns leases and publication. */
export async function cloneSnapshotIdentity({ sourceStore, targetStore, current, targetNetworkId,
  assertLease, stagingRoot, maxSnapshotBytes = 1024 ** 3, timeoutMs = 120_000, signal,
  maxOldSpaceSizeMb = 256, killGraceMs = 1_000, forkProcess = fork } = {}) {
  if (typeof sourceStore?.getSnapshot !== 'function' || typeof targetStore?.putSnapshot !== 'function'
      || typeof targetStore?.putVersion !== 'function' || typeof assertLease !== 'function'
      || typeof stagingRoot !== 'string' || !path.isAbsolute(stagingRoot)
      || !NETWORK_PATTERN.test(targetNetworkId ?? '') || targetNetworkId === current?.networkId
      || !Number.isSafeInteger(maxSnapshotBytes) || maxSnapshotBytes < 4096 || maxSnapshotBytes > 1024 ** 3
      || !Number.isSafeInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 120_000
      || !Number.isSafeInteger(maxOldSpaceSizeMb) || maxOldSpaceSizeMb < 64 || maxOldSpaceSizeMb > 384
      || !Number.isSafeInteger(killGraceMs) || killGraceMs < 1 || killGraceMs > 5_000) throw new TypeError('Invalid snapshot reassignment options');
  validateCloudManifest(current, current?.networkId, maxSnapshotBytes);
  if (current.importPolicy) throw new TypeError('Network-scoped import policies cannot be reassigned');
  const manifest = structuredClone(current);
  if (manifest.version !== snapshotVersion(manifest)) throw integrity();
  const version = snapshotVersion({ networkId: targetNetworkId, sourceSha256: manifest.sourceSha256, agencyIds: manifest.agencyIds });
  const timerController = new AbortController();
  const deadline = setTimeout(() => timerController.abort(failure('ETIMEDOUT', 'Snapshot reassignment exceeded its time budget')), timeoutMs);
  deadline.unref?.();
  const operationSignal = signal ? AbortSignal.any([signal, timerController.signal]) : timerController.signal;
  let directory, source;
  async function check() { operationSignal.throwIfAborted(); await assertLease(); operationSignal.throwIfAborted(); }
  try {
    await check();
    await mkdir(stagingRoot, { recursive: true, mode: 0o700 });
    const info = await lstat(stagingRoot);
    if (!info.isDirectory() || info.isSymbolicLink()) throw new TypeError('Invalid snapshot staging root');
    directory = await mkdtemp(path.join(stagingRoot, 'reassign-'));
    const file = path.join(directory, 'snapshot.sqlite');
    const response = await sourceStore.getSnapshot(manifest.version, manifest);
    source = response?.stream;
    await check();
    if (response?.statusCode !== 200 || !source
        || (response.blob?.size != null && response.blob.size !== manifest.snapshot.bytes)) throw integrity();
    const input = typeof source.getReader === 'function' ? Readable.fromWeb(source) : source;
    if (typeof input?.pipe !== 'function') throw integrity();
    const hash = createHash('sha256');
    let bytes = 0;
    const verify = new Transform({ transform(chunk, _encoding, callback) {
      bytes += chunk.length;
      if (bytes > manifest.snapshot.bytes || bytes > maxSnapshotBytes) return callback(integrity());
      hash.update(chunk); callback(null, chunk);
    } });
    await pipeline(input, verify, createWriteStream(file, { flags: 'wx', mode: 0o600 }), { signal: operationSignal });
    if (bytes !== manifest.snapshot.bytes || hash.digest('hex') !== manifest.snapshot.sha256) throw integrity();
    await check();
    const prepared = await transformInChild({ directory, current: manifest, targetNetworkId, maxSnapshotBytes },
      { signal: operationSignal, maxOldSpaceSizeMb, killGraceMs, forkProcess });
    validateCloudManifest(prepared, targetNetworkId, maxSnapshotBytes);
    const { snapshot: _oldSnapshot, ...before } = manifest;
    const { snapshot: _newSnapshot, ...after } = prepared;
    if (prepared.version !== version || !isDeepStrictEqual(after, { ...before, networkId: targetNetworkId, version })) throw integrity();
    await check();
    // Re-check the artifact after child exit before any persistent store writes.
    const handle = await open(file, constants.O_RDONLY | (constants.O_NOFOLLOW ?? 0));
    try {
      const info = await handle.stat();
      if (!info.isFile() || info.size !== prepared.snapshot.bytes) throw integrity();
      const digest = createHash('sha256');
      for await (const chunk of handle.createReadStream({ autoClose: false })) {
        operationSignal.throwIfAborted(); digest.update(chunk);
      }
      if (digest.digest('hex') !== prepared.snapshot.sha256) throw integrity();
      await handle.sync();
    } finally { await handle.close(); }
    await check();
    await targetStore.putSnapshot(version, file, prepared.snapshot.sha256);
    await check();
    const published = await targetStore.putVersion(prepared);
    validateCloudManifest(published, targetNetworkId, maxSnapshotBytes);
    if (published.version !== version || published.sourceSha256 !== manifest.sourceSha256) throw integrity();
    await check();
    return published;
  } catch (error) {
    if (operationSignal.aborted) throw operationSignal.reason;
    throw error;
  } finally {
    clearTimeout(deadline);
    stopStream(source);
    if (directory) await rm(directory, { recursive: true, force: true });
  }
}

import { fork } from 'node:child_process';
import { mkdir, mkdtemp, lstat, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { validateCloudManifest, VERSION_PATTERN } from './cloud-store.mjs';
import { snapshotVersion } from './importer.mjs';
import { DEFAULT_VPS_IMPORT_LIMITS, checkedVpsImportLimits } from './vps-import-limits.mjs';
import { safeImportErrorCode } from './import-diagnostics.mjs';
import { IDFM_FIXED_TIMETABLE_POLICY } from './idfm-flex-policy.mjs';

const CHILD_PATH = fileURLToPath(new URL('./vps-import-child.mjs', import.meta.url));
const STAGES = new Set(['download', 'import', 'validate', 'upload']);
const failure = (code, message) => Object.assign(new Error(message), { code });
const stopped = () => Object.assign(new Error('The import worker is stopping'), { name: 'AbortError' });

function progressValue(value) {
  if (!value || !STAGES.has(value.stage)) return null;
  const result = { stage: value.stage };
  for (const key of ['completedBytes', 'totalBytes', 'processedRows']) {
    if (Number.isSafeInteger(value[key]) && value[key] >= 0) result[key] = value[key];
  }
  if (typeof value.table === 'string' && /^[a-z_]{1,32}$/.test(value.table)) result.table = value.table;
  return result;
}

/** SQLite import work lives in one disposable child; only this process owns the store. */
export function createVpsWorker({ stagingRoot = path.join(tmpdir(), 'gtfs-vps-imports'),
  maxSnapshotBytes = 1024 ** 3, timeoutMs = 12 * 60_000, maxOldSpaceSizeMb = 512,
  maxSourceBytes = DEFAULT_VPS_IMPORT_LIMITS.maxSourceBytes,
  maxUncompressedBytes = DEFAULT_VPS_IMPORT_LIMITS.maxUncompressedBytes,
  downloadTimeoutMs = DEFAULT_VPS_IMPORT_LIMITS.downloadTimeoutMs,
  leaseMs = DEFAULT_VPS_IMPORT_LIMITS.leaseMs, limitsForNetwork = null,
  leaseCheckIntervalMs = 5_000, killGraceMs = 1_000, forkProcess = fork } = {}) {
  const defaultLimits = checkedVpsImportLimits({ maxSnapshotBytes, timeoutMs, maxSourceBytes, maxUncompressedBytes, downloadTimeoutMs, leaseMs });
  if (!path.isAbsolute(stagingRoot)
      || (limitsForNetwork !== null && typeof limitsForNetwork !== 'function')
      || !Number.isSafeInteger(maxOldSpaceSizeMb) || maxOldSpaceSizeMb < 64 || maxOldSpaceSizeMb > 1024
      || !Number.isSafeInteger(leaseCheckIntervalMs) || leaseCheckIntervalMs < 1
      || !Number.isSafeInteger(killGraceMs) || killGraceMs < 1 || killGraceMs > 5_000) {
    throw new TypeError('Invalid VPS import limits');
  }
  let closed = false, active = null;

  async function prepare(directory, options, signal, limits) {
    signal.throwIfAborted();
    const child = forkProcess(CHILD_PATH, [], {
      execArgv: [`--max-old-space-size=${maxOldSpaceSizeMb}`],
      // The child needs no admin, Blob, Supabase or SSH credentials. Avoid also
      // inheriting NODE_OPTIONS, whose preload hooks can change child behavior.
      env: { PATH: process.env.PATH ?? '', LANG: 'C.UTF-8', TZ: 'UTC', TMPDIR: directory },
      cwd: directory, stdio: ['ignore', 'ignore', 'ignore', 'ipc'], serialization: 'json',
    });
    return new Promise((resolve, reject) => {
      let error = null, result = null, ended = false, killTimer = null, checking = false;
      let latestProgress = null, progressRunning = false;
      const pending = new Set();
      function fail(reason) {
        if (ended || error) return;
        error = reason;
        child.kill('SIGTERM');
        killTimer = setTimeout(() => child.kill('SIGKILL'), killGraceMs);
        killTimer.unref?.();
      }
      const abort = () => fail(signal.reason ?? stopped());
      signal.addEventListener('abort', abort, { once: true });
      const deadline = setTimeout(() => fail(failure('ETIMEDOUT', 'The import exceeded its time budget')), limits.timeoutMs);
      deadline.unref?.();
      const heartbeat = setInterval(async () => {
        if (ended || error || checking) return;
        checking = true;
        try { await options.assertLease(); } catch (reason) { fail(reason); }
        finally { checking = false; }
      }, leaseCheckIntervalMs);
      heartbeat.unref?.();
      const send = value => {
        if (ended || error || !child.connected) return;
        child.send(value, reason => { if (reason) fail(failure('worker_ipc_failed', 'Import communication failed')); });
      };
      async function drainProgress() {
        if (progressRunning) return;
        progressRunning = true;
        try {
          while (latestProgress && !ended && !error) {
            const value = latestProgress;
            latestProgress = null;
            try { await options.onProgress?.(value); } catch { /* Telemetry does not publish data. */ }
          }
        } finally { progressRunning = false; }
      }
      child.on('message', message => {
        if (ended || error || !message || typeof message !== 'object') return;
        if (message.type === 'progress') {
          latestProgress = progressValue(message.value);
          void drainProgress();
          return;
        }
        if (message.type === 'result') {
          if (result) return fail(failure('invalid_worker_result', 'The import returned more than one result'));
          result = message.result;
          return;
        }
        if (message.type === 'failed') {
          return fail(failure(safeImportErrorCode(message), 'GTFS preparation failed'));
        }
        if (message.type !== 'request' || !Number.isSafeInteger(message.id) || message.id < 1
            || pending.has(message.id) || pending.size >= 4) {
          return fail(failure('invalid_worker_message', 'Invalid import communication'));
        }
        pending.add(message.id);
        void (async () => {
          let value;
          if (message.method === 'assertLease') await options.assertLease();
          else if (message.method === 'stage' && STAGES.has(message.value)) await options.onStage?.(message.value);
          else if (message.method === 'readVersion' && VERSION_PATTERN.test(message.value ?? '')) {
            await options.assertLease();
            value = await options.store.readVersion(message.value);
          } else throw failure('invalid_worker_message', 'Invalid import operation');
          send({ type: 'response', id: message.id, value: value ?? null });
        })().catch(fail).finally(() => pending.delete(message.id));
      });
      child.once('error', () => fail(failure('worker_start_failed', 'The import process could not start')));
      child.once('close', (code, exitSignal) => {
        ended = true;
        clearTimeout(deadline); clearTimeout(killTimer); clearInterval(heartbeat);
        signal.removeEventListener('abort', abort);
        latestProgress = null;
        if (error) return reject(error);
        if (code !== 0 || exitSignal || !result) {
          return reject(failure('worker_interrupted', 'The import process ended without a complete result'));
        }
        resolve(result);
      });
      send({ type: 'start', options: { directory, current: options.current ?? null, config: options.config,
        maxSnapshotBytes: limits.maxSnapshotBytes, maxSourceBytes: limits.maxSourceBytes,
        maxUncompressedBytes: limits.maxUncompressedBytes, downloadTimeoutMs: limits.downloadTimeoutMs } });
      if (signal.aborted) abort();
    });
  }

  async function run(options, signal) {
    if (!options.store || typeof options.assertLease !== 'function' || !options.config) {
      throw new TypeError('An import store, network configuration and lease check are required');
    }
    if (options.config.networkId === 'IDFM') options = { ...options,
      config: { ...options.config, importPolicy: IDFM_FIXED_TIMETABLE_POLICY } };
    const limits = checkedVpsImportLimits({ ...defaultLimits, ...limitsForNetwork?.(options.config.networkId) });
    const maxSnapshotBytes = limits.maxSnapshotBytes;
    await options.assertLease();
    signal.throwIfAborted();
    await mkdir(stagingRoot, { recursive: true, mode: 0o700 });
    const directory = await mkdtemp(path.join(stagingRoot, 'job-'));
    try {
      const result = await prepare(directory, options, signal, limits);
      signal.throwIfAborted();
      const manifest = validateCloudManifest(result.manifest, options.config.networkId, maxSnapshotBytes);
      if (manifest.version !== snapshotVersion({ ...options.config, sourceSha256: manifest.sourceSha256 })
          || typeof result.prepared !== 'boolean') throw failure('invalid_worker_result', 'Invalid prepared snapshot');
      await options.assertLease();
      signal.throwIfAborted();
      if (!result.prepared) {
        // A child may skip compilation only for an existing immutable version.
        const known = options.current?.version === manifest.version ? options.current : await options.store.readVersion(manifest.version);
        if (!known || JSON.stringify(known) !== JSON.stringify(manifest)) {
          throw failure('invalid_worker_result', 'The existing snapshot could not be verified');
        }
        signal.throwIfAborted();
        return known;
      }
      const file = path.join(directory, 'prepared.sqlite');
      const info = await lstat(file);
      if (!info.isFile() || info.size !== manifest.snapshot.bytes || info.size > maxSnapshotBytes) {
        throw failure('invalid_worker_result', 'The prepared snapshot size does not match its manifest');
      }
      await options.onStage?.('upload');
      await options.assertLease();
      signal.throwIfAborted();
      await options.store.putSnapshot(manifest.version, file, manifest.snapshot.sha256);
      await options.assertLease();
      signal.throwIfAborted();
      const published = await options.store.putVersion(manifest);
      signal.throwIfAborted();
      await options.assertLease();
      return published;
    } finally { await rm(directory, { recursive: true, force: true }); }
  }

  const worker = async options => {
    if (closed) throw stopped();
    if (active) throw failure('import_running', 'An import is already running');
    const controller = new AbortController();
    const record = { controller, promise: null };
    active = record;
    record.promise = run(options, controller.signal);
    try { return await record.promise; }
    finally { if (active === record) active = null; }
  };
  worker.close = async () => {
    closed = true;
    const running = active;
    running?.controller.abort(stopped());
    await running?.promise.catch(() => {});
  };
  return worker;
}

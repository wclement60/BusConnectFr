import { fork } from 'node:child_process';
import { lstat, realpath } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { CloudReadError, parseCloudReadRequest } from './cloud-read.mjs';
import { NETWORK_PATTERN } from './cloud-store.mjs';

const CHILD = fileURLToPath(new URL('./vps-query-child.mjs', import.meta.url));
const MAX_RESPONSE_BYTES = 4 * 1024 ** 2;
const PUBLIC_ERRORS = new Map([
  ['invalid_request', [400, 'Invalid request parameters']],
  ['not_found', [404, 'Requested GTFS data was not found']],
  ['network_not_found', [404, 'Unknown network']],
  ['route_not_found', [404, 'Unknown route_id']],
  ['trip_not_found', [404, 'Unknown trip_id']],
  ['version_unavailable', [404, 'No imported data for this version']],
  ['trip_too_large', [422, 'Trip exceeds prototype response limit']],
  ['search_too_large', [422, 'Journey search exceeds the bounded search budget']],
  ['url_too_long', [414, 'Request URL too long']],
  ['response_too_large', [413, 'Response exceeds the cloud limit']],
]);
const unavailable = () => new CloudReadError(503, 'query_worker_unavailable', 'Imported data is temporarily unavailable');
const stopped = () => new CloudReadError(503, 'query_executor_closed', 'The data reader is stopping');

/** One persistent, disposable SQL process; the HTTP event loop never runs queryApi. */
export function createVpsQueryExecutor({ cacheRoot, timeoutMs = 5_000, maxOldSpaceSizeMb = 256,
  killGraceMs = 100, forkProcess = fork } = {}) {
  if (typeof cacheRoot !== 'string' || !path.isAbsolute(cacheRoot)
      || !Number.isSafeInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 5_000
      || !Number.isSafeInteger(maxOldSpaceSizeMb) || maxOldSpaceSizeMb < 64 || maxOldSpaceSizeMb > 384
      || !Number.isSafeInteger(killGraceMs) || killGraceMs < 1 || killGraceMs > 1_000) throw new TypeError('Invalid VPS query limits');
  let childRecord = null, active = null, closed = false, closing = null, sequence = 0;
  let spawnCount = 0, completedCount = 0, timeoutCount = 0;

  function terminate(record, reason) {
    if (!record || record.ended || record.reason) return;
    record.reason = reason;
    try { record.child.kill('SIGTERM'); } catch { /* Spawn failures still emit close. */ }
    record.killTimer = setTimeout(() => { try { record.child.kill('SIGKILL'); } catch { /* Already gone. */ } }, killGraceMs);
    record.killTimer.unref?.();
  }
  function spawn(canonicalRoot) {
    const child = forkProcess(CHILD, [canonicalRoot], {
      execArgv: [`--max-old-space-size=${maxOldSpaceSizeMb}`],
      env: { PATH: process.env.PATH ?? '', LANG: 'C.UTF-8', TZ: 'UTC' },
      cwd: canonicalRoot, stdio: ['ignore', 'ignore', 'ignore', 'ipc'], serialization: 'json',
    });
    const record = { child, pending: null, ended: false, reason: null, killTimer: null, closed: null, resolveClose: null };
    record.closed = new Promise(resolve => { record.resolveClose = resolve; });
    childRecord = record; spawnCount++;
    child.on('message', message => {
      const request = record.pending;
      if (!request || record.ended || record.reason) return;
      if (!message || message.id !== request.id || !['result', 'error'].includes(message.type)) {
        terminate(record, unavailable()); return;
      }
      record.pending = null;
      request.cleanup();
      if (message.type === 'error') {
        const known = PUBLIC_ERRORS.get(message.error?.code);
        request.reject(known && known[0] === message.error.status
          ? new CloudReadError(known[0], message.error.code, known[1]) : unavailable());
        return;
      }
      try {
        if (!message.result || message.result.networkId !== request.networkId || message.result.version !== request.version) throw unavailable();
        if (Buffer.byteLength(JSON.stringify(message.result)) > MAX_RESPONSE_BYTES) {
          throw new CloudReadError(413, 'response_too_large', 'Response exceeds the cloud limit');
        }
        completedCount++;
        request.resolve(message.result);
      } catch (error) { request.reject(error instanceof CloudReadError ? error : unavailable()); }
    });
    child.once('error', () => terminate(record, unavailable()));
    child.once('close', () => {
      record.ended = true;
      clearTimeout(record.killTimer);
      if (record.pending) { record.pending.cleanup(); record.pending.reject(record.reason ?? unavailable()); record.pending = null; }
      if (childRecord === record) childRecord = null;
      record.resolveClose();
    });
    return record;
  }
  async function run(options, requestUrl, signal) {
    if (!options || !NETWORK_PATTERN.test(options.networkId ?? '') || typeof options.dataDir !== 'string'
        || !path.isAbsolute(options.dataDir)) throw unavailable();
    signal?.throwIfAborted();
    const request = parseCloudReadRequest(requestUrl, options.networkId);
    if (request.health || !request.version) throw unavailable();
    const root = await realpath(cacheRoot);
    const directory = path.resolve(options.dataDir);
    if (path.dirname(directory) !== root || !/^gtfs-read-\d+-[a-f0-9-]{36}$/.test(path.basename(directory))) throw unavailable();
    const info = await lstat(directory);
    if (!info.isDirectory() || info.isSymbolicLink() || await realpath(directory) !== directory) throw unavailable();
    if (closed) throw stopped();
    signal?.throwIfAborted();
    if (childRecord?.reason) await childRecord.closed;
    if (closed) throw stopped();
    const record = childRecord ?? spawn(root);
    return new Promise((resolve, reject) => {
      const id = ++sequence;
      const abort = () => terminate(record, signal.reason ?? stopped());
      const timer = setTimeout(() => {
        timeoutCount++;
        terminate(record, new CloudReadError(503, 'query_timeout', 'GTFS query exceeded its time budget'));
      }, timeoutMs);
      timer.unref?.();
      const cleanup = () => { clearTimeout(timer); signal?.removeEventListener('abort', abort); };
      record.pending = { id, resolve, reject, cleanup, networkId: options.networkId, version: request.version };
      signal?.addEventListener('abort', abort, { once: true });
      if (signal?.aborted) { abort(); return; }
      try {
        record.child.send({ type: 'query', id, options: { dataDir: directory, networkId: options.networkId },
          requestUrl: request.url.href }, error => { if (error) terminate(record, unavailable()); });
      } catch { terminate(record, unavailable()); }
    });
  }
  const executeQuery = async (options, requestUrl, { signal } = {}) => {
    if (closed) throw stopped();
    if (active) throw new CloudReadError(503, 'query_busy', 'A GTFS query is already running');
    const task = { promise: null };
    active = task;
    task.promise = run(options, requestUrl, signal).catch(error => {
      if (signal?.aborted) throw signal.reason;
      throw error instanceof CloudReadError ? error : unavailable();
    });
    try { return await task.promise; }
    finally { if (active === task) active = null; }
  };
  executeQuery.close = () => {
    if (closing) return closing;
    closed = true;
    closing = (async () => {
      const record = childRecord;
      terminate(record, stopped());
      await record?.closed;
      await active?.promise.catch(() => {});
    })();
    return closing;
  };
  executeQuery.stats = () => ({ spawnCount, completedCount, timeoutCount, active: active !== null, pid: childRecord?.child.pid ?? null });
  return executeQuery;
}

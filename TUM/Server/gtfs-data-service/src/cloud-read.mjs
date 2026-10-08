import { createHash, randomUUID } from 'node:crypto';
import { createWriteStream } from 'node:fs';
import { mkdir, rename, rm, stat, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { Readable, Transform } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { DatabaseSync } from 'node:sqlite';
import { queryApi } from './api.mjs';
import { NETWORK_PATTERN } from './cloud-store.mjs';

const VERSION = /^[a-f0-9]{64}$/;
const MAX_SNAPSHOT_BYTES = 300 * 1024 * 1024;
const MAX_RESPONSE_BYTES = 4 * 1024 * 1024;
const COLLECTIONS = new Set(['routes', 'agencies', 'stops', 'stop-bounds', 'stop-search', 'directions', 'route-stops',
  'route-shapes', 'stop-routes', 'stop-routes-batch', 'departures', 'trips', 'trip', 'shape', 'manifest', 'route', 'trip-service', 'trip-calendar', 'route-shape-index', 'stop-route-index', 'shapes', 'itineraries',
  'nearby-stops', 'planner-timetable', 'planner-departures', 'next-route-trips', 'map-data', 'route-patterns']);

export class CloudReadError extends Error {
  constructor(status, code, message) { super(message); this.status = status; this.code = code; }
}

function failure(code = 'data_unavailable', message = 'Imported data is unavailable') {
  return new CloudReadError(503, code, message);
}
function checkAbort(signal) { signal?.throwIfAborted(); }
export function parseCloudReadRequest(requestUrl, networkId) {
  if (typeof requestUrl !== 'string' || requestUrl.length > 8192) {
    throw new CloudReadError(414, 'url_too_long', 'Request URL too long');
  }
  let url, parts;
  try {
    url = new URL(requestUrl, 'https://gtfs.invalid');
    parts = url.pathname.split('/').filter(Boolean).map(decodeURIComponent);
  } catch { throw new CloudReadError(400, 'invalid_request', 'Invalid request URL'); }
  if (parts.length === 1 && parts[0] === 'health') return { url, health: true };
  if (parts[0] !== 'v1' || parts[1] !== 'networks' || parts[2] !== networkId
      || !((parts.length === 4 && COLLECTIONS.has(parts[3]))
        || (parts.length === 5 && ['trips', 'shapes'].includes(parts[3])))) {
    throw new CloudReadError(404, 'not_found', 'Unknown endpoint');
  }
  if (url.searchParams.getAll('version').length > 1) {
    throw new CloudReadError(400, 'invalid_request', 'Duplicate parameter: version');
  }
  const version = url.searchParams.get('version');
  if (version !== null && !VERSION.test(version)) {
    throw new CloudReadError(400, 'invalid_request', 'Invalid version');
  }
  return { url, version, resource: parts[3], manifestOnly: parts[3] === 'manifest' };
}

export function checkedManifest(value, networkId, requestedVersion, maximumBytes = MAX_SNAPSHOT_BYTES) {
  if (!value || value.schemaVersion !== 1 || value.networkId !== networkId
      || !VERSION.test(value.version ?? '')
      || (requestedVersion !== null && value.version !== requestedVersion)
      || typeof value.timezone !== 'string'
      || !value.counts || typeof value.counts !== 'object' || Array.isArray(value.counts)
      || !Number.isSafeInteger(value.snapshot?.bytes) || value.snapshot.bytes <= 0
      || value.snapshot.bytes > maximumBytes || !VERSION.test(value.snapshot?.sha256 ?? '')) {
    throw failure('invalid_manifest', 'Imported data metadata is invalid');
  }
  try { new Intl.DateTimeFormat('en', { timeZone: value.timezone }); }
  catch { throw failure('invalid_manifest', 'Imported data timezone is invalid'); }
  // Decouple queued requests from mutable objects supplied by storage adapters.
  return structuredClone(value);
}

function disposeStream(stream) {
  if (typeof stream?.destroy === 'function') stream.destroy();
  else if (typeof stream?.cancel === 'function') void stream.cancel().catch(() => {});
}

/**
 * Read-only Vercel adapter. Use one instance per read Function, separate from
 * the import Function. Blob remains authoritative; /tmp is disposable.
 *
 * Store contract: readCurrent()/readVersion(version) return a manifest or null;
 * getSnapshot(version) returns {stream, blob:{size}} or null. The manifest's
 * snapshot.sha256 authenticates the SQLite bytes, not the source ZIP/version.
 */
export function createCloudReader({ store, networkId = 'STAR', cacheRoot = tmpdir(),
  maxSnapshotBytes = MAX_SNAPSHOT_BYTES, maxResponseBytes = MAX_RESPONSE_BYTES,
  downloadTimeoutMs = 60_000, snapshotSizeCeiling = MAX_SNAPSHOT_BYTES, executeQuery = queryApi } = {}) {
  if (!NETWORK_PATTERN.test(networkId) || !store || !['readCurrent', 'readVersion', 'getSnapshot'].every(name => typeof store[name] === 'function')) {
    throw new TypeError('A network cloud store is required');
  }
  if (!Number.isSafeInteger(snapshotSizeCeiling) || snapshotSizeCeiling < 1
      || !Number.isSafeInteger(maxSnapshotBytes) || maxSnapshotBytes <= 0 || maxSnapshotBytes > snapshotSizeCeiling
      || !Number.isSafeInteger(maxResponseBytes) || maxResponseBytes <= 0 || maxResponseBytes > MAX_RESPONSE_BYTES
      || !Number.isSafeInteger(downloadTimeoutMs) || downloadTimeoutMs < 1 || downloadTimeoutMs > 120_000
      || typeof executeQuery !== 'function') {
    throw new TypeError('Invalid cloud read limits');
  }
  // Never remove a caller-provided directory: this instance owns only its child.
  const cacheDir = path.join(cacheRoot, `gtfs-read-${process.pid}-${randomUUID()}`);
  let cached = null;
  let cacheRevision = 0;
  let cachedPhysicalBytes = 0;
  let localMaterialization = null;
  let serial = Promise.resolve();
  let closed = false;
  const enqueue = (work) => {
    const task = serial.then(work, work);
    serial = task.catch(() => {});
    return task;
  };

  const materializationSignal = signal => {
    const timeout = AbortSignal.timeout(downloadTimeoutMs);
    return signal ? AbortSignal.any([signal, timeout]) : timeout;
  };
  async function discardCache() {
    cached = null; cachedPhysicalBytes = 0; cacheRevision++;
    const previous = localMaterialization; localMaterialization = null;
    try { await previous?.release(); }
    finally { await rm(cacheDir, { recursive: true, force: true }); }
  }

  async function materialize(manifest, signal) {
    checkAbort(signal);
    if (cached?.version === manifest.version) {
      if (cached.snapshot.sha256 !== manifest.snapshot.sha256 || cached.snapshot.bytes !== manifest.snapshot.bytes) {
        throw failure('invalid_manifest', 'Immutable version metadata changed');
      }
      const info = await stat(path.join(cacheDir, 'versions', `${manifest.version}.sqlite`)).catch(() => null);
      if (info?.isFile() && info.size === manifest.snapshot.bytes) {
        await localMaterialization?.validate({ signal: materializationSignal(signal) });
        return;
      }
    }
    // Release owned local links before removing the directory, so the store
    // can distinguish this expected ctime change from an external mutation.
    await discardCache();
    const versionsDir = path.join(cacheDir, 'versions');
    await mkdir(versionsDir, { recursive: true, mode: 0o700 });
    const temporary = path.join(versionsDir, 'download.part');
    const finalPath = path.join(versionsDir, `${manifest.version}.sqlite`);
    let source;
    try {
      const deadline = materializationSignal(signal);
      localMaterialization = await store.materializeVerifiedSnapshot?.(manifest.version, manifest, finalPath, { signal: deadline }) ?? null;
      if (!localMaterialization) {
        const response = await store.getSnapshot(manifest.version, manifest);
        source = response?.stream;
        checkAbort(signal);
        if (!source) throw failure('snapshot_unavailable', 'The imported snapshot is unavailable');
        if (response.blob?.size != null && response.blob.size !== manifest.snapshot.bytes) {
          throw failure('snapshot_integrity', 'Snapshot size does not match its manifest');
        }
        const input = typeof source.getReader === 'function' ? Readable.fromWeb(source) : source;
        if (typeof input?.pipe !== 'function') throw failure('snapshot_unavailable', 'Invalid snapshot stream');
        const hash = createHash('sha256');
        let bytes = 0;
        const check = new Transform({ transform(chunk, encoding, callback) {
          bytes += chunk.length;
          if (bytes > manifest.snapshot.bytes || bytes > maxSnapshotBytes) {
            callback(failure('snapshot_integrity', 'Snapshot exceeds its declared size'));
            return;
          }
          hash.update(chunk);
          callback(null, chunk);
        } });
        await pipeline(input, check, createWriteStream(temporary, { flags: 'wx', mode: 0o600 }),
          { signal: deadline });
        checkAbort(signal);
        if (bytes !== manifest.snapshot.bytes || hash.digest('hex') !== manifest.snapshot.sha256) {
          throw failure('snapshot_integrity', 'Snapshot verification failed');
        }
      }
      // Both copied and linked snapshots must prove their embedded identity.
      const verifiedPath = localMaterialization ? finalPath : temporary;
      // Validate the imported identity inside the file as well as its Blob hash.
      let db;
      try {
        db = new DatabaseSync(verifiedPath, { readOnly: true });
        const inside = JSON.parse(db.prepare("SELECT value FROM metadata WHERE key = 'manifest'").get()?.value ?? 'null');
        if (!inside || ['schemaVersion', 'version', 'networkId'].some(key => inside[key] !== manifest[key])
            || (manifest.sourceSha256 && inside.sourceSha256 !== manifest.sourceSha256)) {
          throw failure('snapshot_integrity', 'Snapshot identity does not match its manifest');
        }
      } finally { db?.close(); }
      if (!localMaterialization) await rename(temporary, finalPath);
      await writeFile(path.join(versionsDir, `${manifest.version}.json`), JSON.stringify(manifest), { flag: 'wx', mode: 0o600 });
      cached = manifest; cachedPhysicalBytes = localMaterialization?.linked ? 0 : manifest.snapshot.bytes; cacheRevision++;
    } catch (error) {
      disposeStream(source);
      await discardCache();
      throw error;
    }
  }

  function bounded(payload) {
    if (Buffer.byteLength(JSON.stringify(payload)) > maxResponseBytes) {
      throw new CloudReadError(413, 'response_too_large', 'Response exceeds the cloud limit');
    }
    return payload;
  }

  return {
    // A reservation or a download.part is not disk credit. Only a complete,
    // verified snapshot is counted; revision also detects equal-size swaps.
    cachedSnapshotState: () => ({ bytes: cachedPhysicalBytes, revision: cacheRevision }),
    async query(requestUrl, { signal, selectedManifest = null } = {}) {
      try {
        checkAbort(signal);
        if (closed) throw failure('reader_closed', 'The data reader is closed');
        const request = parseCloudReadRequest(requestUrl, networkId);
        if (request.health) return { status: 'ok', prototype: true };
        const raw = selectedManifest ?? (request.version === null
          ? await store.readCurrent() : await store.readVersion(request.version));
        checkAbort(signal);
        if (!raw) throw new CloudReadError(request.version ? 404 : 503, 'version_unavailable', 'No imported data for this version');
        const manifest = checkedManifest(raw, networkId, request.version, maxSnapshotBytes);
        if (request.manifestOnly) return bounded(manifest);
        return await enqueue(async () => {
          checkAbort(signal);
          if (closed) throw failure('reader_closed', 'The data reader is closed');
          await materialize(manifest, signal);
          checkAbort(signal);
          // Force the selected immutable version. A concurrent publication may
          // change Blob's current pointer while this request waits in the queue.
          request.url.searchParams.set('version', manifest.version);
          let result;
          try { result = await executeQuery({ dataDir: cacheDir, networkId }, request.url.href, { signal }); }
          catch (error) {
            // Only the local API's known HTTP errors may retain their message.
            if (Number.isInteger(error?.status) && error.status >= 400 && error.status <= 599
                && typeof error.code === 'string' && /^[a-z_]+$/.test(error.code)) {
              throw new CloudReadError(error.status, error.code, error.message);
            }
            throw failure();
          }
          return bounded(result);
        });
      } catch (error) {
        if (signal?.aborted) throw signal.reason;
        if (error instanceof CloudReadError) throw error;
        // Blob/filesystem internals must never expose paths, credentials, or
        // raw exception text, even when the SDK exception has HTTP-like fields.
        throw failure();
      }
    },
    async close() {
      closed = true;
      await enqueue(async () => {
        await discardCache();
      });
    },
  };
}

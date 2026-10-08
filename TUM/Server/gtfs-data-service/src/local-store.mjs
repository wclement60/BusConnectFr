import { createHash, randomUUID } from 'node:crypto';
import { constants } from 'node:fs';
import { link, lstat, mkdir, open, realpath, unlink } from 'node:fs/promises';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { CloudConflictError, MAX_SNAPSHOT_BYTES, NETWORK_PATTERN, STATE_KEY,
  VERSION_PATTERN, validateCloudManifest } from './cloud-store.mjs';
import { createSnapshotMaterializer } from './local-snapshot-materializer.mjs';

const MAX_JSON_BYTES = 128 * 1024;
const noFollow = constants.O_NOFOLLOW ?? 0;

function checkedKey(value) {
  if (typeof value !== 'string' || !/^[A-Za-z0-9/_.-]+$/.test(value)
      || value.includes('..') || value.split('/').some(part => !part || part === '.')) {
    throw new Error('Invalid local store key');
  }
  return value;
}

async function syncDirectory(directory) {
  const handle = await open(directory, constants.O_RDONLY);
  try { await handle.sync(); } finally { await handle.close(); }
}

// The caller owns the canonical root. Components beneath it are private and
// must never redirect SQLite or snapshots through a symbolic link.
async function directoryBelow(root, relative, create = false) {
  let current = root;
  for (const part of checkedKey(relative).split('/')) {
    const parent = current;
    current = path.join(current, part);
    let created = false;
    if (create) {
      try { await mkdir(current, { mode: 0o700 }); created = true; }
      catch (error) { if (error.code !== 'EEXIST') throw error; }
    }
    const info = await lstat(current);
    if (!info.isDirectory() || info.isSymbolicLink()) throw new Error('Invalid local store directory');
    if (created) await syncDirectory(parent);
  }
  return current;
}

async function regularFile(file, maximumBytes) {
  const handle = await open(file, constants.O_RDONLY | noFollow);
  try {
    const info = await handle.stat();
    if (!info.isFile() || info.size < 1 || info.size > maximumBytes) {
      throw new Error('Invalid local snapshot size');
    }
    return { handle, size: info.size };
  } catch (error) { await handle.close(); throw error; }
}

async function verifiedDigest(file, expectedHash, expectedBytes, maximumBytes) {
  const { handle, size } = await regularFile(file, maximumBytes);
  try {
    const before = await handle.stat({ bigint: true });
    if (size !== expectedBytes) throw new Error('Local snapshot integrity failure');
    const digest = createHash('sha256');
    let bytes = 0;
    for await (const chunk of handle.createReadStream({ autoClose: false })) {
      bytes += chunk.length;
      if (bytes > expectedBytes) throw new Error('Local snapshot integrity failure');
      digest.update(chunk);
    }
    const after = await handle.stat({ bigint: true });
    if (bytes !== expectedBytes || digest.digest('hex') !== expectedHash
        || ['dev', 'ino', 'size', 'mtimeNs', 'ctimeNs'].some(key => before[key] !== after[key])) {
      throw new Error('Local snapshot integrity failure');
    }
    return after;
  } finally { await handle.close(); }
}

/**
 * Persistent VPS implementation of the cloud-store contract. All namespaces
 * share one SQLite metadata database; each conditional SQL statement is an
 * atomic cross-process CAS. Snapshot files are separately immutable, streamed,
 * fsynced and linked into place before their manifest can be published.
 *
 * root is a trusted, private absolute directory shared by the runtime stores.
 * Each store owns its SQLite connection and must be closed on shutdown.
 */
export async function createLocalStore({ root, networkId = 'STAR', prefix = `gtfs/${networkId}/`,
  maxSnapshotBytes = MAX_SNAPSHOT_BYTES, allowSnapshotHardlinks = false, snapshotCacheRoot } = {}) {
  if (typeof root !== 'string' || !path.isAbsolute(root)) throw new Error('Absolute local store root required');
  if (!NETWORK_PATTERN.test(networkId ?? '')) throw new Error('Invalid network identity');
  if (typeof prefix !== 'string' || !/^[A-Za-z0-9/_-]+\/$/.test(prefix)) throw new Error('Invalid local store prefix');
  checkedKey(prefix.slice(0, -1));
  if (!Number.isSafeInteger(maxSnapshotBytes) || maxSnapshotBytes < 1) throw new Error('Invalid snapshot limit');
  await mkdir(root, { recursive: true, mode: 0o700 });
  root = await realpath(root);
  await directoryBelow(root, 'snapshots', true);
  if (typeof allowSnapshotHardlinks !== 'boolean') throw new TypeError('Invalid local snapshot materialization option');
  const materializer = allowSnapshotHardlinks ? await createSnapshotMaterializer({ cacheRoot: snapshotCacheRoot, sourceRoot: root }) : null;

  const databasePath = path.join(root, 'metadata.sqlite');
  for (const suffix of ['', '-wal', '-shm', '-journal']) {
    const info = await lstat(databasePath + suffix).catch(error => {
      if (error.code === 'ENOENT') return null;
      throw error;
    });
    if (info && (!info.isFile() || info.isSymbolicLink())) throw new Error('Invalid local metadata file');
  }
  const databaseHandle = await open(databasePath, constants.O_RDWR | constants.O_CREAT | noFollow, 0o600);
  await databaseHandle.close();
  let db;
  try {
    db = new DatabaseSync(databasePath);
    db.exec('PRAGMA busy_timeout=5000; PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA trusted_schema=OFF;');
    db.exec('CREATE TABLE IF NOT EXISTS documents (key TEXT PRIMARY KEY, json TEXT NOT NULL, etag TEXT NOT NULL) WITHOUT ROWID');
    await syncDirectory(root);
  } catch (error) { db?.close(); throw error; }

  let closed = false;
  function alive() { if (closed) throw new Error('Local store is closed'); }
  const qualified = key => prefix + checkedKey(key);
  const validate = value => validateCloudManifest(value, networkId, maxSnapshotBytes);
  function versionKey(version) {
    if (!VERSION_PATTERN.test(version ?? '')) throw new Error('Invalid snapshot version');
    return `versions/${version}.json`;
  }
  function snapshotKey(version, sha256) {
    versionKey(version);
    if (!VERSION_PATTERN.test(sha256 ?? '')) throw new Error('Invalid snapshot digest');
    return qualified(`versions/${version}/${sha256}.sqlite`);
  }
  async function readJSON(key) {
    alive();
    const record = db.prepare('SELECT json, etag FROM documents WHERE key = ?').get(qualified(key));
    if (!record) return null;
    if (Buffer.byteLength(record.json) > MAX_JSON_BYTES) throw new Error('Local metadata exceeds limit');
    return { value: JSON.parse(record.json), etag: record.etag };
  }
  async function writeJSON(key, value, { ifMatch = null } = {}) {
    alive();
    const identity = qualified(key);
    if (ifMatch !== null && (typeof ifMatch !== 'string' || !ifMatch.length)) throw new Error('Invalid local ETag');
    const json = JSON.stringify(value);
    if (typeof json !== 'string' || Buffer.byteLength(json) > MAX_JSON_BYTES) throw new Error('Local metadata exceeds limit');
    const etag = `"${randomUUID()}"`;
    // One statement, with no preceding read or await, is the transaction. A
    // stale writer must never overwrite a newer lease, configuration or state.
    const result = ifMatch === null
      ? db.prepare('INSERT INTO documents (key, json, etag) VALUES (?, ?, ?) ON CONFLICT(key) DO NOTHING').run(identity, json, etag)
      : db.prepare('UPDATE documents SET json = ?, etag = ? WHERE key = ? AND etag = ?').run(json, etag, identity, ifMatch);
    if (result.changes !== 1) throw new CloudConflictError();
    return { value: JSON.parse(json), etag };
  }
  async function writeJSONBatch(changes, { check = () => {} } = {}) {
    alive();
    if (!Array.isArray(changes) || !changes.length || changes.length > 16 || typeof check !== 'function') throw new Error('Invalid metadata batch');
    const rows = changes.map(({ key, value, ifMatch = null }) => {
      const identity = qualified(key), json = JSON.stringify(value);
      if (ifMatch !== null && (typeof ifMatch !== 'string' || !ifMatch.length)) throw new Error('Invalid local ETag');
      if (typeof json !== 'string' || Buffer.byteLength(json) > MAX_JSON_BYTES) throw new Error('Local metadata exceeds limit');
      return { identity, json, ifMatch, etag: `"${randomUUID()}"` };
    });
    if (new Set(rows.map(row => row.identity)).size !== rows.length) throw new Error('Duplicate metadata batch key');
    db.exec('BEGIN IMMEDIATE');
    try {
      for (const row of rows) {
        const current = db.prepare('SELECT etag FROM documents WHERE key = ?').get(row.identity);
        if ((current?.etag ?? null) !== row.ifMatch) throw new CloudConflictError();
      }
      // Lease expiry is checked under the same write lock as publication.
      // This trusted callback must be synchronous: no transaction spans await.
      if (check()?.then) throw new Error('Metadata batch check must be synchronous');
      const put = db.prepare('INSERT INTO documents (key,json,etag) VALUES (?,?,?) ON CONFLICT(key) DO UPDATE SET json=excluded.json, etag=excluded.etag');
      for (const row of rows) put.run(row.identity, row.json, row.etag);
      db.exec('COMMIT');
      return rows.map(row => ({ value: JSON.parse(row.json), etag: row.etag }));
    } catch (error) { db.exec('ROLLBACK'); throw error; }
  }
  async function readVersion(version) {
    const result = await readJSON(versionKey(version));
    if (!result) return null;
    const manifest = validate(result.value);
    if (manifest.version !== version) throw new Error('Snapshot identity mismatch');
    return manifest;
  }
  async function getSnapshot(version, knownManifest = null) {
    alive();
    const manifest = knownManifest === null ? await readVersion(version) : validate(knownManifest);
    if (!manifest) return null;
    if (manifest.version !== version) throw new Error('Snapshot identity mismatch');
    const key = snapshotKey(version, manifest.snapshot.sha256);
    try {
      const directory = await directoryBelow(root, `snapshots/${path.posix.dirname(key)}`);
      const { handle, size } = await regularFile(path.join(directory, path.posix.basename(key)), maxSnapshotBytes);
      if (size !== manifest.snapshot.bytes) { await handle.close(); throw new Error('Local snapshot integrity failure'); }
      return { statusCode: 200, blob: { size, pathname: key, etag: `"${manifest.snapshot.sha256}"` },
        stream: handle.createReadStream() };
    } catch (error) { if (error.code === 'ENOENT') return null; throw error; }
  }
  async function putSnapshot(version, filePath, sha256) {
    alive();
    const key = snapshotKey(version, sha256);
    if (typeof filePath !== 'string' || !path.isAbsolute(filePath)) throw new Error('Absolute snapshot path required');
    const { handle: source, size } = await regularFile(filePath, maxSnapshotBytes);
    let temporary, output;
    try {
      const directory = await directoryBelow(root, `snapshots/${path.posix.dirname(key)}`, true);
      const destination = path.join(directory, path.posix.basename(key));
      temporary = path.join(directory, `.upload-${randomUUID()}.part`);
      output = await open(temporary, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL | noFollow, 0o600);
      const digest = createHash('sha256');
      let bytes = 0;
      for await (const chunk of source.createReadStream({ autoClose: false })) {
        bytes += chunk.length;
        if (bytes > size || bytes > maxSnapshotBytes) throw new Error('Local snapshot integrity failure');
        digest.update(chunk);
        let written = 0;
        while (written < chunk.length) {
          const result = await output.write(chunk, written, chunk.length - written);
          if (!result.bytesWritten) throw new Error('Cannot write local snapshot');
          written += result.bytesWritten;
        }
      }
      if (bytes !== size || digest.digest('hex') !== sha256) throw new Error('Local snapshot integrity failure');
      await output.sync();
      const uploadedInfo = await output.stat({ bigint: true });
      let provenInfo;
      try {
        await link(temporary, destination);
        await unlink(temporary); temporary = null;
        const final = await open(destination, constants.O_RDONLY | noFollow);
        try {
          provenInfo = await final.stat({ bigint: true });
          if (['dev', 'ino', 'size', 'mtimeNs'].some(field => uploadedInfo[field] !== provenInfo[field])) {
            throw new Error('Local snapshot integrity failure');
          }
        } finally { await final.close(); }
      }
      catch (error) {
        if (error.code !== 'EEXIST') throw error;
        // A concurrent identical upload is a safe retry; an existing corrupt
        // or symlinked path is never silently trusted or overwritten.
        provenInfo = await verifiedDigest(destination, sha256, bytes, maxSnapshotBytes);
      }
      await syncDirectory(directory);
      materializer?.remember(destination, sha256, bytes, provenInfo);
      return { size: bytes, pathname: key, etag: `"${sha256}"` };
    } finally {
      await source.close();
      await output?.close();
      if (temporary) await unlink(temporary).catch(error => { if (error.code !== 'ENOENT') throw error; });
    }
  }
  async function putVersion(manifest) {
    alive(); validate(manifest);
    // A committed manifest may only reference a complete durable snapshot.
    const snapshot = await getSnapshot(manifest.version, manifest);
    if (!snapshot) throw new Error('Local snapshot is missing');
    snapshot.stream.destroy();
    try { await writeJSON(versionKey(manifest.version), manifest); return manifest; }
    catch (error) {
      if (!(error instanceof CloudConflictError)) throw error;
      const winner = await readVersion(manifest.version);
      if (!winner) throw error;
      return winner;
    }
  }
  return { readJSON, writeJSON, writeJSONBatch, readVersion, getSnapshot, putSnapshot, putVersion,
    ...(materializer ? { async prepareVerifiedSnapshot(version, value, options) {
      alive();
      const manifest = validate(value);
      if (manifest.version !== version) throw new Error('Snapshot identity mismatch');
      const key = snapshotKey(version, manifest.snapshot.sha256);
      const directory = await directoryBelow(root, `snapshots/${path.posix.dirname(key)}`);
      return materializer.prepare(path.join(directory, path.posix.basename(key)), manifest, options);
    }, async materializeVerifiedSnapshot(version, value, target, options) {
      alive();
      const manifest = validate(value);
      if (manifest.version !== version) throw new Error('Snapshot identity mismatch');
      const key = snapshotKey(version, manifest.snapshot.sha256);
      const directory = await directoryBelow(root, `snapshots/${path.posix.dirname(key)}`);
      return materializer.materialize(path.join(directory, path.posix.basename(key)), manifest, target, options);
    } } : {}),
    async readCurrent() {
      const state = await readJSON(STATE_KEY);
      return state?.value.current ? validate(state.value.current) : null;
    },
    async close() { if (!closed) { closed = true; await materializer?.close(); db.close(); } },
  };
}

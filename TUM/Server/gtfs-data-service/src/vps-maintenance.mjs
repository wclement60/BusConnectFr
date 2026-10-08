import { randomUUID } from 'node:crypto';
import { lstatSync, readdirSync, renameSync } from 'node:fs';
import { lstat, mkdir, realpath, rm, statfs } from 'node:fs/promises';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { NETWORK_PATTERN, VERSION_PATTERN, validateCloudManifest } from './cloud-store.mjs';

const DAY = 86_400_000;
const GLOBAL_LEASE_KEY = 'gtfs/admin/import-lease.json';
const MAX_DOCUMENTS = 10_000;
const MAX_ENTRIES = 10_000;
const statePattern = /^gtfs\/([A-Za-z0-9][A-Za-z0-9_-]{0,79})\/admin\/state\.json$/;
const versionPattern = /^gtfs\/([A-Za-z0-9][A-Za-z0-9_-]{0,79})\/versions\/([a-f0-9]{64})\.json$/;
const identity = (network, version) => `${network}/${version}`;
const emptyResult = () => ({ skipped: null, removedVersions: 0, removedOrphans: 0,
  removedStaging: 0, freedBytes: 0, cleanupErrors: 0 });

function info(file) {
  try { return lstatSync(file); } catch (error) { if (error.code === 'ENOENT') return null; throw error; }
}
function directoryEntries(directory) {
  const entry = info(directory);
  if (!entry) return [];
  if (!entry.isDirectory() || entry.isSymbolicLink()) throw new Error('Invalid maintenance directory');
  const entries = readdirSync(directory, { withFileTypes: true });
  if (entries.length > MAX_ENTRIES) throw new Error('Maintenance directory exceeds limit');
  return entries;
}
function checkedDirectories(root, relative) {
  let current = root;
  for (const part of relative.split('/')) {
    current = path.join(current, part);
    const value = info(current);
    if (!value) return;
    if (!value.isDirectory() || value.isSymbolicLink()) throw new Error('Invalid maintenance directory');
  }
}
function physicalDirectory(root, relative) {
  checkedDirectories(root, relative);
  try {
    const value = lstatSync(path.join(root, relative), { bigint: true });
    if (!value.isDirectory() || value.isSymbolicLink()) throw new Error('Invalid maintenance directory');
    return `${value.dev}:${value.ino}`;
  } catch (error) { if (error.code === 'ENOENT') return null; throw error; }
}
function oldSnapshotDirectory(directory, cutoff) {
  const entry = info(directory);
  if (!entry || !entry.isDirectory() || entry.isSymbolicLink() || entry.mtimeMs > cutoff) return null;
  let bytes = 0;
  for (const file of directoryEntries(directory)) {
    // Unknown or symlinked files are left for an operator, never recursively
    // followed. A partially copied snapshot is retained for the same age grace.
    if (!/^(?:[a-f0-9]{64}\.sqlite|\.upload-[a-f0-9-]{36}\.part)$/.test(file.name)) return null;
    const value = info(path.join(directory, file.name));
    if (!value?.isFile() || value.isSymbolicLink() || value.mtimeMs > cutoff) return null;
    bytes += value.size;
  }
  return bytes;
}

function inventory(db, now) {
  const rows = db.prepare("SELECT key, json, etag FROM documents WHERE key LIKE 'gtfs/%' LIMIT ?").all(MAX_DOCUMENTS + 1);
  if (rows.length > MAX_DOCUMENTS) return { skipped: 'invalid_metadata' };
  const manifests = new Map(), protectedVersions = new Set(), currentSnapshots = [];
  for (const row of rows) {
    if (row.key !== GLOBAL_LEASE_KEY && !statePattern.test(row.key) && !versionPattern.test(row.key)) continue;
    let value;
    try { value = JSON.parse(row.json); } catch { return { skipped: 'invalid_metadata' }; }
    if (row.key === GLOBAL_LEASE_KEY) {
      if (!value || !Number.isFinite(value.expiresAt)) return { skipped: 'invalid_metadata' };
      if (value.expiresAt > now) return { skipped: 'import_active' };
      continue;
    }
    const stateMatch = statePattern.exec(row.key);
    if (stateMatch) {
      const networkId = stateMatch[1];
      if (!value || value.schemaVersion !== 1 || value.networkId !== networkId) return { skipped: 'invalid_metadata' };
      if (value.lease) {
        const expires = Date.parse(value.lease.expiresAt);
        if (!Number.isFinite(expires)) return { skipped: 'invalid_metadata' };
        if (expires > now) return { skipped: 'import_active' };
      }
      if (value.current) {
        try { validateCloudManifest(value.current, networkId, Number.MAX_SAFE_INTEGER); }
        catch { return { skipped: 'invalid_metadata' }; }
        protectedVersions.add(identity(networkId, value.current.version));
        currentSnapshots.push({ networkId, version: value.current.version });
      }
      continue;
    }
    const [, networkId, version] = versionPattern.exec(row.key);
    try { validateCloudManifest(value, networkId, Number.MAX_SAFE_INTEGER); }
    catch { return { skipped: 'invalid_metadata' }; }
    const generatedAt = Date.parse(value.generatedAt);
    if (value.version !== version || !Number.isFinite(generatedAt)) return { skipped: 'invalid_metadata' };
    manifests.set(identity(networkId, version), { ...row, networkId, version, generatedAt, manifest: value });
  }
  return { manifests, protectedVersions, currentSnapshots };
}

/**
 * Keep current snapshots, the newest versions and each network's pinned-version
 * window. SQLite's write lock fences import admission and publication while
 * immutable directories are moved aside. Large recursive deletion happens
 * after commit, outside that lock, so a reimport can safely recreate its path.
 */
export async function pruneLocalSnapshots({ root, now = Date.now(), retentionMs = 7 * DAY,
  retentionMsForNetwork = null, minVersions = 2, stagingRoot = null, stagingRetentionMs = DAY } = {}) {
  if (typeof root !== 'string' || !path.isAbsolute(root)
      || !Number.isSafeInteger(now) || now < 0
      || !Number.isSafeInteger(retentionMs) || retentionMs < DAY
      || (retentionMsForNetwork !== null && typeof retentionMsForNetwork !== 'function')
      || !Number.isSafeInteger(minVersions) || minVersions < 1 || minVersions > 100
      || !Number.isSafeInteger(stagingRetentionMs) || stagingRetentionMs < DAY
      || (stagingRoot !== null && (typeof stagingRoot !== 'string' || !path.isAbsolute(stagingRoot)))) {
    throw new TypeError('Invalid local snapshot retention options');
  }
  const result = emptyResult();
  let canonicalRoot;
  try { canonicalRoot = await realpath(root); }
  catch (error) { if (error.code === 'ENOENT') return { ...result, skipped: 'uninitialized' }; throw error; }
  const databasePath = path.join(canonicalRoot, 'metadata.sqlite');
  const databaseInfo = await lstat(databasePath).catch(error => { if (error.code === 'ENOENT') return null; throw error; });
  if (!databaseInfo) return { ...result, skipped: 'uninitialized' };
  if (!databaseInfo.isFile() || databaseInfo.isSymbolicLink()) throw new Error('Invalid local metadata file');
  if (stagingRoot) {
    const entry = await lstat(stagingRoot).catch(error => { if (error.code === 'ENOENT') return null; throw error; });
    if (entry && (!entry.isDirectory() || entry.isSymbolicLink())) throw new Error('Invalid staging directory');
  }
  const trash = path.join(canonicalRoot, '.prune-trash');
  await mkdir(trash, { mode: 0o700 }).catch(error => { if (error.code !== 'EEXIST') throw error; });
  const trashInfo = await lstat(trash);
  if (!trashInfo.isDirectory() || trashInfo.isSymbolicLink()) throw new Error('Invalid maintenance directory');
  const db = new DatabaseSync(databasePath);
  const moved = [];
  let transaction = false, committed = false;
  try {
    db.exec('PRAGMA busy_timeout=1000; PRAGMA trusted_schema=OFF; BEGIN IMMEDIATE;');
    transaction = true;
    const data = inventory(db, now);
    if (data.skipped) {
      db.exec('ROLLBACK'); transaction = false;
      return { ...result, skipped: data.skipped };
    }
    const { manifests, protectedVersions, currentSnapshots } = data;
    const byNetwork = new Map();
    for (const item of manifests.values()) {
      if (!byNetwork.has(item.networkId)) byNetwork.set(item.networkId, []);
      byNetwork.get(item.networkId).push(item);
    }
    for (const items of byNetwork.values()) {
      items.sort((a, b) => b.generatedAt - a.generatedAt || a.version.localeCompare(b.version));
      for (const item of items.slice(0, minVersions)) protectedVersions.add(identity(item.networkId, item.version));
    }
    const cutoffs = new Map();
    function cutoffFor(networkId) {
      if (!cutoffs.has(networkId)) {
        const duration = retentionMsForNetwork?.(networkId) ?? retentionMs;
        if (!Number.isSafeInteger(duration) || duration < DAY) throw new TypeError('Invalid network snapshot retention');
        cutoffs.set(networkId, now - duration);
      }
      return cutoffs.get(networkId);
    }
    // Distinct IDs can share a physical directory on a case-insensitive disk
    // (TBM/tbm on macOS). Resolve each exact metadata path to its inode before
    // classifying files; never infer ownership from the spelling readdir gives.
    const physicalManifests = new Map(), protectedDirectories = new Set();
    const relativeVersion = item => `snapshots/gtfs/${item.networkId}/versions/${item.version}`;
    for (const item of manifests.values()) {
      const physical = physicalDirectory(canonicalRoot, relativeVersion(item));
      if (physical === null) continue;
      if (!physicalManifests.has(physical)) physicalManifests.set(physical, []);
      physicalManifests.get(physical).push(item);
      if (protectedVersions.has(identity(item.networkId, item.version)) || item.generatedAt > cutoffFor(item.networkId)) {
        protectedDirectories.add(physical);
      }
    }
    for (const item of currentSnapshots) {
      const physical = physicalDirectory(canonicalRoot, relativeVersion(item));
      if (physical !== null) protectedDirectories.add(physical);
    }
    const deleteManifest = db.prepare('DELETE FROM documents WHERE key = ? AND etag = ?');
    function move(directory, kind, bytes) {
      const destination = path.join(trash, `${kind}-${randomUUID()}`);
      try { renameSync(directory, destination); }
      catch (error) { if (['ENOENT', 'EXDEV'].includes(error.code)) return false; throw error; }
      moved.push({ source: directory, destination, kind, bytes });
      return true;
    }
    const networksPath = path.join(canonicalRoot, 'snapshots', 'gtfs');
    checkedDirectories(canonicalRoot, 'snapshots/gtfs');
    for (const network of directoryEntries(networksPath)) {
      if (!NETWORK_PATTERN.test(network.name) || !network.isDirectory() || network.isSymbolicLink()) continue;
      const versionsPath = path.join(networksPath, network.name, 'versions');
      for (const version of directoryEntries(versionsPath)) {
        if (!VERSION_PATTERN.test(version.name) || !version.isDirectory() || version.isSymbolicLink()) continue;
        const directory = path.join(versionsPath, version.name);
        const physical = physicalDirectory(canonicalRoot, path.relative(canonicalRoot, directory));
        if (physical === null || protectedDirectories.has(physical)) continue;
        const references = physicalManifests.get(physical) ?? [];
        // Shared physical paths inherit the longest referenced retention.
        const cutoff = references.length ? Math.min(...references.map(item => cutoffFor(item.networkId))) : cutoffFor(network.name);
        const bytes = oldSnapshotDirectory(directory, cutoff);
        if (bytes === null) continue;
        const kind = references.length ? 'version' : 'orphan';
        if (!move(directory, kind, bytes)) continue;
        for (const manifest of references) {
          if (deleteManifest.run(manifest.key, manifest.etag).changes !== 1) {
            throw new Error('Snapshot metadata changed during maintenance');
          }
        }
      }
    }
    if (stagingRoot) {
      for (const directory of directoryEntries(stagingRoot)) {
        if (!/^(?:job|reassign)-[A-Za-z0-9]{6}$/.test(directory.name) || !directory.isDirectory() || directory.isSymbolicLink()) continue;
        const source = path.join(stagingRoot, directory.name);
        if (info(source)?.mtimeMs <= now - stagingRetentionMs) move(source, 'staging', 0);
      }
    }
    db.exec('COMMIT'); transaction = false; committed = true;
  } catch (error) {
    // No asynchronous operation occurred while the writer lock was held.
    // Restore moved data before releasing that lock to another writer.
    if (!committed) {
      for (const item of moved.reverse()) {
        try { if (!info(item.source)) renameSync(item.destination, item.source); }
        catch { /* A crash-safe leftover stays in private trash for recovery. */ }
      }
    }
    if (transaction) { try { db.exec('ROLLBACK'); } catch { /* Preserve original failure. */ } }
    if (error.code === 'ERR_SQLITE_ERROR' && /busy|locked/i.test(error.message)) return { ...result, skipped: 'busy' };
    throw error;
  } finally { db.close(); }
  for (const item of moved) {
    if (item.kind === 'version') result.removedVersions++;
    else if (item.kind === 'orphan') result.removedOrphans++;
    else result.removedStaging++;
    try { await rm(item.destination, { recursive: true, force: true }); result.freedBytes += item.bytes; }
    catch { result.cleanupErrors++; }
  }
  return result;
}

/** Reserve headroom before download/compile; SQLite failure must not evict live data. */
export async function ensureDiskSpace({ root, minimumFreeBytes, statfsImpl = statfs,
  maximumCacheCreditBytes = 0, cachedSnapshotState = null } = {}) {
  if (typeof root !== 'string' || !path.isAbsolute(root)
      || !Number.isSafeInteger(minimumFreeBytes) || minimumFreeBytes < 1
      || !Number.isSafeInteger(maximumCacheCreditBytes) || maximumCacheCreditBytes < 0 || maximumCacheCreditBytes >= minimumFreeBytes
      || (maximumCacheCreditBytes > 0 && typeof cachedSnapshotState !== 'function')) throw new TypeError('Invalid free-space requirement');
  function cacheState() {
    const value = cachedSnapshotState();
    if (!value || !Number.isSafeInteger(value.bytes) || value.bytes < 0 || value.bytes > maximumCacheCreditBytes
        || (typeof value.revision !== 'string' && !Number.isSafeInteger(value.revision))) throw new TypeError('Invalid materialized cache accounting');
    return { bytes: value.bytes, revision: value.revision };
  }
  let statistics, credit = 0;
  // statfs is asynchronous. A generation change, even to the same byte count,
  // invalidates the credit (eviction can otherwise count freed space twice).
  for (let attempt = 0; attempt < (maximumCacheCreditBytes ? 3 : 1); attempt++) {
    const before = maximumCacheCreditBytes ? cacheState() : null;
    statistics = await statfsImpl(root, { bigint: true });
    if (!before) break;
    const after = cacheState();
    if (before.revision === after.revision && before.bytes === after.bytes) { credit = after.bytes; break; }
  }
  minimumFreeBytes -= credit;
  const available = BigInt(statistics.bavail) * BigInt(statistics.bsize);
  const availableBytes = Number(available < 0n ? 0n : available > BigInt(Number.MAX_SAFE_INTEGER) ? BigInt(Number.MAX_SAFE_INTEGER) : available);
  if (available < BigInt(minimumFreeBytes)) {
    throw Object.assign(new Error('Insufficient free disk space for a safe GTFS import'), {
      code: 'ENOSPC', availableBytes, minimumFreeBytes,
    });
  }
  return { availableBytes, minimumFreeBytes };
}

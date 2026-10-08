import { createHash, randomUUID } from 'node:crypto';
import { lstat, mkdir, mkdtemp, open, realpath, rm, chmod } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { isDeepStrictEqual } from 'node:util';
import { DatabaseSync } from 'node:sqlite';
import { createCloudStore, MAX_SNAPSHOT_BYTES, STATE_KEY, VERSION_PATTERN, validateCloudManifest } from '../src/cloud-store.mjs';
import { createCloudAdmin } from '../src/cloud-admin.mjs';
import { createNetworkRegistry, REGISTRY_KEY } from '../src/network-registry.mjs';
import { createLocalStore } from '../src/local-store.mjs';
import { ensureDiskSpace } from '../src/vps-maintenance.mjs';

const GLOBAL_LEASE = 'admin/import-lease.json';
const RECEIPT_KEY = 'migration/cloud-to-local.json';
const DAY = 86_400_000;
const MAX_VERSIONS = 10_000;
const MAX_JSON_BYTES = 128 * 1024;
const migrating = new Set();
const hash = value => createHash('sha256').update(value).digest('hex');
const jsonHash = value => hash(JSON.stringify(value));
const migrationError = code => Object.assign(new Error('GTFS migration could not be completed safely'), { code });
const ACTIVE = new Set(['queued', 'running']);

/** This adapter exposes only reads. It never invokes any Blob write operation. */
export async function createCloudMigrationSource({ token, sdk } = {}) {
  if (typeof token !== 'string' || !token.length) throw migrationError('missing_blob_credentials');
  sdk ??= await import('@vercel/blob');
  const rootStore = await createCloudStore({ sdk, token, prefix: 'gtfs/' });
  const stores = new Map();
  const storeForNetwork = networkId => {
    if (!stores.has(networkId)) stores.set(networkId, createCloudStore({ sdk, token, networkId }));
    return stores.get(networkId);
  };
  async function listVersions(networkId) {
    const versions = new Set(), cursors = new Set();
    const prefix = `gtfs/${networkId}/versions/`;
    let cursor;
    do {
      const page = await sdk.list({ token, prefix, limit: 1000, ...(cursor ? { cursor } : {}) });
      if (!Array.isArray(page.blobs)) throw migrationError('invalid_source');
      for (const item of page.blobs) {
        if (typeof item.pathname !== 'string' || !item.pathname.startsWith(prefix)) throw migrationError('invalid_source');
        const match = /^([a-f0-9]{64})\.json$/.exec(item.pathname.slice(prefix.length));
        if (match) versions.add(match[1]);
        if (versions.size > MAX_VERSIONS) throw migrationError('source_limit');
      }
      if (!page.hasMore) break;
      if (typeof page.cursor !== 'string' || !page.cursor || cursors.has(page.cursor)) throw migrationError('invalid_source');
      cursor = page.cursor; cursors.add(cursor);
      if (cursors.size > MAX_VERSIONS) throw migrationError('source_limit');
    } while (true);
    return [...versions].sort();
  }
  return { rootStore, storeForNetwork, listVersions };
}

function checkLease(document, now, global = false) {
  if (!document) return;
  const lease = global ? document.value : document.value?.lease;
  if (!lease) { if (global) throw migrationError('invalid_source'); return; }
  const expires = global ? lease.expiresAt : Date.parse(lease.expiresAt);
  if (!Number.isFinite(expires)) throw migrationError('invalid_source');
  if (expires > now) throw migrationError('source_import_active');
}

async function captureSource(source, now, retentionMs, minVersions) {
  const registryDocument = await source.rootStore.readJSON(REGISTRY_KEY);
  const globalLease = await source.rootStore.readJSON(GLOBAL_LEASE);
  checkLease(globalLease, now, true);
  // Reuse the application's registry validator and its legacy STAR bootstrap.
  const registry = createNetworkRegistry({
    store: { readJSON: async () => registryDocument }, storeForNetwork: source.storeForNetwork,
  });
  const configs = await registry.all();
  const registryValue = registryDocument?.value ?? { schemaVersion: 1, networks: configs };
  const networks = [];
  for (const config of configs) {
    const store = await source.storeForNetwork(config.networkId);
    const stateDocument = await store.readJSON(STATE_KEY);
    checkLease(stateDocument, now);
    // Validation is read-only; do not call startImport or schedule mutation.
    await createCloudAdmin({ config, store: { readJSON: async () => stateDocument }, now: () => now,
      environment: 'production', logger: () => {} }).getStatus();
    const current = stateDocument?.value.current ?? null;
    const versions = new Set(await source.listVersions(config.networkId));
    if (current) versions.add(current.version);
    if (versions.size > MAX_VERSIONS) throw migrationError('source_limit');
    const manifests = [];
    for (const version of versions) {
      if (!VERSION_PATTERN.test(version)) throw migrationError('invalid_source');
      const manifest = await store.readVersion(version);
      if (!manifest) throw migrationError('source_changed');
      validateCloudManifest(manifest, config.networkId);
      if (manifest.version !== version || !Number.isFinite(Date.parse(manifest.generatedAt))) throw migrationError('invalid_source');
      if (current?.version === version && !isDeepStrictEqual(current, manifest)) throw migrationError('invalid_source');
      manifests.push(manifest);
    }
    manifests.sort((a, b) => Date.parse(b.generatedAt) - Date.parse(a.generatedAt) || a.version.localeCompare(b.version));
    const selected = manifests.filter((manifest, index) => index < minVersions || manifest.version === current?.version
      || Date.parse(manifest.generatedAt) >= now - retentionMs);
    networks.push({ config, store, stateDocument, manifests: selected });
  }
  const fingerprint = jsonHash({ registry: registryValue, states: networks.map(item => [item.config.networkId, item.stateDocument?.value ?? null]),
    versions: networks.map(item => [item.config.networkId, item.manifests]) });
  return { registryDocument, registryValue, globalLease, networks, fingerprint };
}

async function assertSourceUnchanged(source, captured, now) {
  const same = (before, after) => before === null ? after === null : after !== null
    && before.etag === after.etag && isDeepStrictEqual(before.value, after.value);
  if (!same(captured.registryDocument, await source.rootStore.readJSON(REGISTRY_KEY))) throw migrationError('source_changed');
  const global = await source.rootStore.readJSON(GLOBAL_LEASE);
  checkLease(global, now, true);
  if (!same(captured.globalLease, global)) throw migrationError('source_changed');
  for (const network of captured.networks) {
    const state = await network.store.readJSON(STATE_KEY);
    checkLease(state, now);
    if (!same(network.stateDocument, state)) throw migrationError('source_changed');
  }
}

function destinationRows(db) {
  return db.prepare('SELECT key, json FROM documents').all();
}
function verifyDestination(db, fingerprint) {
  const rows = destinationRows(db);
  const rawReceipt = rows.find(row => row.key === RECEIPT_KEY);
  let receipt = null;
  if (rawReceipt) {
    try { receipt = JSON.parse(rawReceipt.json); } catch { throw migrationError('destination_conflict'); }
    if (receipt.schemaVersion !== 1 || receipt.sourceFingerprint !== fingerprint
        || !Array.isArray(receipt.documents) || !Number.isFinite(Date.parse(receipt.migratedAt))) {
      throw migrationError('destination_conflict');
    }
  }
  const expected = new Map(receipt?.documents.map(item => [item.key, item.sha256]) ?? []);
  for (const row of rows) {
    if (row.key === RECEIPT_KEY || /^gtfs\/[A-Za-z0-9][A-Za-z0-9_-]{0,79}\/versions\/[a-f0-9]{64}\.json$/.test(row.key)) continue;
    if (!receipt || expected.get(row.key) !== hash(row.json)) throw migrationError('destination_conflict');
    expected.delete(row.key);
  }
  if (expected.size) throw migrationError('destination_conflict');
  return receipt;
}

async function receiveSnapshot(response, file, manifest) {
  if (response?.statusCode !== 200 || !response.stream
      || (response.blob?.size !== undefined && response.blob.size !== manifest.snapshot.bytes)) {
    await response?.stream?.cancel?.().catch(() => {});
    response?.stream?.destroy?.();
    throw migrationError('snapshot_integrity');
  }
  const output = await open(file, 'wx', 0o600);
  const digest = createHash('sha256');
  let bytes = 0;
  try {
    for await (const chunk of response.stream) {
      bytes += chunk.byteLength;
      if (bytes > manifest.snapshot.bytes || bytes > MAX_SNAPSHOT_BYTES) throw migrationError('snapshot_integrity');
      digest.update(chunk);
      let offset = 0;
      while (offset < chunk.byteLength) {
        const written = await output.write(chunk, offset, chunk.byteLength - offset);
        if (!written.bytesWritten) throw migrationError('snapshot_integrity');
        offset += written.bytesWritten;
      }
    }
    if (bytes !== manifest.snapshot.bytes || digest.digest('hex') !== manifest.snapshot.sha256) throw migrationError('snapshot_integrity');
    await output.sync();
  } finally {
    await output.close();
    response.stream.destroy?.();
  }
  const snapshot = new DatabaseSync(file, { readOnly: true });
  try {
    snapshot.exec('PRAGMA trusted_schema=OFF; PRAGMA query_only=ON;');
    if (snapshot.prepare('PRAGMA quick_check').all().some(row => Object.values(row)[0] !== 'ok')) throw migrationError('snapshot_integrity');
    const inside = JSON.parse(snapshot.prepare("SELECT value FROM metadata WHERE key = 'manifest'").get()?.value ?? 'null');
    if (!inside || ['schemaVersion', 'networkId', 'version', 'sourceSha256'].some(key => inside[key] !== manifest[key])) {
      throw migrationError('snapshot_integrity');
    }
  } finally { snapshot.close(); }
}

function cleanState(state, migratedAt) {
  const result = structuredClone(state);
  result.lease = null;
  for (const job of result.jobs) {
    if (ACTIVE.has(job.status)) Object.assign(job, { status: 'failed', error: 'interrupted', completedAt: migratedAt });
  }
  return result;
}

/** Produce an offline VPS data root. The source is never changed or disabled. */
export async function migrateCloudToLocal({ source, dataRoot, now = Date.now(), retentionMs = 7 * DAY,
  minVersions = 2, freeSpaceMarginBytes = 1024 ** 3 } = {}) {
  if (!source?.rootStore || typeof source.storeForNetwork !== 'function' || typeof source.listVersions !== 'function'
      || typeof dataRoot !== 'string' || !path.isAbsolute(dataRoot)
      || !Number.isSafeInteger(now) || now < 0 || !Number.isSafeInteger(retentionMs) || retentionMs < DAY
      || !Number.isSafeInteger(minVersions) || minVersions < 1 || minVersions > 100
      || !Number.isSafeInteger(freeSpaceMarginBytes) || freeSpaceMarginBytes < 0) throw migrationError('invalid_options');
  const captured = await captureSource(source, now, retentionMs, minVersions);
  await mkdir(dataRoot, { recursive: true, mode: 0o700 });
  dataRoot = await realpath(dataRoot);
  if (migrating.has(dataRoot)) throw migrationError('destination_in_use');
  migrating.add(dataRoot);
  const stores = [];
  let lock, db, temporary;
  try {
    const lockFile = path.join(dataRoot, 'runtime-lock.sqlite');
    for (const suffix of ['', '-journal', '-wal', '-shm']) {
      const info = await lstat(lockFile + suffix).catch(error => { if (error.code === 'ENOENT') return null; throw error; });
      if (info && (!info.isFile() || info.isSymbolicLink())) throw migrationError('destination_conflict');
    }
    try {
      // No native open/close of this inode: that would release SQLite locks held
      // by another runtime in this same process on POSIX systems.
      lock = new DatabaseSync(lockFile);
      lock.exec('PRAGMA busy_timeout=0; PRAGMA journal_mode=DELETE; BEGIN EXCLUSIVE;');
    } catch { throw migrationError('destination_in_use'); }
    await chmod(lockFile, 0o600);
    const storeRoot = path.join(dataRoot, 'store');
    const rootStore = await createLocalStore({ root: storeRoot, prefix: 'gtfs/' });
    stores.push(rootStore);
    db = new DatabaseSync(path.join(storeRoot, 'metadata.sqlite'));
    db.exec('PRAGMA busy_timeout=5000; PRAGMA synchronous=FULL; PRAGMA trusted_schema=OFF;');
    const previousReceipt = verifyDestination(db, captured.fingerprint);
    const migratedAt = previousReceipt?.migratedAt ?? new Date(now).toISOString();
    const allManifests = captured.networks.flatMap(item => item.manifests);
    const snapshotBytes = allManifests.reduce((sum, manifest) => sum + manifest.snapshot.bytes, 0);
    await ensureDiskSpace({ root: storeRoot, minimumFreeBytes: Math.max(1,
      snapshotBytes + Math.max(0, ...allManifests.map(manifest => manifest.snapshot.bytes)) + freeSpaceMarginBytes) });
    temporary = await mkdtemp(path.join(dataRoot, '.cloud-migration-'));
    let downloadedBytes = 0;
    for (const network of captured.networks) {
      const target = await createLocalStore({ root: storeRoot, networkId: network.config.networkId });
      stores.push(target);
      for (const manifest of network.manifests) {
        const existing = await target.readVersion(manifest.version);
        if (existing && !isDeepStrictEqual(existing, manifest)) throw migrationError('destination_conflict');
        let response = existing ? await target.getSnapshot(manifest.version, existing) : null;
        const localSnapshot = response !== null;
        if (!response) {
          response = await network.store.getSnapshot(manifest.version, manifest);
          downloadedBytes += manifest.snapshot.bytes;
        }
        const file = path.join(temporary, `${network.config.networkId}-${manifest.version}.sqlite`);
        await receiveSnapshot(response, file, manifest);
        if (!existing || !localSnapshot) {
          await target.putSnapshot(manifest.version, file, manifest.snapshot.sha256);
          const saved = await target.putVersion(manifest);
          if (!isDeepStrictEqual(saved, manifest)) throw migrationError('destination_conflict');
        }
        await rm(file);
      }
    }
    await assertSourceUnchanged(source, captured, now);
    const documents = [{ key: `gtfs/${REGISTRY_KEY}`, value: captured.registryValue },
      { key: `gtfs/${GLOBAL_LEASE}`, value: { expiresAt: 0 } }];
    for (const network of captured.networks) {
      if (network.stateDocument) documents.push({ key: `gtfs/${network.config.networkId}/${STATE_KEY}`,
        value: cleanState(network.stateDocument.value, migratedAt) });
    }
    const receipt = { schemaVersion: 1, migratedAt, sourceFingerprint: captured.fingerprint,
      documents: documents.map(item => ({ key: item.key, sha256: jsonHash(item.value) })) };
    db.exec('BEGIN IMMEDIATE');
    try {
      verifyDestination(db, captured.fingerprint);
      const put = db.prepare('INSERT INTO documents(key,json,etag) VALUES(?,?,?) ON CONFLICT(key) DO UPDATE SET json=excluded.json,etag=excluded.etag');
      for (const item of [...documents, { key: RECEIPT_KEY, value: receipt }]) {
        const json = JSON.stringify(item.value);
        if (Buffer.byteLength(json) > MAX_JSON_BYTES) throw migrationError('source_limit');
        put.run(item.key, json, `"${randomUUID()}"`);
      }
      db.exec('COMMIT');
    } catch (error) { db.exec('ROLLBACK'); throw error; }
    return { schemaVersion: 1, migratedAt, networkCount: captured.networks.length,
      networks: captured.networks.map(item => ({ networkId: item.config.networkId,
        enabled: item.config.enabled, everEnabled: item.config.everEnabled,
        currentVersion: item.stateDocument?.value.current?.version ?? null, snapshots: item.manifests.length })),
      snapshotCount: allManifests.length, snapshotBytes, downloadedBytes, unchanged: previousReceipt !== null };
  } finally {
    db?.close();
    await Promise.allSettled(stores.map(store => store.close()));
    try { if (temporary) await rm(temporary, { recursive: true, force: true }); }
    finally { try { lock?.close(); } finally { migrating.delete(dataRoot); } }
  }
}

async function main() {
  const args = process.argv.slice(2);
  if (args.length !== 2 || args[0] !== '--output') throw migrationError('invalid_options');
  const source = await createCloudMigrationSource({ token: process.env.BLOB_READ_WRITE_TOKEN });
  const summary = await migrateCloudToLocal({ source, dataRoot: args[1] });
  console.info(JSON.stringify({ event: 'gtfs_migration', outcome: 'succeeded', ...summary }));
}
if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  await main().catch(error => {
    const safe = new Set(['missing_blob_credentials', 'source_import_active', 'source_changed', 'source_limit',
      'destination_conflict', 'destination_in_use', 'snapshot_integrity', 'invalid_source', 'invalid_options', 'ENOSPC']);
    console.error(JSON.stringify({ event: 'gtfs_migration', outcome: 'failed', code: safe.has(error?.code) ? error.code : 'migration_failed' }));
    process.exitCode = 1;
  });
}

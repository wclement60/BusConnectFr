import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtemp, mkdir, readFile, readdir, rm, symlink, utimes, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { createLocalStore } from '../src/local-store.mjs';
import { pruneLocalSnapshots, ensureDiskSpace } from '../src/vps-maintenance.mjs';
import { createVpsImportPolicy } from '../src/vps-import-limits.mjs';

const DAY = 86_400_000;
const NOW = Date.parse('2026-10-06T12:00:00.000Z');
const hash = value => createHash('sha256').update(value).digest('hex');
async function fixture(t) {
  const root = await mkdtemp(path.join(tmpdir(), 'gtfs-prune-test-'));
  const storeRoot = path.join(root, 'store'), stagingRoot = path.join(root, 'staging');
  await mkdir(stagingRoot);
  const stores = new Map();
  const rootStore = await createLocalStore({ root: storeRoot, prefix: 'gtfs/' });
  const db = new DatabaseSync(path.join(storeRoot, 'metadata.sqlite'));
  t.after(async () => {
    db.close();
    await rootStore.close();
    for (const store of stores.values()) await store.close();
    await rm(root, { recursive: true, force: true });
  });
  async function storeFor(network) {
    if (!stores.has(network)) stores.set(network, await createLocalStore({ root: storeRoot, networkId: network }));
    return stores.get(network);
  }
  async function snapshot(network, name, ageDays) {
    const store = await storeFor(network);
    const bytes = Buffer.from(`snapshot:${network}:${name}`);
    const version = hash(`${network}:${name}`), digest = hash(bytes);
    const source = path.join(root, `source-${version}`);
    await writeFile(source, bytes);
    const manifest = { schemaVersion: 1, networkId: network, version, sourceSha256: hash(name),
      generatedAt: new Date(NOW - ageDays * DAY).toISOString(), snapshot: { bytes: bytes.length, sha256: digest } };
    await store.putSnapshot(version, source, digest);
    await store.putVersion(manifest);
    const directory = path.join(storeRoot, 'snapshots', 'gtfs', network, 'versions', version);
    const file = path.join(directory, `${digest}.sqlite`);
    await utimes(file, (NOW - ageDays * DAY) / 1000, (NOW - ageDays * DAY) / 1000);
    await utimes(directory, (NOW - ageDays * DAY) / 1000, (NOW - ageDays * DAY) / 1000);
    return { manifest, directory, file, store };
  }
  async function current(item, lease = null) {
    const document = await item.store.readJSON('admin/state.json');
    await item.store.writeJSON('admin/state.json', { schemaVersion: 1,
      networkId: item.manifest.networkId, current: item.manifest, lease }, { ifMatch: document?.etag ?? null });
  }
  return { root, storeRoot, stagingRoot, rootStore, db, snapshot, current,
    prune: options => pruneLocalSnapshots({ root: storeRoot, stagingRoot, now: NOW, ...options }) };
}

test('retention protects current, newest two per network and every snapshot younger than seven days', async t => {
  const f = await fixture(t);
  const current = await f.snapshot('STAR', 'current-old', 50);
  const old = await f.snapshot('STAR', 'expired', 30);
  const keptSecond = await f.snapshot('STAR', 'second-newest', 9);
  const keptRecent = await f.snapshot('STAR', 'newest', 2);
  const tbmOld = await f.snapshot('TBM', 'expired', 30);
  const tbmSecond = await f.snapshot('TBM', 'second', 10);
  const tbmNewest = await f.snapshot('TBM', 'newest', 9);
  await f.current(current);
  const result = await f.prune();
  assert.equal(result.skipped, null);
  assert.equal(result.removedVersions, 2);
  assert.equal(result.freedBytes, old.manifest.snapshot.bytes + tbmOld.manifest.snapshot.bytes);
  for (const item of [old, tbmOld]) {
    assert.equal(await item.store.readVersion(item.manifest.version), null);
    await assert.rejects(readFile(item.file), { code: 'ENOENT' });
  }
  for (const item of [current, keptSecond, keptRecent, tbmSecond, tbmNewest]) {
    assert.deepEqual(await item.store.readVersion(item.manifest.version), item.manifest);
    assert.ok((await readFile(item.file)).length > 0);
  }
  assert.deepEqual(await readdir(path.join(f.storeRoot, '.prune-trash')), []);
});

test('the seven-day pin window applies even when more than the minimum versions exist', async t => {
  const f = await fixture(t);
  const items = [];
  for (let day = 1; day <= 5; day++) items.push(await f.snapshot('STAR', `day-${day}`, day));
  const result = await f.prune();
  assert.equal(result.removedVersions, 0);
  for (const item of items) assert.ok(await item.store.readVersion(item.manifest.version));
});

test('IDFM two-day retention preserves current, newest two and every in-window pin while STAR keeps seven days', async t => {
  const f = await fixture(t), policy = createVpsImportPolicy({ idfmImportProfile: 'large-v1' });
  const current = await f.snapshot('IDFM', 'current-old', 50);
  await f.current(current);
  const expired = await f.snapshot('IDFM', 'expired', 3);
  const pins = [];
  for (const age of [0.25, 0.5, 1, 1.5]) pins.push(await f.snapshot('IDFM', `pin-${age}`, age));
  const star = [];
  for (const age of [0.25, 1, 3, 6]) star.push(await f.snapshot('STAR', `pin-${age}`, age));
  const result = await f.prune({ retentionMsForNetwork: policy.retentionMsForNetwork });
  assert.equal(result.removedVersions, 1);
  assert.equal(await expired.store.readVersion(expired.manifest.version), null);
  for (const item of [current, ...pins, ...star]) assert.ok(await readFile(item.file));
  assert.equal(pins.length, 4, 'retention is not a maximum of two versions');
});

test('IDFM newest two survive beyond its pin window and disabling the profile keeps the default seven days', async t => {
  const f = await fixture(t);
  const oldest = await f.snapshot('IDFM', 'oldest', 6);
  const second = await f.snapshot('IDFM', 'second', 5);
  const newest = await f.snapshot('IDFM', 'newest', 4);
  assert.equal((await f.prune({ retentionMsForNetwork: createVpsImportPolicy().retentionMsForNetwork })).removedVersions, 0);
  assert.equal((await f.prune({ retentionMsForNetwork: createVpsImportPolicy({ idfmImportProfile: 'large-v1' }).retentionMsForNetwork })).removedVersions, 1);
  await assert.rejects(readFile(oldest.file), { code: 'ENOENT' });
  for (const item of [second, newest]) assert.ok(await readFile(item.file));
});

test('global or per-network active leases fence every deletion, including abandoned staging', async t => {
  for (const global of [true, false]) {
    const f = await fixture(t);
    const old = await f.snapshot('STAR', 'old', 20);
    await f.snapshot('STAR', 'newer', 10);
    await f.snapshot('STAR', 'newest', 9);
    const staged = path.join(f.stagingRoot, 'job-abc123');
    await mkdir(staged);
    await writeFile(path.join(staged, 'source.zip'), 'abandoned');
    await utimes(staged, (NOW - 3 * DAY) / 1000, (NOW - 3 * DAY) / 1000);
    if (global) await f.rootStore.writeJSON('admin/import-lease.json', { expiresAt: NOW + DAY, token: 'running' });
    else await f.current(old, { expiresAt: new Date(NOW + DAY).toISOString() });
    const result = await f.prune();
    assert.equal(result.skipped, 'import_active');
    assert.ok(await old.store.readVersion(old.manifest.version));
    assert.equal(await readFile(path.join(staged, 'source.zip'), 'utf8'), 'abandoned');
  }
});

test('old orphan versions and staging are removed conservatively while fresh files remain', async t => {
  const f = await fixture(t);
  const orphan = await f.snapshot('STAR', 'orphan', 20);
  const freshOrphan = await f.snapshot('STAR', 'fresh-orphan', 2);
  for (const item of [orphan, freshOrphan]) {
    f.db.prepare('DELETE FROM documents WHERE key = ?').run(`gtfs/STAR/versions/${item.manifest.version}.json`);
  }
  const oldStage = path.join(f.stagingRoot, 'job-abc123');
  const freshStage = path.join(f.stagingRoot, 'job-def456');
  const unknown = path.join(f.stagingRoot, 'personal-folder');
  for (const directory of [oldStage, freshStage, unknown]) { await mkdir(directory); await writeFile(path.join(directory, 'file'), 'value'); }
  await utimes(oldStage, (NOW - 2 * DAY) / 1000, (NOW - 2 * DAY) / 1000);
  await utimes(freshStage, NOW / 1000, NOW / 1000);
  await utimes(unknown, (NOW - 20 * DAY) / 1000, (NOW - 20 * DAY) / 1000);
  const result = await f.prune();
  assert.equal(result.removedOrphans, 1);
  assert.equal(result.removedStaging, 1);
  await assert.rejects(readFile(orphan.file), { code: 'ENOENT' });
  await assert.rejects(readFile(path.join(oldStage, 'file')), { code: 'ENOENT' });
  assert.ok(await readFile(freshOrphan.file));
  assert.ok(await readFile(path.join(freshStage, 'file')));
  assert.ok(await readFile(path.join(unknown, 'file')));
});

test('a current snapshot without immutable metadata can never be treated as an orphan', async t => {
  const f = await fixture(t);
  const current = await f.snapshot('STAR', 'current', 30);
  await f.current(current);
  f.db.prepare('DELETE FROM documents WHERE key = ?').run(`gtfs/STAR/versions/${current.manifest.version}.json`);
  const result = await f.prune();
  assert.equal(result.removedOrphans, 0);
  assert.ok(await readFile(current.file));
});

test('case-distinct network identities protect physical current/newest paths and delete the right metadata', async t => {
  const f = await fixture(t);
  const original = await f.snapshot('TBM', 'current-original', 60);
  await f.current(original);
  const canonical = await f.snapshot('tbm', 'current-canonical', 50);
  await f.current(canonical);
  // A missing version document must not turn a current copy into an orphan,
  // even when readdir spells its physical network directory as the source ID.
  f.db.prepare('DELETE FROM documents WHERE key = ?').run(`gtfs/tbm/versions/${canonical.manifest.version}.json`);
  const expired = await f.snapshot('tbm', 'expired-canonical', 40);
  const second = await f.snapshot('tbm', 'second-canonical', 20);
  const latest = await f.snapshot('tbm', 'latest-canonical', 10);
  const result = await f.prune();
  assert.equal(result.removedVersions, 1);
  assert.equal(result.removedOrphans, 0);
  assert.equal(result.freedBytes, expired.manifest.snapshot.bytes);
  assert.equal(await expired.store.readVersion(expired.manifest.version), null);
  await assert.rejects(readFile(expired.file), { code: 'ENOENT' });
  for (const item of [original, canonical, second, latest]) assert.ok(await readFile(item.file));
  assert.deepEqual((await canonical.store.readJSON('admin/state.json')).value.current, canonical.manifest);
  assert.deepEqual(await original.store.readVersion(original.manifest.version), original.manifest);
  assert.deepEqual(await second.store.readVersion(second.manifest.version), second.manifest);
  assert.deepEqual(await latest.store.readVersion(latest.manifest.version), latest.manifest);
});

test('abandoned reassignment staging follows the same age/lease rules as imports', async t => {
  const f = await fixture(t);
  const directory = path.join(f.stagingRoot, 'reassign-abc123');
  await mkdir(directory);
  await writeFile(path.join(directory, 'snapshot.sqlite'), 'abandoned copy');
  await utimes(directory, (NOW - 3 * DAY) / 1000, (NOW - 3 * DAY) / 1000);
  const lease = await f.rootStore.writeJSON('admin/import-lease.json', { expiresAt: NOW + DAY });
  assert.equal((await f.prune()).skipped, 'import_active');
  assert.ok(await readFile(path.join(directory, 'snapshot.sqlite')));
  await f.rootStore.writeJSON('admin/import-lease.json', { expiresAt: 0 }, { ifMatch: lease.etag });
  assert.equal((await f.prune()).removedStaging, 1);
  await assert.rejects(readFile(path.join(directory, 'snapshot.sqlite')), { code: 'ENOENT' });
});

test('malformed lease or state metadata fails closed without removing snapshots', async t => {
  const f = await fixture(t);
  const old = await f.snapshot('STAR', 'old', 20);
  await f.snapshot('STAR', 'newer', 10);
  await f.snapshot('STAR', 'newest', 9);
  await f.rootStore.writeJSON('admin/import-lease.json', { expiresAt: 'invalid' });
  const result = await f.prune();
  assert.equal(result.skipped, 'invalid_metadata');
  assert.ok(await readFile(old.file));
  assert.ok(await old.store.readVersion(old.manifest.version));
});

test('symlinked snapshots and unknown file names are not followed or deleted', async t => {
  const f = await fixture(t);
  const orphan = await f.snapshot('STAR', 'orphan', 20);
  f.db.prepare('DELETE FROM documents WHERE key = ?').run(`gtfs/STAR/versions/${orphan.manifest.version}.json`);
  const external = path.join(f.root, 'external-data');
  await writeFile(external, 'preserve');
  await symlink(external, path.join(orphan.directory, `${'b'.repeat(64)}.sqlite`));
  await utimes(orphan.directory, (NOW - 20 * DAY) / 1000, (NOW - 20 * DAY) / 1000);
  const result = await f.prune();
  assert.equal(result.removedOrphans, 0);
  assert.equal(await readFile(external, 'utf8'), 'preserve');
  assert.ok(await readFile(orphan.file));
});

test('failed filesystem traversal restores earlier moved files and rolls metadata back', async t => {
  const f = await fixture(t);
  const old = await f.snapshot('AAA', 'old', 20);
  await f.snapshot('AAA', 'newer', 10);
  await f.snapshot('AAA', 'newest', 9);
  const unsafe = path.join(f.storeRoot, 'snapshots', 'gtfs', 'ZZZ');
  await mkdir(unsafe);
  await symlink(f.root, path.join(unsafe, 'versions'));
  await assert.rejects(f.prune(), /Invalid maintenance directory/);
  assert.deepEqual(await old.store.readVersion(old.manifest.version), old.manifest);
  assert.ok(await readFile(old.file));
  assert.deepEqual(await readdir(path.join(f.storeRoot, '.prune-trash')), []);
});

test('free-space checks count available user blocks and fail with ENOSPC before import', async () => {
  const stats = async (_root, options) => { assert.equal(options.bigint, true); return { bavail: 5n, bfree: 1000n, bsize: 4096n }; };
  assert.deepEqual(await ensureDiskSpace({ root: '/tmp', minimumFreeBytes: 20_480, statfsImpl: stats }), {
    availableBytes: 20_480, minimumFreeBytes: 20_480,
  });
  await assert.rejects(ensureDiskSpace({ root: '/tmp', minimumFreeBytes: 20_481, statfsImpl: stats }), {
    code: 'ENOSPC', availableBytes: 20_480, minimumFreeBytes: 20_481,
  });
});

test('IDFM admission reserves 14GiB at cold boot and only subtracts complete cache bytes already occupying the volume', async () => {
  const GiB = 1024 ** 3, snapshotBytes = 2_959_417_344;
  let bytes = 0;
  const options = { root: '/tmp', minimumFreeBytes: 14 * GiB, maximumCacheCreditBytes: 4 * GiB,
    cachedSnapshotState: () => ({ bytes, revision: 1 }),
    statfsImpl: async () => ({ bavail: BigInt(12 * GiB), bsize: 1n }) };
  await assert.rejects(ensureDiskSpace(options), { code: 'ENOSPC', minimumFreeBytes: 14 * GiB });
  bytes = snapshotBytes;
  assert.equal((await ensureDiskSpace(options)).minimumFreeBytes, 14 * GiB - snapshotBytes);
  await assert.rejects(ensureDiskSpace({ ...options, statfsImpl: async () => ({ bavail: BigInt(14 * GiB - snapshotBytes - 1), bsize: 1n }) }), { code: 'ENOSPC' });
});

test('cache eviction and equal-size rematerialization during statfs invalidate credit and retry at most three times', async () => {
  const GiB = 1024 ** 3;
  let revision = 0, calls = 0, changing = true;
  const options = { root: '/tmp', minimumFreeBytes: 14 * GiB, maximumCacheCreditBytes: 4 * GiB,
    cachedSnapshotState: () => ({ bytes: 3 * GiB, revision }),
    statfsImpl: async () => { calls++; if (changing) revision += 2; return { bavail: BigInt(12 * GiB), bsize: 1n }; } };
  await assert.rejects(ensureDiskSpace(options), { code: 'ENOSPC', minimumFreeBytes: 14 * GiB });
  assert.equal(calls, 3, 'unstable measurements fall back to no credit, never unlimited retries');
  calls = 0;
  options.statfsImpl = async () => { calls++; if (calls === 1) revision++; return { bavail: BigInt(12 * GiB), bsize: 1n }; };
  assert.equal((await ensureDiskSpace(options)).minimumFreeBytes, 11 * GiB);
  assert.equal(calls, 2);
  const shared = { bytes: 3 * GiB, revision: 0 };
  await assert.rejects(ensureDiskSpace({ ...options, cachedSnapshotState: () => shared,
    statfsImpl: async () => { shared.revision++; return { bavail: BigInt(12 * GiB), bsize: 1n }; } }),
  { code: 'ENOSPC', minimumFreeBytes: 14 * GiB }, 'capture values, not a callback-owned mutable object');
  await assert.rejects(ensureDiskSpace({ ...options, cachedSnapshotState: () => ({ bytes: 5 * GiB, revision }) }), /Invalid materialized/);
});

test('an uninitialized store is not created as a side effect of maintenance', async t => {
  const root = await mkdtemp(path.join(tmpdir(), 'gtfs-prune-empty-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  assert.equal((await pruneLocalSnapshots({ root, now: NOW })).skipped, 'uninitialized');
  assert.deepEqual(await readdir(root), []);
});

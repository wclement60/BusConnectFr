import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtemp, readFile, readdir, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { createCloudMigrationSource, migrateCloudToLocal } from '../scripts/migrate-cloud-to-local.mjs';
import { createLocalStore } from '../src/local-store.mjs';
import { createVpsServer } from '../src/vps-server.mjs';
import { configFingerprint } from '../src/network-registry.mjs';

const DAY = 86_400_000, NOW = Date.parse('2026-10-06T12:00:00.000Z');
const hash = value => createHash('sha256').update(value).digest('hex');
const TOKEN = 'fake-private-token-not-for-output';
async function fixture(t) {
  const root = await mkdtemp(path.join(tmpdir(), 'cloud-migration-test-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const objects = new Map(), calls = [];
  let etag = 0, snapshotHook = null;
  const putObject = (key, bytes) => objects.set(key, { bytes: Buffer.from(bytes), etag: `"${++etag}"` });
  const putJSON = (key, value) => putObject(key, JSON.stringify(value));
  const readJSON = key => JSON.parse(objects.get(key).bytes);
  const sdk = {
    async get(key, options) {
      assert.equal(options.token, TOKEN);
      calls.push(['get', key]);
      if (key.endsWith('.sqlite') && snapshotHook) await snapshotHook(key);
      const object = objects.get(key);
      if (!object) return null;
      return { statusCode: 200, blob: { size: object.bytes.length, etag: object.etag },
        stream: new ReadableStream({ start(controller) { controller.enqueue(object.bytes); controller.close(); } }) };
    },
    async list({ prefix, token, cursor }) {
      assert.equal(token, TOKEN);
      calls.push(['list', prefix]);
      const keys = [...objects.keys()].filter(key => key.startsWith(prefix)).sort();
      const start = cursor ? Number(cursor) : 0;
      return { blobs: keys.slice(start, start + 3).map(pathname => ({ pathname })),
        hasMore: start + 3 < keys.length, cursor: String(start + 3) };
    },
    async put() { throw new Error('Migration must not write to the source'); },
  };
  const configs = [
    { networkId: 'STAR', name: 'STAR', sourceUrl: 'https://example.test/star.zip', agencyIds: [], enabled: true, everEnabled: true, updatedAt: null },
    { networkId: 'TBM', name: 'TBM', sourceUrl: 'https://example.test/tbm.zip?private=not-logged', agencyIds: ['1'], enabled: false, everEnabled: true, updatedAt: '2026-10-05T00:00:00.000Z' },
  ];
  putJSON('gtfs/admin/networks.json', { schemaVersion: 1, networks: configs });
  putJSON('gtfs/admin/import-lease.json', { expiresAt: 0 });
  async function snapshot(name, ageDays) {
    const manifest = { schemaVersion: 1, networkId: 'STAR', version: hash(name), sourceSha256: hash(`${name}-source`),
      sourceUrl: configs[0].sourceUrl, agencyIds: [], generatedAt: new Date(NOW - ageDays * DAY).toISOString(),
      timezone: 'Europe/Paris', serviceStart: '20261001', serviceEnd: '20261031', counts: { routes: 1 } };
    const file = path.join(root, `${name}.sqlite`);
    const db = new DatabaseSync(file);
    db.exec('CREATE TABLE metadata (key TEXT PRIMARY KEY,value TEXT NOT NULL) STRICT; CREATE TABLE routes (route_id TEXT PRIMARY KEY) STRICT;');
    db.prepare('INSERT INTO metadata VALUES (?,?)').run('manifest', JSON.stringify(manifest));
    db.prepare('INSERT INTO routes VALUES (?)').run('raw/gtfs-route-id');
    db.close();
    const bytes = await readFile(file);
    manifest.snapshot = { bytes: bytes.length, sha256: hash(bytes) };
    putObject(`gtfs/STAR/versions/${manifest.version}/${manifest.snapshot.sha256}.sqlite`, bytes);
    putJSON(`gtfs/STAR/versions/${manifest.version}.json`, manifest);
    return manifest;
  }
  const current = await snapshot('current', 50);
  const newest = await snapshot('newest', 1);
  const previous = await snapshot('previous', 10);
  const expired = await snapshot('expired', 20);
  const starState = { schemaVersion: 1, networkId: 'STAR', current, lease: null, jobs: [
    { id: 'old-job', status: 'succeeded', trigger: 'schedule', version: current.version, completedAt: current.generatedAt },
  ], schedule: { enabled: true, intervalMinutes: 1440, nextRunAt: '2026-10-07T01:00:00.000Z' }, importConfigFingerprint: configFingerprint(configs[0]) };
  const tbmState = { schemaVersion: 1, networkId: 'TBM', current: null, lease: null,
    jobs: [{ id: 'too-large', status: 'failed', error: 'snapshot_too_large', version: null }],
    schedule: { enabled: false, intervalMinutes: 360, nextRunAt: null } };
  putJSON('gtfs/STAR/admin/state.json', starState);
  putJSON('gtfs/TBM/admin/state.json', tbmState);
  const source = await createCloudMigrationSource({ sdk, token: TOKEN });
  const dataRoot = path.join(root, 'export');
  const migrate = options => migrateCloudToLocal({ source, dataRoot, now: NOW, freeSpaceMarginBytes: 0, ...options });
  return { root, dataRoot, source, calls, objects, putJSON, readJSON, configs, current, newest, previous, expired,
    starState, tbmState, migrate, setSnapshotHook: hook => { snapshotHook = hook; } };
}

async function targetStore(t, f, networkId = 'STAR', root = false) {
  const store = await createLocalStore({ root: path.join(f.dataRoot, 'store'), networkId, ...(root ? { prefix: 'gtfs/' } : {}) });
  t.after(() => store.close());
  return store;
}

test('migration preserves exact identities, activation history, current state, schedules and recent immutable snapshots', async t => {
  const f = await fixture(t);
  const result = await f.migrate();
  assert.equal(result.networkCount, 2);
  assert.equal(result.snapshotCount, 3, 'current plus newest two are kept; the expired fourth is excluded');
  assert.equal(result.unchanged, false);
  assert.ok(!JSON.stringify(result).includes('https://'));
  assert.ok(!JSON.stringify(result).includes(TOKEN));
  const root = await targetStore(t, f, 'STAR', true);
  const star = await targetStore(t, f);
  const tbm = await targetStore(t, f, 'TBM');
  assert.deepEqual((await root.readJSON('admin/networks.json')).value, { schemaVersion: 1, networks: f.configs });
  assert.deepEqual((await star.readJSON('admin/state.json')).value, f.starState);
  assert.deepEqual((await tbm.readJSON('admin/state.json')).value, f.tbmState);
  assert.deepEqual((await root.readJSON('admin/import-lease.json')).value, { expiresAt: 0 });
  for (const manifest of [f.current, f.newest, f.previous]) assert.deepEqual(await star.readVersion(manifest.version), manifest);
  assert.equal(await star.readVersion(f.expired.version), null);
  const file = path.join(f.dataRoot, 'store', 'snapshots', 'gtfs', 'STAR', 'versions', f.current.version, `${f.current.snapshot.sha256}.sqlite`);
  const db = new DatabaseSync(file, { readOnly: true });
  assert.equal(db.prepare('SELECT route_id FROM routes').get().route_id, 'raw/gtfs-route-id');
  db.close();
});

test('repeated migration is idempotent and reuses verified local snapshots without Blob downloads', async t => {
  const f = await fixture(t);
  const first = await f.migrate();
  const gets = () => f.calls.filter(([action, key]) => action === 'get' && key.endsWith('.sqlite')).length;
  const before = gets();
  const second = await f.migrate();
  assert.equal(second.unchanged, true);
  assert.equal(second.downloadedBytes, 0);
  assert.equal(second.snapshotBytes, first.snapshotBytes);
  assert.equal(gets(), before);
  assert.ok(!(await readdir(f.dataRoot)).some(name => name.startsWith('.cloud-migration-')));
});

test('an identical rerun repairs a missing local snapshot before retaining its current pointer', async t => {
  const f = await fixture(t);
  await f.migrate();
  const file = path.join(f.dataRoot, 'store', 'snapshots', 'gtfs', 'STAR', 'versions', f.current.version,
    `${f.current.snapshot.sha256}.sqlite`);
  await rm(file);
  const result = await f.migrate();
  assert.equal(result.unchanged, true);
  assert.equal(result.downloadedBytes, f.current.snapshot.bytes);
  assert.equal(hash(await readFile(file)), f.current.snapshot.sha256);
});

test('source active leases prevent export before the destination is created', async t => {
  for (const global of [true, false]) {
    const f = await fixture(t);
    if (global) f.putJSON('gtfs/admin/import-lease.json', { token: 'must-not-copy', expiresAt: NOW + DAY });
    else f.putJSON('gtfs/STAR/admin/state.json', { ...f.starState,
      lease: { token: 'must-not-copy', jobId: 'running', expiresAt: new Date(NOW + DAY).toISOString() } });
    await assert.rejects(f.migrate(), { code: 'source_import_active' });
    await assert.rejects(readdir(f.dataRoot), { code: 'ENOENT' });
    assert.equal(f.calls.some(([action, key]) => action === 'get' && key.endsWith('.sqlite')), false);
  }
});

test('expired leases are discarded and unfinished history is marked interrupted without changing schedules', async t => {
  const f = await fixture(t);
  f.putJSON('gtfs/admin/import-lease.json', { token: 'expired-global-token', expiresAt: NOW - 1 });
  f.putJSON('gtfs/STAR/admin/state.json', { ...f.starState,
    lease: { token: 'expired-local-token', jobId: 'interrupted', expiresAt: new Date(NOW - 1).toISOString() },
    jobs: [{ id: 'interrupted', status: 'running', completedAt: null }, ...f.starState.jobs] });
  await f.migrate();
  const star = await targetStore(t, f);
  const state = (await star.readJSON('admin/state.json')).value;
  assert.equal(state.lease, null);
  assert.deepEqual(state.jobs[0], { id: 'interrupted', status: 'failed', error: 'interrupted', completedAt: new Date(NOW).toISOString() });
  assert.deepEqual(state.schedule, f.starState.schedule);
  assert.ok(!JSON.stringify(state).includes('expired-local-token'));
  assert.equal((await f.migrate()).unchanged, true);
});

test('a changing source aborts publication and can be retried from its new consistent state', async t => {
  const f = await fixture(t);
  let changed = false;
  f.setSnapshotHook(() => {
    if (changed) return;
    changed = true;
    f.putJSON('gtfs/TBM/admin/state.json', { ...f.tbmState,
      schedule: { enabled: false, intervalMinutes: 720, nextRunAt: null } });
  });
  await assert.rejects(f.migrate(), { code: 'source_changed' });
  const root = await targetStore(t, f, 'STAR', true);
  const star = await targetStore(t, f);
  assert.equal(await root.readJSON('admin/networks.json'), null);
  assert.equal(await star.readJSON('admin/state.json'), null);
  f.setSnapshotHook(null);
  await f.migrate();
  const tbm = await targetStore(t, f, 'TBM');
  assert.equal((await tbm.readJSON('admin/state.json')).value.schedule.intervalMinutes, 720);
});

test('corrupt or mismatched snapshot bytes never publish registry or current pointers', async t => {
  const f = await fixture(t);
  const key = `gtfs/STAR/versions/${f.newest.version}/${f.newest.snapshot.sha256}.sqlite`;
  const original = f.objects.get(key);
  f.objects.set(key, { ...original, bytes: Buffer.alloc(original.bytes.length, 1) });
  await assert.rejects(f.migrate(), { code: 'snapshot_integrity' });
  const root = await targetStore(t, f, 'STAR', true);
  assert.equal(await root.readJSON('admin/networks.json'), null);
});

test('rerun cannot overwrite local configuration changed after migration', async t => {
  const f = await fixture(t);
  await f.migrate();
  const star = await targetStore(t, f);
  const state = await star.readJSON('admin/state.json');
  const changed = { ...state.value, schedule: { enabled: false, intervalMinutes: 60, nextRunAt: null } };
  await star.writeJSON('admin/state.json', changed, { ifMatch: state.etag });
  await assert.rejects(f.migrate(), { code: 'destination_conflict' });
  assert.deepEqual((await star.readJSON('admin/state.json')).value, changed);
});

test('an active VPS runtime excludes migration and remains usable after rejection', async t => {
  const f = await fixture(t);
  const app = await createVpsServer({ dataRoot: f.dataRoot, adminToken: 'test-admin-'.repeat(5), logger() {} });
  t.after(() => app.close());
  await assert.rejects(f.migrate(), { code: 'destination_in_use' });
  assert.equal((await app.runtime.query('/v1/networks')).schemaVersion, 1);
});

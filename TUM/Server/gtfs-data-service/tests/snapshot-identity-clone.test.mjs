import test from 'node:test';
import assert from 'node:assert/strict';
import { fork } from 'node:child_process';
import { createHash } from 'node:crypto';
import { EventEmitter } from 'node:events';
import { mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { Readable } from 'node:stream';
import { DatabaseSync } from 'node:sqlite';
import { createLocalStore } from '../src/local-store.mjs';
import { snapshotVersion } from '../src/importer.mjs';
import { cloneSnapshotIdentity } from '../src/snapshot-identity-clone.mjs';

const digest = data => createHash('sha256').update(data).digest('hex');
const identities = ['A', 'a', 'Ligne:é', '005', '01', 'Trip:Case', 'stop-A'];

async function fixture(t, { insideChange } = {}) {
  const root = await mkdtemp(path.join(tmpdir(), 'gtfs-reassign-test-'));
  const sourceStore = await createLocalStore({ root: path.join(root, 'store'), networkId: 'TBM' });
  const targetStore = await createLocalStore({ root: path.join(root, 'store'), networkId: 'tbm' });
  t.after(async () => { sourceStore.close(); targetStore.close(); await rm(root, { recursive: true, force: true }); });
  const sourceSha256 = 'a'.repeat(64);
  const core = { schemaVersion: 1, networkId: 'TBM', sourceSha256, agencyIds: ['A', 'a'],
    version: snapshotVersion({ networkId: 'TBM', sourceSha256, agencyIds: ['A', 'a'] }),
    sourceUrl: 'https://example.test/feed.zip', generatedAt: '2026-10-06T15:00:00.000Z', timezone: 'Europe/Paris',
    counts: { agency: 2, routes: 7, trips: 7, stops: 7, stop_times: 7 }, serviceStart: '20261001', serviceEnd: '20261030',
    stopBounds: { count: 1, minLat: 48, maxLat: 48, minLon: 2, maxLon: 2, centerLat: 48, centerLon: 2 } };
  const file = path.join(root, 'source.sqlite');
  const db = new DatabaseSync(file);
  db.exec('CREATE TABLE metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL) STRICT');
  db.prepare('INSERT INTO metadata VALUES (?,?)').run('manifest', JSON.stringify(insideChange ? insideChange(core) : core));
  for (const table of ['agency', 'routes', 'trips', 'stops', 'stop_times', 'calendar', 'transfers']) {
    db.exec(`CREATE TABLE ${table} (id TEXT PRIMARY KEY, clock TEXT, sequence INTEGER) STRICT`);
    const insert = db.prepare(`INSERT INTO ${table} VALUES (?,?,?)`);
    identities.forEach((id, i) => insert.run(id, i === 0 ? null : '25:05:00', i));
  }
  db.close();
  const data = await readFile(file);
  const current = { ...core, snapshot: { bytes: data.length, sha256: digest(data) } };
  await sourceStore.putSnapshot(current.version, file, current.snapshot.sha256);
  await sourceStore.putVersion(current);
  const writes = [];
  const options = { sourceStore, targetStore: {
    putSnapshot: async (...args) => { writes.push('snapshot'); return targetStore.putSnapshot(...args); },
    putVersion: async (...args) => { writes.push('version'); return targetStore.putVersion(...args); },
  }, current, targetNetworkId: 'tbm', stagingRoot: path.join(root, 'staging'), assertLease: async () => {} };
  return { root, file, data, current, core, sourceStore, targetStore, writes, options };
}

async function consume(response) {
  const chunks = [];
  for await (const chunk of response.stream) chunks.push(chunk);
  return Buffer.concat(chunks);
}

function fakeChild(onStart, { ignoreTerm = false } = {}) {
  const child = new EventEmitter();
  child.connected = true; child.signals = [];
  child.send = (message, callback) => { callback?.(); if (message.type === 'start') void onStart(child, message.options); };
  child.kill = signal => {
    child.signals.push(signal);
    if (signal !== 'SIGTERM' || !ignoreTerm) { child.connected = false; queueMicrotask(() => child.emit('close', null, signal)); }
    return true;
  };
  return child;
}

test('reassigns only snapshot identity in a separate child, preserving raw IDs, data and source bytes', async t => {
  const f = await fixture(t);
  let childOptions, closed = false;
  const result = await cloneSnapshotIdentity({ ...f.options, forkProcess: (module, args, options) => {
    childOptions = options;
    const child = fork(module, args, options); child.on('close', () => { closed = true; }); return child;
  } });
  assert.ok(closed);
  assert.equal(result.networkId, 'tbm');
  assert.equal(result.version, snapshotVersion({ ...f.core, networkId: 'tbm' }));
  assert.notEqual(result.version, f.current.version);
  assert.deepEqual(result.counts, f.current.counts);
  assert.deepEqual(result.agencyIds, f.current.agencyIds);
  assert.equal(result.generatedAt, f.current.generatedAt);
  assert.deepEqual(childOptions.execArgv, ['--max-old-space-size=256']);
  assert.deepEqual(Object.keys(childOptions.env).sort(), ['LANG', 'PATH', 'TMPDIR', 'TZ']);
  const data = await consume(await f.targetStore.getSnapshot(result.version));
  assert.equal(data.length, result.snapshot.bytes); assert.equal(digest(data), result.snapshot.sha256);
  assert.deepEqual(await consume(await f.sourceStore.getSnapshot(f.current.version)), f.data);
  const target = path.join(f.root, 'target.sqlite'); await writeFile(target, data);
  const before = new DatabaseSync(f.file, { readOnly: true }), after = new DatabaseSync(target, { readOnly: true });
  try {
    for (const table of ['agency', 'routes', 'trips', 'stops', 'stop_times', 'calendar', 'transfers']) {
      assert.deepEqual(after.prepare(`SELECT * FROM ${table} ORDER BY id`).all(), before.prepare(`SELECT * FROM ${table} ORDER BY id`).all());
    }
    const inside = JSON.parse(after.prepare("SELECT value FROM metadata WHERE key='manifest'").get().value);
    const { snapshot: _snapshot, ...expected } = result;
    assert.deepEqual(inside, expected); assert.equal(inside.snapshot, undefined);
  } finally { before.close(); after.close(); }
  assert.equal(await f.targetStore.readCurrent(), null, 'clone must not publish current or mutate registry');
  assert.deepEqual(f.writes, ['snapshot', 'version']);
  assert.deepEqual(await readdir(f.options.stagingRoot), []);
  assert.deepEqual(await cloneSnapshotIdentity(f.options), result, 'safe retry retains immutable target identity');
});

test('rejects incorrect source length or digest before starting SQL or writing artifacts', async t => {
  const f = await fixture(t);
  for (const data of [f.data.subarray(1), Buffer.concat([f.data, Buffer.from('extra')]), Buffer.alloc(f.data.length)]) {
    await assert.rejects(cloneSnapshotIdentity({ ...f.options,
      sourceStore: { getSnapshot: async () => ({ statusCode: 200, stream: Readable.from([data]), blob: { size: f.data.length } }) },
      forkProcess: () => { throw new Error('SQL child must not start'); },
    }), { code: 'snapshot_integrity' });
  }
  assert.deepEqual(f.writes, []);
  assert.deepEqual(await readdir(f.options.stagingRoot), []);
});

test('rejects mismatched metadata inside a correctly hashed snapshot', async t => {
  const f = await fixture(t, { insideChange: manifest => ({ ...manifest, networkId: 'different' }) });
  await assert.rejects(cloneSnapshotIdentity(f.options), { code: 'snapshot_integrity' });
  assert.deepEqual(f.writes, []);
  assert.deepEqual(await readdir(f.options.stagingRoot), []);
});

test('lease loss before copying or after copying never publishes version metadata', async t => {
  const f = await fixture(t);
  const lost = Object.assign(new Error('Lease expired'), { code: 'lease_lost' });
  await assert.rejects(cloneSnapshotIdentity({ ...f.options, assertLease: async () => { throw lost; } }), error => error === lost);
  assert.deepEqual(f.writes, []);
  let expired = false;
  await assert.rejects(cloneSnapshotIdentity({ ...f.options,
    assertLease: async () => { if (expired) throw lost; },
    targetStore: { ...f.options.targetStore, putSnapshot: async (...args) => {
      await f.options.targetStore.putSnapshot(...args); expired = true;
    } },
  }), error => error === lost);
  assert.deepEqual(f.writes, ['snapshot']);
  assert.equal(await f.targetStore.readVersion(snapshotVersion({ ...f.core, networkId: 'tbm' })), null);
  assert.deepEqual(await readdir(f.options.stagingRoot), []);
});

test('timeout kills and drains an unresponsive child before cleaning staging', async t => {
  const f = await fixture(t);
  let child;
  const keepAlive = setInterval(() => {}, 10);
  try {
    await assert.rejects(cloneSnapshotIdentity({ ...f.options, timeoutMs: 75, killGraceMs: 10,
      forkProcess: () => (child = fakeChild(() => {}, { ignoreTerm: true })),
    }), { code: 'ETIMEDOUT' });
  } finally { clearInterval(keepAlive); }
  assert.deepEqual(child.signals, ['SIGTERM', 'SIGKILL']);
  assert.deepEqual(f.writes, []);
  assert.deepEqual(await readdir(f.options.stagingRoot), []);
});

test('shutdown abort drains child and source stream without any persistent writes', async t => {
  const f = await fixture(t);
  const controller = new AbortController();
  const stopped = Object.assign(new Error('Stopping'), { name: 'AbortError' });
  let child;
  await assert.rejects(cloneSnapshotIdentity({ ...f.options, signal: controller.signal,
    forkProcess: () => (child = fakeChild(() => controller.abort(stopped))),
  }), error => error === stopped);
  assert.deepEqual(child.signals, ['SIGTERM']);
  assert.deepEqual(f.writes, []);
  assert.deepEqual(await readdir(f.options.stagingRoot), []);
});

test('child errors are sanitized and forged result identity or digest cannot publish', async t => {
  const f = await fixture(t);
  const goodCore = { ...f.core, networkId: 'tbm', version: snapshotVersion({ ...f.core, networkId: 'tbm' }) };
  for (const reply of [
    { type: 'failed', code: 'https://private.example/secret' },
    { type: 'result', manifest: f.current },
    { type: 'result', manifest: { ...goodCore, counts: { routes: 999 }, snapshot: f.current.snapshot } },
    { type: 'result', manifest: { ...goodCore, snapshot: { ...f.current.snapshot, sha256: 'f'.repeat(64) } } },
  ]) {
    await assert.rejects(cloneSnapshotIdentity({ ...f.options, forkProcess: () => fakeChild(child => {
      child.emit('message', reply);
      if (reply.type === 'result') child.emit('close', 0, null);
    }) }), error => !`${error.code} ${error.message}`.includes('secret'));
  }
  assert.deepEqual(f.writes, []);
  assert.deepEqual(await readdir(f.options.stagingRoot), []);
});

test('parent event loop remains available during busy child validation', async t => {
  const f = await fixture(t);
  const childFile = path.join(f.root, 'busy.mjs');
  await writeFile(childFile, `process.on('message', () => {
    const end = Date.now() + 150; while (Date.now() < end) {}
    process.send({type:'failed',code:'snapshot_integrity'}, () => process.exit(1));
  });`);
  let ticks = 0;
  const timer = setInterval(() => { ticks++; }, 10);
  try {
    await assert.rejects(cloneSnapshotIdentity({ ...f.options,
      forkProcess: (_module, args, options) => fork(childFile, args, options),
    }), { code: 'snapshot_integrity' });
  } finally { clearInterval(timer); }
  assert.ok(ticks >= 5, `Parent timer progress: ${ticks}`);
  assert.deepEqual(f.writes, []);
});

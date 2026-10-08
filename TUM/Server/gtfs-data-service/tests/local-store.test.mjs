import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { execFile } from 'node:child_process';
import { mkdtemp, mkdir, readFile, readdir, rm, stat, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { promisify } from 'node:util';
import { createLocalStore } from '../src/local-store.mjs';
import { CloudConflictError, STATE_KEY } from '../src/cloud-store.mjs';

const execute = promisify(execFile);
const hash = bytes => createHash('sha256').update(bytes).digest('hex');
const version = 'a'.repeat(64);

async function fixture(t, options = {}) {
  const directory = await mkdtemp(path.join(tmpdir(), 'gtfs-local-store-test-'));
  const root = path.join(directory, 'store');
  const stores = [];
  const openStore = async extra => {
    const store = await createLocalStore({ root, ...options, ...extra });
    stores.push(store);
    return store;
  };
  t.after(async () => {
    for (const store of stores) await store.close();
    await rm(directory, { recursive: true, force: true });
  });
  const store = await openStore();
  return { directory, root, store, openStore };
}

function manifest(bytes, networkId = 'STAR', id = version) {
  return { schemaVersion: 1, networkId, version: id, sourceSha256: 'b'.repeat(64),
    generatedAt: '2026-10-06T12:00:00.000Z', timezone: 'Europe/Paris',
    counts: { trips: 1 }, snapshot: { bytes: bytes.length, sha256: hash(bytes) } };
}

async function consume(stream) {
  const parts = [];
  for await (const chunk of stream) parts.push(chunk);
  return Buffer.concat(parts);
}

test('metadata survives reopening, namespaces stay isolated, and stale CAS cannot win', async t => {
  const { root, store, openStore } = await fixture(t);
  const second = await openStore();
  assert.equal(await store.readJSON('admin/test.json'), null);
  const original = await store.writeJSON('admin/test.json', { n: 1 });
  await assert.rejects(second.writeJSON('admin/test.json', { n: 2 }), CloudConflictError);
  const changed = await second.writeJSON('admin/test.json', { n: 1 }, { ifMatch: original.etag });
  assert.notEqual(changed.etag, original.etag, 'even identical JSON gets a new opaque write validator');
  await assert.rejects(store.writeJSON('admin/test.json', { n: 3 }, { ifMatch: original.etag }), CloudConflictError);
  await assert.rejects(store.writeJSON('missing.json', {}, { ifMatch: changed.etag }), CloudConflictError);
  const otherNetwork = await openStore({ networkId: 'TBM' });
  const rootStore = await openStore({ prefix: 'gtfs/' });
  await otherNetwork.writeJSON('admin/test.json', { n: 20 });
  await rootStore.writeJSON('admin/test.json', { n: 30 });
  assert.deepEqual((await store.readJSON('admin/test.json')).value, { n: 1 });
  assert.deepEqual((await otherNetwork.readJSON('admin/test.json')).value, { n: 20 });
  assert.deepEqual((await rootStore.readJSON('admin/test.json')).value, { n: 30 });
  await store.close(); await second.close();
  const reopened = await openStore();
  assert.deepEqual(await reopened.readJSON('admin/test.json'), changed);
  assert.equal((await stat(path.join(root, 'metadata.sqlite'))).mode & 0o777, 0o600);
  await assert.rejects(store.readJSON('admin/test.json'), /closed/);
});

test('separate processes compete on one persisted CAS without lost updates', async t => {
  const { root, store } = await fixture(t);
  const initial = await store.writeJSON('admin/race.json', { winner: null });
  const moduleURL = new URL('../src/local-store.mjs', import.meta.url).href;
  const code = `import { createLocalStore } from ${JSON.stringify(moduleURL)};
    const [root, etag, contender] = process.argv.slice(1);
    const store = await createLocalStore({ root });
    try {
      await store.writeJSON('admin/race.json', { winner: contender }, { ifMatch: etag });
      process.stdout.write('won');
    } catch (error) {
      if (error.name !== 'CloudConflictError') throw error;
      process.stdout.write('conflict');
    } finally { await store.close(); }`;
  const results = await Promise.all(['first', 'second', 'third'].map(contender =>
    execute(process.execPath, ['--input-type=module', '-e', code, root, initial.etag, contender])));
  assert.equal(results.filter(result => result.stdout === 'won').length, 1);
  assert.equal(results.filter(result => result.stdout === 'conflict').length, 2);
  const winningIndex = results.findIndex(result => result.stdout === 'won');
  assert.equal((await store.readJSON('admin/race.json')).value.winner, ['first', 'second', 'third'][winningIndex]);
});

test('snapshots stream to durable immutable files and retain pinned versions after publication', async t => {
  const { directory, root, store, openStore } = await fixture(t);
  const bytes = Buffer.from('snapshot contents '.repeat(100_000));
  const source = path.join(directory, 'staged.sqlite');
  await writeFile(source, bytes);
  const first = manifest(bytes);
  assert.equal(await store.getSnapshot(version), null);
  await assert.rejects(store.putVersion(first), /missing/);
  const uploads = await Promise.all([
    store.putSnapshot(version, source, first.snapshot.sha256),
    store.putSnapshot(version, source, first.snapshot.sha256),
  ]);
  assert.deepEqual(uploads[0], uploads[1]);
  assert.deepEqual(await store.putVersion(first), first);
  const initial = await store.writeJSON(STATE_KEY, { current: first });
  assert.deepEqual(await store.readCurrent(), first);
  await store.close();
  const reopened = await openStore();
  const snapshot = await reopened.getSnapshot(version);
  assert.equal(snapshot.statusCode, 200);
  assert.equal(snapshot.blob.size, bytes.length);
  assert.deepEqual(await consume(snapshot.stream), bytes);
  const sourceNext = path.join(directory, 'next.sqlite');
  const nextBytes = Buffer.from('next snapshot');
  await writeFile(sourceNext, nextBytes);
  const next = manifest(nextBytes, 'STAR', 'c'.repeat(64));
  await reopened.putSnapshot(next.version, sourceNext, next.snapshot.sha256);
  await reopened.putVersion(next);
  await reopened.writeJSON(STATE_KEY, { current: next }, { ifMatch: initial.etag });
  assert.equal((await reopened.readCurrent()).version, next.version);
  assert.deepEqual(await consume((await reopened.getSnapshot(version)).stream), bytes);
  const publishedDirectory = path.join(root, 'snapshots/gtfs/STAR/versions', version);
  assert.deepEqual(await readdir(publishedDirectory), [`${first.snapshot.sha256}.sqlite`]);
  assert.equal((await stat(path.join(publishedDirectory, `${first.snapshot.sha256}.sqlite`))).mode & 0o777, 0o600);
});

test('bad digest and bounded-size failures never publish partial snapshots', async t => {
  const { directory, root, store } = await fixture(t, { maxSnapshotBytes: 1024 });
  const source = path.join(directory, 'staged.sqlite');
  const bytes = Buffer.from('valid source');
  await writeFile(source, bytes);
  await assert.rejects(store.putSnapshot(version, source, '0'.repeat(64)), /integrity/);
  assert.deepEqual(await readdir(path.join(root, 'snapshots/gtfs/STAR/versions', version)), []);
  assert.equal(await store.getSnapshot(version, manifest(bytes)), null);
  await writeFile(source, Buffer.alloc(1025));
  await assert.rejects(store.putSnapshot(version, source, hash(Buffer.alloc(1025))), /size/);
  await writeFile(source, Buffer.alloc(0));
  await assert.rejects(store.putSnapshot(version, source, hash(Buffer.alloc(0))), /size/);
  assert.equal(await store.readVersion(version), null);
});

test('an existing corrupt snapshot is rejected rather than accepted as an upload retry', async t => {
  const { directory, root, store } = await fixture(t);
  const source = path.join(directory, 'staged.sqlite');
  const bytes = Buffer.from('original bytes');
  const digest = hash(bytes);
  await writeFile(source, bytes);
  await store.putSnapshot(version, source, digest);
  const destination = path.join(root, 'snapshots/gtfs/STAR/versions', version, `${digest}.sqlite`);
  await writeFile(destination, Buffer.from('corrupt! bytes'));
  await assert.rejects(store.putSnapshot(version, source, digest), /integrity/);
  assert.deepEqual(await readFile(destination), Buffer.from('corrupt! bytes'));
  assert.deepEqual(await readdir(path.dirname(destination)), [`${digest}.sqlite`]);
});

test('version metadata is create-only and validates network, digest and published byte size', async t => {
  const { directory, store } = await fixture(t);
  const source = path.join(directory, 'staged.sqlite');
  const bytes = Buffer.from('original bytes');
  const first = manifest(bytes);
  await writeFile(source, bytes);
  await store.putSnapshot(version, source, first.snapshot.sha256);
  await store.putVersion(first);
  assert.deepEqual(await store.putVersion({ ...first, generatedAt: '2026-10-07T12:00:00.000Z' }), first);
  await assert.rejects(store.putVersion({ ...first, networkId: 'TBM' }), /manifest/);
  await assert.rejects(store.getSnapshot(version, { ...first, version: 'c'.repeat(64) }), /identity/);
  await assert.rejects(store.getSnapshot(version, { ...first, snapshot: { ...first.snapshot, bytes: bytes.length + 1 } }), /integrity/);
  await assert.rejects(store.readVersion('../escape'), /version/);
});

test('untrusted keys and symlinked metadata, snapshot directories or source files are rejected', async t => {
  const { directory, root, store } = await fixture(t);
  for (const key of ['../outside', '/outside', 'admin//state.json', 'admin/./state.json', 'admin\\state.json', 'admin/%2e%2e']) {
    await assert.rejects(store.readJSON(key), /key/);
    await assert.rejects(store.writeJSON(key, {}), /key/);
  }
  await assert.rejects(createLocalStore({ root, prefix: '../evil/' }), /prefix/);
  await assert.rejects(createLocalStore({ root, prefix: 'gtfs//STAR/' }), /key/);
  await assert.rejects(createLocalStore({ root, networkId: '../STAR' }), /identity/);
  await assert.rejects(createLocalStore({ root: 'relative' }), /Absolute/);
  await assert.rejects(store.writeJSON('large.json', 'a'.repeat(128 * 1024)), /limit/);
  const outside = path.join(directory, 'outside');
  await mkdir(outside);
  await symlink(outside, path.join(root, 'snapshots/gtfs'));
  const source = path.join(directory, 'staged.sqlite');
  const bytes = Buffer.from('source bytes');
  await writeFile(source, bytes);
  await assert.rejects(store.putSnapshot(version, source, hash(bytes)), /directory/);
  assert.deepEqual(await readdir(outside), []);
  const symbolicSource = path.join(directory, 'symlink.sqlite');
  await symlink(source, symbolicSource);
  await assert.rejects(store.putSnapshot(version, symbolicSource, hash(bytes)), error => error.code === 'ELOOP');
  const maliciousRoot = path.join(directory, 'malicious-root');
  await mkdir(maliciousRoot);
  await symlink(source, path.join(maliciousRoot, 'metadata.sqlite'));
  await assert.rejects(createLocalStore({ root: maliciousRoot }), /metadata/);
  assert.deepEqual(await readFile(source), bytes);
});

test('multi-document CAS publishes all namespaces together and rolls back stale or expired batches', async t => {
  const { openStore } = await fixture(t);
  const root = await openStore({ prefix: 'gtfs/' });
  const before = await root.writeJSON('admin/networks.json', { id: 'old' });
  const stale = [{ key: 'target/admin/state.json', value: { id: 'target' } }, { key: 'admin/networks.json', value: { id: 'new' }, ifMatch: 'wrong' }];
  await assert.rejects(root.writeJSONBatch(stale), CloudConflictError);
  assert.equal(await root.readJSON('target/admin/state.json'), null);
  const changes = [{ key: 'target/admin/state.json', value: { id: 'target' } }, { key: 'admin/networks.json', value: { id: 'new' }, ifMatch: before.etag }];
  await assert.rejects(root.writeJSONBatch(changes, { check: () => { throw new Error('expired'); } }), /expired/);
  assert.deepEqual(await root.readJSON('admin/networks.json'), before);
  assert.equal(await root.readJSON('target/admin/state.json'), null);
  await root.writeJSONBatch(changes);
  assert.deepEqual((await root.readJSON('target/admin/state.json')).value, { id: 'target' });
  assert.deepEqual((await root.readJSON('admin/networks.json')).value, { id: 'new' });
  await assert.rejects(root.writeJSONBatch([{ key: 'duplicate', value: {} }, { key: 'duplicate', value: {} }]), /Duplicate/);
});

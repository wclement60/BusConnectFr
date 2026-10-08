import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash, randomUUID } from 'node:crypto';
import { link, lstat, mkdir, mkdtemp, readFile, realpath, rename, rm, stat, symlink, unlink, utimes, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { createSnapshotMaterializer } from '../src/local-snapshot-materializer.mjs';
import { createLocalStore } from '../src/local-store.mjs';
import { createCloudReader } from '../src/cloud-read.mjs';

const digest = value => createHash('sha256').update(value).digest('hex');
const version = 'a'.repeat(64);
async function setup(t, options = {}) {
  const directory = await realpath(await mkdtemp(path.join(tmpdir(), 'gtfs-materializer-')));
  const cacheRoot = path.join(directory, 'cache');
  const sourceRoot = path.join(directory, 'store');
  await mkdir(cacheRoot); await mkdir(sourceRoot);
  const materializer = await createSnapshotMaterializer({ cacheRoot, sourceRoot, ...options });
  t.after(() => rm(directory, { recursive: true, force: true }));
  async function target(id = version) {
    const dir = path.join(cacheRoot, `gtfs-read-${process.pid}-${randomUUID()}`, 'versions');
    await mkdir(dir, { recursive: true });
    return path.join(dir, `${id}.sqlite`);
  }
  async function source(value = 'valid immutable SQLite bytes', id = version) {
    const file = path.join(sourceRoot, `${id}.sqlite`);
    await writeFile(file, value);
    return { file, manifest: { version: id, snapshot: { sha256: digest(value), bytes: Buffer.byteLength(value) } } };
  }
  return { directory, sourceRoot, cacheRoot, materializer, source, target };
}

test('first digest is reused across validation, controlled unlink and reader rematerialization', async t => {
  const { materializer, source, target } = await setup(t);
  const { file, manifest } = await source();
  const one = await target(), two = await target();
  const first = await materializer.materialize(file, manifest, one);
  assert.equal(first.linked, true);
  assert.equal((await stat(one)).ino, (await stat(file)).ino);
  await first.validate();
  assert.deepEqual(materializer.stats(), { hashChecks: 1, proofs: 1 });
  await first.release();
  await assert.rejects(stat(one), { code: 'ENOENT' });
  const second = await materializer.materialize(file, manifest, two);
  await second.validate(); await second.release(); await second.release();
  assert.deepEqual(materializer.stats(), { hashChecks: 1, proofs: 1 });
  assert.equal((await stat(file)).nlink, 1);
});

test('same-size corruption with restored mtime invalidates the proof and never reaches a warm query', async t => {
  const { materializer, source, target } = await setup(t);
  const { file, manifest } = await source('original');
  const linked = await materializer.materialize(file, manifest, await target());
  const before = await stat(file);
  await writeFile(file, 'corrupt!');
  await utimes(file, before.atime, before.mtime);
  await assert.rejects(linked.validate(), /integrity/);
  await linked.release();
  const next = await target();
  await assert.rejects(materializer.materialize(file, manifest, next), /integrity/);
  await assert.rejects(stat(next), { code: 'ENOENT' });
  assert.equal(materializer.stats().proofs, 0);
});

test('external hardlinks require revalidation, but a controlled release keeps subsequent reads warm', async t => {
  const { materializer, source, target, directory } = await setup(t);
  const { file, manifest } = await source();
  const linked = await materializer.materialize(file, manifest, await target());
  const external = path.join(directory, 'external.sqlite');
  await link(file, external);
  await linked.validate();
  assert.equal(materializer.stats().hashChecks, 2);
  await unlink(external);
  await linked.validate();
  assert.equal(materializer.stats().hashChecks, 3);
  await linked.release();
  await (await materializer.materialize(file, manifest, await target())).release();
  assert.equal(materializer.stats().hashChecks, 3);
});

test('replaced inode, restarted store and bounded memo eviction cannot inherit old verification', async t => {
  const { materializer, source, target, sourceRoot, cacheRoot } = await setup(t);
  const { file, manifest } = await source();
  const first = await materializer.materialize(file, manifest, await target());
  await first.release();
  await rename(file, `${file}.old`);
  await writeFile(file, await readFile(`${file}.old`));
  await (await materializer.materialize(file, manifest, await target())).release();
  assert.equal(materializer.stats().hashChecks, 2);
  for (let i = 0; i < 9; i++) {
    const id = i.toString(16).repeat(64);
    const row = await source(`snapshot ${i}`, id);
    await (await materializer.materialize(row.file, row.manifest, await target(id))).release();
  }
  assert.equal(materializer.stats().proofs, 8);
  await (await materializer.materialize(file, manifest, await target())).release();
  assert.equal(materializer.stats().hashChecks, 12);
  const restarted = await createSnapshotMaterializer({ sourceRoot, cacheRoot });
  await (await restarted.materialize(file, manifest, await target())).release();
  assert.equal(restarted.stats().hashChecks, 1);
});

test('targets are confined, create-only, and cannot traverse symbolic links in either tree', async t => {
  const { materializer, source, target, directory, sourceRoot, cacheRoot } = await setup(t);
  const { file, manifest } = await source();
  const outside = path.join(directory, 'outside.sqlite');
  await assert.rejects(materializer.materialize(file, manifest, outside), /target/);
  const occupied = await target();
  await writeFile(occupied, 'keep');
  await assert.rejects(materializer.materialize(file, manifest, occupied), { code: 'EEXIST' });
  assert.equal(await readFile(occupied, 'utf8'), 'keep');
  const symbolic = await target();
  await symlink(file, symbolic);
  await assert.rejects(materializer.materialize(file, manifest, symbolic), { code: 'EEXIST' });
  const sourceLink = path.join(sourceRoot, 'link.sqlite');
  await symlink(file, sourceLink);
  await assert.rejects(materializer.materialize(sourceLink, manifest, await target()), { code: 'ELOOP' });
  const dirTarget = await target();
  await rm(path.dirname(dirTarget), { recursive: true });
  await symlink(sourceRoot, path.dirname(dirTarget));
  await assert.rejects(materializer.materialize(file, manifest, dirTarget), /directory/);
  const symbolicParent = path.join(sourceRoot, 'redirect');
  await symlink(sourceRoot, symbolicParent);
  await assert.rejects(materializer.materialize(path.join(symbolicParent, path.basename(file)), manifest, await target()), /directory/);
  await assert.rejects(createSnapshotMaterializer({ sourceRoot, cacheRoot: `${cacheRoot}/../cache` }), /root/);
});

test('a source swap between digest and link fails final inode verification and cleans the target', async t => {
  const state = await setup(t, { linkFile: async (source, target) => {
    const original = await readFile(source);
    await rename(source, `${source}.old`);
    await writeFile(source, original);
    await link(source, target);
  } });
  const { file, manifest } = await state.source();
  const target = await state.target();
  await assert.rejects(state.materializer.materialize(file, manifest, target), /integrity/);
  await assert.rejects(stat(target), { code: 'ENOENT' });
  assert.equal(state.materializer.stats().proofs, 0);
});

test('unsupported hardlinks return the streaming fallback, while cancellation and missing sources fail safely', async t => {
  const { materializer, source, target } = await setup(t, { linkFile: async () => { throw Object.assign(new Error('unsupported'), { code: 'EXDEV' }); } });
  const { file, manifest } = await source();
  const destination = await target();
  assert.equal(await materializer.materialize(file, manifest, destination), null);
  await assert.rejects(stat(destination), { code: 'ENOENT' });
  const abort = new AbortController(); abort.abort(new Error('cancelled'));
  await assert.rejects(materializer.materialize(file, manifest, destination, { signal: abort.signal }), /cancelled/);
  await unlink(file);
  await assert.rejects(materializer.materialize(file, manifest, destination), { code: 'ENOENT' });
});

async function sqliteStore(t) {
  const { directory, sourceRoot: root, cacheRoot } = await setup(t);
  const store = await createLocalStore({ root, networkId: 'IDFM', allowSnapshotHardlinks: true, snapshotCacheRoot: cacheRoot });
  const records = [];
  for (const id of ['a'.repeat(64), 'b'.repeat(64)]) {
    const file = path.join(directory, `${id}.sqlite`);
    const inside = { schemaVersion: 1, networkId: 'IDFM', version: id, sourceSha256: 'c'.repeat(64), timezone: 'Europe/Paris', counts: { trips: 1 } };
    const db = new DatabaseSync(file);
    db.exec('CREATE TABLE metadata(key TEXT PRIMARY KEY,value TEXT)');
    db.prepare('INSERT INTO metadata VALUES(?,?)').run('manifest', JSON.stringify(inside));
    db.close();
    const bytes = await readFile(file);
    const manifest = { ...inside, snapshot: { bytes: bytes.length, sha256: digest(bytes) } };
    await store.putSnapshot(id, file, manifest.snapshot.sha256); await store.putVersion(manifest);
    records.push(manifest);
  }
  t.after(() => store.close());
  return { directory, root, cacheRoot, store, records };
}

test('reader alternates pinned SQLite versions with zero extra physical bytes and preserves identity validation', async t => {
  const { root, cacheRoot, store, records } = await sqliteStore(t);
  let queries = 0;
  const reader = createCloudReader({ store: { ...store, getSnapshot() { throw new Error('No streaming expected'); } }, networkId: 'IDFM', cacheRoot,
    executeQuery: async ({ dataDir }, url) => {
      const id = new URL(url).searchParams.get('version');
      const file = path.join(dataDir, 'versions', `${id}.sqlite`);
      assert.equal((await stat(file)).ino, (await stat(path.join(root, 'snapshots/gtfs/IDFM/versions', id, `${records.find(r => r.version === id).snapshot.sha256}.sqlite`))).ino);
      queries++; return { version: id };
    } });
  t.after(() => reader.close());
  for (const manifest of [records[0], records[1], records[0]]) {
    assert.equal((await reader.query(`/v1/networks/IDFM/routes?version=${manifest.version}`)).version, manifest.version);
    assert.equal(reader.cachedSnapshotState().bytes, 0);
  }
  assert.equal(queries, 3);
  const source = path.join(root, 'snapshots/gtfs/IDFM/versions', records[0].version, `${records[0].snapshot.sha256}.sqlite`);
  const before = await stat(source);
  const bytes = await readFile(source); bytes[bytes.length - 1] ^= 1;
  await writeFile(source, bytes); await utimes(source, before.atime, before.mtime);
  await assert.rejects(reader.query(`/v1/networks/IDFM/routes?version=${records[0].version}`), { code: 'data_unavailable' });
  assert.equal(queries, 3, 'corruption is rejected before the query executor');
  await reader.close();
  assert.equal(reader.cachedSnapshotState().bytes, 0);
});

test('reader keeps copy/hash fallback disk accounting and rejects mismatched embedded identities', async t => {
  const { cacheRoot, store, records } = await sqliteStore(t);
  const disabled = await createLocalStore({ root: path.join(cacheRoot, 'disabled') });
  t.after(() => disabled.close());
  assert.equal(disabled.materializeVerifiedSnapshot, undefined);
  const reader = createCloudReader({ store: { ...store, materializeVerifiedSnapshot: async () => null }, networkId: 'IDFM', cacheRoot,
    executeQuery: async () => ({ ok: true }) });
  t.after(() => reader.close());
  await reader.query(`/v1/networks/IDFM/routes?version=${records[0].version}`);
  assert.equal(reader.cachedSnapshotState().bytes, records[0].snapshot.bytes);
  const wrong = { ...records[0], version: 'd'.repeat(64) };
  const source = await store.getSnapshot(records[0].version, records[0]);
  const pieces = [];
  for await (const chunk of source.stream) pieces.push(chunk);
  const file = path.join(cacheRoot, 'wrong-identity.sqlite');
  await writeFile(file, Buffer.concat(pieces));
  await store.putSnapshot(wrong.version, file, wrong.snapshot.sha256);
  await store.putVersion(wrong);
  const wrongReader = createCloudReader({ networkId: 'IDFM', cacheRoot, store,
    executeQuery: async () => { throw new Error('must not execute'); } });
  t.after(() => wrongReader.close());
  await assert.rejects(wrongReader.query(`/v1/networks/IDFM/routes?version=${wrong.version}`), { code: 'snapshot_integrity' });
});

test('cancellation after linking cleans its target and a new materialization can retry', async t => {
  const controller = new AbortController();
  let cancel = true;
  const { materializer, source, target } = await setup(t, { linkFile: async (source, destination) => {
    await link(source, destination);
    if (cancel) controller.abort(new Error('cancelled after link'));
  } });
  const { file, manifest } = await source();
  const destination = await target();
  await assert.rejects(materializer.materialize(file, manifest, destination, { signal: controller.signal }), /cancelled/);
  await assert.rejects(stat(destination), { code: 'ENOENT' });
  assert.equal((await stat(file)).nlink, 1);
  assert.equal(materializer.stats().proofs, 0);
  cancel = false;
  await (await materializer.materialize(file, manifest, destination)).release();
});

test('concurrent owned readers share a verified inode and pruning the source fails closed', async t => {
  const { materializer, source, target } = await setup(t);
  const { file, manifest } = await source();
  const destinations = await Promise.all([target(), target()]);
  const readers = await Promise.all(destinations.map(destination => materializer.materialize(file, manifest, destination)));
  assert.equal(materializer.stats().hashChecks, 1);
  await readers[0].release();
  await readers[1].validate();
  assert.equal(materializer.stats().hashChecks, 1);
  await unlink(file);
  await assert.rejects(readers[1].validate(), { code: 'ENOENT' });
  await readers[1].release();
  assert.equal(materializer.stats().proofs, 0);
});

test('preverification coalesces per source, bounds outstanding jobs, and prepares without creating cache files', async t => {
  const { materializer, source, target, cacheRoot } = await setup(t);
  const row = await source();
  const first = materializer.prepare(row.file, row.manifest);
  const same = materializer.prepare(row.file, row.manifest);
  assert.equal(first, same);
  await Promise.all([first, same]);
  assert.equal(materializer.stats().hashChecks, 1);
  assert.deepEqual(await import('node:fs/promises').then(fs => fs.readdir(cacheRoot)), []);
  await (await materializer.materialize(row.file, row.manifest, await target())).release();
  assert.equal(materializer.stats().hashChecks, 1, 'prepared proof is reused by materialization');
  const rows = await Promise.all(Array.from({ length: 9 }, (_, index) => source(`candidate ${index}`, index.toString(16).repeat(64))));
  const work = rows.map(row => materializer.prepare(row.file, row.manifest));
  const results = await Promise.allSettled(work);
  assert.equal(results.filter(result => result.status === 'fulfilled').length, 8);
  assert.equal(results.filter(result => result.status === 'rejected').length, 1);
  await materializer.prepare(rows[8].file, rows[8].manifest);
  assert.equal(materializer.stats().proofs, 8);
  await materializer.close();
  assert.equal(materializer.stats().proofs, 0);
  await assert.rejects(materializer.prepare(row.file, row.manifest), { name: 'AbortError' });
});

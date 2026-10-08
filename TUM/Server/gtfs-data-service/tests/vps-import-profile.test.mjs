import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { tmpdir } from 'node:os';
import { DatabaseSync } from 'node:sqlite';
import { createHash } from 'node:crypto';
import { DEFAULT_VPS_IMPORT_LIMITS, IDFM_VPS_IMPORT_LIMITS, createVpsImportPolicy, checkedVpsImportLimits } from '../src/vps-import-limits.mjs';
import { importIdfmIsolated } from '../scripts/import-idfm-isolated.mjs';
import { snapshotVersion } from '../src/importer.mjs';
import { compileCloudSnapshot } from '../src/cloud-admin.mjs';

test('IDFM larger limits are opt-in, exact-identity scoped and bounded without increasing the heap', () => {
  const normal = createVpsImportPolicy(), large = createVpsImportPolicy({ idfmImportProfile: 'large-v1' });
  assert.deepEqual(normal.forNetwork('IDFM'), DEFAULT_VPS_IMPORT_LIMITS);
  assert.deepEqual(large.forNetwork('IDFM'), IDFM_VPS_IMPORT_LIMITS);
  for (const id of ['STAR', 'tbm', 'idfm', 'OTHER']) assert.deepEqual(large.forNetwork(id), normal.forNetwork(id));
  assert.equal(large.maxSnapshotBytes, 3 * 1024 ** 3);
  assert.ok(IDFM_VPS_IMPORT_LIMITS.maxSourceBytes > 149537316);
  assert.throws(() => createVpsImportPolicy({ idfmImportProfile: 'unbounded' }), /Unknown/);
  for (const field of Object.keys(IDFM_VPS_IMPORT_LIMITS)) {
    assert.throws(() => checkedVpsImportLimits({ ...IDFM_VPS_IMPORT_LIMITS, [field]: Infinity }), /Invalid/);
  }
  assert.throws(() => checkedVpsImportLimits({ ...IDFM_VPS_IMPORT_LIMITS, maxSourceBytes: 257 * 1024 ** 2 }), /Invalid/);
  assert.throws(() => checkedVpsImportLimits({ ...IDFM_VPS_IMPORT_LIMITS, leaseMs: 15 * 60_000 }), /timeout/);
});

test('only opted-in IDFM shortens retention and credits already materialized cache against the larger disk reserve', () => {
  const GiB = 1024 ** 3, DAY = 86_400_000;
  const options = { minimumFreeBytes: 8 * GiB, maxSnapshotCacheBytes: 4 * GiB };
  const normal = createVpsImportPolicy(), large = createVpsImportPolicy({ idfmImportProfile: 'large-v1' });
  assert.equal(normal.retentionMsForNetwork('IDFM'), 7 * DAY);
  assert.equal(large.retentionMsForNetwork('IDFM'), 2 * DAY);
  assert.deepEqual(large.diskSpaceForNetwork('IDFM', options), { minimumFreeBytes: 14 * GiB, maximumCacheCreditBytes: 4 * GiB });
  for (const id of ['STAR', 'tbm', 'idfm', 'OTHER']) {
    assert.equal(large.retentionMsForNetwork(id), 7 * DAY);
    assert.deepEqual(large.diskSpaceForNetwork(id, options), normal.diskSpaceForNetwork(id, options));
  }
  assert.deepEqual(normal.diskSpaceForNetwork('IDFM', options), { minimumFreeBytes: 8 * GiB, maximumCacheCreditBytes: 0 });
  assert.equal(large.diskSpaceForNetwork('IDFM', { ...options, minimumFreeBytes: 1 }).minimumFreeBytes, 14 * GiB,
    'a caller cannot undercut the three-snapshot + 1GiB + cache IDFM floor');
  assert.equal(large.diskSpaceForNetwork('IDFM', { ...options, minimumFreeBytes: 10 * GiB }).minimumFreeBytes, 16 * GiB,
    'an explicitly larger operator reserve remains respected');
});

test('the compiler passes source, expansion and SQLite caps through while keeping public-source checks', async t => {
  const root = await mkdtemp(path.join(tmpdir(), 'gtfs-profile-compiler-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const sentinel = new Error('stop before archive creation');
  await assert.rejects(compileCloudSnapshot({ ...IDFM_VPS_IMPORT_LIMITS, tempRoot: root,
    config: { networkId: 'IDFM', sourceUrl: 'https://example.test/gtfs.zip', agencyIds: [] },
    assertLease: async () => {}, store: { readVersion: async () => null },
    download: async (_url, _file, options) => {
      assert.equal(options.maxBytes, 256 * 1024 ** 2);
      assert.equal(options.timeoutMs, 300_000);
      assert.equal(options.publicOnly, true);
      return { sha256: 'a'.repeat(64) };
    },
    importer: async options => {
      assert.equal(options.maxUncompressedBytes, 3 * 1024 ** 3);
      assert.equal(options.maxDatabaseBytes, 3 * 1024 ** 3);
      throw sentinel;
    },
  }), error => error === sentinel);
  assert.deepEqual(await readdir(root), []);
});

test('isolated import stores only immutable artifacts in a new directory, never activation or a current pointer', async t => {
  const parent = await mkdtemp(path.join(tmpdir(), 'gtfs-isolated-profile-'));
  t.after(() => rm(parent, { recursive: true, force: true }));
  const directory = path.join(parent, 'new-run'), progress = [], stages = [], disk = [];
  const config = { networkId: 'IDFM', sourceUrl: 'https://example.test/gtfs.zip', agencyIds: [] };
  const bytes = Buffer.from('small fixture, no complete regional feed downloaded');
  const sourceSha256 = 'b'.repeat(64), version = snapshotVersion({ ...config, sourceSha256 });
  const manifest = { schemaVersion: 1, networkId: 'IDFM', sourceSha256, version,
    generatedAt: '2026-10-07T10:00:00Z', timezone: 'Europe/Paris', serviceStart: '20261001', serviceEnd: '20261101', counts: { agency: 63, routes: 2026 },
    snapshot: { bytes: bytes.length, sha256: createHash('sha256').update(bytes).digest('hex') } };
  let closed = false;
  const report = await importIdfmIsolated({ directory, config, onProgress: value => progress.push(value), onStage: stage => stages.push(stage),
    checkDisk: async options => disk.push(options), workerFactory: options => {
      assert.equal(options.maxSourceBytes, IDFM_VPS_IMPORT_LIMITS.maxSourceBytes);
      assert.equal(options.timeoutMs, IDFM_VPS_IMPORT_LIMITS.timeoutMs);
      const worker = async args => {
        assert.equal(args.current, null);
        await args.assertLease();
        await args.onProgress({ stage: 'download', completedBytes: 1, totalBytes: 1 });
        await args.onStage('validate');
        const file = path.join(directory, 'fixture.sqlite');
        await writeFile(file, bytes);
        await args.store.putSnapshot(version, file, manifest.snapshot.sha256);
        await rm(file);
        return args.store.putVersion(manifest);
      };
      worker.close = async () => { closed = true; };
      return worker;
    } });
  assert.equal(closed, true);
  assert.equal(report.published, false);
  assert.equal(report.version, version);
  assert.equal(disk[0].minimumFreeBytes, 10 * 1024 ** 3);
  assert.equal(progress.length, 1);
  assert.deepEqual(stages, ['validate'], 'isolated CLI receives the validation boundary before synchronous indexing');
  assert.deepEqual(JSON.parse(await readFile(path.join(directory, 'report.json'), 'utf8')), report);
  const db = new DatabaseSync(path.join(directory, 'store/metadata.sqlite'), { readOnly: true });
  try { assert.deepEqual(db.prepare('SELECT key FROM documents').all().map(row => row.key), [`gtfs/IDFM/versions/${version}.json`]); }
  finally { db.close(); }
  await assert.rejects(importIdfmIsolated({ directory, config, checkDisk: async () => {} }), { code: 'EEXIST' });
  await assert.rejects(importIdfmIsolated({ directory: path.join(parent, 'inside'), config, productionRoot: parent }), /outside/);
});

test('disk refusal and pre-abort never create an isolated directory or start a worker', async t => {
  const parent = await mkdtemp(path.join(tmpdir(), 'gtfs-isolated-refusal-'));
  t.after(() => rm(parent, { recursive: true, force: true }));
  const options = { directory: path.join(parent, 'new-run'),
    config: { networkId: 'IDFM', sourceUrl: 'https://example.test/gtfs.zip' },
    workerFactory: () => { throw new Error('must not start'); },
    checkDisk: async () => { throw Object.assign(new Error('disk'), { code: 'ENOSPC' }); } };
  await assert.rejects(importIdfmIsolated(options), { code: 'ENOSPC' });
  await assert.rejects(importIdfmIsolated({ ...options, signal: AbortSignal.abort() }), { name: 'AbortError' });
  assert.deepEqual(await readdir(parent), []);
});

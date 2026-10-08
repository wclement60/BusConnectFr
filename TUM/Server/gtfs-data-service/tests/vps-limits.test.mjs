import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, writeFile, rm, readdir } from 'node:fs/promises';
import path from 'node:path';
import { tmpdir } from 'node:os';
import { createLocalStore } from '../src/local-store.mjs';
import { MAX_SNAPSHOT_BYTES, validateCloudManifest } from '../src/cloud-store.mjs';
import { createCloudRuntime } from '../src/cloud-networks.mjs';
import { compileCloudSnapshot } from '../src/cloud-admin.mjs';
import { createCloudReader } from '../src/cloud-read.mjs';
import { STAR_SOURCE } from '../src/network-registry.mjs';

const gib = 1024 ** 3;
const manifest = { schemaVersion: 1, networkId: 'STAR', version: 'a'.repeat(64), sourceSha256: 'b'.repeat(64),
  snapshot: { bytes: 550264832, sha256: 'c'.repeat(64) }, sourceUrl: STAR_SOURCE, agencyIds: [],
  generatedAt: '2026-10-06T00:00:00.000Z', timezone: 'Europe/Paris', counts: { stops: 1 },
  serviceStart: '20261001', serviceEnd: '20261031' };

test('VPS publication, persisted status, catalogue and pinned manifest share the larger limit', async t => {
  const root = await mkdtemp(path.join(tmpdir(), 'gtfs-vps-limits-'));
  const rootStore = await createLocalStore({ root, prefix: 'gtfs/', maxSnapshotBytes: gib });
  const networkStore = await createLocalStore({ root, maxSnapshotBytes: gib });
  const runtime = await createCloudRuntime({ rootStore, storeForNetwork: () => networkStore,
    maxSnapshotBytes: gib, snapshotSizeCeiling: gib, maxSnapshotCacheBytes: 4 * gib,
    snapshotCacheCeiling: 4 * gib, sharedResponseCache: null, logger: () => {}, worker: async () => manifest });
  t.after(async () => { await runtime.close(); await networkStore.close(); await rootStore.close(); await rm(root, { recursive: true, force: true }); });
  await (await runtime.manager.startImport('STAR')).run();
  assert.equal((await runtime.manager.getStatus('STAR')).lastJob.status, 'succeeded');
  assert.equal((await runtime.query('/v1/networks')).limits.maxSnapshotBytes, gib);
  assert.equal((await runtime.query(`/v1/networks/STAR/manifest?version=${manifest.version}`)).snapshot.bytes, manifest.snapshot.bytes);
  assert.throws(() => validateCloudManifest(manifest), /Invalid cloud snapshot/);
  assert.equal(validateCloudManifest(manifest, 'STAR', gib), manifest);
  const store = { readCurrent() {}, readVersion() {}, getSnapshot() {} };
  assert.throws(() => createCloudReader({ store, maxSnapshotBytes: gib }), /limits/);
  const reader = createCloudReader({ store, maxSnapshotBytes: gib, snapshotSizeCeiling: gib });
  await reader.close();
  assert.equal(MAX_SNAPSHOT_BYTES, 300 * 1024 ** 2, 'Vercel defaults remain unchanged');
});

test('VPS compiler uses disk temporary storage and its configured cap; failures leave no staging', async t => {
  const root = await mkdtemp(path.join(tmpdir(), 'gtfs-vps-compile-limit-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const passed = [];
  const opts = { tempRoot: root, sqliteTempStore: 'FILE', current: null,
    config: { networkId: 'STAR', sourceUrl: STAR_SOURCE, agencyIds: [] }, assertLease: async () => {},
    download: async () => ({ sha256: manifest.sourceSha256 }),
    importer: async args => {
      passed.push({ cap: args.maxDatabaseBytes, tempStore: args.sqliteTempStore });
      assert.ok(args.dataDir.startsWith(root + path.sep));
      await mkdir(path.join(args.dataDir, 'versions'), { recursive: true });
      await writeFile(path.join(args.dataDir, 'versions', `${manifest.version}.sqlite`), Buffer.alloc(5000));
      return { ...manifest, snapshot: undefined };
    },
    store: { readVersion: async () => null, putSnapshot: async () => {}, putVersion: async value => value } };
  assert.equal((await compileCloudSnapshot({ ...opts, maxSnapshotBytes: 10000 })).snapshot.bytes, 5000);
  await assert.rejects(compileCloudSnapshot({ ...opts, maxSnapshotBytes: 4096 }), { code: 'snapshot_too_large' });
  assert.deepEqual(passed, [{ cap: 10000, tempStore: 'FILE' }, { cap: 4096, tempStore: 'FILE' }]);
  assert.deepEqual(await readdir(root), []);
});

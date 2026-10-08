import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtemp, readFile, readdir, rm, stat } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { Readable } from 'node:stream';
import { createCloudRuntime } from '../src/cloud-networks.mjs';
import { createCloudStore, CloudConflictError, STATE_KEY } from '../src/cloud-store.mjs';
import { createNetworkRegistry, configFingerprint } from '../src/network-registry.mjs';
import { importGtfs } from '../src/importer.mjs';

function documentStore() {
  const documents = new Map(); let sequence = 0;
  return { reads: 0, fail: false,
    async readJSON(key) {
      this.reads++;
      if (this.fail) throw new Error('Storage unavailable');
      return structuredClone(documents.get(key) ?? null);
    },
    async writeJSON(key, value, { ifMatch = null } = {}) {
      if ((documents.get(key)?.etag ?? null) !== ifMatch) throw new CloudConflictError();
      const next = { value: structuredClone(value), etag: String(++sequence) };
      documents.set(key, next); return structuredClone(next);
    },
  };
}

async function setup(t, options = {}) {
  const directory = await mkdtemp(path.join(tmpdir(), 'gtfs-runtime-cache-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  const rootStore = documentStore(), stores = new Map(), records = new Map(), downloads = [];
  const storeForNetwork = async id => {
    if (!stores.has(id)) {
      const store = documentStore();
      Object.assign(store, { versionReads: 0, currentReads: 0,
        async readCurrent() { this.currentReads++; return (await this.readJSON(STATE_KEY))?.value.current ?? null; },
        async readVersion(version) { this.versionReads++; return records.get(`${id}:${version}`)?.manifest ?? null; },
        async getSnapshot(version, knownManifest) {
          downloads.push(id);
          assert.equal(knownManifest.version, version, 'checked manifest is reused, not fetched again');
          if (this.beforeDownload) await this.beforeDownload();
          const row = records.get(`${id}:${version}`);
          return { stream: Readable.from([row.bytes]), blob: { size: row.bytes.length } };
        },
      });
      stores.set(id, store);
    }
    return stores.get(id);
  };
  const registry = createNetworkRegistry({ store: rootStore, storeForNetwork,
    resolveSource: async value => ({ url: new URL(value) }), environment: 'production' });
  await registry.save({ networkId: 'SECOND', name: 'Second', sourceUrl: 'https://feed.example/second.zip', agencyIds: [] });
  const versions = {};
  for (const [id, title] of [['STAR', 'Original'], ['STAR', 'Updated'], ['SECOND', 'Second']]) {
    const config = await registry.get(id), zipPath = path.join(directory, `${id}-${title}.zip`);
    const files = {
      'agency.txt': 'agency_id,agency_name,agency_url,agency_timezone\nA,Agency,https://example.test,Europe/Paris\n',
      'routes.txt': `route_id,agency_id,route_type,route_long_name\nR,A,3,${title}\n`,
      'stops.txt': 'stop_id,stop_name,stop_lat,stop_lon\nS,Start,48,-1\nE,End,49,-2\n',
      'trips.txt': 'trip_id,route_id,service_id\nSHARED,R,DAY\n',
      'stop_times.txt': 'trip_id,stop_id,arrival_time,departure_time,stop_sequence\nSHARED,S,08:00:00,08:00:00,0\nSHARED,E,08:10:00,08:10:00,1\n',
      'calendar_dates.txt': 'service_id,date,exception_type\nDAY,20261005,1\n',
    };
    execFileSync('python3', ['-c', 'import json,sys,zipfile\nwith zipfile.ZipFile(sys.argv[1],"w",zipfile.ZIP_DEFLATED) as z:\n for name,body in json.load(sys.stdin).items(): z.writestr(name,body)', zipPath], { input: JSON.stringify(files) });
    const dataDir = path.join(directory, `${id}-${title}`);
    const imported = await importGtfs({ zipPath, dataDir, networkId: id, sourceUrl: config.sourceUrl });
    const bytes = await readFile(path.join(dataDir, 'versions', `${imported.version}.sqlite`));
    const manifest = { ...imported, snapshot: { bytes: bytes.length, sha256: createHash('sha256').update(bytes).digest('hex') } };
    delete manifest.unchanged;
    records.set(`${id}:${manifest.version}`, { manifest, bytes }); versions[title] = manifest;
  }
  async function publish(id, manifest) {
    const store = await storeForNetwork(id), previous = await store.readJSON(STATE_KEY), config = await registry.get(id);
    await store.writeJSON(STATE_KEY, { schemaVersion: 1, networkId: id, current: manifest,
      importConfigFingerprint: configFingerprint(config), lease: null, jobs: [],
      schedule: { enabled: false, intervalMinutes: 360, nextRunAt: null } }, { ifMatch: previous?.etag ?? null });
  }
  await publish('STAR', versions.Original); await publish('SECOND', versions.Second);
  const secondConfig = await registry.get('SECOND');
  const editable = config => ({ name: config.name, sourceUrl: config.sourceUrl, agencyIds: config.agencyIds, enabled: config.enabled });
  await registry.save({ ...editable(secondConfig), enabled: true }, 'SECOND');
  const cacheRoot = path.join(directory, 'snapshots');
  const runtimeOptions = { rootStore, registry, storeForNetwork, cacheRoot, sharedResponseCache: null, ...options };
  const runtime = await createCloudRuntime(runtimeOptions);
  t.after(() => runtime.close());
  const resetReads = () => { rootStore.reads = 0; for (const store of stores.values()) store.reads = store.versionReads = store.currentReads = 0; };
  const readCount = () => rootStore.reads + [...stores.values()].reduce((n, store) => n + store.reads + store.versionReads, 0);
  resetReads();
  return { directory, cacheRoot, runtime, runtimeOptions, registry, rootStore, stores, versions, downloads,
    publish, editable, resetReads, readCount };
}

test('current and pinned warm queries use exactly two authoritative metadata reads and no extra manifest/download', async t => {
  const f = await setup(t);
  const first = await f.runtime.query('/v1/networks/STAR/routes');
  assert.equal(f.readCount(), 2, 'cold request: registry + publication state, without duplicate reads');
  f.resetReads();
  first.items[0].route_long_name = 'Caller mutation';
  const pinned = await f.runtime.query(`/v1/networks/STAR/routes?version=${f.versions.Original.version}`);
  assert.equal(pinned.items[0].route_long_name, 'Original');
  assert.equal(f.readCount(), 2, 'cache hit still checks authoritative activation/publication');
  assert.deepEqual(f.downloads, ['STAR']);
  assert.equal(f.stores.get('STAR').versionReads, 0);
  assert.equal(f.stores.get('STAR').currentReads, 0);
  assert.equal(f.runtime.cacheStats().localHits, 1);
});

test('regional shared responses serve another runtime without downloading SQLite and remain gated', async t => {
  const data = new Map(), shared = { async get(key) { return structuredClone(data.get(key)); },
    async set(key, value) { data.set(key, structuredClone(value)); } };
  const f = await setup(t, { sharedResponseCache: shared });
  await f.runtime.query('/v1/networks/STAR/routes');
  const second = await createCloudRuntime(f.runtimeOptions); t.after(() => second.close());
  f.resetReads();
  assert.equal((await second.query('/v1/networks/STAR/routes')).items[0].route_long_name, 'Original');
  assert.equal(f.readCount(), 2); assert.equal(second.cacheStats().sharedHits, 1);
  assert.equal(second.cacheStats().snapshots, 0); assert.deepEqual(f.downloads, ['STAR']);
  const config = await f.registry.get('STAR');
  await f.registry.save({ ...f.editable(config), enabled: false }, 'STAR');
  await assert.rejects(second.query('/v1/networks/STAR/routes'), error => error.status === 503);
  await assert.rejects(f.runtime.query(`/v1/networks/STAR/routes?version=${f.versions.Original.version}`), error => error.status === 503);
});

test('publication switches keep old pinned responses isolated; source/config changes and storage failures fail closed', async t => {
  const f = await setup(t);
  await f.runtime.query('/v1/networks/STAR/routes');
  await f.publish('STAR', f.versions.Updated);
  assert.equal((await f.runtime.query('/v1/networks/STAR/routes')).items[0].route_long_name, 'Updated');
  f.resetReads();
  const old = await f.runtime.query(`/v1/networks/STAR/routes?version=${f.versions.Original.version}`);
  assert.equal(old.items[0].route_long_name, 'Original'); assert.equal(f.readCount(), 2);
  f.rootStore.fail = true;
  await assert.rejects(f.runtime.query('/v1/networks/STAR/routes'), /Storage unavailable/);
  f.rootStore.fail = false; f.stores.get('STAR').fail = true;
  await assert.rejects(f.runtime.query('/v1/networks/STAR/routes'), /Storage unavailable/);
  f.stores.get('STAR').fail = false;
  const config = await f.registry.get('STAR');
  await f.registry.save({ ...f.editable(config), sourceUrl: 'https://feed.example/changed.zip' }, 'STAR');
  await assert.rejects(f.runtime.query(`/v1/networks/STAR/routes?version=${old.version}`), error => error.status === 503);
});

test('warm SQLite pool retains several networks; LRU eviction respects byte budget before the next download', async t => {
  const f = await setup(t);
  assert.equal(f.runtime.cachedSnapshotState().bytes, 0);
  for (const id of ['STAR', 'SECOND']) await f.runtime.query(`/v1/networks/${id}/routes`);
  for (const id of ['STAR', 'SECOND']) await f.runtime.query(`/v1/networks/${id}/trip?trip_id=SHARED`);
  assert.deepEqual(f.downloads, ['STAR', 'SECOND'], 'different uncached queries reuse both files');
  assert.equal(f.runtime.cacheStats().snapshots, 2);
  assert.equal(f.runtime.cachedSnapshotState().bytes, f.versions.Original.snapshot.bytes + f.versions.Second.snapshot.bytes);
  const singleBudget = Math.max(f.versions.Original.snapshot.bytes, f.versions.Second.snapshot.bytes);
  const small = await createCloudRuntime({ ...f.runtimeOptions, maxSnapshotCacheBytes: singleBudget });
  t.after(() => small.close()); f.downloads.length = 0;
  let previousRevision = small.cachedSnapshotState().revision;
  for (const [id, resource] of [['STAR', 'routes'], ['SECOND', 'routes'], ['STAR', 'trip?trip_id=SHARED']]) {
    await small.query(`/v1/networks/${id}/${resource}`);
    assert.ok(small.cacheStats().snapshotBytes <= singleBudget);
    const state = small.cachedSnapshotState();
    assert.equal(state.bytes, small.cacheStats().snapshotBytes);
    assert.notEqual(state.revision, previousRevision, 'a replaced reader changes generation even if bytes match');
    previousRevision = state.revision;
  }
  assert.deepEqual(f.downloads, ['STAR', 'SECOND', 'STAR']);
  assert.equal(small.cacheStats().snapshots, 1); assert.equal(small.cacheStats().snapshotEvictions, 2);
  await f.runtime.close();
  assert.equal(f.runtime.cachedSnapshotState().bytes, 0);
  const directories = await readdir(f.cacheRoot);
  assert.equal(directories.length, 1, 'evicted and closed readers removed all their temporary files');
  const files = await readdir(path.join(f.cacheRoot, directories[0], 'versions'));
  const sizes = await Promise.all(files.filter(name => name.endsWith('.sqlite')).map(name => stat(path.join(f.cacheRoot, directories[0], 'versions', name))));
  assert.ok(sizes.reduce((n, item) => n + item.size, 0) <= singleBudget);
});

test('queued cold query rechecks activation after another network download, without materializing disabled data', async t => {
  const f = await setup(t); let release, started;
  const began = new Promise(resolve => { started = resolve; });
  const gate = new Promise(resolve => { release = resolve; });
  f.stores.get('STAR').beforeDownload = async () => { started(); await gate; };
  const first = f.runtime.query('/v1/networks/STAR/routes'); await began;
  assert.equal(f.runtime.cacheStats().snapshotBytes, f.versions.Original.snapshot.bytes);
  assert.equal(f.runtime.cachedSnapshotState().bytes, 0, 'an admitted reader without a complete file receives no disk credit');
  const queued = f.runtime.query('/v1/networks/SECOND/routes');
  // Wait for the second request's authoritative state read before disabling it.
  while (f.runtime.cacheStats().pending < 2) await new Promise(resolve => setImmediate(resolve));
  const config = await f.registry.get('SECOND');
  await f.registry.save({ ...f.editable(config), enabled: false }, 'SECOND');
  release(); await first;
  await assert.rejects(queued, error => error.status === 503);
  assert.deepEqual(f.downloads, ['STAR']);
});

test('snapshot download uses an already checked manifest; mutable and immutable Blob reads use appropriate cache semantics', async () => {
  const calls = [], version = 'a'.repeat(64), manifest = { schemaVersion: 1, networkId: 'STAR', version,
    sourceSha256: 'b'.repeat(64), snapshot: { bytes: 1024, sha256: 'c'.repeat(64) } };
  const sdk = { async get(key, options) {
    calls.push({ key, options });
    return { statusCode: 200, blob: { etag: 'etag' }, stream: Readable.from([JSON.stringify(manifest)]) };
  } };
  const store = await createCloudStore({ sdk });
  await store.readJSON(STATE_KEY); await store.readJSON('admin/networks.json', { immutable: true });
  await store.readVersion(version);
  assert.deepEqual(calls.map(call => call.options.useCache), [false, false, true]);
  calls.length = 0;
  const response = await store.getSnapshot(version, manifest); response.stream.destroy();
  assert.equal(calls.length, 1, 'only snapshot GET, no additional version manifest GET');
  assert.equal(calls[0].options.useCache, true);
  assert.match(calls[0].key, /\.sqlite$/);
  await assert.rejects(store.getSnapshot('d'.repeat(64), manifest), /identity mismatch/);
});

test('minute cron reuses one registry read across every configured network without caching admin state', async t => {
  const f = await setup(t);
  assert.equal(await f.runtime.manager.cron(), null);
  assert.equal(f.rootStore.reads, 1, 'one configuration read, not one repeated registry fetch per network');
  assert.equal(f.stores.get('STAR').reads, 1); assert.equal(f.stores.get('SECOND').reads, 1);
});

test('catalogue requires a fresh registry read but reuses publication summaries for at most 15 seconds across instances', async t => {
  let now = 0;
  const data = new Map(), shared = { async get(key) { return structuredClone(data.get(key)); },
    async set(key, value) { data.set(key, structuredClone(value)); } };
  const f = await setup(t, { now: () => now, sharedResponseCache: shared });
  const original = await f.runtime.query('/v1/networks');
  assert.equal(f.readCount(), 3, 'one registry and two network publication states on a miss');
  assert.equal(original.networks.length, 2);
  await f.publish('STAR', f.versions.Updated);
  now = 14_000;
  const second = await createCloudRuntime(f.runtimeOptions); t.after(() => second.close());
  f.resetReads();
  const cached = await second.query('/v1/networks');
  assert.equal(f.readCount(), 1, 'shared catalogue avoids N state reads, keeps fresh registry gate');
  assert.equal(cached.networks.find(row => row.networkId === 'STAR').version, f.versions.Original.version);
  now = 15_001; f.resetReads();
  const fresh = await second.query('/v1/networks');
  assert.equal(f.readCount(), 3, 'expiration is measured from original write, not shared-cache retrieval');
  assert.equal(fresh.networks.find(row => row.networkId === 'STAR').version, f.versions.Updated.version);
  f.rootStore.fail = true;
  await assert.rejects(second.query('/v1/networks'), /Storage unavailable/);
  f.rootStore.fail = false;
  now = 30_002; f.stores.get('STAR').fail = true;
  await assert.rejects(second.query('/v1/networks'), /Storage unavailable/, 'expired summary is not a stale fallback');
});

test('fresh config identity immediately bypasses cached catalogue on disable and source change', async t => {
  const f = await setup(t, { now: () => 0 });
  await f.runtime.query('/v1/networks');
  const second = await f.registry.get('SECOND');
  await f.registry.save({ ...f.editable(second), enabled: false }, 'SECOND');
  const disabled = await f.runtime.query('/v1/networks');
  assert.equal(disabled.networks.some(row => row.networkId === 'SECOND'), false);
  assert.equal(disabled.networkStatuses.find(row => row.networkId === 'SECOND').enabled, false);
  assert.ok(disabled.managedNetworkIds.includes('SECOND'), 'migration tombstone remains in every cached summary');
  const star = await f.registry.get('STAR');
  await f.registry.save({ ...f.editable(star), sourceUrl: 'https://feed.example/new.zip' }, 'STAR');
  const changed = await f.runtime.query('/v1/networks');
  assert.equal(changed.networks.length, 0);
  assert.equal(changed.networkStatuses.find(row => row.networkId === 'STAR').ready, false);
});

test('new import bounds use validated manifest metadata without SQLite and stay behind activation checks', async t => {
  const f = await setup(t);
  const bounds = await f.runtime.query(`/v1/networks/STAR/stop-bounds?version=${f.versions.Original.version}`);
  assert.deepEqual(bounds, { networkId: 'STAR', version: f.versions.Original.version,
    generatedAt: f.versions.Original.generatedAt, count: 2, minLat: 48, maxLat: 49,
    minLon: -2, maxLon: -1, centerLat: 48.5, centerLon: -1.5 });
  assert.equal(f.readCount(), 2); assert.deepEqual(f.downloads, []);
  assert.equal(f.runtime.cacheStats().snapshots, 0);
  const config = await f.registry.get('STAR');
  await f.registry.save({ ...f.editable(config), enabled: false }, 'STAR');
  await assert.rejects(f.runtime.query('/v1/networks/STAR/stop-bounds'), error => error.status === 503);
});

test('legacy or malformed bounds metadata falls back to verified SQLite; invalid parameters remain rejected', async t => {
  const f = await setup(t);
  const { stopBounds, ...legacy } = f.versions.Original;
  for (const bad of [undefined, { ...stopBounds, count: -1 }, { ...stopBounds, count: 1.5 },
    { ...stopBounds, count: 3 }, { ...stopBounds, minLat: -91 }, { ...stopBounds, maxLon: Infinity },
    { ...stopBounds, centerLat: NaN }, { ...stopBounds, centerLon: 200 }, { ...stopBounds, minLat: 50 },
    { ...stopBounds, count: 0 }, { ...stopBounds, minLat: null }, { ...stopBounds, centerLat: '48.5' }]) {
    await f.publish('STAR', { ...legacy, ...(bad === undefined ? {} : { stopBounds: bad }) });
    const bounds = await f.runtime.query('/v1/networks/STAR/stop-bounds');
    assert.deepEqual({ ...bounds, networkId: undefined, version: undefined, generatedAt: undefined },
      { ...stopBounds, networkId: undefined, version: undefined, generatedAt: undefined });
  }
  assert.deepEqual(f.downloads, ['STAR'], 'invalid metadata never forces repeated materialization');
  await f.publish('STAR', f.versions.Original);
  for (const params of ['limit=0', 'limit=1&limit=2', 'offset=-1', `version=${legacy.version}&version=${legacy.version}`]) {
    await assert.rejects(f.runtime.query(`/v1/networks/STAR/stop-bounds?${params}`), error => error.status === 400);
  }
});

test('empty coordinates and tiny AVG drift are accepted as manifest bounds without materializing data', async t => {
  const f = await setup(t);
  const empty = { count: 0, minLat: null, maxLat: null, minLon: null, maxLon: null, centerLat: null, centerLon: null };
  await f.publish('STAR', { ...f.versions.Original, stopBounds: empty });
  assert.equal((await f.runtime.query('/v1/networks/STAR/stop-bounds')).count, 0);
  const drift = { count: 2, minLat: 48, maxLat: 48, minLon: -1, maxLon: -1, centerLat: 48 + 1e-10, centerLon: -1 - 1e-10 };
  await f.publish('STAR', { ...f.versions.Original, stopBounds: drift });
  assert.equal((await f.runtime.query('/v1/networks/STAR/stop-bounds')).centerLat, drift.centerLat);
  assert.deepEqual(f.downloads, []);
});

test('catalogue reads at most eight states concurrently and preserves registry order', async () => {
  const configs = Array.from({ length: 19 }, (_, index) => ({ networkId: `N${index}`, name: `Network ${index}`,
    sourceUrl: `https://feed.example/${index}.zip`, agencyIds: [], enabled: true, everEnabled: true }));
  let running = 0, maximum = 0, reads = 0;
  const registry = createNetworkRegistry({ store: { async readJSON() { return { value: { schemaVersion: 1, networks: configs } }; } },
    storeForNetwork: async id => ({ async readJSON() {
      running++; reads++; maximum = Math.max(maximum, running);
      await new Promise(resolve => setImmediate(resolve)); running--;
      const config = configs.find(row => row.networkId === id);
      return { value: { current: { networkId: id, version: id }, importConfigFingerprint: configFingerprint(config) } };
    } }),
  });
  const catalogue = await registry.catalogue();
  assert.equal(maximum, 8); assert.equal(reads, 19);
  assert.deepEqual(catalogue.networks.map(row => row.networkId), configs.map(row => row.networkId));
  assert.deepEqual(catalogue.networkStatuses.map(row => row.networkId), configs.map(row => row.networkId));
});

test('local preverification leaves the SQL queue free for another network and coalesces response loads', async t => {
  const f = await setup(t);
  let release, started, prepared = 0;
  const began = new Promise(resolve => { started = resolve; });
  const gate = new Promise(resolve => { release = resolve; });
  f.stores.get('STAR').prepareVerifiedSnapshot = async () => { prepared++; started(); await gate; };
  const cold = f.runtime.query('/v1/networks/STAR/routes');
  const duplicate = f.runtime.query('/v1/networks/STAR/routes');
  await began;
  try {
    const other = await Promise.race([
      f.runtime.query('/v1/networks/SECOND/routes'),
      new Promise((_, reject) => { const timer = setTimeout(() => reject(new Error('unrelated SQL blocked by preverification')), 2000); timer.unref(); }),
    ]);
    assert.equal(other.networkId, 'SECOND');
    assert.equal(prepared, 1);
    assert.deepEqual(f.downloads, ['SECOND']);
  } finally { release(); }
  await Promise.all([cold, duplicate]);
  assert.deepEqual(f.downloads, ['SECOND', 'STAR']);
});

test('activation and configuration are rechecked after preverification even when the SQL queue was empty', async t => {
  for (const change of ['disabled', 'source_changed']) {
    const f = await setup(t);
    let release, started;
    const began = new Promise(resolve => { started = resolve; });
    const gate = new Promise(resolve => { release = resolve; });
    f.stores.get('STAR').prepareVerifiedSnapshot = async () => { started(); await gate; };
    const pending = f.runtime.query('/v1/networks/STAR/routes');
    await began;
    const config = await f.registry.get('STAR');
    await f.registry.save({ ...f.editable(config), ...(change === 'disabled'
      ? { enabled: false } : { sourceUrl: 'https://feed.example/different.zip' }) }, 'STAR');
    release();
    await assert.rejects(pending, error => error.status === 503);
    assert.deepEqual(f.downloads, [], 'changed access never materializes SQLite');
  }
});

test('preverification is authorized first, fails without exposing internals, and closes without orphaned hashes', async t => {
  const f = await setup(t);
  let count = 0;
  f.stores.get('STAR').prepareVerifiedSnapshot = async () => { count++; throw new Error('/private/store/sensitive.sqlite'); };
  await assert.rejects(f.runtime.query('/v1/networks/STAR/routes'), error => error.code === 'data_unavailable' && !error.message.includes('sensitive'));
  assert.equal(count, 1);
  const config = await f.registry.get('STAR');
  await f.registry.save({ ...f.editable(config), enabled: false }, 'STAR');
  await assert.rejects(f.runtime.query('/v1/networks/STAR/routes'), error => error.status === 503);
  assert.equal(count, 1, 'disabled data does not begin verification');
  let started, stopped = false;
  const began = new Promise(resolve => { started = resolve; });
  f.stores.get('SECOND').prepareVerifiedSnapshot = async (_version, _manifest, { signal }) => {
    started();
    await new Promise((_, reject) => signal.addEventListener('abort', () => {
      stopped = true; reject(signal.reason);
    }, { once: true }));
  };
  const pending = f.runtime.query('/v1/networks/SECOND/routes');
  const rejection = assert.rejects(pending, error => error.status === 503);
  await began; await f.runtime.close(); await rejection;
  assert.equal(stopped, true);
  assert.deepEqual(f.downloads, []);
});

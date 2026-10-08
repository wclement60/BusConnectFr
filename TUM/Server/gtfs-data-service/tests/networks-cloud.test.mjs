import test from 'node:test';
import assert from 'node:assert/strict';
import { createCloudStore, CloudConflictError, STATE_KEY } from '../src/cloud-store.mjs';
import { createNetworkRegistry, configFingerprint, STAR_SOURCE } from '../src/network-registry.mjs';
import { createCloudRuntime, createNetworkManager } from '../src/cloud-networks.mjs';
import { createCloudAdminHandler, LEASE_MS } from '../src/cloud-admin.mjs';
import { createHash } from 'node:crypto';
import { mkdtemp, rm, readFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { Readable } from 'node:stream';
import { execFileSync } from 'node:child_process';
import { importGtfs } from '../src/importer.mjs';
import { isPublicAddress, validateSourceURL, resolvePublicSource } from '../src/source-security.mjs';
import { createVpsImportPolicy } from '../src/vps-import-limits.mjs';

function memoryStore() {
  const documents = new Map(); let sequence = 0;
  return {
    async readJSON(key) { return documents.has(key) ? structuredClone(documents.get(key)) : null; },
    async writeJSON(key, value, { ifMatch = null } = {}) {
      const before = documents.get(key);
      if ((before?.etag ?? null) !== ifMatch) throw new CloudConflictError();
      const next = { value: structuredClone(value), etag: String(++sequence) };
      documents.set(key, next); return structuredClone(next);
    },
  };
}
function manifest(networkId = 'STAR', letter = 'a', config = {}) {
  return { schemaVersion: 1, networkId, version: letter.repeat(64), sourceSha256: '1'.repeat(64),
    snapshot: { bytes: 1024, sha256: '2'.repeat(64) }, sourceUrl: config.sourceUrl ?? STAR_SOURCE,
    agencyIds: config.agencyIds ?? [], generatedAt: '2026-10-05T00:00:00Z', timezone: 'Europe/Paris',
    serviceStart: '20261001', serviceEnd: '20261031', counts: { agency: 1, routes: 1, stops: 2, trips: 1,
      stop_times: 2, calendar: 1, calendar_dates: 0, shapes: 0 } };
}
async function fixture(options = {}) {
  const rootStore = memoryStore(); const stores = new Map();
  const storeForNetwork = async id => {
    if (!stores.has(id)) stores.set(id, memoryStore());
    return stores.get(id);
  };
  const registry = createNetworkRegistry({ store: rootStore, storeForNetwork,
    resolveSource: async value => ({ url: validateSourceURL(value) }), ...options });
  const manager = createNetworkManager({ registry, rootStore, storeForNetwork,
    worker: async ({ config }) => manifest(config.networkId, config.networkId === 'STAR' ? 'a' : 'b', config),
    logger: () => {}, ...options });
  return { rootStore, stores, storeForNetwork, registry, manager };
}
const second = { networkId: 'SECOND', name: 'Second Network', sourceUrl: 'https://feed.example/second.zip', agencyIds: ['B'] };
const enabled = config => { const { networkId, ...rest } = config; return { ...rest, enabled: true }; };

test('IDFM profile fences both leases beyond the ordinary import budget without changing other networks', async () => {
  let now = 0;
  const policy = createVpsImportPolicy({ idfmImportProfile: 'large-v1' });
  const config = { networkId: 'IDFM', name: 'Île-de-France', sourceUrl: 'https://example.test/idfm.zip', agencyIds: [] };
  const f = await fixture({ now: () => now, maxSnapshotBytes: policy.maxSnapshotBytes, importLimitsForNetwork: policy.forNetwork,
    worker: async ({ config, assertLease }) => {
      now += 20 * 60_000;
      await assertLease();
      return { ...manifest(config.networkId, 'd', config), snapshot: { bytes: 1536 * 1024 ** 2, sha256: '2'.repeat(64) } };
    } });
  await f.registry.save(config);
  const work = await f.manager.startImport('IDFM');
  assert.equal((await f.rootStore.readJSON('admin/import-lease.json')).value.expiresAt, 60 * 60_000);
  assert.equal(Date.parse((await (await f.storeForNetwork('IDFM')).readJSON(STATE_KEY)).value.lease.expiresAt), 60 * 60_000);
  await assert.rejects(f.manager.startImport('STAR'), error => error.code === 'import_running');
  await work.run();
  assert.equal((await f.manager.getStatus('IDFM')).lastJob.status, 'succeeded');
  await f.manager.startImport('STAR');
  assert.equal((await f.rootStore.readJSON('admin/import-lease.json')).value.expiresAt, now + LEASE_MS);
  assert.equal(Date.parse((await (await f.storeForNetwork('STAR')).readJSON(STATE_KEY)).value.lease.expiresAt), now + LEASE_MS);
});

test('IDFM catalogue capability is explicit, cache-isolated and keeps disabled migration tombstones only for opted-in clients', async t => {
  const f = await fixture();
  const config = { networkId: 'IDFM', name: 'Île-de-France', sourceUrl: 'https://example.test/idfm.zip', agencyIds: [] };
  await (await f.manager.startImport('STAR')).run();
  await f.registry.save(config);
  await (await f.manager.startImport('IDFM')).run();
  await f.registry.save(enabled(config), 'IDFM');
  const sharedData = new Map(), shared = { get: async key => structuredClone(sharedData.get(key)),
    set: async (key, value) => { sharedData.set(key, structuredClone(value)); } };
  const options = { registry: f.registry, rootStore: f.rootStore, storeForNetwork: f.storeForNetwork, sharedResponseCache: shared };
  const runtime = await createCloudRuntime(options), secondRuntime = await createCloudRuntime(options);
  t.after(async () => { await runtime.close(); await secondRuntime.close(); });
  const modern = await runtime.query('/v1/networks?idfm_static=1');
  assert.deepEqual(modern.networks.map(row => row.networkId), ['STAR', 'IDFM']);
  assert.deepEqual(modern.managedNetworkIds, ['STAR', 'IDFM']);
  const legacy = await secondRuntime.query('/v1/networks');
  for (const field of ['networks', 'networkStatuses']) assert.deepEqual(legacy[field].map(row => row.networkId), ['STAR']);
  assert.deepEqual(legacy.managedNetworkIds, ['STAR']);
  assert.deepEqual(await secondRuntime.query('/v1/networks?idfm_static=1'), modern, 'shared cache keeps opted-in response separate');
  for (const query of ['?idfm_static=0', '?idfm_static=true', '?idfm_static=', '?idfm_static=1&idfm_static=1', '?idfm_static=1&other=1']) {
    await assert.rejects(runtime.query(`/v1/networks${query}`), error => error.code === 'invalid_request' && error.status === 400);
  }
  await f.registry.save({ ...enabled(config), enabled: false }, 'IDFM');
  const disabled = await secondRuntime.query('/v1/networks?idfm_static=1');
  assert.deepEqual(disabled.networks.map(row => row.networkId), ['STAR']);
  assert.ok(disabled.managedNetworkIds.includes('IDFM'));
  assert.equal(disabled.networkStatuses.find(row => row.networkId === 'IDFM').enabled, false);
  assert.deepEqual((await runtime.query('/v1/networks')).managedNetworkIds, ['STAR']);
  await assert.rejects(runtime.query('/v1/networks/IDFM/manifest'), error => error.code === 'network_unavailable');
  const document = await f.rootStore.readJSON('admin/networks.json');
  await f.rootStore.writeJSON('admin/networks.json', { ...document.value,
    aliases: [{ networkId: 'IDFM_OLD', canonicalNetworkId: 'IDFM', everEnabled: true, reassignedAt: '2026-10-07T00:00:00Z' }],
  }, { ifMatch: document.etag });
  assert.deepEqual((await runtime.query('/v1/networks')).managedNetworkIds, ['STAR'], 'aliases cannot bypass legacy protection');
  assert.ok((await runtime.query('/v1/networks?idfm_static=1')).managedNetworkIds.includes('IDFM_OLD'));
});

test('new networks require an import and explicit activation; tombstones survive source changes and disable', async () => {
  const f = await fixture();
  await (await f.manager.startImport()).run();
  assert.deepEqual((await f.registry.catalogue()).networks.map(row => row.networkId), ['STAR']);
  assert.equal((await f.registry.save(second)).enabled, false);
  await assert.rejects(f.registry.save(enabled(second), 'SECOND'), error => error.code === 'import_required');
  await (await f.manager.startImport('SECOND')).run();
  assert.equal((await f.registry.catalogue()).networks.length, 1);
  await f.registry.save(enabled(second), 'SECOND');
  let catalogue = await f.registry.catalogue();
  assert.deepEqual(catalogue.managedNetworkIds, ['STAR', 'SECOND']);
  assert.equal(catalogue.networks.length, 2);
  assert.equal(JSON.stringify(catalogue).includes('feed.example'), false);
  await f.registry.save({ ...enabled(second), sourceUrl: 'https://feed.example/new.zip' }, 'SECOND');
  catalogue = await f.registry.catalogue();
  assert.equal(catalogue.networks.length, 1);
  assert.equal(catalogue.networkStatuses.find(row => row.networkId === 'SECOND').enabled, false);
  assert.ok(catalogue.managedNetworkIds.includes('SECOND'));
  await assert.rejects(f.registry.requireReadable('SECOND'), error => error.status === 503);
  await assert.rejects(f.registry.get('UNKNOWN'), error => error.status === 404);
});

test('STAR existing state migrates without rewriting the snapshot, jobs, dates or schedule', async () => {
  const f = await fixture(); const store = await f.storeForNetwork('STAR');
  const old = { schemaVersion: 1, networkId: 'STAR', current: manifest(), lease: null,
    jobs: [{ id: 'old-job', status: 'succeeded', createdAt: '2026-10-01T00:00:00Z' }],
    schedule: { enabled: true, intervalMinutes: 360, nextRunAt: '2026-10-05T12:00:00Z' } };
  await store.writeJSON(STATE_KEY, old);
  const before = await store.readJSON(STATE_KEY);
  assert.equal((await f.registry.catalogue()).networks[0].version, old.current.version);
  assert.equal((await f.manager.getStatus()).lastJob.id, 'old-job');
  assert.deepEqual(await store.readJSON(STATE_KEY), before);
});

test('a global lease fences simultaneous imports across different networks and releases after completion', async () => {
  let finish; const held = new Promise(resolve => { finish = resolve; });
  const f = await fixture({ worker: async ({ config }) => { await held; return manifest(config.networkId, 'c', config); } });
  await f.registry.save(second);
  const first = await f.manager.startImport('STAR');
  const run = first.run();
  await first.run(); // A repeated dispatch must not release the live global lease.
  await assert.rejects(f.manager.startImport('SECOND'), error => error.code === 'import_running');
  finish(); await run;
  await (await f.manager.startImport('SECOND')).run();
  assert.equal((await f.manager.getStatus('STAR')).lastJob.status, 'succeeded');
  assert.equal((await f.manager.getStatus('SECOND')).lastJob.status, 'succeeded');
});

test('source changes during import cannot publish or reactivate a stale configuration', async () => {
  let finish; const held = new Promise(resolve => { finish = resolve; });
  const f = await fixture({ worker: async ({ config }) => { await held; return manifest(config.networkId, 'd', config); } });
  await f.registry.save(second);
  const work = await f.manager.startImport('SECOND'); const run = work.run();
  await f.registry.save({ ...enabled(second), sourceUrl: 'https://feed.example/changed.zip', enabled: false }, 'SECOND');
  finish(); await run;
  assert.equal((await f.manager.getStatus('SECOND')).lastJob.status, 'failed');
  assert.equal((await f.manager.getStatus('SECOND')).manifest, null);
});

test('HTTP admin keeps STAR compatibility and strictly accepts network selection/configuration', async () => {
  const f = await fixture(); const pending = []; const token = 'a'.repeat(40);
  const handle = createCloudAdminHandler({ manager: f.manager, adminToken: token, cronToken: 'b'.repeat(40), waitUntil: job => pending.push(job) });
  const call = (path, method = 'GET', body) => handle(new Request(`https://example.test${path}`, {
    method, headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
    ...(body !== undefined ? { body: JSON.stringify(body) } : {}) }));
  assert.equal((await call('/admin/status')).status, 200);
  assert.equal((await call('/admin/networks', 'POST', second)).status, 201);
  assert.equal((await call('/admin/status?network_id=SECOND')).status, 200);
  assert.equal((await call('/admin/import?network_id=SECOND', 'POST', {})).status, 202);
  await Promise.all(pending);
  assert.equal((await call('/admin/network?network_id=SECOND', 'PUT', enabled(second))).status, 200);
  assert.equal((await call('/admin/import?network_id=SECOND&network_id=STAR', 'POST', {})).status, 400);
  assert.equal((await call('/admin/networks?network_id=STAR')).status, 400);
  assert.equal((await call('/admin/network', 'PUT', enabled(second))).status, 400);
  assert.equal((await call('/admin/status?network_id=UNKNOWN')).status, 404);
});

test('configured GTFS sources reject private, metadata, numeric disguise and rebinding addresses', async () => {
  for (const value of ['http://example.com/a.zip', 'https://127.0.0.1/a', 'https://2130706433/a',
    'https://0x7f000001/a', 'https://169.254.169.254/latest/meta-data', 'https://[::1]/a',
    'https://[::ffff:127.0.0.1]/a', 'https://foo.local/a', 'https://user:pass@example.com/a',
    'https://example.com:8443/a', 'https://example.com/a#fragment']) assert.throws(() => validateSourceURL(value));
  for (const address of ['10.0.0.1', '192.168.1.1', '172.16.0.1', '100.64.0.1', '198.18.0.1',
    '0.0.0.0', '224.0.0.1', 'fc00::1', 'fe80::1', '2001:db8::1', '::ffff:8.8.8.8']) assert.equal(isPublicAddress(address), false);
  assert.equal(isPublicAddress('8.8.8.8'), true);
  assert.equal(isPublicAddress('2606:4700:4700::1111'), true);
  await assert.rejects(resolvePublicSource('https://feed.example/a.zip', async () => [
    { address: '8.8.8.8', family: 4 }, { address: '127.0.0.1', family: 4 }]), /DNS is not public/);
  const good = await resolvePublicSource('https://feed.example/a.zip', async () => [{ address: '8.8.8.8', family: 4 }]);
  assert.equal(good.addresses[0].address, '8.8.8.8');
  assert.throws(() => validateSourceURL(new URL('http://169.254.169.254/', good.url).href));
});


test('runtime isolates identical GTFS IDs across real snapshots and denies pinned reads after deactivation', async t => {
  const directory = await mkdtemp(path.join(tmpdir(), 'gtfs-multiple-runtime-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  const f = await fixture();
  const configuration = { ...second, sourceUrl: 'https://feed.example/second.zip?secret=admin-only', agencyIds: [] };
  await f.registry.save(configuration);
  const versions = new Map(); const downloads = [];
  for (const networkId of ['STAR', 'SECOND']) {
    const config = await f.registry.get(networkId);
    const zipPath = path.join(directory, `${networkId}.zip`);
    const files = {
      'agency.txt': 'agency_id,agency_name,agency_url,agency_timezone\nA,Agency,https://example.test,Europe/Paris\n',
      'routes.txt': `route_id,agency_id,route_type,route_long_name\nR,A,3,${networkId}\n`,
      'stops.txt': 'stop_id,stop_name,stop_lat,stop_lon\nS,Start,48,-1\nE,End,49,-2\n',
      'trips.txt': 'trip_id,route_id,service_id\nSHARED,R,DAY\n',
      'stop_times.txt': 'trip_id,stop_id,arrival_time,departure_time,stop_sequence\nSHARED,S,08:00:00,08:00:00,0\nSHARED,E,08:10:00,08:10:00,1\n',
      'calendar_dates.txt': 'service_id,date,exception_type\nDAY,20261005,1\n',
    };
    execFileSync('python3', ['-c', 'import json,sys,zipfile\nwith zipfile.ZipFile(sys.argv[1],"w",zipfile.ZIP_DEFLATED) as z:\n for name,body in json.load(sys.stdin).items(): z.writestr(name,body)', zipPath], { input: JSON.stringify(files) });
    const dataDir = path.join(directory, networkId);
    const imported = await importGtfs({ zipPath, dataDir, networkId, sourceUrl: config.sourceUrl });
    const bytes = await readFile(path.join(dataDir, 'versions', `${imported.version}.sqlite`));
    const manifest = { ...imported, snapshot: { bytes: bytes.length, sha256: createHash('sha256').update(bytes).digest('hex') } };
    versions.set(networkId, manifest.version);
    const store = await f.storeForNetwork(networkId);
    await store.writeJSON(STATE_KEY, { schemaVersion: 1, networkId, current: manifest, importConfigFingerprint: configFingerprint(config),
      lease: null, jobs: [], schedule: { enabled: false, intervalMinutes: 360, nextRunAt: null } });
    store.readCurrent = async () => manifest;
    store.readVersion = async version => version === manifest.version ? manifest : null;
    store.getSnapshot = async version => { downloads.push(networkId); return version === manifest.version ? { blob: { size: bytes.length }, stream: Readable.toWeb(Readable.from([bytes])) } : null; };
  }
  await f.registry.save(enabled(configuration), 'SECOND');
  const runtime = await createCloudRuntime({ rootStore: f.rootStore, registry: f.registry, storeForNetwork: f.storeForNetwork });
  t.after(() => runtime.close());
  const result = await Promise.all(['STAR', 'SECOND', 'STAR'].map(id => runtime.query(`/v1/networks/${id}/route?route_id=R&version=${versions.get(id)}`)));
  assert.deepEqual(result.map(row => row.route.route_long_name), ['STAR', 'SECOND', 'STAR']);
  assert.deepEqual(downloads, ['STAR', 'SECOND'], 'concurrent repeated queries reuse their immutable response');
  const publicManifest = await runtime.query('/v1/networks/SECOND/manifest');
  assert.equal(publicManifest.sourceUrl, undefined);
  assert.equal(JSON.stringify(await runtime.query('/v1/networks')).includes('admin-only'), false);
  await f.registry.save({ ...enabled(configuration), enabled: false }, 'SECOND');
  await assert.rejects(runtime.query(`/v1/networks/SECOND/trip?trip_id=SHARED&version=${versions.get('SECOND')}`), error => error.status === 503);
  assert.ok((await runtime.query('/v1/networks')).managedNetworkIds.includes('SECOND'));
});

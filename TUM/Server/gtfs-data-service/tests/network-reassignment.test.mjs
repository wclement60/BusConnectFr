import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { createLocalStore } from '../src/local-store.mjs';
import { createNetworkRegistry, configFingerprint } from '../src/network-registry.mjs';
import { createCloudRuntime } from '../src/cloud-networks.mjs';
import { createCloudAdminHandler } from '../src/cloud-admin.mjs';
import { STATE_KEY } from '../src/cloud-store.mjs';
import { importGtfs } from '../src/importer.mjs';
import { cloneSnapshotIdentity } from '../src/snapshot-identity-clone.mjs';
import { cloudRequestURL } from '../src/vercel-http.mjs';

const editable = config => ({ name: config.name, sourceUrl: config.sourceUrl, agencyIds: config.agencyIds, enabled: config.enabled });
async function fixture(t, { imported = true, enabled = true, beforeClone, afterClone, clock = Date.now } = {}) {
  const directory = await mkdtemp(path.join(tmpdir(), 'gtfs-reassignment-'));
  const stores = new Map();
  const rootStore = await createLocalStore({ root: path.join(directory, 'store'), prefix: 'gtfs/' });
  const storeForNetwork = async networkId => {
    if (!stores.has(networkId)) stores.set(networkId, await createLocalStore({ root: path.join(directory, 'store'), networkId }));
    return stores.get(networkId);
  };
  const registry = createNetworkRegistry({ store: rootStore, storeForNetwork, now: clock, environment: 'production', resolveSource: async url => ({ url: new URL(url) }) });
  await registry.save({ networkId: 'SOURCE', name: 'Original', sourceUrl: 'https://data.example/feed.zip', agencyIds: [] });
  const sourceStore = await storeForNetwork('SOURCE');
  const versions = [], originalBytes = [];
  if (imported) for (const name of ['Older', 'Current']) {
    const zipPath = path.join(directory, `${name}.zip`);
    const files = {
      'agency.txt': 'agency_id,agency_name,agency_url,agency_timezone\nA,First,https://example.test,Europe/Paris\nB,Second,https://example.test,Europe/Paris\n',
      'routes.txt': `route_id,agency_id,route_type,route_long_name\nR,A,3,${name}\nR2,B,3,Other\n`,
      'stops.txt': 'stop_id,stop_name,stop_lat,stop_lon\nS,Start,48,-1\nE,End,49,-2\n',
      'trips.txt': 'trip_id,route_id,service_id\nTRIP,R,DAY\nTRIP2,R2,DAY\n',
      'stop_times.txt': 'trip_id,stop_id,arrival_time,departure_time,stop_sequence\nTRIP,S,08:00:00,08:00:00,0\nTRIP,E,08:10:00,08:10:00,1\nTRIP2,S,09:00:00,09:00:00,0\nTRIP2,E,09:10:00,09:10:00,1\n',
      'calendar_dates.txt': 'service_id,date,exception_type\nDAY,20261006,1\n',
    };
    execFileSync('python3', ['-c', 'import json,sys,zipfile\nwith zipfile.ZipFile(sys.argv[1],"w",zipfile.ZIP_DEFLATED) as z:\n for name,body in json.load(sys.stdin).items(): z.writestr(name,body)', zipPath], { input: JSON.stringify(files) });
    const imported = await importGtfs({ zipPath, dataDir: path.join(directory, name), networkId: 'SOURCE', sourceUrl: 'https://data.example/feed.zip' });
    const file = path.join(directory, name, 'versions', `${imported.version}.sqlite`), bytes = await readFile(file);
    const { unchanged: _, ...manifest } = imported;
    manifest.snapshot = { bytes: bytes.length, sha256: createHash('sha256').update(bytes).digest('hex') };
    await sourceStore.putSnapshot(manifest.version, file, manifest.snapshot.sha256); await sourceStore.putVersion(manifest);
    versions.push(manifest); originalBytes.push(bytes);
  }
  if (imported) {
    const config = await registry.get('SOURCE');
    await sourceStore.writeJSON(STATE_KEY, { schemaVersion: 1, networkId: 'SOURCE', current: versions.at(-1), importConfigFingerprint: configFingerprint(config),
      lease: null, jobs: [{ id: 'original-job', status: 'succeeded', trigger: 'manual', createdAt: '2026-10-06T01:00:00.000Z', version: versions.at(-1).version }],
      schedule: { enabled: true, intervalMinutes: 1440, nextRunAt: new Date(clock() + 86400000).toISOString() } });
    if (enabled) await registry.save({ ...editable(config), enabled: true }, 'SOURCE');
  }
  let cloneCalls = 0;
  const runtime = await createCloudRuntime({ rootStore, registry, storeForNetwork, now: clock, environment: 'production', logger: () => {},
    cacheRoot: path.join(directory, 'cache'), sharedResponseCache: null,
    reassignSnapshot: async options => { cloneCalls++; await beforeClone?.(options); const result = await cloneSnapshotIdentity({ ...options, stagingRoot: path.join(directory, 'staging') }); await afterClone?.(options); return result; },
  });
  t.after(async () => { await runtime.close(); for (const store of stores.values()) await store.close(); await rootStore.close(); await rm(directory, { recursive: true, force: true }); });
  return { directory, rootStore, registry, runtime, sourceStore, storeForNetwork, versions, originalBytes, cloneCalls: () => cloneCalls,
    reassign: (input = { networkId: 'canonical', name: 'Canonical catalogue name' }) => runtime.manager.reassignNetwork(input, 'SOURCE') };
}
async function bytesOf(store, manifest) {
  const data = await store.getSnapshot(manifest.version, manifest), pieces = [];
  for await (const piece of data.stream) pieces.push(piece);
  return Buffer.concat(pieces);
}

test('atomic reassignment preserves old pinned reads, schedules, identities, and canonical current reads', async t => {
  const f = await fixture(t), originalState = (await f.sourceStore.readJSON(STATE_KEY)).value;
  const warmed = await f.runtime.query('/v1/networks/SOURCE/routes');
  const result = await f.reassign();
  assert.equal(result.enabled, true); assert.equal(result.alreadyReassigned, false); assert.notEqual(result.version, warmed.version);
  const canonicalStore = await f.storeForNetwork('canonical'), canonicalState = (await canonicalStore.readJSON(STATE_KEY)).value;
  const archived = (await f.sourceStore.readJSON(STATE_KEY)).value;
  assert.deepEqual(archived.current, originalState.current); assert.deepEqual(archived.jobs, originalState.jobs);
  assert.equal(archived.schedule.enabled, false); assert.deepEqual(canonicalState.schedule, originalState.schedule);
  assert.equal(canonicalState.current.generatedAt, originalState.current.generatedAt); assert.equal(canonicalState.current.counts.agency, 2);
  assert.equal((await f.rootStore.readJSON('admin/import-lease.json')).value.expiresAt, 0);
  for (let i = 0; i < f.versions.length; i++) {
    assert.deepEqual(await bytesOf(f.sourceStore, f.versions[i]), f.originalBytes[i]);
    const pinned = await f.runtime.query(`/v1/networks/SOURCE/routes?version=${f.versions[i].version}`);
    assert.equal(pinned.networkId, 'SOURCE'); assert.equal(pinned.version, f.versions[i].version);
    assert.equal(pinned.items[0].route_long_name, i ? 'Current' : 'Older');
  }
  for (const resource of ['routes', 'manifest', 'trip?trip_id=TRIP', 'stop-bounds', 'stop-routes?stop_id=S']) {
    const canonical = await f.runtime.query(`/v1/networks/canonical/${resource}`);
    const alias = await f.runtime.query(`/v1/networks/SOURCE/${resource}`);
    assert.equal(alias.networkId, 'SOURCE'); assert.equal(alias.version, result.version);
    assert.deepEqual({ ...alias, networkId: 'canonical' }, canonical);
    const pinned = await f.runtime.query(`/v1/networks/SOURCE/${resource}${resource.includes('?') ? '&' : '?'}version=${result.version}`);
    assert.deepEqual(pinned, alias);
  }
  const catalogue = await f.runtime.query('/v1/networks');
  assert.deepEqual(catalogue.networks.map(row => row.networkId), ['canonical']);
  assert(catalogue.managedNetworkIds.includes('SOURCE')); assert(catalogue.managedNetworkIds.includes('canonical'));
  assert.equal(catalogue.networkStatuses.find(row => row.networkId === 'SOURCE').ready, true);
  assert(!JSON.stringify(catalogue).includes('sourceUrl'));
  assert.equal((await f.runtime.manager.listNetworks()).networks.some(row => row.networkId === 'SOURCE'), false);
  assert.deepEqual(await f.reassign(), { ...result, alreadyReassigned: true }); assert.equal(f.cloneCalls(), 1);
  await assert.rejects(f.runtime.manager.startImport('SOURCE'), error => error.code === 'network_not_found');
  await assert.rejects(f.registry.save({ networkId: 'SOURCE', name: 'Reuse', sourceUrl: 'https://data.example/new.zip', agencyIds: [] }), error => error.code === 'network_reassigned');
  const canonicalConfig = await f.registry.get('canonical');
  await f.registry.save({ ...editable(canonicalConfig), enabled: false }, 'canonical');
  for (const version of [f.versions[0].version, result.version]) await assert.rejects(f.runtime.query(`/v1/networks/SOURCE/routes?version=${version}`), error => error.status === 503);
});

test('unimported configuration is corrected without cloning, activation, or losing idempotency', async t => {
  const f = await fixture(t, { imported: false });
  const result = await f.reassign(); assert.equal(result.version, null); assert.equal(result.enabled, false); assert.equal(f.cloneCalls(), 0);
  const target = (await (await f.storeForNetwork('canonical')).readJSON(STATE_KEY)).value;
  assert.equal(target.current, null); assert.equal(target.schedule.enabled, false); assert.deepEqual(target.jobs, []);
  assert(!(await f.registry.catalogue()).managedNetworkIds.includes('SOURCE'), 'an ID never activated must not override legacy SQL routing');
  assert.deepEqual(await f.reassign(), { ...result, alreadyReassigned: true });
});

test('a held reassignment fences imports and concurrent reassignment without hiding the source', async t => {
  let started, release;
  const waiting = new Promise(resolve => { started = resolve; }), held = new Promise(resolve => { release = resolve; });
  const f = await fixture(t, { beforeClone: async () => { started(); await held; } });
  const pending = f.reassign(); await waiting;
  assert.equal((await f.runtime.query('/v1/networks/SOURCE/routes')).items[0].route_id, 'R');
  await assert.rejects(f.runtime.manager.startImport('STAR'), error => error.code === 'import_running');
  await assert.rejects(f.reassign(), error => error.code === 'import_running');
  release(); await pending;
});

test('clone failure and changed configuration leave the original publication and schedule intact', async t => {
  for (const mode of ['failure', 'changed']) {
    let f;
    f = await fixture(t, { beforeClone: async () => {
      if (mode === 'failure') throw new Error('private snapshot path');
      const config = await f.registry.get('SOURCE'); await f.registry.save({ ...editable(config), name: 'Concurrent edit' }, 'SOURCE');
    } });
    const previous = await f.sourceStore.readJSON(STATE_KEY);
    await assert.rejects(f.reassign());
    assert.equal((await f.registry.get('SOURCE')).enabled, true);
    assert.deepEqual(await f.sourceStore.readJSON(STATE_KEY), previous);
    assert.equal(await (await f.storeForNetwork('canonical')).readJSON(STATE_KEY), null);
    assert.equal((await f.rootStore.readJSON('admin/import-lease.json')).value.expiresAt, 0);
  }
});

test('a conflicting state CAS after staging cannot partially switch the registry or target', async t => {
  let f;
  f = await fixture(t, { afterClone: async () => {
    const state = await f.sourceStore.readJSON(STATE_KEY);
    await f.sourceStore.writeJSON(STATE_KEY, { ...state.value, schedule: { ...state.value.schedule, intervalMinutes: 360 } }, { ifMatch: state.etag });
  } });
  await assert.rejects(f.reassign(), error => error.code === 'state_changed');
  assert.equal((await f.registry.get('SOURCE')).enabled, true);
  assert.equal(await (await f.storeForNetwork('canonical')).readJSON(STATE_KEY), null);
  assert.equal((await f.sourceStore.readJSON(STATE_KEY)).value.schedule.enabled, true);
});

test('occupied targets, stale leases, alias chains and changed destinations are rejected', async t => {
  const f = await fixture(t);
  await assert.rejects(f.reassign({ networkId: 'SOURCE', name: 'Same' }), error => error.status === 400);
  await assert.rejects(f.reassign({ networkId: 'STAR', name: 'Other' }), error => error.code === 'reassignment_conflict');
  const before = await f.sourceStore.readJSON(STATE_KEY);
  await f.sourceStore.writeJSON(STATE_KEY, { ...before.value, lease: { jobId: 'active', expiresAt: new Date(Date.now() + 60000).toISOString() } }, { ifMatch: before.etag });
  await assert.rejects(f.reassign(), error => error.code === 'import_running');
  const locked = await f.sourceStore.readJSON(STATE_KEY); await f.sourceStore.writeJSON(STATE_KEY, before.value, { ifMatch: locked.etag });
  await f.reassign();
  await assert.rejects(f.reassign({ networkId: 'OTHER', name: 'Wrong target' }), error => error.code === 'network_reassigned');
  await assert.rejects(f.runtime.manager.reassignNetwork({ networkId: 'NEXT', name: 'Next' }, 'canonical'), error => error.code === 'reassignment_conflict');
});

test('admin route requires bearer, method, source identity and strict body; failures hide diagnostics', async t => {
  const f = await fixture(t, { imported: false }), token = 'a'.repeat(40);
  const handle = createCloudAdminHandler({ manager: f.runtime.manager, adminToken: token });
  const call = (route, method = 'POST', body = { networkId: 'canonical', name: 'Official' }, auth = token) => handle(new Request(`https://example.test${route}`, {
    method, headers: { authorization: `Bearer ${auth}`, 'content-type': 'application/json' }, ...(method === 'POST' ? { body: JSON.stringify(body) } : {}) }));
  const route = '/admin/network/reassign?network_id=SOURCE';
  assert.equal(cloudRequestURL(route, 'admin'), route);
  assert.equal(cloudRequestURL('/api/admin?action=network%2Freassign&network_id=SOURCE', 'admin'), route);
  assert.equal((await call(route, 'POST', {}, 'invalid')).status, 401);
  assert.equal((await call(route, 'GET')).status, 405);
  assert.equal((await call('/admin/network/reassign')).status, 400);
  assert.equal((await call(`${route}&network_id=OTHER`)).status, 400);
  assert.equal((await call(route, 'POST', { networkId: 'canonical', name: 'Official', enabled: true })).status, 400);
  const response = await call(route); assert.equal(response.status, 200); assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.deepEqual(await response.json(), { sourceNetworkId: 'SOURCE', networkId: 'canonical', version: null, enabled: false, alreadyReassigned: false });
});

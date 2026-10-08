import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtemp, readFile, readdir, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { Readable } from 'node:stream';
import { importGtfs } from '../src/importer.mjs';
import { createCloudReader } from '../src/cloud-read.mjs';

const base = '/v1/networks/STAR';
const digest = bytes => createHash('sha256').update(bytes).digest('hex');
const rejects = (promise, status, code) => assert.rejects(promise, error => error.status === status && error.code === code);

async function setup(t, options = {}) {
  const dir = await mkdtemp(path.join(tmpdir(), 'gtfs-cloud-read-test-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const dataDir = path.join(dir, 'import');
  const records = [];
  for (const title of ['Original', 'Updated']) {
    const zipPath = path.join(dir, `${title}.zip`);
    const files = {
      'agency.txt': 'agency_id,agency_name,agency_url,agency_timezone\nA,Alpha,https://example.test,Europe/Paris\nB,Beta,https://example.test,Europe/Paris\n',
      'routes.txt': `route_id,agency_id,route_short_name,route_long_name,route_type\nRA,A,1,${title},3\nRB,B,1,Beta,3\n`,
      'stops.txt': 'stop_id,stop_name,stop_lat,stop_lon\nS/0007,First,48.1,-1.6\nS2,Last,48.2,-1.7\n',
      'trips.txt': 'route_id,service_id,trip_id,trip_headsign,direction_id\nRA,SPECIAL,..,Night,0\n',
      'stop_times.txt': 'trip_id,arrival_time,departure_time,stop_id,stop_sequence\n..,25:10:00,25:10:00,S/0007,0\n..,25:20:00,25:20:00,S2,1\n..,25:30:00,25:30:00,S/0007,2\n',
      'calendar_dates.txt': 'service_id,date,exception_type\nSPECIAL,20261005,1\n',
    };
    const zipped = spawnSync('python3', ['-c', 'import json,sys,zipfile\nwith zipfile.ZipFile(sys.argv[1], "w", zipfile.ZIP_DEFLATED) as z:\n for name,body in json.load(sys.stdin).items(): z.writestr(name,body)', zipPath],
      { input: JSON.stringify(files), encoding: 'utf8' });
    assert.equal(zipped.status, 0, zipped.stderr);
    const imported = await importGtfs({ zipPath, dataDir, networkId: 'STAR' });
    const bytes = await readFile(path.join(dataDir, 'versions', `${imported.version}.sqlite`));
    const manifest = { ...imported, snapshot: { bytes: bytes.length, sha256: digest(bytes) } };
    delete manifest.unchanged;
    records.push({ manifest, bytes });
  }
  const store = {
    current: records[0].manifest,
    versions: new Map(records.map(record => [record.manifest.version, record])),
    reads: 0, downloads: [], onDownload: null,
    async readCurrent() { this.reads++; return this.current; },
    async readVersion(version) { this.reads++; return this.versions.get(version)?.manifest ?? null; },
    async getSnapshot(version) {
      this.downloads.push(version);
      if (this.onDownload) return this.onDownload(version);
      const record = this.versions.get(version);
      return record ? { stream: Readable.toWeb(Readable.from([record.bytes])), blob: { size: record.bytes.length } } : null;
    },
  };
  const cacheRoot = path.join(dir, 'cache');
  const reader = createCloudReader({ store, cacheRoot, ...options });
  t.after(() => reader.close());
  const request = (resource, params = {}) => reader.query(`${base}/${resource}?${new URLSearchParams(params)}`);
  return { dir, cacheRoot, reader, store, records, request };
}

test('manifest is fresh without SQLite download; actual SQL preserves IDs, agencies, calendar-only dates and 25h', async t => {
  const { request, store, records } = await setup(t);
  assert.equal((await request('manifest')).version, records[0].manifest.version);
  assert.equal(store.downloads.length, 0);
  const routes = await request('routes', { limit: '1' });
  assert.equal(routes.items[0].route_long_name, 'Original');
  assert.equal(routes.hasMore, true);
  assert.deepEqual((await request('routes')).items.map(route => [route.agency_id, route.route_short_name]), [['A', '1'], ['B', '1']]);
  const departures = await request('departures', { stop_id: 'S/0007', service_date: '2026-10-05', from: '24:00:00' });
  assert.deepEqual(departures.items.map(row => [row.trip_id, row.stop_sequence, row.departure_time]), [['..', 0, '25:10:00'], ['..', 2, '25:30:00']]);
  assert.equal((await request('trip', { trip_id: '..' })).stopTimes.length, 3);
  assert.equal(store.downloads.length, 1);
  store.current = records[1].manifest;
  assert.equal((await request('manifest')).version, records[1].manifest.version);
  assert.equal(store.downloads.length, 1, 'checking publication does not fetch a new SQLite');
});

test('parallel reads deduplicate downloads and a version switch preserves old pinned requests', async t => {
  const { request, store, records, cacheRoot } = await setup(t);
  const [old, fresh] = records.map(record => record.manifest.version);
  const rows = await Promise.all(Array.from({ length: 8 }, () => request('routes', { version: old })));
  assert.equal(store.downloads.length, 1);
  assert.ok(rows.every(response => response.version === old));
  store.current = records[1].manifest;
  const switched = await Promise.all([
    request('routes', { version: fresh }), request('routes', { version: old }), request('routes', { version: fresh }),
  ]);
  assert.deepEqual(switched.map(response => [response.version, response.items[0].route_long_name]), [
    [fresh, 'Updated'], [old, 'Original'], [fresh, 'Updated'],
  ]);
  assert.equal(store.downloads.length, 4);
  const folders = await readdir(cacheRoot);
  assert.equal(folders.length, 1);
  const files = await readdir(path.join(cacheRoot, folders[0], 'versions'));
  assert.deepEqual(files.sort(), [`${fresh}.json`, `${fresh}.sqlite`].sort(), 'only one snapshot occupies disk');
});

test('disk credit excludes partial downloads and revisions change for materialization, replacement and close', async t => {
  const { reader, request, store, records } = await setup(t);
  assert.deepEqual(reader.cachedSnapshotState(), { bytes: 0, revision: 0 });
  let release, started;
  const waiting = new Promise(resolve => { release = resolve; });
  const downloading = new Promise(resolve => { started = resolve; });
  store.onDownload = async () => ({ stream: Readable.from((async function* () {
    yield records[0].bytes.subarray(0, 4096);
    started(); await waiting;
    yield records[0].bytes.subarray(4096);
  })()), blob: { size: records[0].bytes.length } });
  const query = request('routes');
  await downloading;
  const partial = reader.cachedSnapshotState();
  assert.equal(partial.bytes, 0, 'manifest reservation and .part bytes cannot reduce admission headroom');
  assert.ok(partial.revision > 0);
  release(); await query;
  const complete = reader.cachedSnapshotState();
  assert.equal(complete.bytes, records[0].bytes.length);
  assert.ok(complete.revision > partial.revision);
  store.onDownload = null;
  await request('routes', { version: records[1].manifest.version });
  const replacement = reader.cachedSnapshotState();
  assert.equal(replacement.bytes, records[1].bytes.length);
  assert.ok(replacement.revision > complete.revision, 'even equal-size replacement has a new generation');
  await reader.close();
  assert.equal(reader.cachedSnapshotState().bytes, 0);
  assert.ok(reader.cachedSnapshotState().revision > replacement.revision);
});

test('invalid version/path is rejected before storage and unavailable versions never become empty schedules', async t => {
  const { reader, request, store } = await setup(t);
  await rejects(request('routes', { version: '../oops' }), 400, 'invalid_request');
  await rejects(reader.query(`${base}/routes?version=${'a'.repeat(64)}&version=${'b'.repeat(64)}`), 400, 'invalid_request');
  await rejects(reader.query('/v1/networks/OTHER/routes'), 404, 'not_found');
  await rejects(reader.query(`${base}/unknown`), 404, 'not_found');
  await rejects(reader.query(`${base}/%zz`), 400, 'invalid_request');
  assert.equal(store.reads, 0);
  await rejects(request('routes', { version: 'a'.repeat(64) }), 404, 'version_unavailable');
  store.current = null;
  await rejects(request('routes'), 503, 'version_unavailable');
  assert.equal(store.downloads.length, 0);
  assert.equal((await reader.query('/health')).status, 'ok');
});

test('stale or mismatched manifests cannot reuse another SQLite version', async t => {
  const { request, store, records } = await setup(t);
  const version = records[0].manifest.version;
  await request('routes', { version });
  store.versions.get(version).manifest = { ...records[1].manifest };
  await rejects(request('routes', { version }), 503, 'invalid_manifest');
  store.versions.get(version).manifest = { ...records[0].manifest, snapshot: { ...records[0].manifest.snapshot, sha256: 'a'.repeat(64) } };
  await rejects(request('routes', { version }), 503, 'invalid_manifest');
  assert.equal(store.downloads.length, 1);
});

test('corrupt, truncated and oversized streams are discarded before SQL and can retry', async t => {
  const { request, store, records, cacheRoot } = await setup(t);
  const good = records[0].bytes;
  for (const bad of [Buffer.alloc(good.length, 1), good.subarray(0, good.length - 1), Buffer.concat([good, Buffer.from('x')])]) {
    store.onDownload = async () => ({ stream: Readable.from([bad]) });
    await rejects(request('routes'), 503, 'snapshot_integrity');
    assert.deepEqual(await readdir(cacheRoot), [], 'failure removes parts and prior metadata');
  }
  store.onDownload = null;
  assert.equal((await request('routes')).items[0].route_long_name, 'Original');
});

test('snapshot identity must match even if bytes pass their SHA256', async t => {
  const { request, store, records } = await setup(t);
  store.current = { ...records[1].manifest, snapshot: { ...records[0].manifest.snapshot } };
  store.onDownload = async () => ({ stream: Readable.from([records[0].bytes]), blob: { size: records[0].bytes.length } });
  await rejects(request('routes'), 503, 'snapshot_integrity');
});

test('declared snapshot sizes and response bodies have explicit cloud limits', async t => {
  const { request, store, records } = await setup(t, { maxResponseBytes: 100 });
  await rejects(request('routes'), 413, 'response_too_large');
  store.current = { ...records[0].manifest, snapshot: { ...records[0].manifest.snapshot, bytes: 301 * 1024 * 1024 } };
  await rejects(request('manifest'), 503, 'invalid_manifest');
  assert.equal(store.downloads.length, 1, 'invalid declared size does not download');
});

test('cancellation cleans partial data and does not break the serialization queue', async t => {
  const { request, reader, store, records, cacheRoot } = await setup(t);
  const abort = new AbortController();
  store.onDownload = async () => ({ stream: Readable.from((async function* () {
    yield records[0].bytes.subarray(0, 16);
    abort.abort(new Error('test cancellation'));
    yield records[0].bytes.subarray(16);
  })()) });
  await assert.rejects(reader.query(`${base}/routes`, { signal: abort.signal }), /test cancellation/);
  assert.deepEqual(await readdir(cacheRoot), []);
  store.onDownload = null;
  assert.equal((await request('routes')).items.length, 2);
  await reader.close();
  await rejects(request('routes'), 503, 'reader_closed');
});

test('missing blobs, remote errors and malformed SQLite fail with safe structured errors', async t => {
  const { request, store, records } = await setup(t);
  store.onDownload = async () => null;
  await rejects(request('routes'), 503, 'snapshot_unavailable');
  store.onDownload = async () => { throw Object.assign(new Error('SECRET_TOKEN=/private/path'), { status: 503, code: 'storage_unavailable' }); };
  await assert.rejects(request('routes'), error => error.status === 503 && error.code === 'data_unavailable' && !error.message.includes('SECRET'));
  const invalid = Buffer.from('not a SQLite file');
  store.current = { ...records[0].manifest, snapshot: { bytes: invalid.length, sha256: digest(invalid) } };
  store.onDownload = async () => ({ stream: Readable.from([invalid]) });
  await rejects(request('routes'), 503, 'data_unavailable');
});

test('a stalled download times out, destroys the stream and releases the reader queue', async t => {
  const { request, store } = await setup(t, { downloadTimeoutMs: 25 });
  const stalled = new Readable({ read() {} });
  store.onDownload = async () => ({ stream: stalled });
  await rejects(request('routes'), 503, 'data_unavailable');
  assert.equal(stalled.destroyed, true);
  store.onDownload = null;
  assert.equal((await request('routes')).items.length, 2);
});

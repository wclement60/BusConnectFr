import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtemp, mkdir, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { importGtfs } from '../src/importer.mjs';
import { snapshotVersion } from '../src/importer.mjs';
import { IDFM_FIXED_TIMETABLE_POLICY as FLEX_POLICY } from '../src/idfm-flex-policy.mjs';
import { compileCloudSnapshot } from '../src/cloud-admin.mjs';
import { createLocalStore } from '../src/local-store.mjs';
import { createHash } from 'node:crypto';
import { copyFile } from 'node:fs/promises';
import { cloneSnapshotIdentity } from '../src/snapshot-identity-clone.mjs';
import { queryApi } from '../src/api.mjs';

const BASE = {
  'agency.txt': 'agency_id,agency_name,agency_url,agency_timezone\nA,Agency A,https://a.example,Europe/Paris\nB,Agency B,https://b.example,Europe/Paris\n',
  'routes.txt': 'route_id,agency_id,route_short_name,route_long_name,route_type\nR1,A,1,First,3\nR2,B,1,Second,3\n',
  'stops.txt': 'stop_id,stop_name,stop_lat,stop_lon,parent_station,location_type\nS1,First,48.1,-1.6,,0\nS2,Middle,48.2,-1.5,,0\nS3,Last,48.3,-1.4,,0\n',
  'trips.txt': 'route_id,service_id,trip_id,trip_headsign,direction_id\nR1,WK,T1,Last,0\nR2,SPECIAL,T2,First,1\n',
  'stop_times.txt': 'trip_id,arrival_time,departure_time,stop_id,stop_sequence\nT1,23:55:00,23:55:00,S1,0\nT1,,,S2,1\nT1,25:05:00,25:05:00,S3,2\nT2,08:00:00,08:00:00,S2,0\nT2,08:20:00,08:20:00,S1,1\n',
  'calendar.txt': 'service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date\nWK,1,1,1,1,1,1,1,20261001,20261231\n',
  'calendar_dates.txt': 'service_id,date,exception_type\nWK,20261004,2\nSPECIAL,20261004,1\n',
};

async function fixture(t) {
  const directory = await mkdtemp(path.join(os.tmpdir(), 'gtfs-import-test-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  return { directory, dataDir: path.join(directory, 'data'), zipPath: path.join(directory, 'feed.zip') };
}

function writeZip(zipPath, files = BASE) {
  const entries = Array.isArray(files) ? files : Object.entries(files);
  execFileSync('python3', ['-c', 'import json,sys,zipfile\nwith zipfile.ZipFile(sys.argv[1],"w",zipfile.ZIP_DEFLATED) as z:\n for name,body in json.load(sys.stdin): z.writestr(name,body)', zipPath], {
    input: JSON.stringify(entries), encoding: 'utf8',
  });
}

function flexFixture() {
  return { ...BASE,
    'trips.txt': BASE['trips.txt'] + 'R1,WK,F1,Reservation,0\nR1,WK,F2,Reservation,0\n',
    'stop_times.txt': BASE['stop_times.txt'].split('\n').map((line, index) => !line ? '' : line + (index === 0
      ? ',pickup_type,drop_off_type,timepoint,start_pickup_drop_off_window,end_pickup_drop_off_window,pickup_booking_rule_id,drop_off_booking_rule_id' : ',0,0,1,,,,')).join('\n')
      + 'F1,,,S1,0,2,1,0,07:00:00,19:00:00,BOOK,BOOK\nF1,,,S3,1,1,2,0,07:00:00,19:00:00,BOOK,BOOK\n'
      + 'F2,08:00:00,08:00:00,S1,0,0,1,1,,,,\nF2,,,S3,1,1,2,0,08:00:00,19:00:00,BOOK,BOOK\n',
    'booking_rules.txt': 'booking_rule_id,booking_type\nBOOK,0\n',
    'transfers.txt': 'from_stop_id,to_stop_id,transfer_type,from_trip_id,to_trip_id\nS1,S2,0,F1,T1\nS1,S3,0,T1,F2\nS1,S2,0,T1,T2\n',
  };
}

test('IDFM flex policy has its own version and preserves complete source audits without inventing events', async t => {
  const paths = await fixture(t); writeZip(paths.zipPath, flexFixture());
  await assert.rejects(importGtfs({ ...paths, networkId: 'IDFM' }), { code: 'gtfs_missing_endpoint_time' });
  const result = await importGtfs({ ...paths, networkId: 'IDFM', importPolicy: FLEX_POLICY });
  assert.equal(result.importPolicy, FLEX_POLICY);
  assert.equal(result.version, snapshotVersion(result));
  assert.notEqual(result.version, snapshotVersion({ ...result, importPolicy: null }));
  assert.equal(result.counts.trips, 2); assert.equal(result.counts.stop_times, 5);
  assert.equal(result.counts.routes, 2); assert.equal(result.counts.stops, 3);
  assert.deepEqual({ ...result.excludedServices, samples: undefined, auditTables: undefined }, {
    reason: 'flex_reservation_windows_unsupported', trips: 2, stopTimes: 4, transfers: 2,
    samples: undefined, auditTables: undefined, samplesTruncated: false,
  });
  const db = new DatabaseSync(path.join(paths.dataDir, 'versions', `${result.version}.sqlite`), { readOnly: true });
  try {
    assert.deepEqual(db.prepare('SELECT trip_id FROM trips ORDER BY trip_id').all().map(x => x.trip_id), ['T1', 'T2']);
    assert.equal(db.prepare('SELECT COUNT(*) n FROM transfers').get().n, 1);
    assert.equal(db.prepare('SELECT COUNT(*) n FROM excluded_flex_windows').get().n, 3);
    assert.equal(db.prepare('SELECT COUNT(*) n FROM excluded_flex_stop_times WHERE arrival_time IS NULL AND departure_time IS NULL').get().n, 3);
    assert.equal(db.prepare("SELECT arrival_time FROM excluded_flex_stop_times WHERE trip_id='F2' AND stop_sequence=0").get().arrival_time, '08:00:00');
  } finally { db.close(); }
  await assert.rejects(importGtfs({ ...paths, networkId: 'STAR', importPolicy: FLEX_POLICY }), /Invalid network import policy/);
  assert.throws(() => snapshotVersion({ networkId: 'STAR', sourceSha256: result.sourceSha256, importPolicy: FLEX_POLICY }));
  const unchanged = await importGtfs({ ...paths, networkId: 'IDFM', importPolicy: FLEX_POLICY });
  assert.equal(unchanged.unchanged, true);
  assert.deepEqual(unchanged.excludedServices, result.excludedServices);
});

test('IDFM flex exclusion rejects invalid windows, booking references and incomplete unclassified visits', async t => {
  const edits = [
    files => { files['stop_times.txt'] = files['stop_times.txt'].replace('07:00:00,19:00:00', '19:00:00,07:00:00'); },
    files => { files['stop_times.txt'] = files['stop_times.txt'].replace('07:00:00,19:00:00', ',19:00:00'); },
    files => { files['stop_times.txt'] = files['stop_times.txt'].replace('BOOK,BOOK', 'UNKNOWN,BOOK'); },
    files => { files['stop_times.txt'] = files['stop_times.txt'].replace('BOOK,BOOK', 'BOOK,UNKNOWN'); },
    files => { delete files['booking_rules.txt']; },
    files => { files['stop_times.txt'] = files['stop_times.txt'].replace('F1,,,S1', 'F1,07:00:00,,S1'); },
    files => { files['stop_times.txt'] = files['stop_times.txt'].replace('F2,08:00:00,08:00:00', 'F2,,'); },
    files => { files['stop_times.txt'] = files['stop_times.txt'].replace('2,1,0,07:', '0,1,0,07:'); },
  ];
  for (const edit of edits) {
    const paths = await fixture(t), files = flexFixture(); edit(files); writeZip(paths.zipPath, files);
    await assert.rejects(importGtfs({ ...paths, networkId: 'IDFM', importPolicy: FLEX_POLICY }), { code: 'gtfs_invalid_flex_window' });
    await assert.rejects(readFile(path.join(paths.dataDir, 'current.json')), { code: 'ENOENT' });
  }
  const paths = await fixture(t), files = flexFixture();
  files['stop_times.txt'] = files['stop_times.txt'].replace('T1,23:55:00,23:55:00', 'T1,,');
  writeZip(paths.zipPath, files);
  await assert.rejects(importGtfs({ ...paths, networkId: 'IDFM', importPolicy: FLEX_POLICY }), { code: 'gtfs_missing_endpoint_time' });
});

test('cloud compilation and immutable local-store publication preserve the scoped policy and omission audit', async t => {
  const paths = await fixture(t); writeZip(paths.zipPath, flexFixture());
  const store = await createLocalStore({ root: path.join(paths.directory, 'store'), networkId: 'IDFM' });
  t.after(() => store.close());
  const config = { networkId: 'IDFM', sourceUrl: 'https://example.test/idfm.zip', agencyIds: [], importPolicy: FLEX_POLICY };
  const result = await compileCloudSnapshot({ config, store, tempRoot: paths.directory, assertLease: async () => {},
    download: async (_url, destination) => { await copyFile(paths.zipPath, destination); return { sha256: createHash('sha256').update(await readFile(paths.zipPath)).digest('hex') }; },
  });
  assert.equal(result.version, snapshotVersion(result));
  assert.equal(result.importPolicy, FLEX_POLICY);
  assert.equal(result.excludedServices.trips, 2);
  assert.deepEqual(await store.readVersion(result.version), result);
  const snapshot = await store.getSnapshot(result.version, result);
  assert.equal(snapshot.statusCode, 200); snapshot.stream.destroy();
  const repeat = await compileCloudSnapshot({ config, store, tempRoot: paths.directory, assertLease: async () => {},
    download: async (_url, destination) => { await copyFile(paths.zipPath, destination); return { sha256: result.sourceSha256 }; },
    importer: () => { throw new Error('existing scoped immutable version must be reused'); },
  });
  assert.deepEqual(repeat, result);
  await assert.rejects(cloneSnapshotIdentity({ current: result, sourceStore: store, targetStore: store,
    targetNetworkId: 'TBM', assertLease: async () => {}, stagingRoot: path.join(paths.directory, 'clone') }),
    /Network-scoped import policies cannot be reassigned/);
});

test('streams a multi-agency feed, keeps source IDs, >24h and missing intermediate times', async (t) => {
  const paths = await fixture(t);
  writeZip(paths.zipPath);
  const result = await importGtfs({ ...paths, networkId: 'star', sourceUrl: 'https://example.test/feed.zip' });
  assert.equal(result.unchanged, false);
  assert.equal(result.networkId, 'star');
  assert.equal(result.timezone, 'Europe/Paris');
  assert.equal(result.serviceStart, '20261001');
  assert.equal(result.serviceEnd, '20261231');
  assert.deepEqual(result.counts, { agency: 2, routes: 2, stops: 3, trips: 2, stop_times: 5, calendar: 1, calendar_dates: 2, shapes: 0 });
  const current = JSON.parse(await readFile(path.join(paths.dataDir, 'current.json'), 'utf8'));
  const version = JSON.parse(await readFile(path.join(paths.dataDir, 'versions', `${result.version}.json`), 'utf8'));
  assert.deepEqual(current, version);
  assert.equal(current.unchanged, undefined);
  const db = new DatabaseSync(path.join(paths.dataDir, 'versions', `${result.version}.sqlite`), { readOnly: true });
  try {
    assert.deepEqual(db.prepare('SELECT agency_id FROM agency ORDER BY agency_id').all().map((row) => row.agency_id), ['A', 'B']);
    assert.equal(db.prepare("SELECT departure_seconds FROM stop_times WHERE trip_id='T1' AND stop_sequence=2").get().departure_seconds, 90_300);
    assert.equal(db.prepare("SELECT departure_seconds FROM stop_times WHERE trip_id='T1' AND stop_sequence=1").get().departure_seconds, null);
    assert.equal(db.prepare('SELECT COUNT(*) AS n FROM shapes').get().n, 0);
    assert.equal(db.prepare("SELECT exception_type FROM calendar_dates WHERE service_id='WK'").get().exception_type, 2);
  } finally { db.close(); }
});

test('an explicit expanded-archive budget rejects before SQLite creation and preserves the published version', async t => {
  const paths = await fixture(t);
  writeZip(paths.zipPath);
  const old = await importGtfs({ ...paths, networkId: 'IDFM' });
  writeZip(paths.zipPath, { ...BASE, 'extra.txt': 'x'.repeat(10000) });
  await assert.rejects(importGtfs({ ...paths, networkId: 'IDFM', maxUncompressedBytes: 1024 }), /uncompressed size limit/);
  assert.equal(JSON.parse(await readFile(path.join(paths.dataDir, 'current.json'), 'utf8')).version, old.version);
  assert.ok((await readdir(path.join(paths.dataDir, 'versions'))).every(file => !file.endsWith('.tmp')));
  await assert.rejects(importGtfs({ ...paths, networkId: 'IDFM', maxUncompressedBytes: 13 * 1024 ** 3 }), /Invalid uncompressed/);
});

test('import reports aggregate parsed CSV bytes and rows while filtering agencies, then awaits validation', async t => {
  const paths = await fixture(t);
  const supported = { ...BASE,
    'stops.txt': BASE['stops.txt'].replace('First', 'Arrêt éè'),
    'stop_times.txt': BASE['stop_times.txt'] + Array.from({ length: 6000 }, (_, i) => `T1,25:10:00,25:10:00,S3,${i + 3}\n`).join('') };
  writeZip(paths.zipPath, { ...supported, 'README.md': 'This unsupported file does not count toward imported CSV bytes.' });
  const expectedBytes = Object.values(supported).reduce((sum, body) => sum + Buffer.byteLength(body), 0);
  const progress = [], stages = [];
  const result = await importGtfs({ ...paths, networkId: 'STAR', agencyIds: ['A'],
    onProgress: p => { assert.equal(stages.length, 0); progress.push(p); },
    onStage: async stage => { await new Promise(resolve => setImmediate(resolve)); stages.push(stage); },
  });
  assert.deepEqual(stages, ['validate']);
  assert.equal(result.counts.stop_times, 6003);
  assert.equal(progress.at(-1).completedBytes, expectedBytes);
  assert.equal(progress.at(-1).processedRows, 6017, 'processed rows include records excluded by agency selection');
  assert.ok(progress.every((p, i) => p.stage === 'import' && p.totalBytes === expectedBytes && p.completedBytes <= p.totalBytes
    && (i === 0 || p.completedBytes >= progress[i - 1].completedBytes)));
  assert.ok(progress.some(p => p.table === 'stop_times' && p.processedRows === 5009 && p.completedBytes < expectedBytes), 'large tables report before completing');
});

test('SQLite full during unique index creation is a size failure, never mislabeled as duplicate IDs', async t => {
  const paths = await fixture(t);
  writeZip(paths.zipPath);
  const original = DatabaseSync.prototype.exec;
  let indexAttempted = false;
  DatabaseSync.prototype.exec = function(sql) {
    if (sql.startsWith('CREATE UNIQUE INDEX "stop_times_identity"')) {
      indexAttempted = true;
      // Force a real SQLite SQLITE_FULL at the same indexing point as a large
      // production feed, without requiring a 300 MiB test artifact.
      original.call(this, `PRAGMA max_page_count = ${this.prepare('PRAGMA page_count').get().page_count}`);
    }
    return original.call(this, sql);
  };
  t.after(() => { DatabaseSync.prototype.exec = original; });
  await assert.rejects(importGtfs({ ...paths, networkId: 'STAR', maxDatabaseBytes: 300 * 1024 ** 2 }), error => {
    assert.equal(indexAttempted, true);
    assert.equal(error.code, 'snapshot_too_large');
    assert.equal(error.cause.errcode, 13);
    assert.equal(error.cause.message.includes('Duplicate'), false);
    return true;
  });
  await assert.rejects(readFile(path.join(paths.dataDir, 'current.json')), { code: 'ENOENT' });
});

test('calendar_dates-only and an omitted single agency_id are supported', async (t) => {
  const paths = await fixture(t);
  const files = {
    ...BASE,
    'agency.txt': 'agency_name,agency_url,agency_timezone\nSingle,https://example.test,Europe/Paris\n',
    'routes.txt': 'route_id,route_short_name,route_type\nR1,1,3\nR2,2,3\n',
    'calendar_dates.txt': 'service_id,date,exception_type\nWK,20261004,1\nSPECIAL,20261005,1\n',
  };
  delete files['calendar.txt'];
  writeZip(paths.zipPath, files);
  const result = await importGtfs({ ...paths, networkId: 'single' });
  assert.equal(result.counts.calendar, 0);
  assert.equal(result.serviceStart, '20261004');
  assert.equal(result.serviceEnd, '20261005');
});

test('validation failures expose only fixed table/reference codes after the validate stage', async t => {
  const cases = [
    [{ 'routes.txt': BASE['routes.txt'] + 'R1,A,duplicate,Other,3\n' }, 'gtfs_duplicate_routes'],
    [{ 'routes.txt': BASE['routes.txt'].replace('R1,A,', 'R1,PRIVATE-UNKNOWN-ID,') }, 'gtfs_reference_routes_agency_id'],
    [{ 'trips.txt': BASE['trips.txt'].replace('R1,WK,', 'UNKNOWN,WK,') }, 'gtfs_reference_trips_route_id'],
    [{ 'stop_times.txt': BASE['stop_times.txt'].replace('T1,23:55:00,23:55:00,S1,', 'T1,23:55:00,23:55:00,UNKNOWN,') }, 'gtfs_reference_stop_times_stop_id'],
    [{ 'stop_times.txt': BASE['stop_times.txt'].replace('23:55:00,23:55:00', ',') }, 'gtfs_missing_endpoint_time'],
    [{ 'agency.txt': BASE['agency.txt'].replace('B,Agency B,https://b.example,Europe/Paris', 'B,Agency B,https://b.example,Europe/London') }, 'gtfs_multiple_timezones'],
  ];
  for (const [changes, code] of cases) {
    const paths = await fixture(t), stages = [];
    writeZip(paths.zipPath, { ...BASE, ...changes });
    await assert.rejects(importGtfs({ ...paths, networkId: 'IDFM', onStage: stage => stages.push(stage) }), error => {
      assert.equal(error.code, code);
      assert.equal(error.code.includes('PRIVATE'), false);
      return true;
    });
    assert.deepEqual(stages, ['validate']);
    await assert.rejects(readFile(path.join(paths.dataDir, 'current.json')), { code: 'ENOENT' });
  }
});

test('identical verified network/schema/source skips rebuilding the immutable version', async (t) => {
  const paths = await fixture(t);
  writeZip(paths.zipPath);
  const first = await importGtfs({ ...paths, networkId: 'star' });
  const second = await importGtfs({ ...paths, networkId: 'star' });
  assert.equal(second.unchanged, true);
  assert.equal(second.version, first.version);
  assert.equal(second.generatedAt, first.generatedAt);
  assert.equal((await readdir(path.join(paths.dataDir, 'versions'))).filter((name) => name.endsWith('.sqlite')).length, 1);
  await assert.rejects(importGtfs({ ...paths, networkId: 'different-network' }), /another network/);
});

test('new manifests persist exact coordinate aggregates after agency filtering, including station parents', async t => {
  const paths = await fixture(t);
  const files = { ...BASE, 'stops.txt': BASE['stops.txt'].replace('S3,Last,48.3,-1.4,,0', 'S3,Last,48.3,-1.4,PARENT,0')
    + 'PARENT,Station,48.4,-1.3,,1\nUNUSED,Other,1,2,,0\nMISSING,Without coordinates,,,,1\n' };
  writeZip(paths.zipPath, files);
  const all = await importGtfs({ ...paths, networkId: 'STAR' });
  const selected = await importGtfs({ ...paths, networkId: 'STAR', agencyIds: ['A'] });
  assert.equal(all.stopBounds.count, 5, 'missing coordinates are excluded, station locations retained');
  assert.equal(all.stopBounds.minLat, 1);
  assert.equal(all.stopBounds.maxLon, 2);
  assert.equal(selected.stopBounds.count, 4);
  assert.equal(selected.stopBounds.minLat, 48.1);
  assert.equal(selected.stopBounds.maxLat, 48.4);
  assert.equal(selected.stopBounds.minLon, -1.6);
  assert.equal(selected.stopBounds.maxLon, -1.3);
  for (const manifest of [all, selected]) {
    const aggregate = queryApi({ dataDir: paths.dataDir, networkId: 'STAR' },
      `/v1/networks/STAR/stop-bounds?version=${manifest.version}`);
    const { networkId, version, generatedAt, ...fields } = aggregate;
    assert.deepEqual(manifest.stopBounds, fields, 'manifest and SQL endpoint must have exactly the same semantics');
    const sidecar = JSON.parse(await readFile(path.join(paths.dataDir, 'versions', `${manifest.version}.json`), 'utf8'));
    assert.deepEqual(sidecar.stopBounds, fields);
    const db = new DatabaseSync(path.join(paths.dataDir, 'versions', `${manifest.version}.sqlite`), { readOnly: true });
    try {
      const embedded = JSON.parse(db.prepare("SELECT value FROM metadata WHERE key='manifest'").get().value);
      assert.deepEqual(embedded.stopBounds, fields, 'aggregate must be protected by the immutable snapshot hash');
    } finally { db.close(); }
  }
});

test('coordinate-free manifests retain explicit empty aggregates', async t => {
  const paths = await fixture(t);
  writeZip(paths.zipPath, { ...BASE,
    'stops.txt': 'stop_id,stop_name,stop_lat,stop_lon,location_type\nS1,First,,,1\nS2,Middle,,,1\nS3,Last,,,1\n' });
  const manifest = await importGtfs({ ...paths, networkId: 'EMPTY-COORDS' });
  assert.deepEqual(manifest.stopBounds, { count: 0, minLat: null, maxLat: null, minLon: null,
    maxLon: null, centerLat: null, centerLon: null });
});

test('existing schema-1 snapshots without aggregates are reused without rewriting their bytes', async t => {
  const paths = await fixture(t);
  writeZip(paths.zipPath);
  const first = await importGtfs({ ...paths, networkId: 'LEGACY' });
  const dbPath = path.join(paths.dataDir, 'versions', `${first.version}.sqlite`);
  // Build an old-format fixture; production import must never alter this file.
  const db = new DatabaseSync(dbPath);
  try {
    const metadata = JSON.parse(db.prepare("SELECT value FROM metadata WHERE key='manifest'").get().value);
    delete metadata.stopBounds;
    db.prepare("UPDATE metadata SET value=? WHERE key='manifest'").run(JSON.stringify(metadata));
  } finally { db.close(); }
  const before = await readFile(dbPath);
  const reused = await importGtfs({ ...paths, networkId: 'LEGACY' });
  assert.equal(reused.unchanged, true);
  assert.equal(reused.version, first.version);
  assert.equal(reused.stopBounds, undefined);
  assert.deepEqual(await readFile(dbPath), before);
  const result = queryApi({ dataDir: paths.dataDir, networkId: 'LEGACY' },
    `/v1/networks/LEGACY/stop-bounds?version=${reused.version}`);
  assert.equal(result.count, 3, 'legacy snapshots still support the SQL fallback');
});

test('a missing or interrupted version manifest is recovered from the verified SQLite metadata', async (t) => {
  const paths = await fixture(t);
  writeZip(paths.zipPath);
  const first = await importGtfs({ ...paths, networkId: 'star' });
  const target = path.join(paths.dataDir, 'versions', `${first.version}.json`);
  const original = await readFile(target, 'utf8');
  for (const failure of ['partial', 'missing', 'wrong-content']) {
    if (failure === 'missing') await rm(target);
    else await writeFile(target, failure === 'partial' ? '{"schemaVersion":1,"version":' : '{"schemaVersion":99}');
    const recovered = await importGtfs({ ...paths, networkId: 'star' });
    assert.equal(recovered.unchanged, true);
    assert.equal(recovered.generatedAt, first.generatedAt);
    assert.equal(await readFile(target, 'utf8'), original);
    assert.equal((await readdir(path.join(paths.dataDir, 'versions'))).some((name) => name.endsWith('.tmp')), false);
  }
});

test('new version is published while the old SQLite snapshot remains readable', async (t) => {
  const paths = await fixture(t);
  writeZip(paths.zipPath);
  const first = await importGtfs({ ...paths, networkId: 'star' });
  writeZip(paths.zipPath, { ...BASE, 'routes.txt': BASE['routes.txt'].replace('First', 'Updated') });
  const second = await importGtfs({ ...paths, networkId: 'star' });
  assert.notEqual(first.version, second.version);
  assert.equal(second.unchanged, false);
  const current = JSON.parse(await readFile(path.join(paths.dataDir, 'current.json'), 'utf8'));
  assert.equal(current.version, second.version);
  const old = new DatabaseSync(path.join(paths.dataDir, 'versions', `${first.version}.sqlite`), { readOnly: true });
  try { assert.equal(old.prepare("SELECT route_long_name FROM routes WHERE route_id='R1'").get().route_long_name, 'First'); }
  finally { old.close(); }
});

for (const [label, mutate, pattern] of [
  ['missing stop reference', (files) => { files['stop_times.txt'] = files['stop_times.txt'].replace('S3,2', 'UNKNOWN,2'); }, /Invalid reference: stop_times stop_id/],
  ['missing service reference', (files) => { files['trips.txt'] = files['trips.txt'].replace('R1,WK,T1', 'R1,MISSING,T1'); }, /Invalid reference: trips service_id/],
  ['missing route reference', (files) => { files['trips.txt'] = files['trips.txt'].replace('R1,WK,T1', 'MISSING,WK,T1'); }, /Invalid reference: trips route_id/],
  ['malformed clock', (files) => { files['stop_times.txt'] = files['stop_times.txt'].replace('25:05:00', '25:65:00'); }, /Invalid GTFS clock/],
  ['missing time columns', (files) => { files['stop_times.txt'] = 'trip_id,stop_id,stop_sequence\nT1,S1,0\nT1,S3,1\nT2,S2,0\nT2,S1,1\n'; }, /missing column arrival_time/],
  ['missing departure_time column', (files) => { files['stop_times.txt'] = files['stop_times.txt'].split('\n').map((line) => line.split(',').filter((_, index) => index !== 2).join(',')).join('\n'); }, /missing column departure_time/],
  ['missing first-stop arrival', (files) => { files['stop_times.txt'] = files['stop_times.txt'].replace('T1,23:55:00,23:55:00', 'T1,,23:55:00'); }, /first and last stops require/],
  ['missing last-stop departure', (files) => { files['stop_times.txt'] = files['stop_times.txt'].replace('T1,25:05:00,25:05:00', 'T1,25:05:00,'); }, /first and last stops require/],
  ['duplicate trip ID', (files) => { files['trips.txt'] += 'R1,WK,T1,Last,0\n'; }, /Duplicate IDs in trips/],
  ['frequencies unsupported', (files) => { files['frequencies.txt'] = 'trip_id,start_time,end_time,headway_secs\nT1,08:00:00,12:00:00,600\n'; }, /frequencies.txt is unsupported/],
]) {
  test(`${label} cannot replace the published feed`, async (t) => {
    const paths = await fixture(t);
    writeZip(paths.zipPath);
    await importGtfs({ ...paths, networkId: 'star' });
    const before = await readFile(path.join(paths.dataDir, 'current.json'), 'utf8');
    const files = { ...BASE };
    mutate(files);
    writeZip(paths.zipPath, files);
    await assert.rejects(importGtfs({ ...paths, networkId: 'star' }), pattern);
    assert.equal(await readFile(path.join(paths.dataDir, 'current.json'), 'utf8'), before);
    assert.equal((await readdir(paths.dataDir)).includes('.import.lock'), false);
    assert.equal((await readdir(path.join(paths.dataDir, 'versions'))).some((name) => name.endsWith('.tmp')), false);
  });
}

test('duplicate ZIP basenames and invalid ZIP retain the previous manifest', async (t) => {
  const paths = await fixture(t);
  writeZip(paths.zipPath);
  await importGtfs({ ...paths, networkId: 'star' });
  const before = await readFile(path.join(paths.dataDir, 'current.json'), 'utf8');
  writeZip(paths.zipPath, [...Object.entries(BASE), ['nested/stops.txt', BASE['stops.txt']]]);
  await assert.rejects(importGtfs({ ...paths, networkId: 'star' }), /Duplicate ZIP basename/);
  await writeFile(paths.zipPath, 'not a zip');
  await assert.rejects(importGtfs({ ...paths, networkId: 'star' }));
  assert.equal(await readFile(path.join(paths.dataDir, 'current.json'), 'utf8'), before);
});

test('an existing local lock is never automatically taken over', async (t) => {
  const paths = await fixture(t);
  writeZip(paths.zipPath);
  await mkdir(path.join(paths.dataDir, '.import.lock'), { recursive: true });
  await writeFile(path.join(paths.dataDir, '.import.lock', 'owner.json'), '{"pid":-1}');
  await assert.rejects(importGtfs({ ...paths, networkId: 'star' }), /import lock already exists/);
  assert.equal(await readFile(path.join(paths.dataDir, '.import.lock', 'owner.json'), 'utf8'), '{"pid":-1}');
});


test('agency selection streams only selected journeys, preserves IDs and retained station parents', async t => {
  const paths = await fixture(t);
  const files = { ...BASE, 'stops.txt': BASE['stops.txt'].replace('S3,Last,48.3,-1.4,,0', 'S3,Last,48.3,-1.4,PARENT,0')
    + 'PARENT,Station,48.3,-1.4,,1\nUNUSED,Other,48.0,-1.0,,0\n' };
  writeZip(paths.zipPath, files);
  const all = await importGtfs({ ...paths, networkId: 'STAR' });
  const selected = await importGtfs({ ...paths, networkId: 'STAR', agencyIds: ['A'] });
  assert.notEqual(all.version, selected.version);
  assert.deepEqual(selected.agencyIds, ['A']);
  assert.equal(selected.counts.routes, 1);
  assert.equal(selected.counts.trips, 1);
  assert.equal(selected.counts.stop_times, 3);
  assert.equal(selected.counts.stops, 4);
  const db = new DatabaseSync(path.join(paths.dataDir, 'versions', `${selected.version}.sqlite`), { readOnly: true });
  try {
    assert.deepEqual(db.prepare('SELECT trip_id FROM trips').all().map(row => row.trip_id), ['T1']);
    assert.equal(db.prepare('SELECT departure_time FROM stop_times WHERE stop_sequence = 2').get().departure_time, '25:05:00');
    assert.ok(db.prepare("SELECT 1 FROM stops WHERE stop_id='PARENT'").get());
    assert.equal(db.prepare("SELECT 1 FROM stops WHERE stop_id='UNUSED'").get(), undefined);
  } finally { db.close(); }
  const before = await readFile(path.join(paths.dataDir, 'current.json'), 'utf8');
  await assert.rejects(importGtfs({ ...paths, networkId: 'STAR', agencyIds: ['UNKNOWN'] }), /Unknown selected agency/);
  assert.equal(await readFile(path.join(paths.dataDir, 'current.json'), 'utf8'), before);
  const secondNetwork = await importGtfs({ ...paths, dataDir: path.join(paths.directory, 'second'), networkId: 'SECOND', agencyIds: ['A'] });
  assert.notEqual(secondNetwork.version, selected.version);
});

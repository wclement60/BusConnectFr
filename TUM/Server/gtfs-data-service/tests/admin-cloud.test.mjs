import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { tmpdir } from 'node:os';
import { spawnSync } from 'node:child_process';
import { DatabaseSync } from 'node:sqlite';
import { createCloudStore, CloudConflictError, STATE_KEY } from '../src/cloud-store.mjs';
import { createCloudAdmin, createCloudAdminHandler, compileCloudSnapshot, LEASE_MS } from '../src/cloud-admin.mjs';
import { importGtfs, schemaVersion } from '../src/importer.mjs';

const SECRET = 'admin-test-'.repeat(5), CRON = 'cron-test-'.repeat(5);
const hash = (bytes) => createHash('sha256').update(bytes).digest('hex');
function manifest(letter = 'a') {
  return { schemaVersion: 1, networkId: 'STAR', version: letter.repeat(64), sourceSha256: '1'.repeat(64),
    sourceUrl: 'https://never-expose.example/source.zip', generatedAt: '2026-10-05T01:00:00.000Z',
    timezone: 'Europe/Paris', serviceStart: '20261001', serviceEnd: '20261031', counts: { trips: 3 },
    snapshot: { bytes: 1024, sha256: '2'.repeat(64) } };
}
function deferred() {
  let resolve, reject;
  const promise = new Promise((yes, no) => { resolve = yes; reject = no; });
  return { promise, resolve, reject };
}
function memorySDK() {
  // Real SDK subclasses keep Error.name == 'Error'; instanceof must work.
  class BlobPreconditionFailedError extends Error {}
  const files = new Map(), calls = [];
  let serial = 0, rejectNext = false;
  return {
    files, calls, BlobPreconditionFailedError,
    failNextWrite() { rejectNext = true; },
    async get(key, options) {
      calls.push({ method: 'get', key, options });
      const item = files.get(key);
      if (!item) return null;
      // Reproduce Blob/CDN compression: HTTP's representation validator differs
      // from the storage validator once JSON becomes large enough to compress.
      const compressed = key.endsWith('.json') && item.bytes.length > 1024
        && options.headers?.['Accept-Encoding'] !== 'identity';
      return { statusCode: 200, headers: new Headers(compressed ? { 'content-encoding': 'br' } : {}),
        blob: { etag: compressed ? `W/${item.etag}` : item.etag, size: item.bytes.length, pathname: key },
        stream: new ReadableStream({ start(controller) { controller.enqueue(item.bytes); controller.close(); } }) };
    },
    async put(key, body, options) {
      calls.push({ method: 'put', key, options });
      let bytes;
      if (typeof body === 'string') bytes = Buffer.from(body);
      else { const parts = []; for await (const part of body) parts.push(Buffer.from(part)); bytes = Buffer.concat(parts); }
      if (rejectNext) { rejectNext = false; throw new Error(`SDK credentials must stay hidden ${SECRET}`); }
      const previous = files.get(key);
      if (options.ifMatch !== undefined && previous?.etag !== options.ifMatch) throw new BlobPreconditionFailedError();
      if (!options.allowOverwrite && previous) throw new Error('generic create-only collision');
      const etag = `"${++serial}"`;
      files.set(key, { bytes, etag });
      return { etag, pathname: key };
    },
  };
}
async function fixture(options = {}) {
  const sdk = memorySDK();
  const store = await createCloudStore({ sdk });
  const admin = createCloudAdmin({ store, worker: async () => manifest(), logger: () => {}, ...options });
  const pending = [];
  const handle = createCloudAdminHandler({ admin, adminToken: SECRET, cronToken: CRON, waitUntil: (promise) => pending.push(promise) });
  const request = (pathname, { method = 'GET', body, token = SECRET, headers = {} } = {}) => handle(new Request(`https://gtfs.example${pathname}`, {
    method, headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), ...(body !== undefined ? { 'Content-Type': 'application/json' } : {}), ...headers },
    ...(body !== undefined ? { body: typeof body === 'string' ? body : JSON.stringify(body) } : {}),
  }));
  return { sdk, store, admin, pending, handle, request };
}

test('Blob private CAS supports bootstrap races and real SDK Error subclass identity', async () => {
  const { sdk, store } = await fixture();
  const writes = await Promise.allSettled([store.writeJSON('test.json', { n: 1 }), store.writeJSON('test.json', { n: 2 })]);
  assert.equal(writes.filter((r) => r.status === 'fulfilled').length, 1);
  assert.ok(writes.find((r) => r.status === 'rejected').reason instanceof CloudConflictError);
  const first = await store.readJSON('test.json');
  await store.writeJSON('test.json', { n: 3 }, { ifMatch: first.etag });
  await assert.rejects(store.writeJSON('test.json', { n: 4 }, { ifMatch: first.etag }), CloudConflictError);
  assert.equal((await store.readJSON('test.json')).value.n, 3);
  assert.ok(sdk.calls.every((c) => c.options.access === 'private'));
  assert.ok(sdk.calls.filter((c) => c.method === 'get').every((c) => c.options.useCache === false));
  assert.ok(sdk.calls.filter((c) => c.method === 'put').every((c) => c.options.addRandomSuffix === false));
});

test('auth and method/body limits cannot queue work or reveal source URLs and secrets', async () => {
  const { sdk, request, pending, admin } = await fixture();
  for (const token of [null, 'wrong', SECRET.slice(1)]) {
    assert.equal((await request('/admin/import', { method: 'POST', body: {}, token })).status, 401);
    assert.equal((await request('/admin/status', { token })).status, 401);
  }
  assert.equal(sdk.calls.length, 0);
  assert.equal((await request('/admin/import')).status, 405);
  assert.equal((await request('/admin/import', { method: 'POST', body: { sourceUrl: 'http://127.0.0.1/' } })).status, 400);
  assert.equal((await request('/admin/import', { method: 'POST', body: '{}'.padEnd(5000) })).status, 413);
  assert.equal((await request('/admin/import', { method: 'POST', body: '[]' })).status, 400);
  assert.equal((await request('/admin/import?sourceUrl=x', { method: 'POST', body: {} })).status, 400);
  assert.equal((await request('/admin/schedule', { method: 'PUT', body: { enabled: true, intervalMinutes: 1 } })).status, 400);
  assert.equal((await request('/admin/cron')).status, 401);
  assert.equal(pending.length, 0);
  const response = await request('/admin/status');
  assert.equal(response.headers.get('access-control-allow-origin'), null);
  assert.equal((await response.json()).schedule.enabled, false);
  const disabled = createCloudAdminHandler({ admin, adminToken: undefined });
  assert.equal((await disabled(new Request('https://gtfs.example/admin/status'))).status, 404);
});

test('large compressed metadata uses the original ETag and preserves stale-writer rejection', async () => {
  const { sdk, store, admin } = await fixture({ worker: async () => ({ ...manifest(),
    counts: { agencies: 1, routes: 151, stops: 2830, trips: 32980, stopTimes: 795329, shapes: 297130,
      calendar: 50, calendarDates: 335 } }) });
  await (await admin.startImport()).run();
  const key = `gtfs/STAR/${STATE_KEY}`;
  assert.ok(sdk.files.get(key).bytes.length > 1024);
  const compressed = await sdk.get(key, { access: 'private', useCache: false });
  assert.ok(compressed.blob.etag.startsWith('W/'));
  await compressed.stream.cancel();
  const before = await store.readJSON(STATE_KEY);
  assert.equal(before.etag, sdk.files.get(key).etag);
  await admin.updateSchedule({ enabled: true, intervalMinutes: 360 });
  const after = await admin.getStatus();
  assert.equal(after.schedule.enabled, true);
  assert.equal(after.lastJob.status, 'succeeded');
  assert.equal(after.manifest.version, before.value.current.version);
  await assert.rejects(store.writeJSON(STATE_KEY, before.value, { ifMatch: before.etag }), CloudConflictError);
  assert.equal((await admin.getStatus()).schedule.enabled, true);
  const reads = sdk.calls.filter((call) => call.method === 'get' && call.options.headers);
  assert.ok(reads.length > 0 && reads.every((call) => call.options.headers['Accept-Encoding'] === 'identity'));
});

test('two instances admit one job, keep reads responsive and never publish partial/failing work', async () => {
  const entered = deferred(), finish = deferred();
  const { store, admin, request, pending } = await fixture({ worker: async () => { entered.resolve(); return finish.promise; } });
  const second = createCloudAdmin({ store, worker: async () => manifest('b') });
  const initial = await admin.getStatus();
  assert.equal(initial.manifest, null);
  const [a, b] = await Promise.allSettled([admin.startImport(), second.startImport()]);
  assert.equal([a, b].filter((r) => r.status === 'fulfilled').length, 1);
  assert.equal([a, b].find((r) => r.status === 'rejected').reason.code, 'import_running');
  const job = [a, b].find((r) => r.status === 'fulfilled').value;
  // Both controllers use the same deferred worker for this assertion's winner.
  const firstRun = job.run();
  if (a.status === 'fulfilled') {
    await entered.promise;
    assert.equal((await admin.getStatus()).activeJob.status, 'running');
    assert.equal((await request('/admin/import', { method: 'POST', body: {} })).status, 409);
    await admin.updateSchedule({ enabled: true, intervalMinutes: 60 });
    finish.resolve(manifest());
  }
  await firstRun;
  assert.equal((await admin.getStatus()).lastJob.status, 'succeeded');
  assert.equal(pending.length, 0);
  const before = await store.readCurrent();
  const failing = createCloudAdmin({ store, worker: async () => { throw new Error(`${SECRET} ${before.sourceUrl}`); } });
  await (await failing.startImport()).run();
  const failed = await failing.getStatus();
  assert.equal(failed.lastJob.status, 'failed');
  assert.equal(failed.lastJob.error, 'import_failed');
  assert.deepEqual(await store.readCurrent(), before);
  assert.equal(JSON.stringify(failed).includes(SECRET), false);
  assert.equal(JSON.stringify(failed).includes('https://'), false);
});

test('expired worker is fenced after restart and cannot publish or change a new job', async () => {
  let now = Date.parse('2026-10-05T00:00:00Z');
  const entered = deferred(), finish = deferred();
  const { store, admin } = await fixture({ now: () => now, worker: async () => { entered.resolve(); return finish.promise; } });
  const first = await admin.startImport(), run = first.run();
  await entered.promise;
  now += LEASE_MS + 1;
  const restarted = createCloudAdmin({ store, now: () => now, worker: async () => manifest('b') });
  assert.equal((await restarted.getStatus()).lastJob.error, 'interrupted');
  const next = await restarted.startImport();
  await next.run();
  finish.resolve(manifest('a'));
  await run;
  const state = await restarted.getStatus();
  assert.equal(state.manifest.version, 'b'.repeat(64));
  assert.equal(state.lastJob.id, next.job.id);
  assert.equal(state.lastJob.status, 'succeeded');
  assert.equal(state.history[1].error, 'interrupted');
  assert.equal(state.activeJob, null);
});

test('cron obeys persisted schedule, disabled default, unchanged versions and preview isolation', async () => {
  let now = Date.parse('2026-10-05T00:00:00Z');
  const { store, admin, request, pending, sdk } = await fixture({ now: () => now });
  assert.deepEqual(await (await request('/admin/cron', { token: CRON })).json(), { skipped: true });
  assert.equal(pending.length, 0);
  await admin.updateSchedule({ enabled: true, intervalMinutes: 360 });
  assert.equal((await admin.getStatus()).schedule.nextRunAt, '2026-10-05T06:00:00.000Z');
  assert.equal(await admin.cron(), null);
  now += 360 * 60_000;
  const response = await request('/admin/cron', { token: CRON });
  assert.equal(response.status, 202);
  await Promise.all(pending);
  assert.equal((await admin.getStatus()).schedule.nextRunAt, '2026-10-05T12:00:00.000Z');
  await (await admin.startImport()).run();
  assert.equal((await admin.getStatus()).lastJob.unchanged, true);
  await admin.updateSchedule({ enabled: false, intervalMinutes: 1440 });
  const restarted = createCloudAdmin({ store, now: () => now });
  assert.deepEqual((await restarted.getStatus()).schedule, { enabled: false, intervalMinutes: 1440, nextRunAt: null });
  const preview = createCloudAdmin({ store, environment: 'preview' });
  const writes = sdk.calls.filter((c) => c.method === 'put').length;
  await assert.rejects(preview.startImport(), (error) => error.code === 'preview_read_only');
  await assert.rejects(preview.cron(), (error) => error.code === 'preview_read_only');
  await assert.rejects(preview.updateSchedule({ enabled: true, intervalMinutes: 60 }), (error) => error.code === 'preview_read_only');
  assert.equal(sdk.calls.filter((c) => c.method === 'put').length, writes);
});

test('snapshot upload orphan is recoverable and an immutable version winner stays consistent', async (t) => {
  const directory = await mkdtemp(path.join(tmpdir(), 'gtfs-cloud-orphan-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  const { store, sdk } = await fixture();
  const first = Buffer.from('first sqlite artifact'), second = Buffer.from('second sqlite artifact');
  const file = path.join(directory, 'snapshot.sqlite');
  const version = 'a'.repeat(64);
  await writeFile(file, first);
  await store.putSnapshot(version, file, hash(first));
  // Crash here: no manifest. Retry may have another generatedAt/SQLite digest.
  assert.equal(await store.readVersion(version), null);
  await writeFile(file, second);
  await store.putSnapshot(version, file, hash(second));
  const winner = { ...manifest(), snapshot: { bytes: second.length, sha256: hash(second) } };
  assert.deepEqual(await store.putVersion(winner), winner);
  const loser = { ...manifest(), snapshot: { bytes: first.length, sha256: hash(first) } };
  assert.deepEqual(await store.putVersion(loser), winner);
  const snapshot = await store.getSnapshot(version);
  assert.deepEqual(Buffer.from(await new Response(snapshot.stream).arrayBuffer()), second);
  const requests = sdk.calls.filter((c) => c.method === 'put' && c.key.endsWith('.sqlite'));
  assert.equal(requests.length, 2);
  assert.ok(requests.every((c) => c.options.multipart && c.options.allowOverwrite === false));
});

test('worker compiles a bounded real SQLite, uploads digest metadata and skips unchanged ZIPs', async (t) => {
  const directory = await mkdtemp(path.join(tmpdir(), 'gtfs-cloud-worker-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  const zip = path.join(directory, 'feed.zip');
  const files = {
    'agency.txt': 'agency_id,agency_name,agency_url,agency_timezone\nA,STAR,https://example.test,Europe/Paris\n',
    'routes.txt': 'route_id,agency_id,route_type\nR,A,3\n',
    'stops.txt': 'stop_id,stop_name,stop_lat,stop_lon\nS,Stop,48,-1\n',
    'trips.txt': 'route_id,service_id,trip_id\nR,D,T\n',
    'stop_times.txt': 'trip_id,arrival_time,departure_time,stop_id,stop_sequence\nT,25:00:00,25:00:00,S,1\n',
    'calendar_dates.txt': 'service_id,date,exception_type\nD,20261005,1\n',
  };
  const result = spawnSync('python3', ['-c', 'import json,sys,zipfile\nwith zipfile.ZipFile(sys.argv[1],"w",zipfile.ZIP_DEFLATED) as z:\n for n,b in json.load(sys.stdin).items(): z.writestr(n,b)', zip], { input: JSON.stringify(files) });
  assert.equal(result.status, 0);
  const zipBytes = await readFile(zip), sha = hash(zipBytes);
  const { store } = await fixture();
  let checks = 0, imports = 0;
  const stages = [], progress = [];
  const work = { store, current: null, assertLease: async () => { checks++; }, onStage: (stage) => stages.push(stage),
    onProgress: (value) => progress.push(value),
    download: async (url, dest, limits) => {
      assert.match(url, /^https:\/\/eu\.ftp\.opendatasoft\.com\/star\//);
      assert.equal(limits.maxBytes, 64 * 1024 ** 2);
      await writeFile(dest, zipBytes); return { sha256: sha };
    },
    importer: async (options) => { imports++; assert.equal(options.maxDatabaseBytes, 300 * 1024 ** 2); return importGtfs(options); },
  };
  const built = await compileCloudSnapshot(work);
  assert.deepEqual(stages, ['download', 'import', 'validate', 'upload']);
  assert.ok(progress.length >= Object.keys(files).length * 2);
  assert.equal(progress.at(-1).stage, 'import');
  assert.equal(progress.at(-1).completedBytes, Object.values(files).reduce((sum, value) => sum + Buffer.byteLength(value), 0));
  assert.equal(progress.at(-1).totalBytes, progress.at(-1).completedBytes);
  assert.equal(progress.at(-1).processedRows, 6);
  assert.equal(imports, 1);
  assert.ok(checks >= 3);
  assert.equal(built.version, hash(JSON.stringify({ schemaVersion, networkId: 'STAR', sourceSha256: sha })));
  const snapshot = await store.getSnapshot(built.version);
  const bytes = Buffer.from(await new Response(snapshot.stream).arrayBuffer());
  assert.equal(bytes.length, built.snapshot.bytes);
  assert.equal(hash(bytes), built.snapshot.sha256);
  const local = path.join(directory, 'verify.sqlite'); await writeFile(local, bytes);
  const db = new DatabaseSync(local, { readOnly: true });
  assert.equal(db.prepare('PRAGMA quick_check').get().quick_check, 'ok');
  assert.equal(db.prepare('SELECT departure_seconds FROM stop_times').get().departure_seconds, 25 * 3600);
  db.close();
  const completedProgressCount = progress.length, completedStageCount = stages.length;
  assert.deepEqual(await compileCloudSnapshot({ ...work, current: built }), built);
  assert.equal(imports, 1);
  assert.equal(progress.length, completedProgressCount);
  assert.deepEqual(stages.slice(completedStageCount), ['download']);
  await assert.rejects(importGtfs({ zipPath: zip, dataDir: path.join(directory, 'limited'), networkId: 'STAR', maxDatabaseBytes: 4096 }),
    { code: 'snapshot_too_large' });
});

test('job history is bounded and Blob failures remain generic at the HTTP boundary', async () => {
  const { admin, sdk, request } = await fixture();
  for (let index = 0; index < 23; index++) await (await admin.startImport()).run();
  assert.equal((await admin.getStatus()).history.length, 20);
  sdk.failNextWrite();
  const response = await request('/admin/import', { method: 'POST', body: {} });
  assert.equal(response.status, 503);
  const text = await response.text();
  assert.equal(text.includes(SECRET), false);
  assert.equal(text.includes('SDK'), false);
});

test('import diagnostics expose only known stages and allowlisted error codes', async () => {
  const lines = [];
  const { admin, store } = await fixture({ logger: (line) => lines.push(line), worker: async ({ onStage }) => {
    onStage('download'); onStage(SECRET); onStage('import');
    throw Object.assign(new Error(SECRET), { name: SECRET, code: SECRET });
  } });
  await (await admin.startImport()).run();
  assert.equal(lines.some((line) => line.includes(SECRET)), false);
  assert.deepEqual(JSON.parse(lines.at(-1)), { event: 'gtfs_import', stage: 'import', outcome: 'failed', code: 'unexpected_error' });
  const timeout = createCloudAdmin({ store, logger: (line) => lines.push(line), worker: async ({ onStage }) => {
    onStage('upload'); throw Object.assign(new Error(SECRET), { code: 'ETIMEDOUT' });
  } });
  await (await timeout.startImport()).run();
  assert.deepEqual(JSON.parse(lines.at(-1)), { event: 'gtfs_import', stage: 'upload', outcome: 'failed', code: 'ETIMEDOUT' });
  const success = createCloudAdmin({ store, logger: (line) => lines.push(line), worker: async () => manifest() });
  await (await success.startImport()).run();
  assert.deepEqual(JSON.parse(lines.at(-1)), { event: 'gtfs_import', stage: 'published', outcome: 'succeeded' });
  const brokenLogger = createCloudAdmin({ store, logger: () => { throw new Error(SECRET); }, worker: async () => manifest() });
  await (await brokenLogger.startImport()).run();
  assert.equal((await brokenLogger.getStatus()).lastJob.status, 'succeeded');
});

test('progress is throttled, stage-specific, sanitized and never overwrites a terminal job', async () => {
  let time = Date.parse('2026-10-06T12:00:00Z'), lateProgress;
  const { admin, sdk } = await fixture({ now: () => time, worker: async ({ onStage, onProgress }) => {
    lateProgress = onProgress;
    await onStage('download');
    const start = sdk.calls.filter(call => call.method === 'put').length;
    await Promise.all(Array.from({ length: 100 }, (_, i) => onProgress({ stage: 'download', completedBytes: i, totalBytes: 1000 })));
    assert.equal(sdk.calls.filter(call => call.method === 'put').length, start);
    time += 10_000;
    await onProgress({ stage: 'download', completedBytes: 450, totalBytes: null, sourceUrl: SECRET });
    assert.deepEqual((await admin.getStatus()).activeJob.progress, {
      stage: 'download', updatedAt: new Date(time).toISOString(), completedBytes: 450, totalBytes: null, table: null, processedRows: null,
    });
    await onProgress({ stage: 'import', completedBytes: 25, totalBytes: 100, processedRows: 7, table: 'stop_times', sourceUrl: SECRET });
    assert.equal((await admin.getStatus()).activeJob.progress.table, 'stop_times');
    time += 10_000;
    await onProgress({ stage: 'import', completedBytes: Infinity, totalBytes: -2, processedRows: 'secret', table: SECRET });
    const safe = (await admin.getStatus()).activeJob.progress;
    assert.deepEqual([safe.completedBytes, safe.totalBytes, safe.processedRows, safe.table], [null, null, null, null]);
    await onStage('validate');
    await onProgress({ stage: 'download', completedBytes: 999, totalBytes: 1000 });
    assert.equal((await admin.getStatus()).activeJob.progress.stage, 'validate');
    assert.equal(JSON.stringify(await admin.getStatus()).includes(SECRET), false);
    return manifest();
  } });
  const job = await admin.startImport();
  assert.equal(job.job.progress, null);
  await job.run();
  const writes = sdk.calls.filter(call => call.method === 'put').length;
  time += 10_000;
  await lateProgress({ stage: 'publish', completedBytes: 999 });
  assert.equal(sdk.calls.filter(call => call.method === 'put').length, writes);
  assert.equal((await admin.getStatus()).lastJob.status, 'succeeded');
});

test('status accepts historical jobs without progress and strips unsafe persisted telemetry', async () => {
  const { store, admin } = await fixture();
  await (await admin.startImport()).run();
  async function replace(progress, omit = false) {
    const document = await store.readJSON(STATE_KEY);
    if (omit) delete document.value.jobs[0].progress;
    else document.value.jobs[0].progress = progress;
    await store.writeJSON(STATE_KEY, document.value, { ifMatch: document.etag });
    return (await admin.getStatus()).lastJob.progress;
  }
  assert.equal(await replace(null, true), null);
  assert.equal(await replace({ stage: SECRET, updatedAt: '2026-10-06T12:00:00.000Z' }), null);
  assert.equal(await replace({ stage: 'import', updatedAt: SECRET }), null);
  assert.equal(await replace({ stage: 'import', updatedAt: '2026-02-30T12:00:00.000Z' }), null);
  const safe = await replace({ stage: 'upload', updatedAt: '2026-10-06T12:00:00.000Z', completedBytes: 1, totalBytes: 2,
    table: 'stops', processedRows: 1, url: SECRET });
  assert.deepEqual(safe, { stage: 'upload', updatedAt: '2026-10-06T12:00:00.000Z', completedBytes: null, totalBytes: null, table: null, processedRows: null });
});

test('progress storage failures do not mask import success or the original import failure', async () => {
  let shouldFailImport = false;
  const { admin, sdk } = await fixture({ worker: async ({ onStage }) => {
    sdk.failNextWrite();
    await onStage('download');
    if (shouldFailImport) throw new Error('Real import failure');
    return manifest();
  } });
  await (await admin.startImport()).run();
  assert.equal((await admin.getStatus()).lastJob.status, 'succeeded');
  shouldFailImport = true;
  await (await admin.startImport()).run();
  assert.equal((await admin.getStatus()).lastJob.status, 'failed');
  assert.equal((await admin.getStatus()).lastJob.error, 'import_failed');
  assert.equal((await admin.getStatus()).manifest.version, manifest().version);
});

test('database size failures expose only the safe actionable job code and keep the prior publication', async () => {
  const { store, admin } = await fixture();
  await (await admin.startImport()).run();
  const failing = createCloudAdmin({ store, logger: () => {}, worker: async () => {
    throw Object.assign(new Error(`${SECRET} /tmp/private-database.sqlite`), { code: 'snapshot_too_large' });
  } });
  await (await failing.startImport()).run();
  const status = await failing.getStatus();
  assert.equal(status.lastJob.error, 'snapshot_too_large');
  assert.equal(status.lastJob.status, 'failed');
  assert.equal(status.manifest.version, manifest().version);
  assert.equal(JSON.stringify(status).includes(SECRET), false);
  assert.equal(JSON.stringify(status).includes('/tmp'), false);
});

test('progress writes drain before publication and stop after lease loss', async () => {
  let time = Date.parse('2026-10-06T12:00:00Z'), callback;
  const entered = deferred(), finish = deferred();
  const { admin, store, sdk } = await fixture({ now: () => time, worker: async ({ onProgress }) => {
    callback = onProgress;
    await onProgress({ stage: 'download', completedBytes: 1, totalBytes: 2 });
    entered.resolve();
    return finish.promise;
  } });
  const first = await admin.startImport(), run = first.run();
  await entered.promise;
  time += LEASE_MS + 1;
  const other = createCloudAdmin({ store, now: () => time, worker: async () => manifest('b'), logger: () => {} });
  await (await other.startImport()).run();
  const count = sdk.calls.filter(call => call.method === 'put').length;
  await callback({ stage: 'import', completedBytes: 1, totalBytes: 2, table: 'stops', processedRows: 1 });
  time += 10_000;
  await callback({ stage: 'validate' });
  assert.equal(sdk.calls.filter(call => call.method === 'put').length, count);
  finish.resolve(manifest('a'));
  await run;
  assert.equal((await other.getStatus()).manifest.version, manifest('b').version);
  assert.equal((await other.getStatus()).lastJob.status, 'succeeded');
});

test('an in-flight progress CAS cannot commit after the terminal publication CAS', async () => {
  const blocked = deferred(), release = deferred();
  const { store, admin } = await fixture({ worker: async ({ onProgress }) => {
    onProgress({ stage: 'download', completedBytes: 1, totalBytes: 2 });
    await blocked.promise;
    return manifest();
  } });
  const write = store.writeJSON.bind(store), statuses = [];
  store.writeJSON = async (key, state, options) => {
    if (key === STATE_KEY && state.jobs[0]?.progress?.stage === 'download') {
      blocked.resolve(); await release.promise;
    }
    await write(key, state, options);
    if (key === STATE_KEY) statuses.push(state.jobs[0]?.status);
  };
  const running = (await admin.startImport()).run();
  await blocked.promise;
  assert.equal((await admin.getStatus()).activeJob.status, 'running');
  release.resolve(); await running;
  assert.equal(statuses.at(-1), 'succeeded');
  assert.equal(statuses.slice(0, -1).includes('succeeded'), false);
});

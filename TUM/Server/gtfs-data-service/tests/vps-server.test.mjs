import test from 'node:test';
import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { request as httpRequest } from 'node:http';
import { mkdtemp, mkdir, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { promisify } from 'node:util';
import { createVpsServer } from '../src/vps-server.mjs';
import { CloudReadError } from '../src/cloud-read.mjs';
import { createLocalStore } from '../src/local-store.mjs';
import { configFingerprint, REGISTRY_KEY } from '../src/network-registry.mjs';

const ADMIN = 'test-admin-'.repeat(5), CRON = 'test-cron-'.repeat(5);
const execute = promisify(execFile);
function deferred() {
  let resolve, reject;
  const promise = new Promise((yes, no) => { resolve = yes; reject = no; });
  return { promise, resolve, reject };
}

async function fixture(t, options = {}) {
  const events = [], queries = [], logs = [];
  const manager = {
    async getStatus(networkId) { return { networkId, activeJob: null }; },
    async listNetworks() { return { schemaVersion: 1, networks: [] }; },
    async saveNetwork(input, networkId = input.networkId) { return { ...input, networkId }; },
    async updateSchedule(input, networkId) { return { ...input, networkId }; },
    async startImport(networkId) { return { job: { id: 'manual-job', networkId }, run: async () => {} }; },
    async cron() { return null; },
    ...options.manager,
  };
  const runtime = { manager,
    async query(url) { queries.push(url); return { networkId: 'STAR', version: 'v1', items: [] }; },
    async close() { events.push('runtime-closed'); },
    ...options.runtime,
  };
  const application = await createVpsServer({ runtime, adminToken: ADMIN, cronToken: CRON,
    logger: line => logs.push(line), ...options.server });
  t.after(() => application.close());
  await new Promise((resolve, reject) => {
    application.server.once('error', reject);
    application.server.listen(0, '127.0.0.1', resolve);
  });
  const base = `http://127.0.0.1:${application.server.address().port}`;
  const call = async (resource, { method = 'GET', token, body, headers = {} } = {}) => {
    const response = await fetch(base + resource, { method,
      headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}),
        ...(body !== undefined ? { 'Content-Type': 'application/json' } : {}), ...headers },
      ...(body !== undefined ? { body: typeof body === 'string' ? body : JSON.stringify(body) } : {}) });
    return { status: response.status, headers: response.headers, body: await response.json() };
  };
  return { application, runtime, manager, events, queries, logs, call, base };
}

test('factory requires a strong administrator token and bounded timing/storage configuration', async () => {
  const runtime = { manager: {}, query() {}, close() {} };
  for (const adminToken of [undefined, '', 'short', 'secret with spaces'.repeat(4), 'x'.repeat(1025)]) {
    await assert.rejects(createVpsServer({ runtime, adminToken }), /credentials/);
  }
  await assert.rejects(createVpsServer({ adminToken: ADMIN, dataRoot: 'relative' }), /Absolute/);
  await assert.rejects(createVpsServer({ runtime, adminToken: ADMIN, requestTimeoutMs: 0 }), /timing/);
  await assert.rejects(createVpsServer({ runtime, adminToken: ADMIN, maxSnapshotBytes: 2 * 1024 ** 3 }), /limits/);
  await assert.rejects(createVpsServer({ runtime, adminToken: ADMIN, cronToken: 'short' }), /credentials/);
});

test('public HTTP preserves GTFS paths, rewrite compatibility and noncached JSON without serving the demo', async t => {
  const { call, queries } = await fixture(t);
  assert.deepEqual((await call('/health')).body, { status: 'ok', service: 'busconnect-gtfs' });
  const routes = await call('/v1/networks/STAR/routes?limit=2');
  assert.equal(routes.status, 200);
  assert.equal(routes.headers.get('cache-control'), 'no-store');
  assert.equal(routes.headers.get('x-content-type-options'), 'nosniff');
  assert.equal(routes.headers.get('content-type'), 'application/json; charset=utf-8');
  assert.equal(queries.at(-1), '/v1/networks/STAR/routes?limit=2');
  await call('/api/query?__gtfs_path=networks%2FSTAR%2Ftrip&trip_id=raw%2FID');
  assert.equal(queries.at(-1), '/v1/networks/STAR/trip?trip_id=raw%2FID');
  assert.equal((await call('/v1/networks')).status, 200);
  const wrongMethod = await call('/v1/networks/STAR/routes', { method: 'POST', body: {} });
  assert.equal(wrongMethod.status, 405);
  assert.equal(wrongMethod.headers.get('allow'), 'GET');
  for (const resource of ['/test', '/app.js', '/unknown', '/admin/unknown']) {
    assert.equal((await call(resource)).status, 404, resource);
  }
});

test('browser CORS permits only public timetable reads, including failures, never administration', async t => {
  const { base, call, queries } = await fixture(t);
  const headers = { Origin: 'https://www.busconnect.fr' };
  const response = await call('/v1/networks', { headers });
  assert.equal(response.headers.get('access-control-allow-origin'), '*');
  assert.equal(response.headers.get('access-control-allow-credentials'), null);
  const preflight = await fetch(base + '/v1/networks/STAR/trip', { method: 'OPTIONS', headers: {
    ...headers, 'Access-Control-Request-Method': 'GET', 'Access-Control-Request-Headers': 'Accept',
  } });
  assert.equal(preflight.status, 204);
  assert.equal(preflight.headers.get('access-control-allow-methods'), 'GET');
  assert.equal(queries.length, 1, 'preflight never queries the snapshot');
  for (const requested of [{ 'Access-Control-Request-Method': 'POST' }, { 'Access-Control-Request-Headers': 'Authorization' }]) {
    assert.equal((await fetch(base + '/v1/networks', { method: 'OPTIONS', headers: {...headers,...requested} })).status, 405);
  }
  const admin = await fetch(base + '/admin/networks', { headers });
  assert.equal(admin.status, 401);
  assert.equal(admin.headers.get('access-control-allow-origin'), null);
  const other = await fetch(base + '/status.json', {headers});
  assert.equal(other.headers.get('access-control-allow-origin'), null);
  const failed = await fixture(t, {runtime:{async query(){throw new CloudReadError(503,'network_unavailable','Unavailable');}}});
  const unavailable = await failed.call('/v1/networks/STAR/routes', {headers});
  assert.equal(unavailable.status,503);
  assert.equal(unavailable.headers.get('access-control-allow-origin'), '*');
});

test('public status assets allow GET/HEAD with CSP and expose no arbitrary files', async t => {
  const { base, call, queries } = await fixture(t);
  for (const [resource, mime] of [['/', 'text/html'], ['/status/status.css', 'text/css'],
    ['/status/status.js', 'text/javascript'], ['/status/busconnect.svg', 'image/svg+xml']]) {
    const response = await fetch(base + resource);
    assert.equal(response.status, 200, resource);
    assert.ok(response.headers.get('content-type').startsWith(mime));
    assert.equal(response.headers.get('x-content-type-options'), 'nosniff');
    assert.equal(response.headers.get('referrer-policy'), 'no-referrer');
    assert.ok(!response.headers.get('content-security-policy').includes('unsafe-inline'));
    assert.ok(response.headers.get('content-security-policy').includes("default-src 'none'"));
    const bytes = await response.arrayBuffer();
    assert.ok(bytes.byteLength > 0);
    const head = await fetch(base + resource, { method: 'HEAD' });
    assert.equal(head.status, 200);
    assert.equal(Number(head.headers.get('content-length')), bytes.byteLength);
    assert.equal((await head.arrayBuffer()).byteLength, 0);
    const unchanged = await fetch(base + resource, { headers: { 'If-None-Match': response.headers.get('etag') } });
    assert.equal(unchanged.status, 304);
  }
  for (const resource of ['/status/index.html', '/status/../package.json', '/src/vps-server.mjs', '/?token=private', '/status.json?x=1']) {
    assert.equal((await call(resource)).status, 404, resource);
  }
  const wrongMethod = await call('/status.json', { method: 'POST', body: {} });
  assert.equal(wrongMethod.status, 405);
  assert.equal(wrongMethod.headers.get('allow'), 'GET, HEAD');
  assert.deepEqual(queries, [], 'static and monitoring requests never query timetable SQLite');
});

test('public monitoring is unauthenticated, supports HEAD and preserves its bounded cache age', async t => {
  const time = Date.parse('2026-10-06T15:00:20.000Z');
  const body = { schemaVersion: 1, generatedAt: '2026-10-06T15:00:00.000Z', status: 'operational',
    refreshAfterSeconds: 30, networks: [] };
  const { base, call, queries } = await fixture(t, { server: { now: () => time,
    publicMonitoring: { async read() { return { statusCode: 200, body }; } } } });
  const result = await call('/status.json');
  assert.equal(result.status, 200);
  assert.deepEqual(result.body, body);
  assert.equal(result.headers.get('cache-control'), 'public, max-age=30');
  assert.equal(result.headers.get('age'), '20');
  const head = await fetch(base + '/status.json', { method: 'HEAD' });
  assert.equal(head.status, 200);
  assert.equal((await head.text()).length, 0);
  assert.equal(head.headers.get('content-length'), result.headers.get('content-length'));
  assert.deepEqual(queries, []);
});

test('production monitoring wiring reads local metadata without opening snapshots or fetching logos', async t => {
  const dataRoot = await mkdtemp(path.join(tmpdir(), 'gtfs-vps-public-test-'));
  let application;
  t.after(async () => { await application?.close(); await rm(dataRoot, { recursive: true, force: true }); });
  const cfg = { networkId: 'STAR', name: 'STAR', enabled: true, everEnabled: true,
    sourceUrl: 'https://example.org/feed.zip?private=secret', agencyIds: [] };
  const store = await createLocalStore({ root: path.join(dataRoot, 'store'), prefix: 'gtfs/' });
  try {
    await store.writeJSON(REGISTRY_KEY, { schemaVersion: 1, networks: [cfg] });
    await store.writeJSON('STAR/admin/state.json', { schemaVersion: 1, networkId: 'STAR',
      importConfigFingerprint: configFingerprint(cfg), current: { schemaVersion: 1, networkId: 'STAR',
        version: 'a'.repeat(64), sourceSha256: 'b'.repeat(64), snapshot: { bytes: 1024, sha256: 'c'.repeat(64) },
        generatedAt: '2026-10-06T12:00:00.000Z', timezone: 'Europe/Paris', serviceStart: '20261001', serviceEnd: '20261031',
        counts: { routes: 1, stops: 2, trips: 3, stop_times: 4 } }, lease: null, jobs: [],
      schedule: { enabled: false, intervalMinutes: 360, nextRunAt: null } });
  } finally { await store.close(); }
  const branding = { logoFor() { return null; }, close() {}, refresh() { throw new Error('No external fetch allowed'); } };
  application = await createVpsServer({ dataRoot, adminToken: ADMIN, now: () => Date.parse('2026-10-06T15:00:00.000Z'),
    branding, logger: () => {} });
  await new Promise(resolve => application.server.listen(0, '127.0.0.1', resolve));
  const base = `http://127.0.0.1:${application.server.address().port}`;
  const response = await fetch(base + '/status.json');
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.equal(body.status, 'operational');
  assert.deepEqual(body.networks[0].counts, { routes: 1, stops: 2, trips: 3, stop_times: 4 });
  assert.equal(body.networks[0].availability, 'available');
  assert.ok(!JSON.stringify(body).includes('secret'));
  assert.deepEqual(await readdir(path.join(dataRoot, 'cache')), [], 'no timetable snapshot was downloaded/opened');
});

test('logos serve local immutable files; visitors do not trigger refreshes and shutdown aborts then drains refresh', async t => {
  const logoPath = `/status/logos/${'a'.repeat(64)}.svg`;
  const bytes = Buffer.from('<svg xmlns="http://www.w3.org/2000/svg"/>');
  const gate = deferred(), began = deferred(), order = [];
  let reads = 0, refreshes = 0, time = 0;
  const branding = {
    async readLogo(resource) { reads++; return resource === logoPath ? { bytes, contentType: 'image/svg+xml', etag: '"logo-etag"' } : null; },
    async refresh(ids) {
      refreshes++; assert.deepEqual(ids, ['STAR']); began.resolve();
      if (refreshes === 2) { await gate.promise; order.push('refresh-drained'); }
    },
    close() { order.push('branding-aborted'); gate.resolve(); },
  };
  const { base, call, application } = await fixture(t, { server: { branding, now: () => time },
    runtime: { registry: { async all() { return [{ networkId: 'STAR' }]; } }, async close() { order.push('runtime-closed'); } } });
  await fetch(base + '/'); await call('/status.json');
  const response = await fetch(base + logoPath);
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('cache-control'), 'public, max-age=31536000, immutable');
  assert.equal(response.headers.get('content-security-policy'), "default-src 'none'; sandbox");
  assert.equal(response.headers.get('x-content-type-options'), 'nosniff');
  assert.equal(await response.text(), bytes.toString());
  const head = await fetch(base + logoPath, { method: 'HEAD' });
  assert.equal(head.status, 200); assert.equal(await head.text(), '');
  assert.equal((await call('/status/logos/missing.svg')).status, 404);
  assert.equal(reads, 3);
  assert.equal(refreshes, 0);
  await application.runScheduledImport(); await began.promise;
  await application.runScheduledImport();
  assert.equal(refreshes, 1);
  time = 3_600_000;
  await application.runScheduledImport();
  assert.equal(refreshes, 2);
  await application.close();
  assert.deepEqual(order, ['branding-aborted', 'refresh-drained', 'runtime-closed']);
});

test('administrator HTTP authenticates actions and preserves network/status/schedule contracts', async t => {
  const { call } = await fixture(t);
  for (const token of [undefined, 'incorrect']) {
    assert.equal((await call('/admin/status', { token })).status, 401);
    assert.equal((await call('/admin/import', { method: 'POST', body: {}, token })).status, 401);
  }
  assert.deepEqual((await call('/admin/status?network_id=TBM', { token: ADMIN })).body,
    { networkId: 'TBM', activeJob: null });
  const created = await call('/admin/networks', { method: 'POST', token: ADMIN,
    body: { networkId: 'TBM', name: 'TBM', sourceUrl: 'https://example.test/feed.zip', agencyIds: [] } });
  assert.equal(created.status, 201);
  assert.equal(created.body.network.networkId, 'TBM');
  assert.equal((await call('/admin/networks', { token: ADMIN })).status, 200);
  const schedule = await call('/admin/schedule?network_id=TBM', { method: 'PUT', token: ADMIN,
    body: { enabled: true, intervalMinutes: 1440 } });
  assert.deepEqual(schedule.body.schedule, { enabled: true, intervalMinutes: 1440, networkId: 'TBM' });
  assert.equal((await call('/admin/cron', { token: ADMIN })).status, 401);
  assert.deepEqual((await call('/admin/cron', { token: CRON })).body, { skipped: true });
  assert.equal((await call('/admin/import', { token: ADMIN })).status, 405);
  assert.equal((await call('/admin/status?network_id=STAR&network_id=TBM', { token: ADMIN })).status, 400);
});

test('HTTP bounds URLs and both declared and streamed request bodies', async t => {
  const { call, base } = await fixture(t);
  const huge = await call('/admin/network?network_id=STAR', { method: 'PUT', token: ADMIN, body: 'x'.repeat(4097) });
  assert.equal(huge.status, 413);
  assert.equal(huge.body.error.code, 'body_too_large');
  assert.equal((await call('/v1/networks/STAR/routes?x=' + 'a'.repeat(8192))).status, 414);
  const streamed = await new Promise((resolve, reject) => {
    const request = httpRequest(base + '/admin/import', { method: 'POST', headers: {
      Authorization: `Bearer ${ADMIN}`, 'Content-Type': 'application/json', 'Transfer-Encoding': 'chunked',
    } }, response => {
      const parts = [];
      response.on('data', chunk => parts.push(chunk));
      response.on('end', () => resolve({ status: response.statusCode, body: JSON.parse(Buffer.concat(parts)) }));
    });
    request.on('error', reject);
    request.write('a'.repeat(2048)); request.end('b'.repeat(2049));
  });
  assert.equal(streamed.status, 413);
  assert.equal(streamed.body.error.code, 'body_too_large');
});

test('HTTP sanitizes unknown failures and retains known public error contracts', async t => {
  const { call, logs } = await fixture(t, { runtime: { async query(url) {
    if (url.includes('known')) throw new CloudReadError(404, 'version_unavailable', 'No imported data for this version');
    throw Object.assign(new Error('private-key-and-database-path'), { status: 400 });
  } } });
  const unknown = await call('/v1/networks/STAR/routes');
  assert.equal(unknown.status, 503);
  assert.deepEqual(unknown.body, { error: { code: 'data_unavailable', message: 'Imported data is unavailable' } });
  const known = await call('/v1/networks/STAR/routes?known=1');
  assert.equal(known.status, 404);
  assert.equal(known.body.error.code, 'version_unavailable');
  assert.ok(!JSON.stringify(logs).includes('private-key'));
});

test('manual import returns before completion; shutdown aborts worker then drains job before runtime', async t => {
  const gate = deferred(), began = deferred();
  const sequence = [];
  const worker = async () => {};
  worker.close = async () => { sequence.push('worker-closed'); gate.resolve(); };
  const { application, call } = await fixture(t, {
    server: { worker },
    manager: { async startImport(networkId) {
      return { job: { id: 'long-import', networkId }, run: async () => {
        sequence.push('job-started'); began.resolve(); await gate.promise; sequence.push('job-drained');
      } };
    } },
    runtime: { async close() { sequence.push('runtime-closed'); } },
  });
  const response = await call('/admin/import?network_id=TBM', { method: 'POST', token: ADMIN, body: {} });
  await began.promise;
  assert.equal(response.status, 202);
  assert.equal(response.body.job.networkId, 'TBM');
  assert.deepEqual(sequence, ['job-started']);
  const closing = application.close();
  assert.equal(application.close(), closing, 'shutdown is idempotent');
  await closing;
  assert.deepEqual(sequence, ['job-started', 'worker-closed', 'job-drained', 'runtime-closed']);
  assert.equal(application.server.listening, false);
  assert.throws(() => application.startScheduler(), /stopping/);
  assert.equal(await application.runScheduledImport(), null);
});

test('shutdown drains delayed admin admission after client disconnect before closing its runtime', async t => {
  const admitting = deferred(), admission = deferred(), running = deferred(), job = deferred();
  const sequence = [];
  const worker = async () => {};
  worker.close = async () => { sequence.push('worker-closed'); };
  const { application, base } = await fixture(t, {
    server: { worker },
    manager: { async startImport() {
      sequence.push('admission-started'); admitting.resolve();
      await admission.promise;
      sequence.push('admission-finished');
      return { job: { id: 'admitted-after-disconnect' }, run: async () => {
        sequence.push('job-started'); running.resolve();
        await job.promise;
        sequence.push('job-cleanup-finished');
      } };
    } },
    runtime: { async close() { sequence.push('runtime-closed'); } },
  });
  const controller = new AbortController();
  const response = fetch(base + '/admin/import', { method: 'POST', body: '{}', signal: controller.signal,
    headers: { Authorization: `Bearer ${ADMIN}`, 'Content-Type': 'application/json' } });
  await admitting.promise;
  controller.abort();
  await assert.rejects(response, error => error.name === 'AbortError');
  let closed = false;
  const closing = application.close().then(() => { closed = true; });
  try {
    await delay(15);
    assert.equal(closed, false);
    assert.deepEqual(sequence, ['admission-started', 'worker-closed']);
    admission.resolve();
    await running.promise;
    assert.equal(closed, false);
    assert.ok(!sequence.includes('runtime-closed'));
  } finally {
    admission.resolve(); job.resolve();
    await closing;
  }
  assert.deepEqual(sequence, ['admission-started', 'worker-closed', 'admission-finished',
    'job-started', 'job-cleanup-finished', 'runtime-closed']);
});

test('shutdown deadline interrupts an unfinished request body before draining handlers', async t => {
  let admissions = 0;
  const { application, base, events } = await fixture(t, {
    server: { shutdownTimeoutMs: 20 },
    manager: { async startImport() { admissions++; throw new Error('Incomplete body must not be admitted'); } },
  });
  const received = new Promise(resolve => application.server.once('request', resolve));
  const client = httpRequest(base + '/admin/import', { method: 'POST', headers: {
    Authorization: `Bearer ${ADMIN}`, 'Content-Type': 'application/json', 'Transfer-Encoding': 'chunked',
  } });
  client.on('error', () => {});
  client.write('{');
  try {
    await received;
    await application.close();
  } finally { client.destroy(); }
  assert.equal(admissions, 0);
  assert.deepEqual(events, ['runtime-closed']);
});

test('scheduler drains one due import at a time and does not overlap timer ticks', async t => {
  const gate = deferred(), began = deferred();
  let ticks = 0, runs = 0;
  const { application } = await fixture(t, {
    server: { schedulerIntervalMs: 10 },
    manager: { async cron() {
      ticks++;
      return ticks === 1 ? { job: { id: 'scheduled' }, run: async () => { runs++; began.resolve(); await gate.promise; } } : null;
    } },
  });
  application.startScheduler(); application.startScheduler();
  await began.promise;
  await delay(40);
  assert.equal(ticks, 1);
  assert.equal(runs, 1);
  application.stopScheduler();
  gate.resolve();
  await application.runScheduledImport();
  await application.runScheduledImport();
  assert.equal(ticks, 2);
  await delay(30);
  assert.equal(ticks, 2, 'stopped timer schedules no more work');
});

test('a slow public query receives a bounded safe timeout while its eventual result is discarded', async t => {
  const gate = deferred();
  const { call, application } = await fixture(t, { server: { requestTimeoutMs: 25 },
    runtime: { async query() { return gate.promise; } } });
  try {
    const result = await call('/v1/networks/STAR/routes');
    assert.equal(result.status, 503);
    assert.equal(result.body.error.code, 'request_timeout');
  } finally { gate.resolve({ secret: 'late response must not be sent' }); }
  await application.close();
});

test('maintenance runs before scheduled work, respects its interval and retries active-import skips', async t => {
  let time = 0, calls = 0, skip = false;
  const order = [];
  const { application } = await fixture(t, { server: {
    now: () => time,
    maintenance: async () => { calls++; order.push('maintenance'); return { skipped: skip ? 'import_active' : null }; },
    maintenanceIntervalMs: 1000,
  }, manager: { async cron() { order.push('cron'); return null; } } });
  assert.equal(calls, 1, 'startup maintenance ran before the HTTP server was returned');
  await application.runScheduledImport();
  assert.deepEqual(order, ['maintenance', 'cron']);
  time = 1000; skip = true;
  await application.runScheduledImport();
  await application.runScheduledImport();
  assert.equal(calls, 3, 'busy imports defer cleanup without consuming the hourly interval');
  skip = false;
  await application.runScheduledImport();
  await application.runScheduledImport();
  assert.equal(calls, 4);
  assert.deepEqual(order.slice(2, 4), ['maintenance', 'cron']);
});

test('exclusive runtime lock protects another server cache and is released on shutdown', async t => {
  const dataRoot = await mkdtemp(path.join(tmpdir(), 'gtfs-vps-runtime-test-'));
  const applications = [];
  t.after(async () => {
    for (const application of applications) await application.close();
    await rm(dataRoot, { recursive: true, force: true });
  });
  const cache = path.join(dataRoot, 'cache');
  await mkdir(cache);
  await writeFile(path.join(cache, 'previous-crash-cache'), 'old');
  const first = await createVpsServer({ dataRoot, adminToken: ADMIN, logger: () => {} });
  applications.push(first);
  assert.deepEqual(await readdir(cache), []);
  await writeFile(path.join(cache, 'active-reader'), 'keep');
  await assert.rejects(createVpsServer({ dataRoot, adminToken: ADMIN, logger: () => {} }), /already in use/);
  const moduleURL = new URL('../src/vps-server.mjs', import.meta.url).href;
  const contender = `import { createVpsServer } from ${JSON.stringify(moduleURL)};
    let app;
    try {
      app = await createVpsServer({ dataRoot: process.argv[1], adminToken: ${JSON.stringify(ADMIN)}, logger: () => {} });
      process.stdout.write('acquired');
    } catch (error) {
      if (!error.message.includes('already in use')) throw error;
      process.stdout.write('blocked');
    } finally { await app?.close(); }`;
  const competing = await execute(process.execPath, ['--input-type=module', '-e', contender, dataRoot]);
  assert.equal(competing.stdout, 'blocked', 'a rejected same-process duplicate must not release the first OS lock');
  assert.equal(await readFile(path.join(cache, 'active-reader'), 'utf8'), 'keep');
  assert.deepEqual(await first.runtime.query('/v1/networks'), {
    schemaVersion: 1, networks: [], managedNetworkIds: ['STAR'],
    networkStatuses: [{ networkId: 'STAR', enabled: true, ready: false }],
    limits: { maxSnapshotBytes: 1024 ** 3, maxSourceBytes: 64 * 1024 ** 2 },
  });
  await first.close();
  assert.equal((await execute(process.execPath, ['--input-type=module', '-e', contender, dataRoot])).stdout,
    'acquired', 'a different process may acquire the root after clean shutdown');
  const reopened = await createVpsServer({ dataRoot, adminToken: ADMIN, logger: () => {} });
  applications.push(reopened);
  assert.deepEqual(await readdir(cache), []);
});

test('failed server initialization releases both its SQLite lock and canonical-root reservation', async t => {
  const dataRoot = await mkdtemp(path.join(tmpdir(), 'gtfs-vps-failed-init-test-'));
  let application;
  t.after(async () => { await application?.close(); await rm(dataRoot, { recursive: true, force: true }); });
  await writeFile(path.join(dataRoot, 'store'), 'invalid directory');
  await assert.rejects(createVpsServer({ dataRoot, adminToken: ADMIN, logger: () => {} }));
  await rm(path.join(dataRoot, 'store'));
  application = await createVpsServer({ dataRoot, adminToken: ADMIN, logger: () => {} });
  assert.equal((await application.runtime.query('/v1/networks')).schemaVersion, 1);
});

test('insufficient free disk rejects an import before invoking the child and records a terminal job', async t => {
  const dataRoot = await mkdtemp(path.join(tmpdir(), 'gtfs-vps-disk-test-'));
  let workerCalls = 0;
  const application = await createVpsServer({ dataRoot, adminToken: ADMIN, minimumFreeBytes: Number.MAX_SAFE_INTEGER,
    worker: async () => { workerCalls++; throw new Error('child must not start'); }, logger: () => {} });
  t.after(async () => { await application.close(); await rm(dataRoot, { recursive: true, force: true }); });
  const work = await application.runtime.manager.startImport('STAR');
  await work.run();
  assert.equal(workerCalls, 0);
  const status = await application.runtime.manager.getStatus('STAR');
  assert.equal(status.activeJob, null);
  assert.equal(status.lastJob.status, 'failed');
  assert.equal(status.manifest, null);
});

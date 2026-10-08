import test from 'node:test';
import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { fork } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { createReadStream } from 'node:fs';
import { mkdir, mkdtemp, readFile, realpath, rm, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { createVpsQueryExecutor } from '../src/vps-query-executor.mjs';
import { createCloudReader, CloudReadError } from '../src/cloud-read.mjs';
import { createCloudRuntime } from '../src/cloud-networks.mjs';
import { configFingerprint } from '../src/network-registry.mjs';
import { createVpsServer } from '../src/vps-server.mjs';

const VERSION = 'a'.repeat(64);
const query = (resource = 'routes', params = {}) => `/v1/networks/STAR/${resource}?${new URLSearchParams({ version: VERSION, ...params })}`;
async function fixture(t, options = {}) {
  const root = await realpath(await mkdtemp(path.join(tmpdir(), 'vps-query-test-')));
  const dataDir = path.join(root, `gtfs-read-${process.pid}-${randomUUID()}`);
  await mkdir(path.join(dataDir, 'versions'), { recursive: true });
  const file = path.join(dataDir, 'versions', `${VERSION}.sqlite`);
  const manifest = { schemaVersion: 1, version: VERSION, networkId: 'STAR', sourceSha256: 'b'.repeat(64),
    generatedAt: '2026-10-06T00:00:00Z', timezone: 'Europe/Paris', counts: { routes: 1 } };
  const db = new DatabaseSync(file);
  db.exec('CREATE TABLE metadata(key TEXT PRIMARY KEY,value TEXT); CREATE TABLE routes(route_id TEXT PRIMARY KEY,route_short_name TEXT);');
  db.prepare('INSERT INTO metadata VALUES (?,?)').run('manifest', JSON.stringify(manifest));
  db.prepare('INSERT INTO routes VALUES (?,?)').run('original/raw/id', 'C1');
  db.close();
  const bytes = await readFile(file);
  manifest.snapshot = { bytes: bytes.length, sha256: createHash('sha256').update(bytes).digest('hex') };
  await writeFile(path.join(dataDir, 'versions', `${VERSION}.json`), JSON.stringify(manifest));
  const launches = [];
  const executor = createVpsQueryExecutor({ cacheRoot: root, ...options, forkProcess: (module, args, childOptions) => {
    launches.push(childOptions); return fork(module, args, childOptions);
  } });
  t.after(async () => { await executor.close(); await rm(root, { recursive: true, force: true }); });
  function changeRoutes(slow = false, broken = false) {
    const db = new DatabaseSync(file);
    const object = db.prepare("SELECT type FROM sqlite_schema WHERE name='routes'").get();
    if (object) db.exec(`DROP ${object.type === 'view' ? 'VIEW' : 'TABLE'} routes`);
    if (slow) db.exec(`CREATE VIEW routes AS WITH RECURSIVE counter(x) AS (
      VALUES(1) UNION ALL SELECT x+1 FROM counter WHERE x<1000000000
    ) SELECT printf('%012d',x) route_id,'C1' route_short_name FROM counter`);
    else if (broken) db.exec('CREATE VIEW routes AS SELECT secret_internal_diagnostic_that_must_not_leak FROM metadata');
    else { db.exec('CREATE TABLE routes(route_id TEXT PRIMARY KEY,route_short_name TEXT)'); db.prepare('INSERT INTO routes VALUES (?,?)').run('original/raw/id', 'C1'); }
    db.close();
  }
  return { root, dataDir, file, manifest, launches, executor, changeRoutes,
    run: (resource, params, extra) => executor({ dataDir, networkId: 'STAR' }, query(resource, params), extra) };
}

test('real SQL uses one persistent bounded child and returns the original public contract', async t => {
  const f = await fixture(t);
  const first = await f.run('routes');
  const pid = f.executor.stats().pid;
  const second = await f.run('routes');
  assert.deepEqual(first, second);
  assert.deepEqual(first.items, [{ route_id: 'original/raw/id', route_short_name: 'C1' }]);
  assert.equal(first.version, VERSION);
  assert.equal(f.executor.stats().spawnCount, 1);
  assert.equal(f.executor.stats().pid, pid);
  assert.deepEqual(f.launches[0].execArgv, ['--max-old-space-size=256']);
  assert.deepEqual(Object.keys(f.launches[0].env).sort(), ['LANG', 'PATH', 'TZ']);
});

test('CPU-heavy SQL cannot block parent health or heartbeat, times out, and recovers in a new child', async t => {
  const f = await fixture(t, { timeoutMs: 200 });
  await f.run('routes');
  f.changeRoutes(true);
  let heartbeat = 0;
  const timer = setInterval(() => { heartbeat++; }, 5);
  const app = await createVpsServer({ adminToken: 'test-admin-'.repeat(5), logger() {},
    runtime: { manager: {}, query: async () => ({}), close: async () => {} } });
  t.after(() => app.close());
  const began = Date.now();
  const slow = f.run('routes');
  const timedOut = assert.rejects(slow, { status: 503, code: 'query_timeout' });
  const res = new EventEmitter(); let health;
  res.setHeader = () => {};
  res.writeHead = status => { assert.equal(status, 200); res.headersSent = true; };
  res.end = body => { health = JSON.parse(body); res.writableEnded = true; res.emit('finish'); };
  app.server.emit('request', { url: '/health', method: 'GET', headers: {} }, res);
  assert.equal(health?.status, 'ok');
  assert.ok(Date.now() - began < 100, 'parent health must not wait for the SQL budget');
  try { await timedOut; } finally { clearInterval(timer); }
  assert.ok(heartbeat >= 3, `Parent heartbeat stalled (${heartbeat} ticks)`);
  assert.equal(f.executor.stats().timeoutCount, 1);
  assert.equal(f.executor.stats().pid, null, 'timed-out process is gone before rejection completes');
  f.changeRoutes();
  assert.equal((await f.run('routes')).items[0].route_short_name, 'C1');
  assert.equal(f.executor.stats().spawnCount, 2);
});

test('known request errors retain status/code and private SQLite diagnostics are masked', async t => {
  const f = await fixture(t);
  await assert.rejects(f.run('routes', { limit: '0' }), { status: 400, code: 'invalid_request' });
  await assert.rejects(f.run('route', { route_id: 'missing' }), { status: 404, code: 'route_not_found' });
  f.changeRoutes(false, true);
  await assert.rejects(f.run('routes'), error => {
    assert.equal(error.status, 503);
    assert.equal(error.code, 'query_worker_unavailable');
    assert.ok(!error.message.includes('secret'));
    assert.ok(!error.message.includes(f.root));
    return true;
  });
});

test('shutdown kills active SQL, drains its promise, is idempotent and rejects future work', async t => {
  const f = await fixture(t);
  await f.run('routes');
  f.changeRoutes(true);
  const pending = f.run('routes');
  const rejected = assert.rejects(pending, { code: 'query_executor_closed' });
  const closing = f.executor.close();
  assert.equal(f.executor.close(), closing);
  await closing;
  await rejected;
  assert.equal(f.executor.stats().pid, null);
  assert.equal(f.executor.stats().active, false);
  await assert.rejects(f.run('routes'), { code: 'query_executor_closed' });
});

test('only one calculation can be admitted and aborted SQL is killed before another starts', async t => {
  const f = await fixture(t);
  await f.run('routes');
  f.changeRoutes(true);
  const controller = new AbortController();
  const reason = new Error('caller cancelled');
  const pending = f.run('routes', {}, { signal: controller.signal });
  const rejected = assert.rejects(pending, error => error === reason);
  await assert.rejects(f.run('routes'), { code: 'query_busy' });
  controller.abort(reason);
  await rejected;
  f.changeRoutes();
  assert.equal((await f.run('routes')).items.length, 1);
});

test('outside and symlinked cache paths are refused without SQL execution', async t => {
  const f = await fixture(t);
  await assert.rejects(f.executor({ dataDir: '/tmp', networkId: 'STAR' }, query()), { code: 'query_worker_unavailable' });
  const link = path.join(f.root, `gtfs-read-${process.pid}-${randomUUID()}`);
  await symlink(f.dataDir, link);
  await assert.rejects(f.executor({ dataDir: link, networkId: 'STAR' }, query()), { code: 'query_worker_unavailable' });
  assert.equal(f.executor.stats().spawnCount, 0);
});

test('cloud reader injects asynchronous execution after snapshot verification and pins the selected version', async t => {
  const f = await fixture(t);
  const calls = [];
  const reader = createCloudReader({ cacheRoot: f.root, store: {
    readCurrent: async () => f.manifest, readVersion: async () => f.manifest,
    getSnapshot: async () => ({ blob: { size: f.manifest.snapshot.bytes }, stream: createReadStream(f.file) }),
  }, executeQuery: async (...args) => { calls.push(args); return f.executor(...args); } });
  t.after(() => reader.close());
  const result = await reader.query('/v1/networks/STAR/routes');
  assert.equal(result.items[0].route_short_name, 'C1');
  assert.equal(calls.length, 1);
  assert.equal(new URL(calls[0][1]).searchParams.get('version'), VERSION);
  assert.notEqual(calls[0][0].dataDir, f.dataDir, 'only the reader verified private cache is sent to SQL');
});

test('a SQL timeout does not evict or recopy a valid immutable snapshot', async t => {
  const f = await fixture(t);
  const config = { networkId: 'STAR', name: 'STAR', sourceUrl: 'https://example.test/feed.zip', agencyIds: [], enabled: true, everEnabled: true };
  const state = { current: f.manifest, importConfigFingerprint: configFingerprint(config) };
  let downloads = 0, calls = 0;
  const runtime = await createCloudRuntime({ cacheRoot: f.root, sharedResponseCache: null,
    rootStore: { readJSON: async () => ({ value: { schemaVersion: 1, networks: [config] } }) },
    storeForNetwork: async () => ({
      readJSON: async () => ({ value: state }), readCurrent: async () => f.manifest, readVersion: async () => f.manifest,
      getSnapshot: async () => { downloads++; return { blob: { size: f.manifest.snapshot.bytes }, stream: createReadStream(f.file) }; },
    }),
    executeQuery: async (...args) => {
      if (++calls === 1) throw new CloudReadError(503, 'query_timeout', 'GTFS query exceeded its time budget');
      return f.executor(...args);
    },
  });
  t.after(() => runtime.close());
  await assert.rejects(runtime.query(query()), { code: 'query_timeout' });
  assert.equal((await runtime.query(query())).items[0].route_short_name, 'C1');
  assert.equal(downloads, 1);
  assert.equal(runtime.cacheStats().snapshots, 1);
});

test('child refuses a symlinked manifest and bounds its result before IPC serialization', async t => {
  const f = await fixture(t);
  const manifestPath = path.join(f.dataDir, 'versions', `${VERSION}.json`);
  await rm(manifestPath);
  await symlink('/etc/passwd', manifestPath);
  await assert.rejects(f.run('routes'), { code: 'query_worker_unavailable' });
  await rm(manifestPath);
  await writeFile(manifestPath, JSON.stringify(f.manifest));
  const db = new DatabaseSync(f.file);
  db.prepare('UPDATE routes SET route_short_name=?').run('x'.repeat(4 * 1024 ** 2));
  db.close();
  await assert.rejects(f.run('routes'), { status: 413, code: 'response_too_large' });
});

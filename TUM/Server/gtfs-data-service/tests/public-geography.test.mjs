import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, writeFile, rm, symlink, truncate } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { request } from 'node:http';
import { PassThrough } from 'node:stream';
import { setTimeout as delay } from 'node:timers/promises';
import { gzipSync, gunzipSync } from 'node:zlib';
import { createPublicGeography } from '../src/public-geography.mjs';
import { createVpsServer } from '../src/vps-server.mjs';

const DOWNLOAD = '/geography/municipalities-2026.sqlite.gz';
async function fixture(t, options = {}) {
  const directory = await mkdtemp(path.join(tmpdir(), 'public-geography-'));
  const gzip = gzipSync(Buffer.from('tiny public municipality fixture'));
  const archive = path.join(directory, 'municipalities.sqlite.gz');
  await writeFile(archive, gzip);
  await writeFile(path.join(directory, 'municipalities-source.json'), JSON.stringify({
    schema_version: '1', license: 'ODbL-1.0', version: '2026', counts: { municipalities: 1 },
  }));
  const geography = createPublicGeography({ directory, ...options });
  const queries = [];
  const application = await createVpsServer({ adminToken: 'geography-test-admin-'.repeat(3),
    runtime: { manager: { async cron() { return null; } },
      async query(url) { queries.push(url); return { items: [] }; }, async close() {} },
    publicGeography: geography, logger() {} });
  t.after(async () => { await application.close(); await rm(directory, { recursive: true, force: true }); });
  await new Promise(resolve => application.server.listen(0, '127.0.0.1', resolve));
  return { directory, archive, gzip, geography, queries, base: `http://127.0.0.1:${application.server.address().port}` };
}

function raw(base, resource, { method = 'GET', headers = {}, body } = {}) {
  return new Promise((resolve, reject) => {
    const url = new URL(base);
    const req = request({ hostname: url.hostname, port: url.port, path: resource, method, headers }, res => {
      const chunks = [];
      res.on('data', data => chunks.push(data));
      res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, body: Buffer.concat(chunks) }));
      res.on('error', reject);
    });
    req.on('error', reject);
    req.end(body);
  });
}

test('geography page, provenance and only the derived archive support GET/HEAD and cache validation', async t => {
  const { base, gzip, queries } = await fixture(t);
  for (const [resource, mime] of [['/geography/', 'text/html'], ['/geography/source.json', 'application/json'], [DOWNLOAD, 'application/gzip']]) {
    const response = await fetch(base + resource);
    assert.equal(response.status, 200);
    assert.ok(response.headers.get('content-type').startsWith(mime));
    assert.equal(response.headers.get('x-content-type-options'), 'nosniff');
    assert.equal(response.headers.get('content-encoding'), null, 'gzip is a downloaded file, not an automatically decoded HTTP body');
    assert.ok(response.headers.get('cache-control').startsWith('public, max-age='));
    assert.ok(response.headers.get('content-security-policy').includes("default-src 'none'"));
    const bytes = Buffer.from(await response.arrayBuffer());
    assert.equal(bytes.length, Number(response.headers.get('content-length')));
    if (resource === DOWNLOAD) {
      assert.deepEqual(bytes, gzip);
      assert.equal(gunzipSync(bytes).toString(), 'tiny public municipality fixture');
      assert.equal(response.headers.get('content-disposition'), 'attachment; filename="municipalities-2026.sqlite.gz"');
    }
    if (resource === '/geography/') {
      const html = bytes.toString();
      for (const expected of ['IGN ADMIN EXPRESS', 'OpenStreetMap', 'ODbL', '/geography/source.json', DOWNLOAD]) assert.ok(html.includes(expected));
      assert.ok(!html.includes('<script'), 'the licence page needs no third-party or inline execution');
    }
    const head = await fetch(base + resource, { method: 'HEAD' });
    assert.equal(head.status, 200);
    assert.equal(Number(head.headers.get('content-length')), bytes.length);
    assert.equal((await head.arrayBuffer()).byteLength, 0);
    assert.equal((await fetch(base + resource, { headers: { 'If-None-Match': response.headers.get('etag') } })).status, 304);
  }
  assert.deepEqual(queries, [], 'geography does not use GTFS snapshots or accounts');
});

test('fixed paths reject parameters, traversal aliases, bodies and other files', async t => {
  const { base, queries } = await fixture(t);
  for (const resource of ['/geography', '/geography/?file=secret', '/geography/source.json?token=x',
    '/geography/municipalities.sqlite', '/geography/STAR/versions/current.sqlite', '/data/municipalities.sqlite',
    '/geography/sub/../source.json', '/geography/%2e%2e/geography/source.json', '/geography/source%2ejson']) {
    assert.equal((await raw(base, resource)).status, 404, resource);
  }
  const post = await raw(base, DOWNLOAD, { method: 'POST', body: '{}', headers: { 'Content-Length': 2 } });
  assert.equal(post.status, 405);
  assert.equal(post.headers.allow, 'GET, HEAD');
  const body = await raw(base, '/geography/source.json', { body: 'x', headers: { 'Content-Length': 1 } });
  assert.equal(body.status, 400);
  assert.deepEqual(queries, []);
});

test('missing, oversized or symlinked assets fail without exposing local paths or other data', async t => {
  const { base, directory, archive } = await fixture(t);
  await rm(archive);
  const missing = await fetch(base + DOWNLOAD);
  assert.equal(missing.status, 503);
  assert.ok(!(await missing.text()).includes(directory));
  const privateFile = path.join(directory, 'private.txt');
  await writeFile(privateFile, 'not public');
  await symlink(privateFile, archive);
  const link = await fetch(base + DOWNLOAD);
  assert.equal(link.status, 503);
  assert.ok(!(await link.text()).includes('not public'));
  await rm(archive);
  await writeFile(archive, 'x');
  await truncate(archive, 200 * 1024 ** 2 + 1);
  const oversized = await fetch(base + DOWNLOAD, { method: 'HEAD' });
  assert.equal(oversized.status, 503);
});

test('at most two downloads stream; abort releases both slots while page and HEAD stay usable', async t => {
  let stalled = true;
  const { base, geography } = await fixture(t, { timeoutMs: 2000,
    createStream(handle) {
      if (!stalled) return handle.createReadStream({ highWaterMark: 64 * 1024, autoClose: false });
      const stream = new PassThrough({ highWaterMark: 64 * 1024 });
      stream.write(Buffer.from([0x1f]));
      return stream;
    } });
  const controllers = [new AbortController(), new AbortController()];
  const active = await Promise.all(controllers.map(controller => fetch(base + DOWNLOAD, { signal: controller.signal })));
  assert.ok(active.every(response => response.status === 200));
  assert.equal(geography.stats().activeDownloads, 2);
  const busy = await fetch(base + DOWNLOAD);
  assert.equal(busy.status, 503);
  assert.equal((await busy.json()).error.code, 'download_busy');
  assert.equal(busy.headers.get('retry-after'), '30');
  assert.equal((await fetch(base + DOWNLOAD, { method: 'HEAD' })).status, 200);
  controllers.forEach(controller => controller.abort());
  for (let i = 0; i < 50 && geography.stats().activeDownloads; i++) await delay(10);
  assert.equal(geography.stats().activeDownloads, 0);
  stalled = false;
  const recovered = await fetch(base + DOWNLOAD);
  assert.equal(recovered.status, 200);
  await recovered.arrayBuffer();
});

test('absolute stream timeout aborts a slow response and releases its descriptor/slot', async t => {
  const { base, geography } = await fixture(t, { timeoutMs: 50, createStream() {
    const stream = new PassThrough(); stream.write(Buffer.from([0x1f])); return stream;
  } });
  const start = Date.now();
  const response = await fetch(base + DOWNLOAD);
  assert.equal(response.status, 200);
  await assert.rejects(response.arrayBuffer());
  for (let i = 0; i < 50 && geography.stats().activeDownloads; i++) await delay(10);
  assert.equal(geography.stats().activeDownloads, 0);
  assert.ok(Date.now() - start < 1500);
});

test('public geography settings never allow more than two streams or a deadline beyond 30 seconds', () => {
  for (const options of [{ maxStreams: 0 }, { maxStreams: 3 }, { timeoutMs: 0 }, { timeoutMs: 30001 }, { directory: 'relative' }]) {
    assert.throws(() => createPublicGeography(options), /limits/);
  }
});

import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { createServer } from 'node:http';
import { mkdtemp, readFile, rm, access } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { gzipSync } from 'node:zlib';
import { downloadGtfs } from '../src/download.mjs';

async function fixture(t, serve) {
  const directory = await mkdtemp(path.join(tmpdir(), 'gtfs-download-progress-'));
  const server = createServer(serve);
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(async () => {
    server.closeAllConnections();
    await new Promise(resolve => server.close(resolve));
    await rm(directory, { recursive: true, force: true });
  });
  return { url: `http://127.0.0.1:${server.address().port}/feed.zip`, file: path.join(directory, 'feed.zip') };
}

test('download progress counts actual streamed bytes with a trustworthy content length', async t => {
  const body = Buffer.from('GTFS fixture bytes '.repeat(4000));
  const { url, file } = await fixture(t, (_req, res) => {
    res.writeHead(200, { 'Content-Length': body.length });
    res.write(body.subarray(0, 20000));
    setImmediate(() => res.end(body.subarray(20000)));
  });
  const progress = [];
  const result = await downloadGtfs(url, file, { onProgress: value => progress.push(value) });
  assert.equal(progress[0].completedBytes, 0);
  assert.ok(progress.length >= 3);
  assert.ok(progress.every((p, i) => p.stage === 'download' && p.totalBytes === body.length
    && (i === 0 || p.completedBytes >= progress[i - 1].completedBytes)));
  assert.equal(progress.at(-1).completedBytes, body.length);
  assert.equal(result.bytes, body.length);
  assert.equal(result.sha256, createHash('sha256').update(body).digest('hex'));
  assert.deepEqual(await readFile(file), body);
});

for (const mode of ['chunked', 'gzip']) {
  test(`download progress keeps ${mode} totals unknown instead of inventing a percentage`, async t => {
    const body = Buffer.from('GTFS fixture bytes '.repeat(200));
    const compressed = gzipSync(body);
    const { url, file } = await fixture(t, (_req, res) => {
      if (mode === 'gzip') {
        res.writeHead(200, { 'Content-Encoding': 'gzip', 'Content-Length': compressed.length });
        res.end(compressed);
      } else {
        res.writeHead(200);
        res.write(body.subarray(0, 100));
        setImmediate(() => res.end(body.subarray(100)));
      }
    });
    const progress = [];
    await downloadGtfs(url, file, { onProgress: value => progress.push(value) });
    assert.ok(progress.length >= 3);
    assert.ok(progress.every(p => p.totalBytes === null));
    assert.equal(progress.at(-1).completedBytes, body.length);
    assert.deepEqual(await readFile(file), body);
  });
}

test('progress callback failures cannot fail a valid download or hide the actual size limit error', async t => {
  const body = Buffer.from('fixture bytes');
  const { url, file } = await fixture(t, (_req, res) => { res.write(body); res.end(); });
  const onProgress = async () => { throw new Error('Telemetry unavailable'); };
  await downloadGtfs(url, file, { onProgress });
  assert.deepEqual(await readFile(file), body);
  await rm(file);
  await assert.rejects(downloadGtfs(url, file, { maxBytes: 3, onProgress }), /exceeds maxBytes/);
  await assert.rejects(access(file), { code: 'ENOENT' });
});

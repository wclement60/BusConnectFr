import { constants } from 'node:fs';
import { open } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { pipeline } from 'node:stream/promises';

const DATA = fileURLToPath(new URL('../data/', import.meta.url));
const PAGE = fileURLToPath(new URL('../public/status/geography.html', import.meta.url));
const CSP = "default-src 'none'; style-src 'self'; img-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'";

/** Public redistribution of exactly three non-personal geography assets.
 * Download bytes never pass through readFile/JSON serialization or the SQL
 * worker. Backpressure bounds buffering; two slots and an absolute deadline
 * prevent slow consumers from holding unbounded file descriptors or streams.
 */
export function createPublicGeography({ directory = DATA, page = PAGE, timeoutMs = 30_000, maxStreams = 2,
  createStream = (handle, size) => handle.createReadStream({ start: 0, end: size - 1, highWaterMark: 64 * 1024, autoClose: false }) } = {}) {
  if (!path.isAbsolute(directory) || !path.isAbsolute(page)
      || !Number.isSafeInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 30_000
      || !Number.isSafeInteger(maxStreams) || maxStreams < 1 || maxStreams > 2
      || typeof createStream !== 'function') throw new TypeError('Invalid public geography limits');
  const routes = new Map([
    ['/geography/', { file: page, type: 'text/html; charset=utf-8', maximum: 128 * 1024, age: 300 }],
    ['/geography/source.json', { file: path.join(directory, 'municipalities-source.json'),
      type: 'application/json; charset=utf-8', maximum: 256 * 1024, age: 3600 }],
    ['/geography/municipalities-2026.sqlite.gz', { file: path.join(directory, 'municipalities.sqlite.gz'),
      type: 'application/gzip', maximum: 200 * 1024 ** 2, age: 86400, download: true }],
  ]);
  let active = 0;
  const handles = resource => routes.has(resource);
  function fail(req, res, status, code) {
    if (res.destroyed || res.writableEnded) return;
    if (res.headersSent) { res.destroy(); return; }
    const bytes = Buffer.from(JSON.stringify({ error: { code, message: 'Geography resource unavailable' } }));
    res.setHeader('Content-Type', 'application/json; charset=utf-8');
    res.setHeader('Content-Length', bytes.length);
    res.setHeader('Cache-Control', 'no-store');
    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.writeHead(status);
    res.end(req.method === 'HEAD' ? undefined : bytes);
  }
  async function serve(req, res) {
    const asset = routes.get(req.url);
    if (!asset) return fail(req, res, 404, 'not_found');
    if (!['GET', 'HEAD'].includes(req.method)) {
      res.setHeader('Allow', 'GET, HEAD');
      res.setHeader('Connection', 'close');
      return fail(req, res, 405, 'method_not_allowed');
    }
    if (req.headers['transfer-encoding'] || Number(req.headers['content-length'] ?? 0) > 0) {
      res.setHeader('Connection', 'close');
      return fail(req, res, 400, 'invalid_request');
    }
    const takesSlot = asset.download && req.method === 'GET';
    if (takesSlot && active >= maxStreams) {
      res.setHeader('Retry-After', '30');
      return fail(req, res, 503, 'download_busy');
    }
    if (takesSlot) active++;
    let handle;
    const controller = new AbortController();
    const abort = () => { if (!res.writableFinished) controller.abort(); };
    res.once('close', abort);
    const timeout = setTimeout(() => {
      controller.abort();
      fail(req, res, 503, 'download_timeout');
    }, timeoutMs);
    timeout.unref?.();
    try {
      // Fixed trusted basenames only. Refuse a final symlink and inspect the
      // opened descriptor so a rename cannot swap metadata and streamed data.
      handle = await open(asset.file, constants.O_RDONLY | (constants.O_NOFOLLOW ?? 0));
      const info = await handle.stat();
      if (!info.isFile() || info.size < 1 || info.size > asset.maximum) throw new Error('Invalid public geography asset');
      if (controller.signal.aborted || res.destroyed || res.writableEnded) return;
      const etag = `W/"${info.size}-${info.mtimeMs}"`;
      res.setHeader('Content-Type', asset.type);
      res.setHeader('Cache-Control', `public, max-age=${asset.age}`);
      res.setHeader('ETag', etag);
      res.setHeader('Last-Modified', info.mtime.toUTCString());
      res.setHeader('X-Content-Type-Options', 'nosniff');
      res.setHeader('Content-Security-Policy', CSP);
      res.setHeader('Referrer-Policy', 'no-referrer');
      res.setHeader('Cross-Origin-Resource-Policy', 'same-origin');
      res.setHeader('Accept-Ranges', 'none');
      if (asset.download) res.setHeader('Content-Disposition', 'attachment; filename="municipalities-2026.sqlite.gz"');
      if (req.headers['if-none-match'] === etag) { res.writeHead(304); res.end(); return; }
      res.setHeader('Content-Length', info.size);
      res.writeHead(200);
      if (req.method === 'HEAD') { res.end(); return; }
      await pipeline(createStream(handle, info.size), res, { signal: controller.signal });
    } catch {
      fail(req, res, 503, 'geography_unavailable');
    } finally {
      clearTimeout(timeout);
      res.off('close', abort);
      await handle?.close().catch(() => {});
      if (takesSlot) active--;
    }
  }
  return { handles, serve, stats: () => ({ activeDownloads: active, maximumDownloads: maxStreams }) };
}

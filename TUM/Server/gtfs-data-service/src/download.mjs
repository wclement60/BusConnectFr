import { createHash } from 'node:crypto';
import { fetchPublicSource, validateSourceURL } from './source-security.mjs';
import { mkdir, open, rm } from 'node:fs/promises';
import path from 'node:path';
import { Readable, Transform } from 'node:stream';
import { pipeline } from 'node:stream/promises';

function sourceUrl(value) {
  const url = new URL(value);
  if (!['https:', 'http:'].includes(url.protocol) || url.username || url.password) {
    throw new Error('GTFS source must be an HTTP(S) URL without embedded credentials');
  }
  return url;
}

/** Only call with a trusted, configured feed URL; this is not a public URL proxy. */
export async function downloadGtfs(url, dest, { maxBytes = 2 * 1024 ** 3, timeoutMs = 600_000, publicOnly = false, onProgress } = {}) {
  if (!Number.isSafeInteger(maxBytes) || maxBytes <= 0 || !Number.isSafeInteger(timeoutMs) || timeoutMs <= 0) {
    throw new Error('Invalid download limits');
  }
  let current = publicOnly ? validateSourceURL(String(url)) : sourceUrl(url);
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(new Error('GTFS download timed out')), timeoutMs);
  timer.unref();
  let ownsFile = false;
  let handle;
  try {
    let response;
    for (let redirects = 0; ; redirects++) {
      response = await (publicOnly ? fetchPublicSource : fetch)(current, {
        redirect: 'manual', signal: controller.signal,
        headers: { Accept: 'application/zip,application/octet-stream', 'User-Agent': 'BusConnect-GTFS-Prototype/1.0' },
      });
      if (![301, 302, 303, 307, 308].includes(response.status)) break;
      await response.body?.cancel();
      const location = response.headers.get('location');
      if (!location || redirects >= 5) throw new Error('Invalid GTFS download redirect');
      current = publicOnly ? validateSourceURL(new URL(location, current).href) : sourceUrl(new URL(location, current));
    }
    if (!response.ok || !response.body) {
      await response.body?.cancel();
      throw new Error(`GTFS download failed (HTTP ${response.status})`);
    }
    const advertisedBytes = Number(response.headers.get('content-length'));
    if (Number.isFinite(advertisedBytes) && advertisedBytes > maxBytes) {
      await response.body.cancel();
      throw new Error('GTFS download exceeds maxBytes');
    }
    // Fetch can decode HTTP compression. Only compare like-for-like bytes;
    // missing, invalid or encoded Content-Length cannot produce a percentage.
    const length = response.headers.get('content-length');
    const encoding = response.headers.get('content-encoding')?.trim().toLowerCase();
    let totalBytes = (!encoding || encoding === 'identity') && /^[1-9]\d*$/.test(length ?? '')
      && Number.isSafeInteger(advertisedBytes) ? advertisedBytes : null;
    async function report(completedBytes) {
      if (totalBytes !== null && completedBytes > totalBytes) totalBytes = null;
      try { await onProgress?.({ stage: 'download', completedBytes, totalBytes }); }
      catch { /* Progress must not turn a successful download into a failure. */ }
    }
    await mkdir(path.dirname(dest), { recursive: true });
    handle = await open(dest, 'wx', 0o600);
    ownsFile = true;
    const hash = createHash('sha256');
    let bytes = 0;
    await report(0);
    const meter = new Transform({
      transform(chunk, _encoding, callback) {
        bytes += chunk.length;
        if (bytes > maxBytes) return callback(new Error('GTFS download exceeds maxBytes'));
        hash.update(chunk);
        report(bytes).then(() => callback(null, chunk), callback);
      },
    });
    await pipeline(Readable.fromWeb(response.body), meter, handle.createWriteStream(), { signal: controller.signal });
    handle = undefined;
    if (bytes === 0) throw new Error('GTFS download is empty');
    if (totalBytes !== null && bytes !== totalBytes) totalBytes = null;
    await report(bytes);
    return { sha256: hash.digest('hex'), bytes, finalUrl: current.href };
  } catch (error) {
    controller.abort();
    await handle?.close().catch(() => {});
    if (ownsFile) await rm(dest, { force: true }).catch(() => {});
    throw error;
  } finally {
    clearTimeout(timer);
  }
}

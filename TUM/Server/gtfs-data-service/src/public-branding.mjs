import { createHash, randomUUID } from 'node:crypto';
import { constants, lstatSync, readFileSync } from 'node:fs';
import { lstat, mkdir, open, readdir, rename, rm, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { fetchPublicSource, validateSourceURL } from './source-security.mjs';
import { createLogoThumbnail, MAX_THUMBNAIL_BYTES, THUMBNAIL_VERSION } from './public-logo-thumbnail.mjs';

const CATALOGUE_URL = 'https://www.busconnect.fr/api/networks/logos';
const HOUR = 3_600_000;
const JSON_BYTES = 128 * 1024;
const IMAGE_BYTES = 1024 * 1024;
const MAX_NETWORKS = 100;
const MAX_ORPHANS = 100;
const NETWORK = /^[A-Za-z0-9][A-Za-z0-9_-]{0,79}$/;
const LOGO = /^\/status\/logos\/([a-f0-9]{64})\.(png|jpg|webp|gif|svg)$/;
const TYPES = { png: 'image/png', jpg: 'image/jpeg', webp: 'image/webp', gif: 'image/gif', svg: 'image/svg+xml' };
const digest = value => createHash('sha256').update(value).digest('hex');
class InvalidBranding extends Error {}

function publicURL(value) {
  let url;
  try { url = validateSourceURL(value); } catch { throw new InvalidBranding('Invalid public logo URL'); }
  if ([...url.searchParams.keys()].some(key => /token|api[-_]?key|signature|authorization|secret|password|credential/i.test(key))) {
    throw new InvalidBranding('Private logo URL');
  }
  return url.href;
}

async function discard(response) {
  try { await response.body?.cancel(); } catch { /* A failed origin has no reusable body. */ }
}

async function boundedBody(response, maximum) {
  const length = response.headers.get('content-length');
  if (length !== null && (!/^\d+$/.test(length) || Number(length) > maximum)) {
    await discard(response);
    throw new InvalidBranding('Public branding response is too large');
  }
  if (!response.body?.getReader) throw new InvalidBranding('Missing public branding body');
  const reader = response.body.getReader(), chunks = [];
  let bytes = 0;
  try {
    while (true) {
      const item = await reader.read();
      if (item.done) break;
      bytes += item.value.byteLength;
      if (bytes > maximum) throw new InvalidBranding('Public branding response is too large');
      chunks.push(Buffer.from(item.value));
    }
    return Buffer.concat(chunks, bytes);
  } catch (error) {
    try { await reader.cancel(); } catch { /* Preserve the original failure. */ }
    throw error;
  } finally { reader.releaseLock(); }
}

function imageExtension(bytes, contentType) {
  const type = contentType?.split(';', 1)[0].trim().toLowerCase();
  if (type === TYPES.png && bytes.length >= 24 && bytes.subarray(0, 8).equals(Buffer.from('89504e470d0a1a0a', 'hex'))
      && bytes.toString('ascii', 12, 16) === 'IHDR') return 'png';
  if (type === TYPES.jpg && bytes.length >= 4 && bytes[0] === 255 && bytes[1] === 216 && bytes[2] === 255) return 'jpg';
  if (type === TYPES.gif && bytes.length >= 13 && /^GIF8[79]a$/.test(bytes.toString('ascii', 0, 6))) return 'gif';
  if (type === TYPES.webp && bytes.length >= 12 && bytes.toString('ascii', 0, 4) === 'RIFF'
      && bytes.toString('ascii', 8, 12) === 'WEBP') return 'webp';
  if (type === TYPES.svg) {
    let source;
    try { source = new TextDecoder('utf-8', { fatal: true }).decode(bytes); } catch { return null; }
    // SVG remains an untrusted document: the HTTP image route MUST also send
    // CSP "default-src 'none'; sandbox" and X-Content-Type-Options: nosniff.
    if (!/<!DOCTYPE|<!ENTITY/i.test(source)
        && /^\s*(?:<\?xml\b[^?]*\?>\s*)?(?:<!--[\s\S]*?-->\s*)*<svg(?=[\s/>])/i.test(source)) return 'svg';
  }
  return null;
}

function checkedIds(networkIds) {
  if (!Array.isArray(networkIds) || networkIds.length > MAX_NETWORKS
      || networkIds.some(id => typeof id !== 'string' || !NETWORK.test(id))) throw new TypeError('Invalid branding networks');
  return new Set(networkIds);
}

/** A background-only public catalogue mirror. Visitor reads never fetch upstream. */
export function createPublicBranding({ directory, fetchSource = fetchPublicSource, now = Date.now,
  createThumbnail = createLogoThumbnail } = {}) {
  if (typeof directory !== 'string' || !path.isAbsolute(directory)
      || typeof fetchSource !== 'function' || typeof now !== 'function'
      || typeof createThumbnail !== 'function') throw new TypeError('Invalid branding options');
  const indexPath = path.join(directory, 'index.json');
  const lifetime = new AbortController();
  let entries = new Map(), activeIds = null, pending = null, closed = false, lastAttemptAt = null;

  // A tiny local index is sufficient to display the last known logos while
  // the background refresh runs. Corrupt/incomplete cache files are optional.
  try {
    const root = lstatSync(directory), info = lstatSync(indexPath);
    if (!root.isDirectory() || root.isSymbolicLink() || !info.isFile() || info.isSymbolicLink() || info.size > JSON_BYTES) throw new Error();
    const value = JSON.parse(readFileSync(indexPath, 'utf8'));
    if (value?.schemaVersion !== 2 || !Array.isArray(value.entries) || value.entries.length > MAX_NETWORKS) throw new Error();
    const restored = new Map();
    for (const item of value.entries) {
      if (!item || typeof item.networkId !== 'string' || !NETWORK.test(item.networkId) || restored.has(item.networkId)
          || typeof item.logoPath !== 'string' || !LOGO.test(item.logoPath) || !item.logoPath.endsWith('.webp')
          || typeof item.sourceDigest !== 'string' || !/^[a-f0-9]{64}$/.test(item.sourceDigest)) throw new Error();
      restored.set(item.networkId, { logoPath: item.logoPath, sourceDigest: item.sourceDigest });
    }
    entries = restored;
    if (Number.isSafeInteger(value.lastAttemptAt) && value.lastAttemptAt >= 0 && value.lastAttemptAt <= now()) lastAttemptAt = value.lastAttemptAt;
  } catch { /* Missing or malformed cache falls back to network initials. */ }

  async function safeDirectory() {
    await mkdir(directory, { recursive: true, mode: 0o700 });
    const info = await lstat(directory);
    if (!info.isDirectory() || info.isSymbolicLink()) throw new Error('Invalid branding directory');
  }

  async function atomicWrite(filename, bytes) {
    const temporary = path.join(directory, `.branding-${randomUUID()}.part`);
    try {
      await writeFile(temporary, bytes, { flag: 'wx', mode: 0o600 });
      await rename(temporary, filename);
    } finally { await rm(temporary, { force: true }).catch(() => {}); }
  }

  async function persist() {
    const bytes = Buffer.from(JSON.stringify({ schemaVersion: 2, lastAttemptAt,
      entries: [...entries].map(([networkId, entry]) => ({ networkId, ...entry })) }));
    if (bytes.length > JSON_BYTES) throw new Error('Branding index exceeds limit');
    await atomicWrite(indexPath, bytes);
  }

  async function fetchBody(value, maximum, signal, expectedJSON = false) {
    let url = publicURL(value);
    const requestSignal = AbortSignal.any([signal, AbortSignal.timeout(10_000)]);
    for (let hop = 0; hop <= 3; hop++) {
      requestSignal.throwIfAborted();
      // Production fetch validates and pins public DNS anew for every hop.
      const response = await fetchSource(url, { signal: requestSignal });
      if ([301, 302, 303, 307, 308].includes(response.status)) {
        const location = response.headers.get('location');
        await discard(response);
        if (!location || hop === 3) throw new InvalidBranding('Invalid branding redirect');
        let next;
        try { next = new URL(location, url).href; } catch { throw new InvalidBranding('Invalid branding redirect'); }
        url = publicURL(next);
        continue;
      }
      if (!response.ok) { await discard(response); throw new Error('Public branding source unavailable'); }
      const contentType = response.headers.get('content-type');
      if (expectedJSON && !/^application\/(?:json|[a-z0-9.+-]+\+json)(?:\s*;|$)/i.test(contentType ?? '')) {
        await discard(response); throw new InvalidBranding('Invalid public branding catalogue');
      }
      return { bytes: await boundedBody(response, maximum), contentType };
    }
    throw new InvalidBranding('Invalid branding redirect');
  }

  async function cachedFile(logoPath) {
    const match = typeof logoPath === 'string' && LOGO.exec(logoPath);
    if (!match) return null;
    let file;
    try {
      // Never follow a symlink or accept paths supplied outside our own cache.
      const root = await lstat(directory);
      if (!root.isDirectory() || root.isSymbolicLink()) return null;
      file = await open(path.join(directory, `${match[1]}.${match[2]}`), constants.O_RDONLY | constants.O_NOFOLLOW);
      const info = await file.stat();
      if (!info.isFile() || info.size < 1 || info.size > MAX_THUMBNAIL_BYTES) return null;
      const bytes = await file.readFile();
      if (bytes.length > MAX_THUMBNAIL_BYTES || digest(bytes) !== match[1]
          || imageExtension(bytes, TYPES[match[2]]) !== match[2]) return null;
      return { bytes, contentType: TYPES[match[2]], etag: `"${match[1]}"` };
    } catch { return null; }
    finally { await file?.close().catch(() => {}); }
  }

  async function prune() {
    const referenced = new Set([...entries.values()].map(entry => path.basename(entry.logoPath)));
    const orphans = [];
    for (const item of await readdir(directory, { withFileTypes: true })) {
      if (!LOGO.test(`/status/logos/${item.name}`) || !item.isFile() || referenced.has(item.name)) continue;
      const filename = path.join(directory, item.name);
      const info = await lstat(filename);
      orphans.push({ filename, mtime: info.mtimeMs });
    }
    orphans.sort((a, b) => b.mtime - a.mtime || a.filename.localeCompare(b.filename));
    await Promise.all(orphans.slice(MAX_ORPHANS).map(item => rm(item.filename, { force: true })));
  }

  async function synchronize() {
    const signal = AbortSignal.any([lifetime.signal, AbortSignal.timeout(60_000)]);
    lastAttemptAt = now();
    try {
      await safeDirectory();
      const response = await fetchBody(CATALOGUE_URL, JSON_BYTES, signal, true);
      const value = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(response.bytes));
      if (!value || typeof value !== 'object' || Array.isArray(value) || !Object.hasOwn(value, 'logos')
          || !value.logos || typeof value.logos !== 'object' || Array.isArray(value.logos)) throw new InvalidBranding('Invalid public branding catalogue');
      // The public site also returns an empty map on database failure. Keep
      // last-good branding in that ambiguous case; removing the very last
      // global logo cannot be distinguished until the catalogue recovers.
      if (Object.keys(value.logos).length === 0) throw new Error('Public branding catalogue unavailable');
      const ids = [...activeIds];
      let cursor = 0;
      // Decode only one logo at a time to preserve room for large GTFS imports.
      await Promise.all(Array.from({ length: Math.min(1, ids.length) }, async () => {
        while (cursor < ids.length && !signal.aborted) {
          const networkId = ids[cursor++];
          try {
            // Never inherit object properties or infer lowercase/normalized IDs.
            if (!Object.hasOwn(value.logos, networkId) || value.logos[networkId] === null) {
              entries.delete(networkId); continue;
            }
            const url = publicURL(value.logos[networkId]), sourceDigest = digest(`${THUMBNAIL_VERSION}\n${url}`);
            const existing = entries.get(networkId);
            if (existing?.sourceDigest === sourceDigest && await cachedFile(existing.logoPath)) continue;
            const image = await fetchBody(url, IMAGE_BYTES, signal);
            const extension = imageExtension(image.bytes, image.contentType);
            if (!extension) throw new InvalidBranding('Unsupported public logo image');
            const thumbnail = await createThumbnail(image.bytes, { signal });
            if (!Buffer.isBuffer(thumbnail) || thumbnail.length > MAX_THUMBNAIL_BYTES
                || imageExtension(thumbnail, 'image/webp') !== 'webp') throw new Error('Invalid logo thumbnail');
            const hash = digest(thumbnail), logoPath = `/status/logos/${hash}.webp`;
            signal.throwIfAborted();
            await atomicWrite(path.join(directory, `${hash}.webp`), thumbnail);
            entries.set(networkId, { logoPath, sourceDigest });
          } catch (error) {
            if (error instanceof InvalidBranding) entries.delete(networkId);
            // Transport errors keep the last good image; a new network uses initials.
          }
        }
      }));
    } catch { /* A catalogue outage must not make the monitoring page fail. */ }
    finally {
      for (const id of entries.keys()) if (!activeIds.has(id)) entries.delete(id);
      try { await persist(); await prune(); } catch { /* Read-only/damaged optional cache. */ }
    }
  }

  return {
    refresh(networkIds) {
      activeIds = checkedIds(networkIds);
      if (closed) return Promise.resolve();
      if (pending) return pending;
      const timestamp = now();
      if (lastAttemptAt !== null && timestamp >= lastAttemptAt && timestamp - lastAttemptAt < HOUR) return Promise.resolve();
      pending = synchronize().finally(() => { pending = null; });
      return pending;
    },
    logoFor(networkId) {
      return activeIds !== null && !activeIds.has(networkId) ? null : entries.get(networkId)?.logoPath ?? null;
    },
    readLogo: cachedFile,
    close() { closed = true; lifetime.abort(); },
  };
}

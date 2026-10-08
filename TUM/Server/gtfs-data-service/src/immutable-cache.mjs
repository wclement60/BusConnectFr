import { createHash } from 'node:crypto';

// Increment when the response contract changes. Vercel's regional Runtime
// Cache can survive deployments, unlike the bounded per-instance LRU below.
export const RESPONSE_CACHE_NAMESPACE = 'busconnect-gtfs-response-v5';
const ITEM_BYTES = 1024 * 1024; // Comfortably below Runtime Cache's 2 MB limit.

export function immutableQueryKey(requestUrl, manifest) {
  const url = new URL(requestUrl, 'https://gtfs.invalid');
  url.searchParams.set('version', manifest.version);
  url.searchParams.sort(); // Stable for repeated parameters, including stop_id.
  return createHash('sha256').update(JSON.stringify([
    RESPONSE_CACHE_NAMESPACE, manifest.networkId, manifest.version,
    manifest.snapshot.sha256, url.pathname, url.search,
  ])).digest('hex');
}

/** Successful immutable JSON only. Callers must authorize EVERY cache access. */
export function createImmutableResponseCache({ shared = null, now = Date.now,
  maxBytes = 32 * 1024 * 1024, maxEntries = 512, maxItemBytes = ITEM_BYTES,
  ttlSeconds = 86400, timeoutMs = 200 } = {}) {
  for (const value of [maxBytes, maxEntries, maxItemBytes, ttlSeconds, timeoutMs]) {
    if (!Number.isSafeInteger(value) || value < 1) throw new TypeError('Invalid immutable cache limits');
  }
  if (maxItemBytes > ITEM_BYTES) throw new TypeError('Immutable cache item too large');
  const entries = new Map(), pending = new Map();
  const counts = { localHits: 0, sharedHits: 0, misses: 0, coalesced: 0, sharedErrors: 0 };
  let bytes = 0;
  function remove(key) {
    const entry = entries.get(key);
    if (entry) { entries.delete(key); bytes -= entry.bytes; }
  }
  function remember(key, json, expiresAt = now() + ttlSeconds * 1000) {
    const size = Buffer.byteLength(json);
    if (size > Math.min(maxItemBytes, maxBytes)) return;
    remove(key);
    while (entries.size >= maxEntries || bytes + size > maxBytes) remove(entries.keys().next().value);
    entries.set(key, { json, bytes: size, expiresAt: Math.min(expiresAt, now() + ttlSeconds * 1000) });
    bytes += size;
  }
  async function bestEffort(work) {
    let timer;
    try {
      return await Promise.race([
        Promise.resolve().then(work),
        new Promise((_, reject) => { timer = setTimeout(() => reject(new Error('Runtime cache timeout')), timeoutMs); }),
      ]);
    } catch { counts.sharedErrors++; return null; }
    finally { clearTimeout(timer); }
  }
  function accepted(json, validate) {
    if (typeof json !== 'string' || Buffer.byteLength(json) > maxItemBytes) return false;
    try { return validate(JSON.parse(json)); } catch { return false; }
  }
  return {
    async getOrLoad(key, validate, load) {
      const local = entries.get(key);
      if (local) {
        if (local.expiresAt > now() && accepted(local.json, validate)) {
          entries.delete(key); entries.set(key, local);
          counts.localHits++;
          return JSON.parse(local.json); // Never let a caller mutate another response.
        }
        remove(key);
      }
      if (pending.has(key)) {
        counts.coalesced++;
        return JSON.parse(await pending.get(key));
      }
      const work = (async () => {
        if (shared) {
          const hit = await bestEffort(() => shared.get(key));
          if (hit?.schemaVersion === 1 && hit.key === key && Number.isSafeInteger(hit.expiresAt)
              && hit.expiresAt > now() && accepted(hit.json, validate)) {
            counts.sharedHits++; remember(key, hit.json, hit.expiresAt); return hit.json;
          }
        }
        counts.misses++;
        // A slow origin must not extend a short freshness promise: measure
        // TTL from the beginning of its read, never from its completion.
        const expiresAt = now() + ttlSeconds * 1000;
        const result = await load(); // Errors, cancellations and admin data are never stored.
        const json = JSON.stringify(result);
        if (expiresAt > now() && accepted(json, validate)) {
          remember(key, json, expiresAt);
          if (shared) await bestEffort(() => shared.set(key, { schemaVersion: 1, key, json, expiresAt },
            { ttl: ttlSeconds, name: 'GTFS immutable query' }));
        }
        return json;
      })();
      pending.set(key, work);
      try { return JSON.parse(await work); }
      finally { if (pending.get(key) === work) pending.delete(key); }
    },
    clear() { entries.clear(); bytes = 0; },
    stats() { return { ...counts, entries: entries.size, bytes, pending: pending.size }; },
  };
}

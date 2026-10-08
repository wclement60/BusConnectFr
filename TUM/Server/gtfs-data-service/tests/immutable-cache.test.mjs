import test from 'node:test';
import assert from 'node:assert/strict';
import { createImmutableResponseCache, immutableQueryKey } from '../src/immutable-cache.mjs';

const manifest = { networkId: 'STAR', version: 'a'.repeat(64), snapshot: { sha256: 'b'.repeat(64) } };
const validate = value => value?.networkId === 'STAR' && value.version === manifest.version;
const payload = () => ({ networkId: 'STAR', version: manifest.version, items: [{ name: 'Original' }] });
const memoryShared = () => {
  const values = new Map();
  return { values, async get(key) { return values.get(key); }, async set(key, value, options) {
    assert.equal(options.ttl, 86400); values.set(key, structuredClone(value));
  } };
};

test('cache keys isolate network, version, digest and query while normalizing parameter order', () => {
  const url = '/v1/networks/STAR/routes?limit=2&offset=1';
  const key = immutableQueryKey(url, manifest);
  assert.equal(key, immutableQueryKey('/v1/networks/STAR/routes?offset=1&limit=2', manifest));
  assert.equal(key, immutableQueryKey(`${url}&version=${manifest.version}`, manifest));
  for (const changed of [{ ...manifest, networkId: 'SECOND' }, { ...manifest, version: 'c'.repeat(64) },
    { ...manifest, snapshot: { sha256: 'd'.repeat(64) } }]) assert.notEqual(key, immutableQueryKey(url, changed));
  assert.notEqual(key, immutableQueryKey('/v1/networks/STAR/routes?limit=3&offset=1', manifest));
  assert.notEqual(key, immutableQueryKey(`${url}&limit=2`, manifest), 'duplicate parameter validation cannot be bypassed');
});

test('single flight and cloned JSON isolate concurrent callers and reuse data across instances', async () => {
  const shared = memoryShared(), first = createImmutableResponseCache({ shared });
  let finish, loads = 0;
  const gate = new Promise(resolve => { finish = resolve; });
  const jobs = Array.from({ length: 12 }, () => first.getOrLoad('same', validate, async () => {
    loads++; await gate; return payload();
  }));
  finish();
  const results = await Promise.all(jobs);
  assert.equal(loads, 1);
  results[0].items[0].name = 'Mutated';
  assert.equal(results[1].items[0].name, 'Original');
  const second = createImmutableResponseCache({ shared });
  assert.equal((await second.getOrLoad('same', validate, () => assert.fail('shared hit should skip SQL'))).items[0].name, 'Original');
  assert.equal(second.stats().sharedHits, 1);
  assert.equal(first.stats().coalesced, 11);
});

test('untrusted schema, key, network/version and oversized shared cache entries are ignored', async () => {
  const shared = memoryShared();
  const json = JSON.stringify(payload());
  for (const entry of [
    { schemaVersion: 2, key: 'k', json }, { schemaVersion: 1, key: 'wrong', json },
    { schemaVersion: 1, key: 'k', json: JSON.stringify({ ...payload(), networkId: 'SECOND' }) },
    { schemaVersion: 1, key: 'k', json: JSON.stringify({ ...payload(), version: 'c'.repeat(64) }) },
    { schemaVersion: 1, key: 'k', json: '{bad' },
    { schemaVersion: 1, key: 'k', json: ' '.repeat(1024 * 1024 + 1) },
  ]) {
    shared.values.set('k', { expiresAt: Date.now() + 60_000, ...entry });
    let loads = 0;
    const cache = createImmutableResponseCache({ shared });
    await cache.getOrLoad('k', validate, async () => { loads++; return payload(); });
    assert.equal(loads, 1);
  }
});

test('cache errors/timeouts fall back, failed loaders are never cached and the LRU is bounded', async () => {
  let now = 0, loads = 0;
  const cache = createImmutableResponseCache({ maxEntries: 2, maxBytes: 400, ttlSeconds: 1,
    timeoutMs: 10, now: () => now, shared: { get: () => new Promise(() => {}), async set() { throw new Error('unavailable'); } } });
  const load = async () => { loads++; return payload(); };
  await cache.getOrLoad('a', validate, load);
  await cache.getOrLoad('b', validate, load);
  await cache.getOrLoad('a', validate, load);
  await cache.getOrLoad('c', validate, load);
  assert.equal(loads, 3);
  await cache.getOrLoad('b', validate, load);
  assert.equal(loads, 4, 'least recently used entry was evicted');
  assert.ok(cache.stats().bytes <= 400 && cache.stats().entries <= 2);
  now = 1001;
  await cache.getOrLoad('b', validate, load);
  assert.equal(loads, 5, 'expired local entry is not served');
  await assert.rejects(cache.getOrLoad('bad', validate, async () => { throw new Error('failed SQL'); }), /failed SQL/);
  await cache.getOrLoad('bad', validate, load);
  assert.equal(cache.stats().pending, 0);
});

test('successful large responses remain usable without entering local or shared cache', async () => {
  let writes = 0, loads = 0;
  const cache = createImmutableResponseCache({ maxItemBytes: 200, shared: {
    async get() { return null; }, async set() { writes++; },
  } });
  const load = async () => { loads++; return { ...payload(), content: 'x'.repeat(500) }; };
  assert.equal((await cache.getOrLoad('big', validate, load)).content.length, 500);
  await cache.getOrLoad('big', validate, load);
  assert.equal(loads, 2); assert.equal(writes, 0); assert.equal(cache.stats().entries, 0);
});

test('slow origin reads consume TTL and already expired results never enter either cache', async () => {
  let now = 0, writes = 0, loads = 0;
  const cache = createImmutableResponseCache({ now: () => now, ttlSeconds: 15, shared: {
    async get() { return null; }, async set() { writes++; },
  } });
  const first = await cache.getOrLoad('slow', validate, async () => {
    loads++; now = 16_000; return payload();
  });
  assert.equal(first.items[0].name, 'Original', 'successful origin response is still returned');
  assert.equal(cache.stats().entries, 0); assert.equal(writes, 0);
  await cache.getOrLoad('slow', validate, async () => { loads++; return payload(); });
  assert.equal(loads, 2); assert.equal(writes, 1);
  now = 31_001;
  await cache.getOrLoad('slow', validate, async () => { loads++; return payload(); });
  assert.equal(loads, 3, 'subsequent cached result also expires relative to its own read start');
});

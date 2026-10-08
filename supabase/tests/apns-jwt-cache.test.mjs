import assert from 'node:assert/strict';
import { generateKeyPairSync, webcrypto } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

const source = stripTypeScriptTypes(readFileSync(new URL('../functions/_shared/pushDelivery.ts', import.meta.url), 'utf8'))
  .replace(/^import .*;\n/gm, '').replace(/\bexport /g, '') + '\nglobalThis.api = {getApnsJwt, sendApnsPush};';
const privateKey = generateKeyPairSync('ec', { namedCurve: 'P-256' }).privateKey.export({ type: 'pkcs8', format: 'pem' });
const now = Date.parse('2026-09-11T12:20:01Z');

function environment(initialRow = null, initialReadBarrier = 0) {
  const state = { row: initialRow, now, reads: 0, publications: 0, writeAttempts: 0, signatures: 0, fetches: [], deletes: [], sleeps: [], responses: [], readError: false, writeError: false };
  let releaseReads;
  const readBarrier = new Promise(resolve => { releaseReads = resolve; });
  if (!initialReadBarrier) releaseReads();
  const database = {
    from(table) {
      if (table === 'device_tokens') return { delete() { return { async eq(field, token) { state.deletes.push(token); return { error: null }; } }; } };
      assert.equal(table, 'apns_jwt_cache');
      let operation = 'read', value, options;
      const filters = [];
      return {
        select() { return this; },
        eq(field, expected) { filters.push(row => row?.[field] === expected); return this; },
        is(field, expected) { filters.push(row => (row?.[field] ?? null) === expected); return this; },
        update(newValue) { operation = 'update'; value = newValue; return this; },
        upsert(newValue, newOptions) { operation = 'insert'; value = newValue; options = newOptions; return this; },
        async maybeSingle() {
          if (operation === 'read') {
            state.reads++;
            const snapshot = state.row ? { ...state.row } : null;
            if (state.reads === initialReadBarrier) releaseReads();
            if (state.reads <= initialReadBarrier) await readBarrier;
            return state.readError ? { data: null, error: { message: 'offline cache read failure' } } : { data: snapshot, error: null };
          }
          state.writeAttempts++;
          if (state.writeError) return { data: null, error: { message: 'offline cache write failure' } };
          if (operation === 'insert') {
            assert.equal(options.onConflict, 'id'); assert.equal(options.ignoreDuplicates, true);
            if (state.row) return { data: null, error: null };
          } else if (!state.row || !filters.every(matches => matches(state.row))) {
            return { data: null, error: null };
          }
          state.row = { ...value };
          state.publications++;
          return { data: { ...state.row }, error: null };
        },
      };
    },
  };
  function isolate() {
    const ctx = {
      TextEncoder, Uint8Array, URLSearchParams, AbortSignal,
      Date: class extends Date { static now() { return state.now; } },
      setTimeout(callback, ms) { state.sleeps.push(ms); state.now += ms; callback(); },
      console: { log() {}, error() {} },
      Deno: { env: { get(key) { return { APNS_KEY_ID: 'offline', APNS_TEAM_ID: 'offline', APNS_PRIVATE_KEY: privateKey, APNS_BUNDLE_ID: 'offline.example.invalid' }[key]; } } },
      base64url: bytes => Buffer.from(bytes).toString('base64url'),
      atob: value => Buffer.from(value, 'base64').toString('binary'),
      crypto: { subtle: {
        importKey: (...args) => webcrypto.subtle.importKey(...args),
        sign: (...args) => { state.signatures++; return webcrypto.subtle.sign(...args); },
      } },
      async fetch(url, request) {
        state.fetches.push({ url, request });
        const next = state.responses.shift() ?? { status: 200 };
        if (next instanceof Error) throw next;
        return new Response(next.reason ? JSON.stringify({ reason: next.reason }) : null, { status: next.status });
      },
    };
    runInNewContext(source, ctx, { filename: 'pushDelivery.ts' });
    return ctx.api;
  }
  return { state, database, isolate };
}

test('four simultaneous devices in one isolate share one real ES256 signature', async () => {
  const env = environment();
  const api = env.isolate();
  const tokens = await Promise.all(Array.from({ length: 4 }, () => api.getApnsJwt(env.database)));
  assert.equal(new Set(tokens).size, 1);
  assert.equal(env.state.signatures, 1);
  assert.equal(env.state.publications, 1);
  assert.equal(tokens[0], env.state.row.jwt);
});

for (const initialRow of [null, { id: 1, jwt: 'expired-token', window_start: now / 1000 - 3600 }]) {
  test(`independent isolates racing on ${initialRow ? 'expired' : 'missing'} cache return only the published winner`, async () => {
    const env = environment(initialRow, 2);
    const a = env.isolate(), b = env.isolate();
    const tokens = await Promise.all([a.getApnsJwt(env.database), b.getApnsJwt(env.database)]);
    assert.equal(env.state.signatures, 2, 'independent isolates may prepare different candidates');
    assert.equal(env.state.writeAttempts, 2);
    assert.equal(env.state.publications, 1, 'only one candidate may win publication');
    assert.equal(new Set(tokens).size, 1);
    assert.equal(tokens[0], env.state.row.jwt);
  });
}

test('crossing a fixed 20-minute boundary does not rotate an otherwise usable token', async () => {
  const env = environment({ id: 1, jwt: 'previous-window-token', window_start: Date.parse('2026-09-11T12:00:00Z') / 1000 });
  assert.equal(await env.isolate().getApnsJwt(env.database), 'previous-window-token');
  assert.equal(env.state.signatures, 0);
});

test('refresh occurs on rolling 45-minute age and uses the actual issue time', async () => {
  const env = environment({ id: 1, jwt: 'old-token', window_start: now / 1000 - 2701 });
  const api = env.isolate();
  const first = await api.getApnsJwt(env.database);
  const payload = JSON.parse(Buffer.from(first.split('.')[1], 'base64url').toString());
  assert.equal(payload.iat, now / 1000);
  assert.equal(env.state.row.window_start, now / 1000);
  env.state.now += 30 * 60 * 1000;
  assert.equal(await api.getApnsJwt(env.database), first);
  env.state.now += 15 * 60 * 1000;
  assert.notEqual(await api.getApnsJwt(env.database), first);
  assert.equal(env.state.publications, 2);
});

for (const failure of ['readError', 'writeError']) {
  test(`cache ${failure} never sends an uncoordinated JWT, and failed single-flight can recover`, async () => {
    const env = environment();
    env.state[failure] = true;
    const api = env.isolate();
    const result = await api.sendApnsPush('a'.repeat(64), 'Test', 'Body', {}, env.database);
    assert.equal(result.ok, false);
    assert.equal(env.state.fetches.length, 0);
    env.state[failure] = false;
    const token = await api.getApnsJwt(env.database);
    assert.equal(token, env.state.row.jwt);
    assert.equal(env.state.publications, 1);
  });
}

test('provider-token 429 does not retry or switch host or delete the device token', async () => {
  const env = environment({ id: 1, jwt: 'stable-token', window_start: now / 1000 });
  env.state.responses = [{ status: 429, reason: 'TooManyProviderTokenUpdates' }];
  const result = await env.isolate().sendApnsPush('a'.repeat(64), 'Test', 'Body', {}, env.database);
  assert.equal(result.ok, false); assert.equal(result.host, 'production');
  assert.equal(env.state.fetches.length, 1);
  assert.equal(env.state.sleeps.length, 0);
  assert.equal(env.state.signatures, 0);
  assert.equal(env.state.deletes.length, 0);
});

test('sandbox fallback follows explicit device-token rejection and preserves a sandbox rate error', async () => {
  const env = environment({ id: 1, jwt: 'stable-token', window_start: now / 1000 });
  env.state.responses = [{ status: 400, reason: 'BadDeviceToken' }, { status: 429, reason: 'TooManyProviderTokenUpdates' }];
  const result = await env.isolate().sendApnsPush('a'.repeat(64), 'Test', 'Body', {}, env.database);
  assert.equal(result.ok, false); assert.equal(result.host, 'sandbox');
  assert.equal(env.state.fetches.length, 2);
  assert.equal(env.state.deletes.length, 0);
});

test('exhausted production transport failures do not probe sandbox or mask the original host', async () => {
  const env = environment({ id: 1, jwt: 'stable-token', window_start: now / 1000 });
  env.state.responses = [new Error('temporary network failure'), new Error('temporary network failure'), new Error('temporary network failure')];
  const result = await env.isolate().sendApnsPush('a'.repeat(64), 'Test', 'Body', {}, env.database);
  assert.equal(result.ok, false); assert.equal(result.host, 'production');
  assert.equal(env.state.fetches.length, 3);
  assert.ok(env.state.fetches.every(call => call.url.startsWith('https://api.push.apple.com/')));
});

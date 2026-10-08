/* eslint-disable @typescript-eslint/no-require-imports -- Isolated production server modules. */
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { runInNewContext } = require('node:vm');
const ts = require('typescript');
const globals = { URL, URLSearchParams, Request, Response, Date, AbortController, AbortSignal, TextDecoder, TextEncoder, Uint8Array, Map, Set, Promise };
const transpile = path => ts.transpileModule(readFileSync(path, 'utf8'), { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 } }).outputText;
const api = {};
runInNewContext(transpile('lib/primRealtimeServer.ts'), {
  exports: api, ...globals, process: { env: {} }, fetch,
  require(name) { assert.equal(name, 'server-only'); return {}; },
});
const NOW = Date.parse('2026-09-27T12:00:00Z');
const stop = { mode: 'stop', stopRef: 'STIF:StopPoint:Q:22105:' };
const area = { mode: 'stop', stopRef: 'STIF:StopArea:SP:71264:' };
const line = { mode: 'line', lineRef: 'STIF:Line::C01742:' };
const plain = value => JSON.parse(JSON.stringify(value));
const payload = (mode = 'stop', changes = {}) => ({ Siri: { ServiceDelivery: {
  ResponseTimestamp: new Date(NOW).toISOString(),
  [mode === 'stop' ? 'StopMonitoringDelivery' : 'EstimatedTimetableDelivery']: [{ Status: true }],
  ...changes,
} } });
const deferred = () => { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; };

test('strict references and query shape reject duplicated, extra and mismatched parameters', () => {
  for (const input of [stop, area, line]) {
    const query = new URLSearchParams(input);
    assert.deepEqual(plain(api.parsePrimRealtimeRequest(new URL('https://www.busconnect.fr/api/idfm/realtime?' + query))), input);
  }
  for (const query of [
    '', 'mode=stop', 'mode=bus&stopRef=STIF:StopPoint:Q:22105:',
    'mode=stop&lineRef=STIF:Line::C01742:', 'mode=line&stopRef=STIF:StopPoint:Q:22105:',
    'mode=stop&stopRef=22105', 'mode=stop&stopRef=STIF:StopPoint:Q:22105',
    'mode=stop&stopRef=https://evil.invalid', 'mode=line&lineRef=STIF:Line::C01742:&url=https://evil.invalid',
    'mode=stop&mode=line&stopRef=STIF:StopPoint:Q:22105:',
    'mode=stop&stopRef=STIF:StopPoint:Q:22105:&stopRef=STIF:StopPoint:Q:22105:',
    'mode=stop&stopRef=STIF:StopPoint:Q:22105:&apiKey=client-secret',
    'mode=stop&stopRef=STIF:StopPoint:Q:22105:&lineRef=C01742',
    'mode=line&lineRef=STIF:Line::C01742:&stopRef=STIF:StopPoint:Q:22105:',
  ]) assert.equal(api.parsePrimRealtimeRequest(new URL('https://fixture.invalid/?' + query)), null, query);
});

test('optional stop lineRef is validated but filtered by the app, sharing one stop cache and upstream query', async () => {
  let calls = 0;
  const loader = api.createPrimRealtimeLoader({ getKey: () => 'key', now: () => NOW, fetch: async url => {
    calls++; assert.deepEqual([...url.searchParams], [['MonitoringRef', stop.stopRef]]); return Response.json(payload());
  } });
  for (const lineRef of ['STIF:Line::C01742:', 'STIF:Line::C01371:']) {
    const input = api.parsePrimRealtimeRequest(new URL('https://fixture.invalid/?' + new URLSearchParams({ ...stop, lineRef })));
    assert.deepEqual(plain(input), stop); assert.equal((await loader(input)).status, 200);
  }
  assert.equal(calls, 1);
});

test('server key is required, never accepted from request or exposed in JSON', async () => {
  let calls = 0;
  const loader = api.createPrimRealtimeLoader({ getKey: () => undefined, now: () => NOW, fetch: async () => { calls++; } });
  assert.equal((await loader(stop)).status, 503);
  assert.equal(calls, 0);
  assert.equal((await loader({ mode: 'line', lineRef: 'https://evil.invalid' })).status, 400);
});

test('only fixed PRIM endpoints receive apiKey; responses preserve the complete raw SIRI envelope', async () => {
  const requests = [];
  const loader = api.createPrimRealtimeLoader({ getKey: () => 'server-fixture-secret', now: () => NOW, fetch: async (url, options) => {
    requests.push({ url, options });
    return Response.json(payload(url.pathname.endsWith('/requete-ligne') ? 'line' : 'stop'));
  } });
  for (const input of [stop, area, line]) {
    const result = await loader(input);
    const { url, options } = requests.at(-1);
    assert.equal(url.origin, 'https://prim.iledefrance-mobilites.fr');
    assert.equal(url.pathname, input.mode === 'stop' ? '/marketplace/stop-monitoring' : '/marketplace/requete-ligne');
    assert.deepEqual([...url.searchParams], [[input.mode === 'stop' ? 'MonitoringRef' : 'LineRef', input.stopRef || input.lineRef]]);
    assert.equal(options.headers.apiKey, 'server-fixture-secret');
    assert.equal(options.headers.Accept, 'application/json');
    assert.equal(options.cache, 'no-store'); assert.equal(options.redirect, 'error');
    assert.equal(result.status, 200);
    assert.equal(result.body.fetchedAt, new Date(NOW).toISOString());
    assert.equal(result.body.expiresAt, new Date(NOW + (input.mode === 'stop' ? 30000 : 60000)).toISOString());
    assert.deepEqual(plain(result.body.siri), payload(input.mode));
    assert.doesNotMatch(JSON.stringify(result), /server-fixture-secret/);
  }
});

test('same reference coalesces concurrent requests and cached timestamps never become artificially fresh', async () => {
  const gate = deferred(); let calls = 0, now = NOW;
  const loader = api.createPrimRealtimeLoader({ getKey: () => 'key', now: () => now, fetch: async () => { calls++; await gate.promise; return Response.json(payload()); } });
  const a = loader(stop), b = loader(stop);
  assert.equal(calls, 1); gate.resolve();
  const first = await a; assert.deepEqual(plain(await b), plain(first));
  now += 19999; assert.deepEqual(plain(await loader(stop)), plain(first)); assert.equal(calls, 1);
  now++; const refreshed = await loader(stop); assert.equal(calls, 2);
  assert.equal(refreshed.body.fetchedAt, new Date(now).toISOString());
});

test('line refresh is independent from the shorter stop cache', async () => {
  let calls = 0, now = NOW;
  const loader = api.createPrimRealtimeLoader({ getKey: () => 'key', now: () => now, fetch: async url => { calls++; return Response.json(payload(url.pathname.endsWith('requete-ligne') ? 'line' : 'stop')); } });
  await loader(stop); await loader(line); now += 30001; await loader(line); assert.equal(calls, 2);
  await loader(stop); assert.equal(calls, 3); now += 30000; await loader(line); assert.equal(calls, 4);
});

test('line refresh starts at 45 seconds and concurrent renewals share one upstream request', async () => {
  let now = NOW, calls = 0; const gate = deferred();
  const loader = api.createPrimRealtimeLoader({ getKey: () => 'key', now: () => now, fetch: async () => {
    calls++; if (calls > 1) await gate.promise; return Response.json(payload('line'));
  } });
  const first = await loader(line); now += 44999;
  assert.deepEqual(plain(await loader(line)), plain(first)); assert.equal(calls, 1);
  now++; const a = loader(line), b = loader(line); assert.equal(calls, 2);
  gate.resolve(); const refreshed = await a;
  assert.deepEqual(plain(await b), plain(refreshed));
  assert.equal(refreshed.body.fetchedAt, new Date(now).toISOString());
  assert.equal(refreshed.body.expiresAt, new Date(now + 60000).toISOString());
});

test('early refresh failure keeps only the still-fresh original SIRI, respecting shared cooldown', async () => {
  for (const [input, renew, expiry] of [[line, 49000, 60000], [stop, 24000, 30000]]) {
    let now = NOW, calls = 0;
    const loader = api.createPrimRealtimeLoader({ getKey: () => 'key', now: () => now, fetch: async () => {
      calls++; return calls === 1 ? Response.json(payload(input.mode))
        : new Response('private', { status: 429, headers: { 'Retry-After': '60' } });
    } });
    const first = await loader(input); now += renew;
    assert.deepEqual(plain(await loader(input)), plain(first)); assert.equal(calls, 2);
    now++; assert.deepEqual(plain(await loader(input)), plain(first)); assert.equal(calls, 2);
    now = NOW + expiry;
    const failed = await loader(input); assert.equal(failed.status, 429); assert.equal(failed.body.siri, undefined);
    assert.equal(calls, 2);
  }
});

test('an old response expiring while a renewal fails is not returned as fallback', async () => {
  let now = NOW, calls = 0;
  const loader = api.createPrimRealtimeLoader({ getKey: () => 'key', now: () => now, fetch: async () => {
    if (++calls === 1) return Response.json(payload('line'));
    now = NOW + 60001; throw new Error('timeout');
  } });
  await loader(line); now += 49000;
  assert.equal((await loader(line)).status, 503); assert.equal(calls, 2);
});

test('upstream HTTP Age preserves original collection expiry', async () => {
  for (const [age, expectedStatus] of [['10', 200], ['60', 503], ['-1', 503], ['invalid', 503]]) {
    const loader = api.createPrimRealtimeLoader({ getKey: () => 'key', now: () => NOW,
      fetch: async () => Response.json(payload('line'), { headers: { Age: age } }) });
    const result = await loader(line); assert.equal(result.status, expectedStatus);
    if (expectedStatus === 200) {
      assert.equal(result.body.fetchedAt, new Date(NOW - 10000).toISOString());
      assert.equal(result.body.expiresAt, new Date(NOW + 50000).toISOString());
    }
  }
});

test('failure after expiration never returns stale SIRI and bounded cooldown prevents retries', async () => {
  let calls = 0, now = NOW, failed = false;
  const loader = api.createPrimRealtimeLoader({ getKey: () => 'key', now: () => now, fetch: async () => {
    calls++; return failed ? new Response('secret upstream diagnostics', { status: 503, headers: { 'Retry-After': '12' } }) : Response.json(payload());
  } });
  await loader(stop); now += 30001; failed = true;
  const failure = await loader(stop);
  assert.equal(failure.status, 503); assert.equal(failure.retryAfterSeconds, 12);
  assert.equal(failure.body.siri, undefined); assert.doesNotMatch(JSON.stringify(failure), /diagnostics/);
  now += 11000; assert.equal((await loader(area)).status, 503); assert.equal(calls, 2);
  now += 1001; failed = false; assert.equal((await loader(stop)).status, 200); assert.equal(calls, 3);
});

test('429 Retry-After seconds and dates are bounded and shared across references', async () => {
  for (const [header, expected] of [['999999', 86400], ['0', 1], ['invalid', 60], [new Date(NOW + 45000).toUTCString(), 45]]) {
    let calls = 0, now = NOW;
    const loader = api.createPrimRealtimeLoader({ getKey: () => 'key', now: () => now, fetch: async () => { calls++; return new Response('private', { status: 429, headers: { 'Retry-After': header } }); } });
    const result = await loader(stop);
    assert.equal(result.status, 429); assert.equal(result.retryAfterSeconds, expected);
    assert.equal((await loader(line)).status, 429); assert.equal(calls, 1);
    now += expected * 1000; await loader(line); assert.equal(calls, 2);
  }
});

test('daily quota exhaustion respects delta reset and never serves expired cached SIRI', async () => {
  for (const [reset, expected] of [['76316', 76316], ['999999999', 86400], ['invalid', 86400], ['0', 1]]) {
    let calls = 0, now = NOW;
    const loader = api.createPrimRealtimeLoader({ getKey: () => 'key', now: () => now, fetch: async () => {
      calls++; return Response.json(payload(), { headers: { 'ratelimit-remaining': '0', 'x-ratelimit-remaining-day': '0', 'ratelimit-reset': reset } });
    } });
    assert.equal((await loader(stop)).status, 200);
    const exhausted = await loader(line); assert.equal(exhausted.status, 429); assert.equal(exhausted.retryAfterSeconds, expected);
    if (expected > 30) {
      now += 30001;
      const expired = await loader(stop); assert.equal(expired.status, 429); assert.equal(expired.body.siri, undefined); assert.equal(calls, 1);
    }
    now = NOW + expected * 1000;
    assert.equal((await loader(area)).status, 200); assert.equal(calls, 2);
  }
});

test('malformed, failed or wrong-mode SIRI and oversized bodies are not cached as empty service', async () => {
  const bad = [
    () => Response.json({ error: 'key details must not leak' }),
    () => Response.json(payload('line')),
    () => Response.json(payload('stop', { Status: false })),
    () => Response.json(payload('stop', { Status: 'false' })),
    () => Response.json(payload('stop', { StopMonitoringDelivery: [{ Status: false, ErrorCondition: { Description: 'private' } }] })),
    () => Response.json(payload('stop', { StopMonitoringDelivery: [{ Status: 'false' }] })),
    () => new Response('{not-json'),
    () => new Response('{}', { headers: { 'content-length': String(3 * 1024 * 1024) } }),
    () => new Response(' '.repeat(2 * 1024 * 1024 + 1)),
    () => new Response('{"Siri":{"ServiceDelivery":{"StopMonitoringDelivery":[],"extra":[' + '1e9,'.repeat(220000) + '0]}}}'),
  ];
  for (const response of bad) {
    let now = NOW, valid = false, calls = 0;
    const loader = api.createPrimRealtimeLoader({ getKey: () => 'key', now: () => now, fetch: async () => { calls++; return valid ? Response.json(payload()) : response(); } });
    const result = await loader(stop); assert.equal(result.status, 503); assert.equal(result.body.siri, undefined);
    now += 5001; valid = true; assert.equal((await loader(stop)).status, 200); assert.equal(calls, 2);
  }
});

test('one cancelled consumer does not cancel another request sharing the same reference', async () => {
  const gate = deferred(), a = new AbortController(); let upstreamSignal, calls = 0;
  const loader = api.createPrimRealtimeLoader({ getKey: () => 'key', now: () => NOW, fetch: async (_url, options) => {
    calls++; upstreamSignal = options.signal; await gate.promise; return Response.json(payload());
  } });
  const first = loader(stop, a.signal), second = loader(stop);
  a.abort(); assert.equal((await first).status, 503); assert.equal(upstreamSignal.aborted, false);
  gate.resolve(); assert.equal((await second).status, 200); assert.equal(calls, 1);
});

test('all cancelled consumers abort upstream and a rotated server secret invalidates cached data', async () => {
  const gate = deferred(), controller = new AbortController(); let upstreamSignal, key = 'old', calls = 0;
  const loader = api.createPrimRealtimeLoader({ getKey: () => key, now: () => NOW, fetch: async (_url, options) => {
    calls++; upstreamSignal = options.signal; await gate.promise; return Response.json(payload());
  } });
  const cancelled = loader(stop, controller.signal); controller.abort(); await cancelled;
  assert.equal(upstreamSignal.aborted, true); gate.resolve(); await new Promise(resolve => setImmediate(resolve));
  assert.equal((await loader(stop)).status, 200); assert.equal(calls, 2);
  key = 'new'; assert.equal((await loader(stop)).status, 200); assert.equal(calls, 3);
});

test('upstream deadline is 8 seconds and timeout never publishes a fresh envelope', async () => {
  const timeout = new AbortController();
  const loader = api.createPrimRealtimeLoader({ getKey: () => 'key', now: () => NOW,
    timeoutSignal: milliseconds => { assert.equal(milliseconds, 8000); return timeout.signal; },
    fetch: async (_url, options) => new Promise((_resolve, reject) => options.signal.addEventListener('abort', () => reject(new Error('timeout secret')))),
  });
  const request = loader(stop); timeout.abort(); const result = await request;
  assert.equal(result.status, 503); assert.equal(result.body.siri, undefined);
});

test('bounded concurrent work and rolling upstream budget still allow coalescing and cache hits', async () => {
  const gate = deferred(); let calls = 0;
  const loader = api.createPrimRealtimeLoader({ getKey: () => 'key', now: () => NOW, fetch: async () => { calls++; await gate.promise; return Response.json(payload()); } });
  const work = Array.from({ length: 8 }, (_, i) => loader({ mode: 'stop', stopRef: `STIF:StopPoint:Q:${i + 1}:` }));
  const same = loader({ mode: 'stop', stopRef: 'STIF:StopPoint:Q:1:' });
  assert.equal((await loader(stop)).status, 429); assert.equal(calls, 8); gate.resolve(); await Promise.all([...work, same]);
  for (let i = 8; i < 60; i++) assert.equal((await loader({ mode: 'stop', stopRef: `STIF:StopPoint:Q:${i + 1}:` })).status, 200);
  assert.equal((await loader(stop)).status, 429); assert.equal(calls, 60);
  assert.equal((await loader({ mode: 'stop', stopRef: 'STIF:StopPoint:Q:1:' })).status, 200);
});

test('HTTP route applies validation, retry headers and no-store with no database dependency', async () => {
  const route = {}; let calls = 0;
  runInNewContext(transpile('api/idfm/realtime.ts'), { exports: route, ...globals, require(name) {
    assert.equal(name, '../../lib/primRealtimeServer.js');
    return { parsePrimRealtimeRequest: api.parsePrimRealtimeRequest, loadPrimRealtime: async () => { calls++; return { status: 429, body: { error: 'rate_limited' }, retryAfterSeconds: 42 }; } };
  } });
  const valid = await route.default.fetch(new Request('https://www.busconnect.fr/api/idfm/realtime?' + new URLSearchParams(stop)));
  assert.equal(valid.status, 429); assert.equal(valid.headers.get('Retry-After'), '42'); assert.equal(valid.headers.get('Cache-Control'), 'private, no-store');
  assert.equal((await route.default.fetch(new Request('https://www.busconnect.fr/api/idfm/realtime?url=https://evil.invalid'))).status, 400);
  const wrongMethod = await route.default.fetch(new Request('https://www.busconnect.fr/api/idfm/realtime?' + new URLSearchParams(stop), { method: 'POST' }));
  assert.equal(wrongMethod.status, 405); assert.equal(wrongMethod.headers.get('Allow'), 'GET');
  assert.equal(calls, 1);
});

test('CDN shares only successful public SIRI and expires before the source refresh boundary', async () => {
  let now = NOW;
  class ClockDate extends Date { static now() { return now; } }
  const route = {};
  runInNewContext(transpile('api/idfm/realtime.ts'), { exports: route, ...globals, Date: ClockDate, require() {
    return { parsePrimRealtimeRequest: api.parsePrimRealtimeRequest, loadPrimRealtime: async input => ({ status: 200, body: {
      fetchedAt: new Date(NOW).toISOString(), expiresAt: new Date(NOW + (input.mode === 'line' ? 60000 : 30000)).toISOString(), siri: payload(input.mode),
    } }) };
  } });
  const request = input => new Request('https://fixture.invalid/api/idfm/realtime?' + new URLSearchParams(input));
  assert.equal((await route.default.fetch(request(line))).headers.get('Cache-Control'), 'public, max-age=0, s-maxage=45, must-revalidate');
  assert.equal((await route.default.fetch(request(stop))).headers.get('Cache-Control'), 'public, max-age=0, s-maxage=15, must-revalidate');
  now += 49000;
  assert.equal((await route.default.fetch(request(line))).headers.get('Cache-Control'), 'private, no-store');
});

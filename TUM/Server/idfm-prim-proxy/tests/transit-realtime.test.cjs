const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { runInNewContext } = require('node:vm');
const ts = require('typescript');
const globals = { URL, URLSearchParams, Request, Response, Headers, Date, AbortController, AbortSignal, TextDecoder, TextEncoder, Uint8Array, Map, Set, Promise };
const transpile = path => ts.transpileModule(readFileSync(path, 'utf8'), { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 } }).outputText;
const api = {};
runInNewContext(transpile('lib/transitRealtimeServer.ts'), { exports: api, ...globals, process: { env: {} }, fetch });
const nearby = JSON.parse(readFileSync('tests/fixtures/nearby-idfm.json'));
const departures = JSON.parse(readFileSync('tests/fixtures/departures-idfm.json'));
const railTram = JSON.parse(readFileSync('tests/fixtures/nearby-idfm-rail-tram.json'));
const NOW = Date.parse('2026-09-27T14:54:05Z');
const plain = value => JSON.parse(JSON.stringify(value));
const clone = value => structuredClone(value);
const quay = n => `STIF:StopPoint:Q:${n}:`;
const area = n => `STIF:StopArea:SP:${n}:`;
const point = ref => ({ ref, latitude: 48.88513, longitude: 2.35919 });
const bus = { routeId: 'IDFM:C01680', stops: [point(quay(27889)), point(quay(22823))] };
const metro = { routeId: 'IDFM:C01372', stops: [point(quay(22119)), point(quay(22107))] };
const rer = { routeId: 'IDFM:C01729', stops: [point(area(58572))] };
const deferred = () => { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; };
const loader = (override = {}) => api.createTransitRealtimeLoader({ getKey: () => 'fixture-key', now: () => NOW, fetch: async url => Response.json(url.pathname.endsWith('nearby_routes') ? nearby : departures), ...override });

test('request validates official route/stop identities, bounds and exact public contract', () => {
  assert.deepEqual(plain(api.parseTransitRealtimeRequest(bus)), bus);
  for (const value of [null, {}, { ...bus, secret: 'secret' }, { ...bus, routeId: 'C01680' }, { ...bus, routeId: 'TUM:35' },
    { ...bus, stops: [] }, { ...bus, stops: Array(101).fill(bus.stops[0]) }, { ...bus, stops: [bus.stops[0], bus.stops[0]] },
    { ...bus, stops: [{ ...bus.stops[0], ref: 'https://example.invalid/' }] },
    ...[NaN, Infinity, -1, 180, '48.8'].map(latitude => ({ ...bus, stops: [{ ...bus.stops[0], latitude }] })),
    { ...bus, stops: [{ ...bus.stops[0], apiKey: 'secret' }] }]) assert.equal(api.parseTransitRealtimeRequest(value), null);
});

test('only proved IDFM namespaces map stops; numeric parents never become SP aliases', () => {
  assert.deepEqual(plain(api.officialTransitStopRefs({ raw_stop_id: 'IDFM:27889', location_type: 0 })), [quay(27889)]);
  assert.deepEqual(plain(api.officialTransitStopRefs({ raw_stop_id: 'IDFM:monomodalStopPlace:58572', location_type: 0, parent_station: { raw_stop_id: 'IDFM:478733', location_type: 1 } })), [area(58572)]);
  assert.deepEqual(plain(api.officialTransitStopRefs({ raw_stop_id: 'IDFM:12', location_type: 1 })), []);
  assert.deepEqual(plain(api.officialTransitStopRefs({ raw_stop_id: '12', rt_stop_id: '12', location_type: 0 })), []);
  assert.deepEqual(plain(api.officialTransitStopRefs({ raw_stop_id: 'OTHER:27889', location_type: 0, stop_name: 'Place de la Chapelle' })), []);
});

test('real bus, metro and RER fixtures retain native course IDs and both scheduled and predicted clocks', () => {
  for (const input of [bus, metro, rer]) {
    const payload = input === rer ? nearby : departures;
    const calls = api.normalizeTransitCalls(payload, input);
    assert.ok(calls.length > 0, input.routeId);
    for (const call of calls) {
      assert.equal(call.lineRef, `STIF:Line::${input.routeId.slice(5)}:`);
      assert.equal(call.monitored, true); assert.ok(input.stops.some(stop => stop.ref === call.stopRef));
      assert.ok(call.journeyRef.startsWith('transit:'));
      assert.ok(call.aimedDeparture && call.expectedDeparture);
      assert.equal(call.sourceRecordedAt, undefined);
    }
    if (input !== rer) {
      const sameCourse = calls.filter(call => call.journeyRef === calls[0].journeyRef);
      assert.ok(new Set(sameCourse.map(call => call.stopRef)).size >= 2, input.routeId);
    }
  }
});

test('all IDFM modes use the same normalization without short-name matching or mode allowlists', () => {
  for (const mode of ['Bus', 'Subway', 'Tram', 'Rail', 'Ferry', 'Funicular']) {
    const payload = clone(departures), line = payload.route_departures.find(route => route.real_time_route_id === 'C01680');
    line.real_time_route_id = 'C123456'; line.mode_key = mode; line.route_short_name = '35';
    const input = { ...bus, routeId: 'IDFM:C123456' };
    assert.ok(api.normalizeTransitCalls({ route_departures: [line] }, input).length > 0, mode);
    assert.equal(api.normalizeTransitCalls({ route_departures: [line] }, bus).length, 0);
  }
});

test('real tram fixture has a supported mapping but theoretical predictions are not relabelled realtime', async () => {
  const input = { routeId: 'IDFM:C01679', stops: [point(quay(24531)), point(quay(24530))] };
  const result = await loader()(input);
  assert.equal(result.status, 200); assert.deepEqual(plain(result.body.calls), []);
});

test('actual Transilien H, RER D and tram T1/T8 responses all produce genuine realtime with correct stop namespaces', () => {
  for (const [line, stops, count] of [
    ['C01737', [area(412743)], 10], ['C01728', [area(412743)], 10],
    ['C01389', [quay(24431), quay(22635)], 4], ['C01795', [quay(42126), quay(42122)], 2],
  ]) {
    const calls = api.normalizeTransitCalls(railTram, { routeId: `IDFM:${line}`, stops: stops.map(point) });
    assert.equal(calls.length, count, line);
    for (const call of calls) {
      assert.equal(call.lineRef, `STIF:Line::${line}:`); assert.equal(call.monitored, true);
      assert.ok(stops.includes(call.stopRef)); assert.ok(call.aimedDeparture && call.expectedDeparture);
      assert.equal(call.sourceRecordedAt, undefined);
    }
  }
});

test('schedule-only, missing IDs or malformed times never become realtime; cancellation is preserved', () => {
  const payload = clone(departures), route = payload.route_departures.find(route => route.real_time_route_id === 'C01680');
  const merged = route.merged_itineraries[0], item = clone(merged.schedule_items[0]);
  merged.schedule_items = [{ ...item, is_real_time: false }, { ...item, is_real_time: 'true' }, { ...item, rt_trip_id: null, trip_search_key: null },
    { ...item, arrival_time: NaN, departure_time: 'bad' }, { ...item, is_cancelled: true }];
  const calls = api.normalizeTransitCalls({ route_departures: [route] }, bus);
  assert.equal(calls.length, 1); assert.equal(calls[0].isCancelled, true);
  assert.equal(calls[0].expectedDeparture, new Date(item.departure_time * 1000).toISOString());
});

test('same-named stops stay distinct; branching headsigns resolve by itinerary identity', () => {
  const payload = clone(departures), route = payload.route_departures.find(route => route.real_time_route_id === 'C01680');
  const merged = route.merged_itineraries[0]; merged.closest_stop.stop_name = 'Common name';
  merged.itineraries.push({ internal_itinerary_id: 'unrelated', headsign: 'Another branch' });
  merged.schedule_items = [merged.schedule_items[0]];
  const other = clone(merged); other.closest_stop.raw_stop_id = 'IDFM:999'; other.closest_stop.stop_name = 'Common name';
  route.merged_itineraries.push(other);
  const calls = api.normalizeTransitCalls({ route_departures: [route] }, bus);
  assert.equal(calls.length, 1); assert.equal(calls[0].stopRef, quay(27889)); assert.equal(calls[0].destination, 'Gare du Nord');
});

test('duplicates are collapsed and contradictory copies are discarded rather than applied twice', () => {
  const route = clone(departures.route_departures.find(route => route.real_time_route_id === 'C01680'));
  const item = route.merged_itineraries[0].schedule_items[0];
  route.merged_itineraries[0].schedule_items = [item, clone(item)];
  assert.equal(api.normalizeTransitCalls({ route_departures: [route, route] }, bus).length, 1);
  route.merged_itineraries[0].schedule_items.push({ ...item, departure_time: item.departure_time + 60 });
  assert.equal(api.normalizeTransitCalls({ route_departures: [route] }, bus).length, 0);
});

test('fixed host with server-only auth, nearby discovery reused, one batch for other official stops', async () => {
  const requests = [];
  const load = loader({ fetch: async (url, options) => {
    requests.push({ url, options });
    return Response.json(url.pathname.endsWith('nearby_routes') ? nearby : departures);
  } });
  const result = await load(bus); assert.equal(result.status, 200); assert.ok(result.body.calls.length);
  assert.equal(requests.length, 2);
  assert.equal(requests[0].url.searchParams.get('include_stops_and_shapes'), 'true');
  assert.equal(requests[1].url.searchParams.get('global_stop_ids'), 'RATP:164618');
  for (const { url, options } of requests) {
    assert.equal(url.origin, 'https://external.transitapp.com'); assert.ok(url.pathname.startsWith('/v4/public/'));
    assert.equal(options.headers.apiKey, 'fixture-key'); assert.equal(options.redirect, 'error'); assert.equal(options.cache, 'no-store');
  }
  assert.equal(result.body.source, 'transit'); assert.equal(result.body.fetchedAt, new Date(NOW).toISOString());
  assert.equal(result.body.expiresAt, new Date(NOW + 60000).toISOString());
  assert.doesNotMatch(JSON.stringify(result), /fixture-key/);
});

test('response cache, concurrent coalescing and unchanged timestamps conserve the limited quota', async () => {
  let requests = 0, now = NOW; const gate = deferred();
  const load = loader({ now: () => now, fetch: async url => { requests++; await gate.promise; return Response.json(url.pathname.endsWith('nearby_routes') ? nearby : departures); } });
  const first = load(bus), second = load(bus); gate.resolve();
  const a = await first, b = await second; assert.deepEqual(plain(a), plain(b)); assert.equal(requests, 2);
  now += 44999; assert.deepEqual(plain(await load({ ...bus, stops: [...bus.stops].reverse() })), plain(a)); assert.equal(requests, 2);
  now++; assert.equal((await load(bus)).status, 200); assert.equal(requests, 3); // mapping reused, all stops in one batch
});

test('long lines with several proved feed aliases per quay batch at 100 IDs instead of rejecting the line', async () => {
  const stops = Array.from({ length: 100 }, (_, i) => point(quay(i + 1)));
  const mappingStops = stops.flatMap((stop, i) => [0, 1].map(alias => ({ raw_stop_id: `IDFM:${i + 1}`, global_stop_id: `feed${alias}:${i + 1}`, location_type: 0 })));
  const discovery = { nearby_routes: [{ real_time_route_id: 'C77777', merged_itineraries: [{ closest_stop: null, itineraries: [{ stops: mappingStops }], schedule_items: [] }] }] };
  const requests = [];
  const load = loader({ fetch: async url => { requests.push(url); return Response.json(url.pathname.endsWith('nearby_routes') ? discovery : { route_departures: [] }); } });
  const result = await load({ routeId: 'IDFM:C77777', stops });
  assert.equal(result.status, 200); assert.equal(requests.length, 3);
  assert.equal(requests[0].searchParams.get('max_distance'), '400');
  const batches = requests.slice(1).map(url => url.searchParams.get('global_stop_ids').split(','));
  assert.equal(batches[0].length, 100); assert.equal(batches[1].length, 100);
  assert.equal(new Set(batches.flat()).size, 200);
});

test('fresh cache can survive provider exhaustion but expired predictions cannot', async () => {
  let requests = 0, now = NOW, failed = false;
  const load = loader({ now: () => now, fetch: async url => { requests++; return failed ? new Response('private upstream diagnostics', { status: 429, headers: { 'Retry-After': '123' } }) : Response.json(url.pathname.endsWith('nearby_routes') ? nearby : departures); } });
  await load(bus); failed = true; now += 60001;
  const result = await load(bus); assert.equal(result.status, 429); assert.equal(result.retryAfterSeconds, 123); assert.equal(result.body.calls, undefined);
  const count = requests; now += 1000; assert.equal((await load(metro)).status, 429); assert.equal(requests, count);
  assert.doesNotMatch(JSON.stringify(result), /private/);
});

test('renewal at 49 seconds retains original predictions only until their original expiry on quota failure', async () => {
  let now = NOW, requests = 0, failed = false;
  const load = loader({ now: () => now, fetch: async url => {
    requests++;
    if (failed) return new Response('private upstream error', { status: 429, headers: { 'Retry-After': '60' } });
    return Response.json(url.pathname.endsWith('nearby_routes') ? nearby : departures);
  } });
  const first = await load(bus); assert.equal(first.status, 200);
  const count = requests; failed = true; now += 49000;
  assert.deepEqual(plain(await load(bus)), plain(first)); assert.equal(requests, count + 1);
  now += 1000; assert.deepEqual(plain(await load(bus)), plain(first)); assert.equal(requests, count + 1);
  now = NOW + 60000;
  const expired = await load(bus); assert.equal(expired.status, 429); assert.equal(expired.body.calls, undefined);
  assert.equal(requests, count + 1);
});

test('a renewal that fails after the original expiry cannot return the old predictions', async () => {
  let now = NOW, failed = false;
  const load = loader({ now: () => now, fetch: async url => {
    if (failed) { now = NOW + 61000; throw new Error('timeout'); }
    return Response.json(url.pathname.endsWith('nearby_routes') ? nearby : departures);
  } });
  await load(bus); failed = true; now += 49000;
  const result = await load(bus); assert.equal(result.status, 503); assert.equal(result.body.calls, undefined);
});

test('early renewal calls coalesce while fresh collection timestamps change only after success', async () => {
  let now = NOW, requests = 0, hold = false; const gate = deferred();
  const load = loader({ now: () => now, fetch: async url => {
    requests++; if (hold) await gate.promise;
    return Response.json(url.pathname.endsWith('nearby_routes') ? nearby : departures);
  } });
  const first = await load(bus), count = requests; now += 45000; hold = true;
  const a = load(bus), b = load({ ...bus, stops: [...bus.stops].reverse() });
  assert.equal(requests, count + 1); gate.resolve();
  const result = await a; assert.deepEqual(plain(await b), plain(result));
  assert.equal(result.body.fetchedAt, new Date(now).toISOString());
  assert.notEqual(result.body.fetchedAt, first.body.fetchedAt);
  assert.equal(result.body.expiresAt, new Date(now + 60000).toISOString());
});

test('monthly quota headers create a shared cooldown instead of repeated upstream calls', async () => {
  let requests = 0;
  const load = loader({ fetch: async () => { requests++; return Response.json(nearby, { headers: { 'X-RateLimit-Remaining-Month': '0', 'X-RateLimit-Reset-Month': '7200' } }); } });
  const result = await load(bus); assert.equal(result.status, 429); assert.equal(result.retryAfterSeconds, 7200);
  assert.equal((await load(metro)).status, 429); assert.equal(requests, 1);
});

test('observed Transit RateLimit-Reset header is a seconds delta for the minute quota', async () => {
  let requests = 0;
  const load = loader({ fetch: async () => { requests++; return Response.json(nearby, { headers: { 'X-RateLimit-Remaining-Minute': '0', 'RateLimit-Remaining': '0', 'RateLimit-Reset': '34' } }); } });
  const result = await load(bus);
  assert.equal(result.status, 429); assert.equal(result.retryAfterSeconds, 34); assert.equal(requests, 1);
});

test('HTTP Age limits freshness and cached timestamps cannot be renewed artificially', async () => {
  const load = loader({ fetch: async url => Response.json(url.pathname.endsWith('nearby_routes') ? nearby : departures, { headers: { Age: '45' } }) });
  const result = await load(bus); assert.equal(result.status, 200); assert.equal(result.body.fetchedAt, new Date(NOW - 45000).toISOString());
  assert.equal(result.body.expiresAt, new Date(NOW + 15000).toISOString());
  const expired = loader({ fetch: async () => Response.json(nearby, { headers: { Age: '60' } }) });
  assert.equal((await expired(bus)).status, 503);
});

test('missing key and invalid credentials never contact or expose Transit', async () => {
  let requests = 0; const load = loader({ getKey: () => undefined, fetch: async () => { requests++; throw new Error('unreachable'); } });
  assert.equal((await load(bus)).status, 503); assert.equal(requests, 0);
  const rejected = loader({ fetch: async () => new Response('sensitive diagnostics', { status: 401 }) });
  const result = await rejected(bus); assert.equal(result.status, 503); assert.equal(result.retryAfterSeconds, 300); assert.doesNotMatch(JSON.stringify(result), /sensitive/);
});

test('partial mapping discovers a newly requested branch and never equates unknown stops by names', async () => {
  let requests = 0; const partial = clone(nearby);
  const busRoute = partial.nearby_routes.find(route => route.real_time_route_id === 'C01680');
  for (const merged of busRoute.merged_itineraries) for (const it of merged.itineraries) it.stops = [];
  const load = loader({ fetch: async url => { requests++; return Response.json(url.pathname.endsWith('nearby_routes') ? partial : departures); } });
  assert.equal((await load({ ...bus, stops: [bus.stops[0]] })).status, 200);
  const unknown = { ...bus, stops: [{ ref: quay(999), latitude: 48.91, longitude: 2.4 }] };
  assert.equal((await load(unknown)).status, 503); assert.equal(requests, 2);
  assert.equal((await load(unknown)).status, 503); assert.equal(requests, 2);
});

test('request limiter caps new upstream requests at five per minute across all lines', async () => {
  let requests = 0;
  const load = loader({ fetch: async () => { requests++; return Response.json({ nearby_routes: [] }); } });
  for (let i = 0; i < 5; i++) assert.equal((await load({ routeId: `IDFM:C${100 + i}`, stops: [{ ref: quay(i + 1), latitude: 48.5 + i / 100, longitude: 2.5 }] })).status, 503);
  const result = await load({ routeId: 'IDFM:C106', stops: [point(quay(106))] });
  assert.equal(result.status, 429); assert.equal(requests, 5); assert.equal(result.retryAfterSeconds, 60);
});

test('abort of one subscriber does not cancel another; aborting all stops shared work', async () => {
  const gate = deferred(); let requests = 0, signals = [];
  const load = loader({ fetch: async (url, options) => { requests++; signals.push(options.signal); await gate.promise; return Response.json(url.pathname.endsWith('nearby_routes') ? nearby : departures); } });
  const controller = new AbortController(); const first = load(bus, controller.signal), second = load(bus);
  controller.abort(); assert.equal((await first).status, 503); assert.equal(signals[0].aborted, false);
  gate.resolve(); assert.equal((await second).status, 200); assert.equal(requests, 2);
});

test('malformed, oversized or failure payloads never leak or become an empty success', async () => {
  for (const response of [Response.json({ error: 'private' }), new Response('{broken'), new Response('private', { headers: { 'Content-Length': String(4 * 1024 * 1024) } })]) {
    const result = await loader({ fetch: async () => response })(bus);
    assert.equal(result.status, 503); assert.doesNotMatch(JSON.stringify(result), /private/);
  }
});

test('POST endpoint rejects methods, extra secrets, and bodies exceeding the bound before dispatch', async () => {
  let dispatched = 0; const endpoint = {};
  runInNewContext(transpile('api/idfm/transit.ts'), { exports: endpoint, ...globals, require: () => ({ parseTransitRealtimeRequest: api.parseTransitRealtimeRequest, loadTransitRealtime: async () => { dispatched++; return { status: 429, body: { error: 'rate_limited' }, retryAfterSeconds: 60 }; } }) });
  assert.equal((await endpoint.handleTransitRequest(new Request('https://example.test/api/idfm/transit'))).status, 405);
  assert.equal((await endpoint.handleTransitRequest(new Request('https://example.test/', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ ...bus, apiKey: 'bad' }) }))).status, 400);
  assert.equal((await endpoint.handleTransitRequest(new Request('https://example.test/', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: ' '.repeat(32769) }))).status, 400);
  const valid = await endpoint.handleTransitRequest(new Request('https://example.test/', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(bus) }));
  assert.equal(valid.status, 429); assert.equal(valid.headers.get('Retry-After'), '60'); assert.equal(dispatched, 1);
});

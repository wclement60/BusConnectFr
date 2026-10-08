const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { runInNewContext } = require('node:vm');
const ts = require('typescript');
const binding = require('gtfs-realtime-bindings');
const G = binding.transit_realtime;
const globals = { URL, URLSearchParams, Request, Response, Headers, Date, AbortController, AbortSignal, TextDecoder, TextEncoder, Uint8Array, Map, Set, Promise };
const transpile = path => ts.transpileModule(readFileSync(path, 'utf8'), { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 } }).outputText;
const api = {};
runInNewContext(transpile('lib/idfmGTFSRealtimeServer.ts'), { exports: api, ...globals, fetch,
  require(name) { assert.equal(name, 'gtfs-realtime-bindings'); return binding; } });
const plain = value => JSON.parse(JSON.stringify(value));
const fixture = JSON.parse(readFileSync('tests/fixtures/idfm-gtfs-producer-five-modes.json'));
const NOW = fixture.header.timestamp * 1000;
const bus = { routeId: 'IDFM:C01680' }, metro = { routeId: 'IDFM:C01372' };
const encode = source => G.FeedMessage.encode(G.FeedMessage.fromObject(source)).finish();
const decode = source => G.FeedMessage.decode(encode(source));
const payload = () => ({ header: { gtfsRealtimeVersion: '2.0', timestamp: NOW / 1000 }, entity: [{ id: 'course', tripUpdate: {
  trip: { tripId: 'IDFM:operator:course', routeId: bus.routeId, startDate: '20260928', directionId: 1 },
  stopTimeUpdate: [{ stopId: 'IDFM:1234', stopSequence: 1, arrival: { time: NOW / 1000 + 40 }, departure: { time: NOW / 1000 + 60 } }],
} }] });
const normalize = source => api.indexIDFMGTFSFeed(decode(source), NOW).routes.get(bus.routeId) ?? [];
const history = source => api.indexIDFMGTFSFeed(decode(source), NOW).historyRoutes.get(bus.routeId) ?? [];
const skipped = source => api.indexIDFMGTFSFeed(decode(source), NOW).skippedRoutes.get(bus.routeId) ?? [];
const loader = (override = {}) => api.createIDFMGTFSLoader({ now: () => NOW, fetch: async () => new Response(encode(payload())), ...override });
const deferred = () => { let resolve; const promise = new Promise(r => { resolve = r; }); return { promise, resolve }; };

test('GTFS endpoint accepts one exact IDFM route and rejects duplicate/extra/URL/secret query parameters', () => {
  assert.deepEqual(plain(api.parseIDFMGTFSRequest(new URL('https://fixture.invalid/?routeId=IDFM:C01680'))), bus);
  for (const query of ['', 'routeId=C01680', 'routeId=TUM:35', 'routeId=https://evil.invalid',
    'routeId=IDFM:C01680&routeId=IDFM:C01372', 'routeId=IDFM:C01680&url=https://evil.invalid', 'routeId=IDFM:C01680&apiKey=secret']) {
    assert.equal(api.parseIDFMGTFSRequest(new URL('https://fixture.invalid/?' + query)), null);
  }
});

test('real producer fixtures cover bus, metro, RER, train and tram with official course/day/stop identities', () => {
  const index = api.indexIDFMGTFSFeed(decode(fixture), NOW);
  for (const routeId of ['IDFM:C01680', 'IDFM:C01372', 'IDFM:C01729', 'IDFM:C01737', 'IDFM:C01389']) {
    const calls = index.routes.get(routeId); assert.ok(calls?.length > 0, routeId);
    for (const call of calls) {
      assert.equal(call.lineRef, `STIF:Line::${routeId.slice(5)}:`);
      assert.match(call.journeyRef, /^gtfs:IDFM:/); assert.equal(call.serviceDay, '2026-09-28');
      assert.match(call.stopRef, /^STIF:(StopPoint:Q|StopArea:SP):\d+:$/);
      assert.ok(call.expectedArrival || call.expectedDeparture);
      assert.equal(call.monitored, true); assert.equal(call.isCancelled, false);
      assert.equal(call.sourceRecordedAt, undefined); assert.equal(call.latitude, undefined);
    }
  }
});

test('default protobuf delay is not treated as explicit; delay-only events are never propagated into forecasts', () => {
  const source = payload(), stop = source.entity[0].tripUpdate.stopTimeUpdate[0];
  let calls = normalize(source); assert.equal(calls[0].aimedDeparture, undefined); assert.equal(calls[0].aimedArrival, undefined);
  stop.departure.delay = 0; calls = normalize(source);
  assert.equal(calls[0].aimedDeparture, calls[0].expectedDeparture);
  stop.arrival.delay = -20; stop.departure.delay = 30; calls = normalize(source);
  assert.equal(calls[0].aimedArrival, new Date(NOW + 60000).toISOString());
  assert.equal(calls[0].aimedDeparture, new Date(NOW + 30000).toISOString());
  stop.arrival = { delay: 60 }; stop.departure = { delay: 60 };
  assert.equal(normalize(source).length, 0);
});

test('only scheduled trips with canonical IDFM code and valid service day can become matching candidates', () => {
  for (const value of [1, 2, 3, 5, 6, 7]) {
    const source = payload(); source.entity[0].tripUpdate.trip.scheduleRelationship = value;
    assert.equal(normalize(source).length, 0, `relationship ${value}`);
  }
  for (const patch of [{ tripId: '' }, { tripId: 'other:123' }, { tripId: 'IDFM:a b' }, { tripId: 'IDFM:' + 'a'.repeat(508) },
    { startDate: null }, { startDate: '20260230' }, { startDate: '2026-09-28' }, { routeId: 'C01680' }]) {
    const source = payload(); Object.assign(source.entity[0].tripUpdate.trip, patch);
    assert.equal(normalize(source).length, 0, JSON.stringify(patch));
  }
});

test('skipped/no-data/unscheduled stops, empty updates, deleted entities and non-IDFM stop namespaces are excluded', () => {
  for (const patch of [{ scheduleRelationship: 1 }, { scheduleRelationship: 2 }, { scheduleRelationship: 3 },
    { stopId: '1234' }, { stopId: 'OTHER:1234' }, { arrival: {}, departure: {} }]) {
    const source = payload(); Object.assign(source.entity[0].tripUpdate.stopTimeUpdate[0], patch);
    assert.equal(normalize(source).length, 0);
  }
  const deleted = payload(); deleted.entity[0].isDeleted = true; assert.equal(normalize(deleted).length, 0);
  const empty = payload(); empty.entity[0].tripUpdate.stopTimeUpdate = []; assert.equal(normalize(empty).length, 0);
  const area = payload(); area.entity[0].tripUpdate.stopTimeUpdate[0].stopId = 'IDFM:monomodalStopPlace:58572';
  assert.equal(normalize(area)[0].stopRef, 'STIF:StopArea:SP:58572:');
});

test('feed timestamp and full-dataset/version contract prevent stale, future or partial feeds from becoming live', () => {
  for (const patch of [{ timestamp: undefined }, { timestamp: NOW / 1000 - 120 }, { timestamp: NOW / 1000 + 2 },
    { incrementality: 1 }, { gtfsRealtimeVersion: '1.0' }]) {
    const source = payload(); Object.assign(source.header, patch);
    assert.throws(() => normalize(source));
  }
  const almost = payload(); almost.header.timestamp = NOW / 1000 - 119;
  assert.equal(api.indexIDFMGTFSFeed(decode(almost), NOW).expiresAt, NOW + 1000);
});

test('explicit SKIPPED visits survive without invented event times, preserving zero sequence and service day', async () => {
  const source = payload();
  source.entity[0].tripUpdate.stopTimeUpdate = [{ stopId: 'IDFM:1234', stopSequence: 0, scheduleRelationship: 1 }];
  const result = skipped(source);
  assert.equal(result.length, 1); assert.equal(normalize(source).length, 0); assert.equal(history(source).length, 0);
  assert.deepEqual(plain(result[0]), { id: 'gtfs:IDFM:operator:course|2026-09-28|STIF:StopPoint:Q:1234:|0',
    journeyRef: 'gtfs:IDFM:operator:course', lineRef: 'STIF:Line::C01680:', stopRef: 'STIF:StopPoint:Q:1234:',
    serviceDay: '2026-09-28', order: 0, isSkipped: true, monitored: true });
  const response = await loader({ fetch: async () => new Response(encode(source)) })(bus);
  assert.deepEqual(plain(response.body.skippedStops), plain(result));
  assert.equal(response.body.feedTimestamp, new Date(NOW).toISOString());
  assert.equal(response.body.expiresAt, new Date(NOW + 60000).toISOString());
});

test('SKIPPED requires exact visit identity; NO_DATA, deleted entities and inferred whole-trip cancellations never become skipped stops', () => {
  function sample() {
    const source = payload(); source.entity[0].tripUpdate.stopTimeUpdate[0] = { stopId: 'IDFM:1234', stopSequence: 0, scheduleRelationship: 1 };
    return source;
  }
  for (const patch of [{ stopSequence: undefined }, { stopSequence: 1000000 }, { stopId: 'OTHER:1234' },
    { scheduleRelationship: 2 }, { scheduleRelationship: 3 }, { scheduleRelationship: 0 }]) {
    const source = sample(); Object.assign(source.entity[0].tripUpdate.stopTimeUpdate[0], patch);
    assert.equal(skipped(source).length, 0, JSON.stringify(patch));
  }
  const cancelled = sample(); cancelled.entity[0].tripUpdate.trip.scheduleRelationship = 3;
  assert.equal(skipped(cancelled).length, 0);
  const deleted = sample(); deleted.entity[0].isDeleted = true; assert.equal(skipped(deleted).length, 0);
});

test('a skipped repeated stop affects only its sequence; contradictory served/skipped copies are discarded', () => {
  const source = payload();
  source.entity[0].tripUpdate.stopTimeUpdate.push({ stopId: 'IDFM:1234', stopSequence: 5, scheduleRelationship: 1 });
  assert.equal(normalize(source).length, 1); assert.equal(skipped(source).length, 1);
  assert.equal(skipped(source)[0].order, 5);
  source.entity[0].tripUpdate.stopTimeUpdate.push({ stopId: 'IDFM:1234', stopSequence: 5, scheduleRelationship: 1 });
  assert.equal(skipped(source).length, 1, 'identical duplicated status is collapsed');
  source.entity[0].tripUpdate.stopTimeUpdate.push({ stopId: 'IDFM:1234', stopSequence: 1, scheduleRelationship: 1 });
  assert.equal(normalize(source).length, 0, 'contradictory prediction is discarded');
  assert.deepEqual(plain(skipped(source).map(row => row.order)), [5], 'contradictory status is also discarded');
});

test('event horizon bounds exclude old and far future events without inventing missing counterparts', () => {
  for (const offset of [-121, 7201]) {
    const source = payload(); source.entity[0].tripUpdate.stopTimeUpdate[0].arrival.time = NOW / 1000 + offset;
    source.entity[0].tripUpdate.stopTimeUpdate[0].departure = {};
    assert.equal(normalize(source).length, 0);
  }
  const source = payload(); source.entity[0].tripUpdate.stopTimeUpdate[0].arrival = {};
  const result = normalize(source)[0]; assert.equal(result.expectedArrival, undefined); assert.ok(result.expectedDeparture);
});

test('an active course retains just its closest explicit previous event within two hours for position interpolation', () => {
  const source = payload();
  source.entity[0].tripUpdate.stopTimeUpdate = [-7201, -3600, -300, 600].map((offset, index) => ({
    stopId: `IDFM:${1234 + index}`, stopSequence: index + 1, departure: { time: NOW / 1000 + offset },
  }));
  const calls = normalize(source);
  assert.equal(calls.length, 2); assert.deepEqual(plain(calls.map(c => c.order)), [3, 4]);
  assert.equal(calls[0].isPriorAnchor, true); assert.equal(calls[0].expectedDeparture, new Date(NOW - 300000).toISOString());
  assert.equal(calls[0].aimedDeparture, undefined); assert.equal(calls[1].isPriorAnchor, undefined);
  assert.equal(calls[0].sourceRecordedAt, undefined);
  const index = api.indexIDFMGTFSFeed(decode(source), NOW);
  assert.equal(index.fetchedAt, NOW); assert.equal(index.expiresAt, NOW + 60000);
});

test('ended or future-outside-horizon courses do not retain earlier history as a position anchor', () => {
  for (const offsets of [[-3600, -300], [-3600, -300, 7201]]) {
    const source = payload(); source.entity[0].tripUpdate.stopTimeUpdate = offsets.map((offset, index) => ({
      stopId: `IDFM:${index}`, stopSequence: index + 1, departure: { time: NOW / 1000 + offset },
    }));
    assert.equal(normalize(source).length, 0);
  }
  const source = payload(); source.entity[0].tripUpdate.stopTimeUpdate = [-300, -60].map((offset, index) => ({
    stopId: `IDFM:${index}`, stopSequence: index + 1, departure: { time: NOW / 1000 + offset },
  }));
  const recent = normalize(source); assert.equal(recent.length, 1); assert.equal(recent[0].isPriorAnchor, undefined);
});

test('prior anchors still reject skipped stops and missing explicit time, and preserve repeated stop sequence identities', () => {
  const source = payload(); source.entity[0].tripUpdate.stopTimeUpdate = [
    { stopId: 'IDFM:1234', stopSequence: 1, departure: { time: NOW / 1000 - 600 } },
    { stopId: 'IDFM:1234', stopSequence: 2, departure: { time: NOW / 1000 - 300 }, scheduleRelationship: 1 },
    { stopId: 'IDFM:1234', stopSequence: 3, departure: { delay: 60 } },
    { stopId: 'IDFM:1234', stopSequence: 4, departure: { time: NOW / 1000 + 600 } },
  ];
  const calls = normalize(source);
  assert.equal(calls.length, 2); assert.deepEqual(plain(calls.map(c => c.order)), [1, 4]);
  assert.equal(calls[0].isPriorAnchor, true); assert.notEqual(calls[0].id, calls[1].id);
  source.entity[0].tripUpdate.stopTimeUpdate[1].scheduleRelationship = 0;
  const withCloser = normalize(source); assert.deepEqual(plain(withCloser.map(c => c.order)), [2, 4]);
  assert.equal(withCloser[0].isPriorAnchor, true);
});

test('complete published past calls are separate unmonitored history without changing live calls or their anchor', () => {
  const source = payload();
  source.entity[0].tripUpdate.stopTimeUpdate = [-21601, -21600, -10800, -3600, -300, 600].map((offset, index) => ({
    stopId: `IDFM:${1234 + index}`, stopSequence: index + 1, departure: { time: NOW / 1000 + offset },
  }));
  source.entity[0].tripUpdate.stopTimeUpdate[2].departure.delay = 30;
  const old = history(source), calls = normalize(source);
  assert.deepEqual(plain(old.map(call => call.order)), [2, 3, 4]);
  assert.deepEqual(plain(calls.map(call => call.order)), [5, 6]);
  assert.equal(calls[0].isPriorAnchor, true);
  assert.equal(old[0].expectedDeparture, new Date(NOW - 21600000).toISOString());
  assert.equal(old[0].aimedDeparture, undefined);
  assert.equal(old[1].aimedDeparture, new Date(NOW - 10830000).toISOString());
  for (const call of old) {
    assert.equal(call.monitored, false); assert.equal(call.isPriorAnchor, undefined);
    assert.equal(call.sourceRecordedAt, undefined); assert.equal(call.isCancelled, false);
    assert.ok(!calls.some(live => live.id === call.id));
    assert.equal(call.serviceDay, '2026-09-28'); assert.equal(call.journeyRef, 'gtfs:IDFM:operator:course');
  }
});

test('historical events cannot create a live anchor older than two hours or retain a finished course', () => {
  const source = payload();
  source.entity[0].tripUpdate.stopTimeUpdate = [-10800, 600].map((offset, index) => ({
    stopId: `IDFM:${index}`, stopSequence: index + 1, departure: { time: NOW / 1000 + offset },
  }));
  assert.equal(history(source).length, 1);
  const calls = normalize(source); assert.equal(calls.length, 1); assert.equal(calls[0].isPriorAnchor, undefined);
  source.entity[0].tripUpdate.stopTimeUpdate[1].departure.time = NOW / 1000 - 300;
  assert.equal(history(source).length, 0);
  source.entity[0].tripUpdate.stopTimeUpdate[1].departure.time = NOW / 1000 + 7201;
  assert.equal(history(source).length, 0);
});

test('history requires same declared service window, an original order and an explicit scheduled past event', () => {
  function sample() {
    const source = payload(); source.entity[0].tripUpdate.stopTimeUpdate.unshift({
      stopId: 'IDFM:1233', stopSequence: 0, departure: { time: NOW / 1000 - 10800 },
    }); return source;
  }
  assert.equal(history(sample()).length, 1);
  for (const startDate of ['20260929', '20260925']) {
    const source = sample(); source.entity[0].tripUpdate.trip.startDate = startDate;
    assert.equal(history(source).length, 0);
  }
  for (const patch of [{ scheduleRelationship: 1 }, { scheduleRelationship: 2 }, { stopSequence: undefined },
    { stopSequence: 1000000 }, { departure: { delay: 60 } }, { arrival: { time: NOW / 1000 + 30 } }]) {
    const source = sample(); Object.assign(source.entity[0].tripUpdate.stopTimeUpdate[0], patch);
    assert.equal(history(source).length, 0, JSON.stringify(patch));
  }
});

test('past midnight history belongs to the original Paris service day without truncating its journey', () => {
  const collected = Date.parse('2026-09-28T00:30:00+02:00'), source = payload();
  source.header.timestamp = collected / 1000; source.entity[0].tripUpdate.trip.startDate = '20260927';
  source.entity[0].tripUpdate.stopTimeUpdate = [-10800, -300, 600].map((offset, index) => ({
    stopId: `IDFM:${index}`, stopSequence: index + 1, departure: { time: collected / 1000 + offset },
  }));
  const index = api.indexIDFMGTFSFeed(decode(source), collected);
  const old = index.historyRoutes.get(bus.routeId);
  assert.equal(old.length, 1); assert.equal(old[0].serviceDay, '2026-09-27');
  assert.equal(old[0].expectedDeparture, new Date(collected - 10800000).toISOString());
  assert.equal(index.expiresAt, collected + 60000);
});

test('historical duplicate conflicts are removed while repeated visits retain original sequence identities', () => {
  const source = payload(); source.entity[0].tripUpdate.stopTimeUpdate.unshift(
    { stopId: 'IDFM:1234', stopSequence: 0, departure: { time: NOW / 1000 - 10800 } },
    { stopId: 'IDFM:1234', stopSequence: 2, departure: { time: NOW / 1000 - 9000 } });
  assert.equal(history(source).length, 2);
  const copy = structuredClone(source.entity[0]); source.entity.push(copy);
  assert.equal(history(source).length, 2);
  copy.tripUpdate.stopTimeUpdate[0].departure.time++;
  const remaining = history(source); assert.equal(remaining.length, 1); assert.equal(remaining[0].order, 2);
});

test('large history counts toward the existing per-line JSON limit rather than overflowing the response', async () => {
  const source = payload(), base = source.entity[0];
  source.entity = Array.from({ length: 5 }, (_, trip) => ({ id: String(trip), tripUpdate: {
    trip: { ...base.tripUpdate.trip, tripId: `IDFM:${'a'.repeat(480)}${trip}` },
    stopTimeUpdate: Array.from({ length: 1000 }, (_, order) => ({
      stopId: 'IDFM:1234', stopSequence: order,
      departure: { time: NOW / 1000 + (order === 999 ? 600 : -10000 + order) },
    })),
  } }));
  const result = await loader({ fetch: async () => new Response(encode(source)) })(bus);
  assert.equal(result.status, 503); assert.equal(result.body.calls, undefined); assert.equal(result.body.history, undefined);
});

test('duplicate occurrences collapse, conflicting copies disappear, loop stop sequences remain separate', () => {
  const source = payload(), copy = structuredClone(source.entity[0]); source.entity.push(copy);
  assert.equal(normalize(source).length, 1);
  copy.tripUpdate.stopTimeUpdate[0].departure.time++;
  assert.equal(normalize(source).length, 0);
  copy.tripUpdate.stopTimeUpdate[0].stopSequence = 2;
  assert.equal(normalize(source).length, 2);
});

test('all routes share one fixed public fetch and decode, with no credentials or user location upstream', async () => {
  let requests = 0;
  const load = loader({ fetch: async (url, options) => {
    requests++; assert.equal(url, 'http://gtfsidfm.clarifygdps.com/gtfs-rt-trips-idfm');
    assert.deepEqual(plain(options.headers), { Accept: 'application/octet-stream' });
    assert.equal(options.redirect, 'error'); assert.equal(options.cache, 'no-store');
    return new Response(encode(fixture));
  } });
  for (const routeId of ['IDFM:C01680', 'IDFM:C01372', 'IDFM:C01729', 'IDFM:C01737', 'IDFM:C01389']) {
    const result = await load({ routeId }); assert.equal(result.status, 200); assert.ok(result.body.calls.length);
    assert.equal(result.body.source, 'idfm-gtfs'); assert.equal(result.body.fetchedAt, new Date(NOW).toISOString());
    assert.equal(result.body.feedTimestamp, new Date(NOW).toISOString());
  }
  assert.equal(requests, 1);
});

test('different routes coalesce concurrent requests and collection timestamps cannot be refreshed by cache hits', async () => {
  let now = NOW, requests = 0; const gate = deferred();
  const load = loader({ now: () => now, fetch: async () => { requests++; await gate.promise; return new Response(encode(fixture)); } });
  const a = load(bus), b = load(metro); assert.equal(requests, 1); gate.resolve();
  const first = await a; assert.equal((await b).status, 200);
  now += 44999; assert.deepEqual(plain(await load(bus)), plain(first)); assert.equal(requests, 1);
  now++; const next = await load(bus); assert.equal(requests, 2); assert.equal(next.status, 200);
  assert.equal(next.body.expiresAt, new Date(NOW + 105000).toISOString());
  now = NOW + 120000; assert.equal((await load(bus)).status, 503);
});

test('producer publication expiry shortens collection and CDN lifetime; a failed renewal never extends it', async () => {
  let now = NOW, requests = 0; const source = payload(); source.header.timestamp = NOW / 1000 - 100;
  const load = loader({ now: () => now, fetch: async () => {
    requests++; return requests === 1 ? new Response(encode(source)) : new Response('private error', { status: 429, headers: { 'Retry-After': '60' } });
  } });
  const first = await load(bus); assert.equal(first.body.expiresAt, new Date(NOW + 20000).toISOString());
  now += 19000; const retained = await load(bus); assert.deepEqual(plain(retained), plain(first));
  now++; assert.equal((await load(bus)).status, 200); assert.equal(requests, 2);
  now = NOW + 20000; const failed = await load(bus); assert.equal(failed.status, 429); assert.equal(failed.body.calls, undefined);
  assert.doesNotMatch(JSON.stringify(failed), /private error/);
  now++; assert.equal((await load(metro)).status, 429); assert.equal(requests, 2);
});

test('early renewals coalesce and recover the original fresh index on failure, only until its original 60-second expiry', async () => {
  let now = NOW, requests = 0; const gate = deferred();
  const load = loader({ now: () => now, fetch: async () => {
    requests++; if (requests === 1) return new Response(encode(fixture));
    await gate.promise; return new Response('private', { status: 429, headers: { 'Retry-After': '60' } });
  } });
  const first = await load(bus); now += 49000;
  const a = load(bus), b = load(metro); assert.equal(requests, 2); gate.resolve();
  assert.deepEqual(plain(await a), plain(first)); const other = await b;
  assert.equal(other.status, 200); assert.equal(other.body.fetchedAt, first.body.fetchedAt);
  assert.equal(other.body.expiresAt, first.body.expiresAt);
  now += 1000; assert.deepEqual(plain(await load(bus)), plain(first)); assert.equal(requests, 2);
  now = NOW + 60000; const expired = await load(bus);
  assert.equal(expired.status, 429); assert.equal(expired.body.calls, undefined); assert.equal(requests, 2);
});

test('near-expiry publication does not trigger a rapid repeated refresh loop', async () => {
  let now = NOW, requests = 0; const source = payload(); source.header.timestamp = NOW / 1000 - 110;
  const load = loader({ now: () => now, fetch: async () => { requests++; return new Response(encode(source)); } });
  await load(bus);
  for (let i = 0; i < 5; i++) { now += 500; assert.equal((await load(bus)).status, 200); }
  assert.equal(requests, 1);
  now = NOW + 5000; assert.equal((await load(bus)).status, 200); assert.equal(requests, 2);
});

test('unknown route is empty rather than another line, invalid input never triggers any request', async () => {
  let count = 0; const load = loader({ fetch: async () => { count++; return new Response(encode(fixture)); } });
  for (const value of [{}, null, { routeId: 'other' }, { ...bus, url: 'http://evil.invalid' }]) assert.equal((await load(value)).status, 400);
  assert.equal(count, 0); const missing = await load({ routeId: 'IDFM:C999999' });
  assert.equal(missing.status, 200); assert.deepEqual(plain(missing.body.calls), []);
});

test('bounded malformed/oversized input fails closed and shared cooldown suppresses retries', async () => {
  for (const response of [() => new Response('not protobuf'), () => new Response('x', { headers: { 'content-length': String(32 * 1024 * 1024 + 1) } }),
    () => new Response(new Uint8Array(32 * 1024 * 1024 + 1)), () => new Response('upstream debug secret', { status: 503 })]) {
    let count = 0; const load = loader({ fetch: async () => { count++; return response(); } });
    const result = await load(bus); assert.equal(result.status, 503); assert.doesNotMatch(JSON.stringify(result), /debug secret/);
    assert.equal((await load(metro)).status, 503); assert.equal(count, 1);
  }
});

test('oversized per-line JSON and excessive route/entity indexes fail closed rather than truncate forecasts', async () => {
  const source = payload(), base = source.entity[0];
  source.entity = Array.from({ length: 5 }, (_, trip) => ({ id: String(trip), tripUpdate: {
    trip: { ...base.tripUpdate.trip, tripId: `IDFM:${'a'.repeat(480)}${trip}` },
    stopTimeUpdate: Array.from({ length: 1000 }, (_, order) => ({ ...base.tripUpdate.stopTimeUpdate[0], stopSequence: order })),
  } }));
  const result = await loader({ fetch: async () => new Response(encode(source)) })(bus);
  assert.equal(result.status, 503); assert.equal(result.body.calls, undefined);
  const huge = decode(payload()); huge.entity = Array(100001).fill(huge.entity[0]);
  assert.throws(() => api.indexIDFMGTFSFeed(huge, NOW));
  const routes = payload(); routes.entity = Array.from({ length: 4097 }, (_, id) => ({ ...base,
    tripUpdate: { ...base.tripUpdate, trip: { ...base.tripUpdate.trip, routeId: `IDFM:C${id}` } } }));
  assert.throws(() => api.indexIDFMGTFSFeed(decode(routes), NOW));
});

test('8-second deadline is enforced, one consumer cancellation preserves another and all cancellation aborts upstream', async () => {
  const gate = deferred(), controller = new AbortController(); let signal;
  const load = loader({ fetch: async (_url, options) => { signal = options.signal; await gate.promise; return new Response(encode(fixture)); } });
  const a = load(bus, controller.signal), b = load(metro); controller.abort();
  assert.equal((await a).status, 503); assert.equal(signal.aborted, false);
  gate.resolve(); assert.equal((await b).status, 200);
  const timeout = new AbortController();
  const timed = loader({ timeoutSignal: milliseconds => { assert.equal(milliseconds, 8000); return timeout.signal; },
    fetch: async (_url, options) => new Promise((_resolve, reject) => options.signal.addEventListener('abort', () => reject(new Error('timeout')))) });
  const request = timed(bus); timeout.abort(); assert.equal((await request).status, 503);
  const all = new AbortController(); let allSignal;
  const cancelled = loader({ fetch: async (_url, options) => {
    allSignal = options.signal;
    return new Promise((_resolve, reject) => options.signal.addEventListener('abort', () => reject(new Error('cancelled'))));
  } });
  const last = cancelled(bus, all.signal); all.abort();
  assert.equal((await last).status, 503); assert.equal(allSignal.aborted, true);
});

test('HTTP adapter has bounded shared caching only for successful fresh forecasts and no stale-on-error', async () => {
  let now = NOW, status = 200; const route = {};
  class ClockDate extends Date { static now() { return now; } }
  runInNewContext(transpile('api/idfm/gtfs.ts'), { exports: route, ...globals, Date: ClockDate, require() {
    return { parseIDFMGTFSRequest: api.parseIDFMGTFSRequest, loadIDFMGTFS: async () => status === 200
      ? { status, body: { source: 'idfm-gtfs', calls: [], fetchedAt: new Date(NOW).toISOString(),
        feedTimestamp: new Date(NOW - 90000).toISOString(), expiresAt: new Date(NOW + 30000).toISOString() } }
      : { status, body: { error: 'unavailable' }, retryAfterSeconds: 10 } };
  } });
  const url = 'https://fixture.invalid/api/idfm/gtfs?routeId=IDFM:C01680';
  assert.equal((await route.default.fetch(new Request(url))).headers.get('Cache-Control'), 'public, max-age=0, s-maxage=15, must-revalidate');
  now += 25000; assert.equal((await route.default.fetch(new Request(url))).headers.get('Cache-Control'), 'private, no-store');
  status = 503; const failed = await route.default.fetch(new Request(url));
  assert.equal(failed.headers.get('Cache-Control'), 'private, no-store'); assert.equal(failed.headers.get('Retry-After'), '10');
  assert.equal((await route.default.fetch(new Request(url, { method: 'POST' }))).status, 405);
  assert.equal((await route.default.fetch(new Request(url + '&key=secret'))).status, 400);
});

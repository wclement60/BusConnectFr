import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { DatabaseSync } from 'node:sqlite';
import { importGtfs } from '../src/importer.mjs';
import { queryApi } from '../src/api.mjs';
import { planItineraries } from '../src/itineraries.mjs';

async function setup(t, networkId = 'STAR') {
  const dir = await mkdtemp(path.join(tmpdir(), 'gtfs-itinerary-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const trips = [
    ['DIRECT', 'A', '08:00:00', 'D', '08:40:00'],
    ['FIRST', 'A', '08:00:00', 'B', '08:10:00'],
    ['SECOND', 'B', '08:12:00', 'C', '08:20:00'],
    ['THIRD', 'C', '08:22:00', 'D', '08:30:00'],
    ['ONE', 'B', '08:12:00', 'D', '08:35:00'],
    ['WALK', 'X', '08:12:00', 'D', '08:28:00'],
    ['NIGHT', 'A', '25:00:00', 'D', '25:30:00'],
    ['NOBOARD', 'A', '08:00:00', 'D', '08:01:00'],
    ['NOEXIT', 'A', '08:00:00', 'D', '08:02:00'],
    ['INACTIVE', 'A', '08:00:00', 'D', '08:03:00'],
  ];
  const files = {
    'agency.txt': 'agency_id,agency_name,agency_url,agency_timezone\nA,Agency,https://example.test,Europe/Paris\n',
    'routes.txt': 'route_id,agency_id,route_type\n' + trips.map(([id]) => `R${id},A,3\n`).join(''),
    'stops.txt': 'stop_id,stop_name,stop_lat,stop_lon\n' + ['A', 'B', 'C', 'D', 'X'].map(id => `${id},${id},48,-1\n`).join(''),
    'trips.txt': 'trip_id,route_id,service_id\n' + trips.map(([id]) => `${id},R${id},${id === 'INACTIVE' ? 'OFF' : 'DAY'}\n`).join(''),
    'stop_times.txt': 'trip_id,stop_id,arrival_time,departure_time,stop_sequence,pickup_type,drop_off_type\n'
      + trips.map(([id, from, departure, to, arrival]) => `${id},${from},${departure},${departure},0,${id === 'NOBOARD' ? 1 : 0},0\n`
        + `${id},${to},${arrival},${arrival},1,0,${id === 'NOEXIT' ? 1 : 0}\n`).join(''),
    'calendar_dates.txt': 'service_id,date,exception_type\nDAY,20261005,1\nOFF,20261006,1\n',
    'transfers.txt': 'from_stop_id,to_stop_id,transfer_type,min_transfer_time,to_trip_id\nB,X,2,120,\nB,B,3,,ONE\n',
  };
  const zipPath = path.join(dir, 'source.zip');
  execFileSync('python3', ['-c', 'import json,sys,zipfile\nwith zipfile.ZipFile(sys.argv[1],"w",zipfile.ZIP_DEFLATED) as z:\n for name,body in json.load(sys.stdin).items(): z.writestr(name,body)', zipPath], { input: JSON.stringify(files) });
  const options = { networkId, dataDir: path.join(dir, 'data') };
  const manifest = await importGtfs({ zipPath, ...options });
  const query = (overrides = {}, extra = []) => {
    const params = new URLSearchParams({ origin_stop_id: 'A', destination_stop_id: 'D', service_date: '2026-10-05',
      from: '07:59:00', max_transfers: '2', version: manifest.version, ...overrides });
    for (const [key, value] of extra) params.append(key, value);
    return queryApi(options, `/v1/networks/${networkId}/itineraries?${params}`);
  };
  return { query, manifest };
}

test('journeys retain service dates and exact IDs across direct, one and two changes', async t => {
  const { query, manifest } = await setup(t);
  const direct = query({ max_transfers: '0' });
  assert.equal(direct.version, manifest.version);
  assert.deepEqual(direct.items.map(item => item.segments.map(segment => segment.trip_id)), [['DIRECT']]);
  const one = query({ max_transfers: '1' });
  assert.deepEqual(one.items[0].segments.map(segment => segment.trip_id), ['FIRST', 'WALK']);
  assert.deepEqual(one.items[0].transfers, [{ from_stop_id: 'B', to_stop_id: 'X', walk_seconds: 120 }]);
  assert.ok(one.items.every(item => item.segments.length <= 2));
  const two = query();
  assert.ok(two.items.some(item => item.segments.map(segment => segment.trip_id).join(',') === 'FIRST,SECOND,THIRD'));
  for (const item of two.items) {
    assert.equal(item.transfers.length, item.segments.length - 1);
    for (const segment of item.segments) {
      assert.equal(segment.service_date, '2026-10-05');
      assert.equal(segment.from_sequence, 0); assert.equal(segment.to_sequence, 1);
    }
  }
  assert.equal(query({ limit: '1' }).items.length, 1);
});

test('journeys honor explicit transfer prohibitions, pickup/dropoff and service calendars', async t => {
  const { query } = await setup(t);
  const ids = query().items.flatMap(item => item.segments.map(segment => segment.trip_id));
  for (const absent of ['NOBOARD', 'NOEXIT', 'INACTIVE', 'ONE']) assert.equal(ids.includes(absent), false);
  assert.deepEqual(query({ service_date: '2026-10-06' }).items[0].segments.map(segment => segment.trip_id), ['INACTIVE']);
  assert.deepEqual(query({ service_date: '2026-10-07' }).items, []);
  assert.deepEqual(query({ origin_stop_id: 'A', destination_stop_id: 'X' }).items, [], 'same coordinates do not invent pedestrian transfers');
});

test('overnight search uses GTFS 25-hour times, with strict query and workload limits', async t => {
  const { query } = await setup(t);
  const night = query({ from: '24:00:00', max_transfers: '0' });
  assert.equal(night.items[0].segments[0].departure_time, '25:00:00');
  assert.equal(night.items[0].segments[0].service_date, '2026-10-05');
  assert.equal(night.windowSeconds, 21600);
  assert.throws(() => query({ max_transfers: '3' }), error => error.status === 400);
  assert.throws(() => query({ limit: '21' }), error => error.status === 400);
  assert.throws(() => query({ service_date: '2026-02-30' }), error => error.status === 400);
  assert.throws(() => query({}, Array.from({ length: 40 }, () => ['origin_stop_id', 'A'])), error => error.status === 400);
  assert.throws(() => planItineraries({ prepare() { return { all() { return Array(200001); } }; } },
    { origins: ['A'], destinations: ['B'], from: 0, maxTransfers: 2, limit: 10, serviceDate: '2026-10-05', activeServicesSQL: '', calendarBindings: [] }),
    error => error.status === 422 && error.code === 'search_too_large');
});

function denseFixture(t, count = 200) {
  const db = new DatabaseSync(':memory:');
  t.after(() => db.close());
  db.exec(`CREATE TABLE trips(trip_id TEXT PRIMARY KEY, route_id TEXT, service_id TEXT);
    CREATE TABLE stop_times(trip_id TEXT, stop_id TEXT, stop_sequence INTEGER,
      arrival_time TEXT, departure_time TEXT, arrival_seconds INTEGER, departure_seconds INTEGER,
      pickup_type INTEGER, drop_off_type INTEGER);
    CREATE UNIQUE INDEX stop_times_identity ON stop_times(trip_id, stop_sequence);
    CREATE INDEX stop_times_stop_departure ON stop_times(stop_id, departure_seconds, trip_id);
    CREATE INDEX trips_service ON trips(service_id);
    CREATE TABLE transfers(from_stop_id TEXT, to_stop_id TEXT, transfer_type INTEGER,
      min_transfer_time INTEGER, from_trip_id TEXT, to_trip_id TEXT, from_route_id TEXT, to_route_id TEXT);
    CREATE INDEX transfers_from ON transfers(from_stop_id);`);
  const clock = seconds => [Math.floor(seconds / 3600), Math.floor(seconds / 60) % 60, seconds % 60]
    .map(value => String(value).padStart(2, '0')).join(':');
  const tripStatement = db.prepare('INSERT INTO trips VALUES (?, ?, ?)');
  const stopStatement = db.prepare('INSERT INTO stop_times VALUES (?, ?, ?, ?, ?, ?, ?, 0, 0)');
  function trip(id, stops) {
    tripStatement.run(id, `R${id}`, 'DAY');
    stops.forEach(([stop, time], index) => stopStatement.run(id, stop, index, clock(time), clock(time), time, time));
  }
  for (let i = 0; i < count; i++) trip(`P${String(i).padStart(4, '0')}`, [['A', 8 * 3600 + i], ['H', 8 * 3600 + 600]]);
  const options = { origins: ['A'], destinations: ['Z'], from: 7 * 3600, maxTransfers: 2, limit: 20,
    serviceDate: '2026-10-05', activeServicesSQL: "WITH active_services(service_id) AS (VALUES ('DAY'))", calendarBindings: [] };
  return { db, trip, options, query: overrides => planItineraries(db, { ...options, ...overrides }) };
}

test('dense interchanges retain the best twenty paths per incoming trip with unchanged ranking', t => {
  const { trip, query } = denseFixture(t);
  trip('BUS', [['H', 8 * 3600 + 720], ['D', 8 * 3600 + 1200]]);
  trip('LAST', [['D', 8 * 3600 + 1320], ['Z', 8 * 3600 + 1800]]);
  const result = query();
  assert.deepEqual(result.items.map(item => item.segments.map(segment => segment.trip_id)),
    Array.from({ length: 20 }, (_, i) => [`P${String(i).padStart(4, '0')}`, 'BUS', 'LAST']));
  assert.ok(result.items.every(item => item.transfers.length === 2 && item.transfers.every(change => change.walk_seconds === 120)));
  assert.deepEqual(query({ limit: 1 }).items, [result.items[0]]);
});

test('incoming-trip buckets preserve a later trip with the only permitted connection', t => {
  const { db, trip, query } = denseFixture(t);
  trip('CONNECTION', [['H', 8 * 3600 + 600], ['Z', 8 * 3600 + 1200]]);
  trip('DIRECT', [['A', 8 * 3600], ['Z', 8 * 3600 + 1800]]);
  db.prepare('INSERT INTO transfers VALUES (?, ?, ?, ?, ?, ?, ?, ?)').run('H', 'H', 3, null, null, 'CONNECTION', null, null);
  db.prepare('INSERT INTO transfers VALUES (?, ?, ?, ?, ?, ?, ?, ?)').run('H', 'H', 1, null, 'P0199', 'CONNECTION', null, null);
  const result = query({ limit: 1, maxTransfers: 1 });
  assert.deepEqual(result.items[0].segments.map(segment => segment.trip_id), ['P0199', 'CONNECTION']);
  assert.equal(result.items[0].transfers[0].walk_seconds, 0);
});

test('arrival pruning retains equality for departure-time and exact-ID tie breaking', t => {
  const { trip, query } = denseFixture(t, 0);
  trip('Z', [['X', 8 * 3600], ['D', 8 * 3600 + 1800]]);
  trip('A', [['A', 8 * 3600], ['D', 8 * 3600 + 1800]]);
  trip('EARLIER', [['B', 8 * 3600 - 60], ['D', 8 * 3600 + 1800]]);
  const options = { destinations: ['D'], maxTransfers: 0, limit: 1 };
  assert.equal(query({ ...options, origins: ['X', 'A'] }).items[0].segments[0].trip_id, 'A');
  assert.equal(query({ ...options, origins: ['X', 'A', 'B'] }).items[0].segments[0].trip_id, 'EARLIER');
});

test('elapsed-time budget checks SQL completion and bounds dense expansions with an explicit error', t => {
  const { db, trip, options } = denseFixture(t);
  trip('BUS', [['H', 8 * 3600 + 720], ['D', 8 * 3600 + 1200]]);
  trip('LAST', [['D', 8 * 3600 + 1320], ['Z', 8 * 3600 + 1800]]);
  let clock = 0;
  const slowSQL = { prepare(sql) {
    const statement = db.prepare(sql);
    return { all(...args) { const rows = statement.all(...args); clock = 2; return rows; } };
  } };
  const limitError = error => error.status === 422 && error.code === 'search_too_large';
  assert.throws(() => planItineraries(slowSQL, options, { now: () => clock, maxMilliseconds: 1 }), limitError);
  let searching = false;
  const measured = { prepare(sql) {
    const statement = db.prepare(sql);
    return { all(...args) {
      const rows = statement.all(...args);
      if (sql.startsWith('SELECT * FROM transfers')) searching = true;
      return rows;
    } };
  } };
  assert.throws(() => planItineraries(measured, options, { now: () => searching ? 2 : 0, maxMilliseconds: 1 }), limitError);
  assert.equal(planItineraries(db, options).items.length, 20, 'valid bounded searches still return complete results');
});


test('IDFM public endpoint matches legacy planning for calendars, overnight service and zero/two changes', async t => {
  const ordinary = await setup(t), regional = await setup(t, 'IDFM');
  for (const overrides of [
    {}, { max_transfers: '0' }, { max_transfers: '1' }, { limit: '1' },
    { from: '24:00:00' }, { service_date: '2026-10-06' }, { service_date: '2026-10-07' },
    { origin_stop_id: 'B' }, { destination_stop_id: 'X' },
  ]) {
    const expected = ordinary.query(overrides), actual = regional.query(overrides);
    assert.equal(actual.networkId, 'IDFM');
    assert.equal(actual.windowSeconds, expected.windowSeconds);
    const terminals = { FIRST: 'B', SECOND: 'C', THIRD: 'D', DIRECT: 'D', ONE: 'D', WALK: 'D', NIGHT: 'D', INACTIVE: 'D' };
    const rawItems = actual.items.map(item => ({ ...item, segments: item.segments.map(({ trip_display_headsign, ...segment }) => {
      assert.equal(trip_display_headsign, terminals[segment.trip_id]);
      return segment;
    }) }));
    assert.deepEqual(rawItems, expected.items, 'display metadata must not change journey selection, dates or timing');
  }
});

test('regional rounds preserve exact station walking rules and incoming-trip-specific prohibitions', t => {
  const { db, trip, query } = denseFixture(t, 200);
  trip('CONNECTION', [['X', 8 * 3600 + 600], ['Z', 8 * 3600 + 1200]]);
  trip('DIRECT', [['A', 8 * 3600], ['Z', 8 * 3600 + 1800]]);
  const insert = db.prepare('INSERT INTO transfers VALUES (?, ?, ?, ?, ?, ?, ?, ?)');
  insert.run('H', 'X', 3, null, null, null, null, null);
  insert.run('H', 'X', 1, null, 'P0199', 'CONNECTION', null, null);
  for (const maxTransfers of [0, 1, 2]) {
    const options = { maxTransfers, limit: 20 };
    assert.deepEqual(query({ ...options, networkId: 'IDFM' }), query(options));
  }
  const best = query({ networkId: 'IDFM', limit: 1 });
  assert.deepEqual(best.items[0].segments.map(row => row.trip_id), ['P0199', 'CONNECTION']);
  assert.deepEqual(best.items[0].transfers, [{ from_stop_id: 'H', to_stop_id: 'X', walk_seconds: 0 }]);
});

test('regional candidate loads preserve repeated visits, Unicode tie order and all later alighting events', t => {
  const { trip, query } = denseFixture(t, 0);
  trip('LOOP', [['A', 8 * 3600], ['H', 8 * 3600 + 300], ['A', 8 * 3600 + 600], ['D', 8 * 3600 + 900]]);
  trip('é', [['D', 8 * 3600 + 1020], ['Z', 8 * 3600 + 1800]]);
  trip('e\u0301', [['D', 8 * 3600 + 1020], ['Z', 8 * 3600 + 1800]]);
  trip('OTHER', [['B', 8 * 3600 + 60], ['D', 8 * 3600 + 900]]);
  for (const options of [
    { origins: ['A', 'B'] }, { origins: ['A'], from: 8 * 3600 + 400 },
    { destinations: ['A', 'Z'] }, { limit: 1 }, { maxTransfers: 0, destinations: ['D'] },
  ]) assert.deepEqual(query({ ...options, networkId: 'IDFM' }), query(options));
  const afterFirstVisit = query({ networkId: 'IDFM', from: 8 * 3600 + 400, maxTransfers: 0, destinations: ['D'] });
  assert.equal(afterFirstVisit.items[0].segments[0].from_sequence, 2);
});

test('regional requests ignore over 90000 transfers from unreachable stops without raising the transfer budget', t => {
  const { db, trip, query } = denseFixture(t, 0);
  trip('FIRST', [['A', 8 * 3600], ['H', 8 * 3600 + 300]]);
  trip('LAST', [['X', 8 * 3600 + 420], ['Z', 8 * 3600 + 900]]);
  db.exec(`WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i < 90001)
    INSERT INTO transfers SELECT 'UNREACHABLE'||i, 'ELSEWHERE'||i, 2, 120, NULL, NULL, NULL, NULL FROM n;
    INSERT INTO transfers VALUES('H','X',2,120,NULL,NULL,NULL,NULL);`);
  assert.throws(() => query(), error => error.code === 'search_too_large');
  const result = query({ networkId: 'IDFM' });
  assert.deepEqual(result.items[0].segments.map(row => row.trip_id), ['FIRST', 'LAST']);
  assert.equal(result.items[0].transfers[0].walk_seconds, 120);
});

test('regional requests ignore over 200000 disconnected timed events while keeping their complete reachable trips', t => {
  const { db, trip, query } = denseFixture(t, 0);
  trip('DIRECT', [['A', 8 * 3600], ['Z', 8 * 3600 + 600]]);
  db.exec(`INSERT INTO trips VALUES('DISCONNECTED','RDISCONNECTED','DAY');
    WITH RECURSIVE n(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM n WHERE i < 200000)
    INSERT INTO stop_times SELECT 'DISCONNECTED','UNREACHABLE',i,'08:00:00','08:00:00',28800,28800,0,0 FROM n;`);
  assert.throws(() => query(), error => error.code === 'search_too_large');
  const result = query({ networkId: 'IDFM' });
  assert.deepEqual(result.items[0].segments.map(row => row.trip_id), ['DIRECT']);
  assert.equal(result.items[0].segments[0].arrival_time, '08:10:00');
});

test('reachable regional event and transfer overflows still fail explicitly instead of truncating journeys', t => {
  const { db, trip, query } = denseFixture(t, 0);
  trip('FIRST', [['A', 8 * 3600], ['H', 8 * 3600 + 300]]);
  db.exec(`WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i < 20001)
    INSERT INTO transfers SELECT 'H', 'OTHER'||i, 2, 120, NULL, NULL, NULL, NULL FROM n;`);
  assert.throws(() => query({ networkId: 'IDFM' }), error => error.code === 'search_too_large');
  assert.deepEqual(query({ networkId: 'IDFM', maxTransfers: 0, destinations: ['H'] }).items[0].segments.map(row => row.trip_id), ['FIRST']);
  db.exec(`DELETE FROM transfers;
    INSERT INTO trips VALUES('BIG','RBIG','DAY');
    WITH RECURSIVE n(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM n WHERE i < 200000)
    INSERT INTO stop_times SELECT 'BIG',CASE WHEN i=0 THEN 'A' ELSE 'OTHER' END,i,'08:00:00','08:00:00',28800,28800,0,0 FROM n;`);
  assert.throws(() => query({ networkId: 'IDFM' }), error => error.code === 'search_too_large');
});

test('regional SQL and expansion work retain the elapsed-time budget', t => {
  const { db, trip, options } = denseFixture(t, 0);
  trip('FIRST', [['A', 8 * 3600], ['H', 8 * 3600 + 300]]);
  trip('LAST', [['H', 8 * 3600 + 420], ['Z', 8 * 3600 + 900]]);
  let clock = 0;
  const delayedSQL = { prepare(sql) {
    const statement = db.prepare(sql);
    return { all(...args) { const result = statement.all(...args); clock += 1; return result; } };
  } };
  assert.throws(() => planItineraries(delayedSQL, { ...options, networkId: 'IDFM' },
    { now: () => clock, maxMilliseconds: 1 }), error => error.code === 'search_too_large');
  clock = 0;
  assert.throws(() => planItineraries(delayedSQL, { ...options, networkId: 'IDFM' },
    { now: () => clock, maxMilliseconds: 3 }), error => error.code === 'search_too_large');
  assert.deepEqual(planItineraries(db, { ...options, networkId: 'IDFM' }), planItineraries(db, options));
});

test('regional loading is equivalent on deterministic mixed graphs with loops and route-specific rules', t => {
  let seed = 73419;
  const random = maximum => { seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0; return seed % maximum; };
  for (let scenario = 0; scenario < 10; scenario++) {
    const { db, trip, query } = denseFixture(t, 0);
    const stops = ['A', 'B', 'H', 'X', 'D', 'Z'];
    trip('DIRECT', [['A', 8 * 3600], ['Z', 8 * 3600 + 3000]]);
    for (let i = 0; i < 24; i++) {
      let time = 8 * 3600 + random(900);
      const rows = Array.from({ length: 2 + random(4) }, () => {
        time += 60 + random(240); return [stops[random(stops.length)], time];
      });
      trip(`T${i}`, rows);
    }
    db.exec("UPDATE trips SET service_id='OFF' WHERE trip_id='T23'; UPDATE stop_times SET pickup_type=1 WHERE trip_id='T22' AND stop_sequence=1; UPDATE stop_times SET drop_off_type=1 WHERE trip_id='T21' AND stop_sequence=1;");
    const insert = db.prepare('INSERT INTO transfers VALUES (?, ?, ?, ?, ?, ?, ?, ?)');
    for (let i = 0; i < 20; i++) {
      insert.run(stops[random(stops.length)], stops[random(stops.length)], random(6), random(180),
        random(3) ? null : `T${random(24)}`, random(3) ? null : `T${random(24)}`,
        random(3) ? null : `RT${random(24)}`, random(3) ? null : `RT${random(24)}`);
    }
    for (const maxTransfers of [0, 1, 2]) for (const limit of [1, 20]) {
      const options = { origins: ['A', 'B'], destinations: ['D', 'Z'], maxTransfers, limit };
      assert.deepEqual(query({ ...options, networkId: 'IDFM' }), query(options), `scenario ${scenario}, ${maxTransfers} changes, limit ${limit}`);
    }
  }
});

test('the final regional ride does not load a huge boardable course that cannot reach a destination', t => {
  const { db, trip, query } = denseFixture(t, 0);
  trip('FIRST', [['A', 8 * 3600], ['H', 8 * 3600 + 300]]);
  trip('LAST', [['H', 8 * 3600 + 420], ['Z', 8 * 3600 + 900]]);
  db.exec(`INSERT INTO trips VALUES('BIG','RBIG','DAY');
    WITH RECURSIVE n(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM n WHERE i < 200000)
    INSERT INTO stop_times SELECT 'BIG',CASE WHEN i=0 THEN 'H' ELSE 'OTHER' END,i,'08:07:00','08:07:00',29220,29220,0,0 FROM n;`);
  const result = query({ networkId: 'IDFM', maxTransfers: 1 });
  assert.deepEqual(result.items[0].segments.map(row => row.trip_id), ['FIRST', 'LAST']);
  // With a further change allowed, BIG might reach a connecting trip. It must
  // not be silently excluded by the final-destination filter in that round.
  assert.throws(() => query({ networkId: 'IDFM', maxTransfers: 2 }), error => error.code === 'search_too_large');
});

test('penultimate regional reachability excludes a boardable dead end but retains the exact station transfer', t => {
  const { db, trip, query } = denseFixture(t, 0);
  trip('FIRST', [['A', 28800], ['K', 29100]]);
  trip('MIDDLE', [['K', 29220], ['Y', 29520]]);
  trip('LAST', [['X', 29520], ['Z', 30000]]);
  db.exec(`INSERT INTO transfers VALUES('Y','X',1,NULL,'MIDDLE','LAST',NULL,NULL);
    INSERT INTO trips VALUES('BIG','RBIG','DAY');
    WITH RECURSIVE n(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM n WHERE i < 200000)
    INSERT INTO stop_times SELECT 'BIG',CASE WHEN i=0 THEN 'K' ELSE 'OTHER' END,i,'08:07:00','08:07:00',29220,29220,0,0 FROM n;`);
  const result = query({ networkId: 'IDFM', maxTransfers: 2 });
  assert.deepEqual(result.items[0].segments.map(row => row.trip_id), ['FIRST', 'MIDDLE', 'LAST']);
  assert.equal(result.items[0].transfers[1].walk_seconds, 0);
  db.exec("DELETE FROM transfers; INSERT INTO transfers VALUES('Y','X',3,NULL,'MIDDLE','LAST',NULL,NULL)");
  assert.deepEqual(query({ networkId: 'IDFM', maxTransfers: 2 }).items, []);
});

test('measured regional deadline is 3500ms while other networks retain 2000ms and explicit test budgets', t => {
  const { db, trip, options } = denseFixture(t, 0);
  trip('DIRECT', [['A', 28800], ['Z', 29400]]);
  function run(networkId, elapsed, maxMilliseconds) {
    let clock = 0;
    const measuredDB = { prepare(sql) {
      const statement = db.prepare(sql);
      return { all(...args) { const rows = statement.all(...args); clock = elapsed; return rows; } };
    } };
    return planItineraries(measuredDB, { ...options, networkId, maxTransfers: 0 },
      { now: () => clock, ...(maxMilliseconds === undefined ? {} : { maxMilliseconds }) });
  }
  assert.equal(run('STAR', 1999).items.length, 1);
  assert.throws(() => run('STAR', 2000), error => error.code === 'search_too_large');
  assert.equal(run('IDFM', 3499).items.length, 1);
  assert.throws(() => run('IDFM', 3500), error => error.code === 'search_too_large');
  assert.throws(() => run('IDFM', 100, 100), error => error.code === 'search_too_large');
});

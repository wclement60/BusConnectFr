import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { importGtfs } from '../src/importer.mjs';
import { queryApi } from '../src/api.mjs';
import { RESPONSE_CACHE_NAMESPACE } from '../src/immutable-cache.mjs';

// Exact public stop coordinates, with a tiny deterministic municipal lookup.
// Geometry/boundary correctness has its own tests; these test each API contract
// without requiring a national asset, the network, or any Supabase data.
const locations = [
  [48.88468472414712, 2.2607160495433503, 'Neuilly-sur-Seine'],
  [48.74613582863396, 2.595519965249419, 'Lésigny'],
  [44.818588, -0.629203, 'Mérignac'],
];
const cityAt = (lat, lon) => locations.find(row => row[0] === lat && row[1] === lon)?.[2] ?? null;
function writeFeed(zipPath, changed = false, description = 'Entrance via south street') {
  const [a, b, c] = locations;
  const start = changed ? c : a;
  const files = {
    'agency.txt': 'agency_id,agency_name,agency_url,agency_timezone\nA,Agency,https://example.test,Europe/Paris\n',
    'routes.txt': 'route_id,agency_id,route_short_name,route_long_name,route_type\nR,A,1,Test route,3\n',
    'stops.txt': 'stop_id,stop_name,stop_desc,stop_lat,stop_lon,location_type,parent_station,platform_code\n'
      + `raw:/é?x=%25,First stop,${description},${start[0]},${start[1]},0,P,A\n`
      + `S2,Second stop,,${b[0]},${b[1]},0,,B\n`
      + 'U,Unknown city,Road description,10,10,0,,C\n'
      + `P,Parent,,${a[0]},${a[1]},1,,\n`
      + 'CHILD,Without coordinates,,,,0,P,D\n',
    'trips.txt': 'route_id,service_id,trip_id,trip_headsign,direction_id\nR,DAY,T,Destination,0\nR,DAY,LOOP,Destination,0\n',
    'stop_times.txt': 'trip_id,arrival_time,departure_time,stop_id,stop_sequence\n'
      + 'T,08:00:00,08:01:00,raw:/é?x=%25,3\nT,08:10:00,08:11:00,S2,7\nT,08:20:00,08:20:00,U,19\n'
      + 'LOOP,25:00:00,25:00:00,S2,2\nLOOP,25:10:00,25:11:00,raw:/é?x=%25,4\nLOOP,25:20:00,25:20:00,S2,8\n',
    'calendar_dates.txt': 'service_id,date,exception_type\nDAY,20261005,1\n',
  };
  execFileSync('python3', ['-c', 'import json,sys,zipfile\nwith zipfile.ZipFile(sys.argv[1],"w",zipfile.ZIP_DEFLATED) as z:\n for name,body in json.load(sys.stdin).items(): z.writestr(name,body)', zipPath], { input: JSON.stringify(files) });
}
async function setup(t, networkId = 'IDFM') {
  const root = await mkdtemp(path.join(tmpdir(), 'gtfs-api-cities-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const zipPath = path.join(root, 'source.zip'), options = { dataDir: path.join(root, 'data'), networkId, cityLookup: cityAt };
  writeFeed(zipPath, false, networkId === 'STAR' ? 'Rennes' : undefined);
  const manifest = await importGtfs({ zipPath, dataDir: options.dataDir, networkId });
  const query = (resource, params = {}, changes = {}) => queryApi({ ...options, ...changes },
    `/v1/networks/${networkId}/${resource}?${new URLSearchParams({ version: manifest.version, ...params })}`);
  return { query, options, manifest, zipPath };
}

function knownCity(rows, id, city) {
  const matching = rows.filter(row => row.stop_id === id);
  assert.ok(matching.length, `Missing stop ${id}`);
  assert.ok(matching.every(row => row.stop_city === city), `${id} must consistently use ${city}`);
}

test('all public stop projections expose the same municipality without changing raw identities or timetables', async t => {
  const { query } = await setup(t);
  const id = 'raw:/é?x=%25';
  const responses = [
    query('stops').items,
    query('stop-search', { query: 'First' }).items,
    query('route-stops', { route_id: 'R' }).items,
    query('trip', { trip_id: 'T' }).stopTimes,
    query('trips/T').stopTimes,
    query('nearby-stops', { lat: locations[0][0], lon: locations[0][1], radius: 1000 }).items,
    query('map-data').stops,
    query('planner-timetable', { stop_id: id, service_date: '2026-10-05', from: '07:00:00', until: '09:00:00' }).stopTimes,
    query('departures', { stop_id: id, service_date: '2026-10-05', from: '07:00:00' }).items,
  ];
  for (const rows of responses) knownCity(rows, id, 'Neuilly-sur-Seine');
  const trip = query('trip', { trip_id: 'T' });
  assert.deepEqual(trip.stopTimes.map(row => [row.stop_id, row.stop_sequence, row.arrival_time, row.departure_time]), [
    [id, 3, '08:00:00', '08:01:00'], ['S2', 7, '08:10:00', '08:11:00'], ['U', 19, '08:20:00', '08:20:00'],
  ]);
  assert.equal(trip.stopTimes[0].stop_desc, 'Entrance via south street', 'never rewrite the provider description as a city');
  assert.equal(trip.stopTimes[0].stop_name, 'First stop');
  assert.equal(trip.stopTimes[2].stop_city ?? null, null, 'free-form descriptions do not become cities');
  const loop = query('trip', { trip_id: 'LOOP' }).stopTimes;
  knownCity(loop, 'S2', 'Lésigny');
  assert.deepEqual(loop.map(row => row.stop_sequence), [2, 4, 8], 'municipal enrichment must preserve repeated visits');
  assert.equal(loop.at(-1).departure_time, '25:20:00');
  const departures = responses.at(-1);
  assert.deepEqual(departures.map(row => [row.trip_id, row.departure_time, row.service_date]), [
    ['T', '08:01:00', '2026-10-05'], ['LOOP', '25:11:00', '2026-10-05'],
  ]);
  assert.deepEqual(query('departures', { stop_id: id, service_date: '2026-10-06' }).items, []);
});

test('municipality enrichment runs only on the returned page, preserving hasMore and unknowns', async t => {
  const { query } = await setup(t);
  const calls = [];
  const page = query('stops', { limit: 1 }, { cityLookup: (lat, lon) => { calls.push([lat, lon]); return cityAt(lat, lon); } });
  assert.equal(page.items.length, 1); assert.equal(page.hasMore, true);
  assert.equal(page.items[0].stop_id, 'raw:/é?x=%25');
  assert.deepEqual(calls, [locations[0].slice(0, 2)], 'the pagination sentinel must not trigger lookup');
  const all = query('stops').items;
  assert.deepEqual(query('stops', { limit: 1, offset: 1 }).items, [all[1]]);
  knownCity(all, 'CHILD', 'Neuilly-sur-Seine');
  const noCities = query('trip', { trip_id: 'T' }, { cityLookup: () => null });
  assert.equal(noCities.stopTimes.length, 3);
  assert.ok(noCities.stopTimes.every(row => row.stop_city == null));
  assert.equal(noCities.stopTimes[0].departure_time, '08:01:00', 'unavailable geography does not remove a timetable');
  assert.equal(RESPONSE_CACHE_NAMESPACE, 'busconnect-gtfs-response-v5');
});

test('a new snapshot uses changed stop coordinates while pinned old schedules keep their city', async t => {
  const { query, options, manifest, zipPath } = await setup(t);
  writeFeed(zipPath, true);
  const next = await importGtfs({ zipPath, dataDir: options.dataDir, networkId: options.networkId });
  assert.notEqual(next.version, manifest.version);
  assert.equal(query('trip', { trip_id: 'T' }).stopTimes[0].stop_city, 'Neuilly-sur-Seine');
  assert.equal(query('trip', { trip_id: 'T', version: next.version }).stopTimes[0].stop_city, 'Mérignac');
});

test('STAR documented stop descriptions retain priority on timetable and compact map projections', async t => {
  const { query } = await setup(t, 'STAR');
  const id = 'raw:/é?x=%25';
  for (const rows of [query('stops').items, query('trip', { trip_id: 'T' }).stopTimes, query('map-data').stops]) {
    knownCity(rows, id, 'Rennes');
  }
  assert.equal(query('trip', { trip_id: 'T' }).stopTimes[0].stop_desc, 'Rennes');
});

test('unknown cities stay optional and identifier-only projections do not invoke geography', async t => {
  const { query } = await setup(t);
  const unavailable = { cityLookup() { throw new Error('Identifier-only resources must not request geography'); } };
  for (const [resource, params] of [
    ['routes', {}], ['trips', { route_id: 'R', service_date: '2026-10-05' }],
    ['planner-departures', { stop_id: 'S2', service_date: '2026-10-05', days: 0 }],
    ['next-route-trips', { route_id: 'R', service_date: '2026-10-05', lookahead_days: 0 }],
    ['itineraries', { origin_stop_id: 'raw:/é?x=%25', destination_stop_id: 'S2', service_date: '2026-10-05', from: '07:00:00' }],
  ]) assert.ok(query(resource, params, unavailable));
  const map = query('map-data');
  assert.equal(map.stops.find(stop => stop.stop_id === 'U').stop_city ?? null, null);
  assert.ok(map.stops.every(stop => !('stop_desc' in stop) && !('parent_station' in stop)), 'compact map keeps enrichment inputs private');
  assert.equal(map.limited, false);
  assert.ok(Buffer.byteLength(JSON.stringify(map)) < 3500000);
});

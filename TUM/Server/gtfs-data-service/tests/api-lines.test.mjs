import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { importGtfs } from '../src/importer.mjs';
import { queryApi } from '../src/api.mjs';

function feed(zipPath, renamed = false) {
  const files = {
    'agency.txt': 'agency_id,agency_name,agency_url,agency_timezone\nA,Agency A,https://a.example,Europe/Paris\nB,Agency B,https://b.example,Europe/Paris\n',
    'routes.txt': 'route_id,agency_id,route_short_name,route_long_name,route_type\nRA,A,1,Line A,3\nRB,B,1,Line B,3\nEMPTY,A,2,Without trips,3\n',
    'stops.txt': `stop_id,stop_name,stop_desc,stop_lat,stop_lon,location_type,platform_code\nS0,Start A,Rennes,48.1,-1.6,0,A\nS1,Shared stop,Saint-Grégoire,48.2,-1.5,0,B\nS2,${renamed ? 'New terminus A' : 'Terminus A'},Cesson-Sévigné,48.3,-1.4,0,C\nB0,B only,,48.4,-1.3,0,D\n`,
    'trips.txt': 'route_id,service_id,trip_id,trip_headsign,direction_id,shape_id\nRA,WEEK,Tnight,   ,0,SHA\nRA,WEEK,Zearly,Aéroport,,SHA\nRA,WEEK,Aearly, Centre ,0,SHB\nRA,WEEK,Treturn,Centre,1,SHR\nRA,SPECIAL,Toff,Berlin,1,SHB\nRB,WEEK,TB,B terminus,0,OTHER\n',
    'calendar.txt': 'service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date\nWEEK,1,1,1,1,1,1,1,20261001,20261031\n',
    'calendar_dates.txt': 'service_id,date,exception_type\nSPECIAL,20261006,1\n',
    'stop_times.txt': 'trip_id,arrival_time,departure_time,stop_id,stop_sequence\n' + [
      ['Tnight', '25:10:00', '25:30:00', '26:05:00', ['S0', 'S1', 'S2']],
      ['Zearly', '9:00:00', '9:10:00', '9:20:00', ['S0', 'S1', 'S2']],
      ['Aearly', '09:00:00', '09:15:00', '09:30:00', ['S0', 'S1', 'S2']],
      ['Treturn', '10:00:00', '10:15:00', '10:30:00', ['S2', 'S1', 'S0']],
      ['Toff', '07:00:00', '07:15:00', '07:30:00', ['S2', 'S1', 'S0']],
      ['TB', '08:00:00', '08:15:00', '08:30:00', ['B0', 'S1', 'B0']],
    ].flatMap(([id, start, middle, end, stops]) => [start, middle, end].map((time, index) => `${id},${time},${time},${stops[index]},${index + 1}\n`)).join(''),
    'shapes.txt': 'shape_id,shape_pt_lat,shape_pt_lon,shape_pt_sequence\nSHB,48.2,-1.5,2\nSHA,48.3,-1.4,2\nOTHER,49.1,-2.1,1\nSHR,48.1,-1.6,2\nSHA,48.1,-1.6,1\nSHB,48.1,-1.6,1\nSHR,48.3,-1.4,1\nOTHER,49.2,-2.2,2\n',
  };
  execFileSync('python3', ['-c', 'import json,sys,zipfile\nwith zipfile.ZipFile(sys.argv[1],"w",zipfile.ZIP_DEFLATED) as z:\n for name,body in json.load(sys.stdin).items(): z.writestr(name,body)', zipPath], { input: JSON.stringify(files) });
}

async function setup(t) {
  const dir = await mkdtemp(path.join(os.tmpdir(), 'gtfs-lines-api-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const options = { dataDir: path.join(dir, 'data'), networkId: 'STAR' };
  const zipPath = path.join(dir, 'source.zip');
  feed(zipPath);
  const manifest = await importGtfs({ zipPath, ...options });
  const query = (resource, parameters = {}) => queryApi(options, `/v1/networks/STAR/${resource}?${new URLSearchParams({ version: manifest.version, ...parameters })}`);
  return { options, zipPath, manifest, query };
}

test('directions use exact route identity, include null as zero, deduplicate and fall back to last stop', async (t) => {
  const { query, manifest } = await setup(t);
  const a = query('directions', { route_id: 'RA' });
  assert.equal(a.version, manifest.version);
  assert.deepEqual(a.items, [
    { direction_id: 0, terminus_names: ['Aéroport', 'Centre', 'Terminus A'] },
    { direction_id: 1, terminus_names: ['Berlin', 'Centre'] },
  ]);
  assert.deepEqual(query('directions', { route_id: 'RB' }).items, [{ direction_id: 0, terminus_names: ['B terminus'] }]);
  assert.equal(query('directions', { route_id: 'RA', limit: '1' }).hasMore, true);
  assert.deepEqual(query('directions', { route_id: 'RA', limit: '1', offset: '1' }).items, [a.items[1]]);
  assert.deepEqual(query('directions', { route_id: 'EMPTY' }).items, []);
});

test('route map stops are distinct with minimum sequence and geometry pagination never duplicates shared shapes', async (t) => {
  const { query } = await setup(t);
  const stops = query('route-stops', { route_id: 'RA' });
  assert.deepEqual(stops.items.map((stop) => [stop.stop_id, stop.stop_sequence]), [['S0', 1], ['S2', 1], ['S1', 2]]);
  assert.equal(stops.items[0].platform_code, 'A');
  assert.equal(stops.items[0].stop_lat, 48.1);
  assert.equal(stops.items.some((stop) => stop.stop_id === 'B0'), false);
  assert.deepEqual(query('route-stops', { route_id: 'RA', limit: '1', offset: '1' }).items, [stops.items[1]]);
  assert.deepEqual(query('route-stops', { route_id: 'RB' }).items.map((stop) => stop.stop_id), ['B0', 'S1']);
  const pages = [0, 2, 4].map((offset) => query('route-shapes', { route_id: 'RA', limit: '2', offset: String(offset) }));
  assert.deepEqual(pages.map((page) => page.hasMore), [true, true, false]);
  assert.deepEqual(pages.flatMap((page) => page.items.map((point) => [point.shape_id, point.shape_pt_sequence])), [
    ['SHA', 1], ['SHA', 2], ['SHB', 1], ['SHB', 2], ['SHR', 1], ['SHR', 2],
  ]);
  assert.deepEqual(query('route-shapes', { route_id: 'RB' }).items.map((point) => point.shape_id), ['OTHER', 'OTHER']);
  assert.deepEqual(query('route-shapes', { route_id: 'EMPTY' }).items, []);
});

test('trip lists include null direction in zero, order numeric GTFS hours, and expose last arrival', async (t) => {
  const { query } = await setup(t);
  const params = { route_id: 'RA', direction_id: '0', service_date: '2026-10-05' };
  const trips = query('trips', params);
  assert.deepEqual(trips.items.map((trip) => trip.trip_id), ['Aearly', 'Zearly', 'Tnight']);
  assert.equal(trips.items[1].direction_id, null);
  assert.equal(trips.items[1].first_departure_seconds, 9 * 3600);
  assert.equal(trips.items[2].first_departure_time, '25:10:00');
  assert.equal(trips.items[2].last_arrival_time, '26:05:00');
  assert.deepEqual(query('trips', { ...params, limit: '1', offset: '1' }).items, [trips.items[1]]);
  assert.deepEqual(query('trips', { ...params, direction_id: '1' }).items.map((trip) => trip.trip_id), ['Treturn']);
  assert.deepEqual(query('trips', { ...params, direction_id: '1', service_date: '2026-10-06' }).items.map((trip) => trip.trip_id), ['Toff', 'Treturn']);
  assert.deepEqual(query('trip', { trip_id: 'Treturn' }).stopTimes.map((stop) => stop.stop_id), ['S2', 'S1', 'S0']);
});

test('stop routes retain distinct route/agency identities even when the line numbers coincide', async (t) => {
  const { query, manifest } = await setup(t);
  const shared = query('stop-routes', { stop_id: 'S1' });
  assert.equal(shared.version, manifest.version);
  assert.deepEqual(shared.items.map((route) => [route.route_id, route.agency_id, route.route_short_name]), [['RA', 'A', '1'], ['RB', 'B', '1']]);
  assert.equal(query('stop-routes', { stop_id: 'S1', limit: '1' }).hasMore, true);
  assert.deepEqual(query('stop-routes', { stop_id: 'S1', limit: '1', offset: '1' }).items.map((route) => route.route_id), ['RB']);
  assert.deepEqual(query('stop-routes', { stop_id: 'S0' }).items.map((route) => route.route_id), ['RA']);
  assert.deepEqual(query('stop-routes', { stop_id: 'B0' }).items.map((route) => route.route_id), ['RB']);
  assert.throws(() => query('stop-routes', { stop_id: 'unknown' }), (error) => error.status === 404);
  assert.throws(() => query('stop-routes'), (error) => error.status === 400);
});

test('line endpoints reject unknown or missing IDs and remain on a pinned version after publication', async (t) => {
  const { query, options, zipPath, manifest } = await setup(t);
  for (const endpoint of ['directions', 'route-stops', 'route-shapes']) {
    assert.throws(() => query(endpoint, { route_id: 'unknown' }), (error) => error.status === 404);
    assert.throws(() => query(endpoint), (error) => error.status === 400);
    assert.throws(() => query(endpoint, { route_id: 'RA', limit: '0' }), (error) => error.status === 400);
    assert.throws(() => query(endpoint, { route_id: 'RA', version: 'f'.repeat(64) }), (error) => error.status === 404);
  }
  const old = query('directions', { route_id: 'RA' });
  feed(zipPath, true);
  const current = await importGtfs({ zipPath, ...options });
  assert.notEqual(current.version, manifest.version);
  assert.deepEqual(query('directions', { route_id: 'RA' }), old);
  assert.equal(query('route-stops', { route_id: 'RA' }).items.find((stop) => stop.stop_id === 'S2').stop_name, 'Terminus A');
  assert.equal(query('route-stops', { route_id: 'RA', version: current.version }).items.find((stop) => stop.stop_id === 'S2').stop_name, 'New terminus A');
});


test('network map indexes page exact route/shape and stop/route links without collisions', async t => {
  const { query } = await setup(t);
  const links = query('route-shape-index', { limit: '2' });
  assert.equal(links.hasMore, true);
  assert.deepEqual(links.items.map(row => [row.route_id, row.shape_id]), [['RA', 'SHA'], ['RA', 'SHB']]);
  assert.deepEqual(query('route-shape-index', { limit: '2', offset: '2' }).items.map(row => [row.route_id, row.shape_id]), [['RA', 'SHR'], ['RB', 'OTHER']]);
  const stops = query('stop-route-index').items;
  assert.ok(stops.some(row => row.stop_id === 'S1' && row.route_id === 'RA'));
  assert.ok(stops.some(row => row.stop_id === 'S1' && row.route_id === 'RB'));
  assert.equal(new Set(stops.map(row => JSON.stringify(row))).size, stops.length);
  assert.equal(query('shapes').items.length, 8);
  assert.equal(query('shapes', { route_id: 'RA' }).items.length, 6);
  assert.equal(query('shapes', { limit: '3', offset: '6' }).items.length, 2);
});


test('stop descriptions survive catalogue, route layout and exact trip reads without deriving or renaming them', async t => {
  const { query } = await setup(t);
  const stops = query('stops').items;
  assert.equal(stops.find(row => row.stop_id === 'S0').stop_desc, 'Rennes');
  assert.equal(stops.find(row => row.stop_id === 'B0').stop_desc, null);
  const route = query('route-stops', { route_id: 'RA' }).items;
  assert.equal(route.find(row => row.stop_id === 'S1').stop_desc, 'Saint-Grégoire');
  const trip = query('trip', { trip_id: 'Treturn' });
  assert.deepEqual(trip.stopTimes.map(row => [row.stop_id, row.stop_desc]), [
    ['S2', 'Cesson-Sévigné'], ['S1', 'Saint-Grégoire'], ['S0', 'Rennes'],
  ]);
  assert.equal(trip.stopTimes[0].stop_name, 'Terminus A');
  assert.equal(query('trip', { trip_id: 'TB' }).stopTimes[0].stop_desc, null);
});

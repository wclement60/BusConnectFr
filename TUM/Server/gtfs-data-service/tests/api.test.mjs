import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm, readFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { importGtfs } from '../src/importer.mjs';
import { queryApi } from '../src/api.mjs';

function makeZip(file, renamed = false, overrides = {}) {
  const files = {
    'agency.txt': 'agency_id,agency_name,agency_url,agency_timezone\nA,Operator A,https://example.test,Europe/Paris\nB,Operator B,https://example.test,Europe/Paris\n',
    'routes.txt': `route_id,agency_id,route_short_name,route_long_name,route_type\nRA,A,1,${renamed ? 'Updated A' : 'Line A'},3\nRB,B,1,Line B,3\n`,
    'stops.txt': 'stop_id,stop_name,stop_lat,stop_lon,location_type\nS/A?%,First stop,48.1,-1.6,0\nS2,Second stop,48.2,-1.7,0\n',
    'trips.txt': 'route_id,service_id,trip_id,trip_headsign,direction_id\nRA,WEEK,Tnormal,Regular,0\nRB,SPECIAL,T/one%2?,Special,1\nRA,SPECIAL,Tnight,Night,0\nRA,SPECIAL,TnoPickup,No boarding,0\n',
    'stop_times.txt': 'trip_id,arrival_time,departure_time,stop_id,stop_sequence,pickup_type\nTnormal,08:00:00,08:00:00,S/A?%,1,0\nTnormal,08:10:00,08:10:00,S2,2,0\nT/one%2?,09:00:00,09:00:00,S/A?%,1,0\nT/one%2?,09:15:00,09:15:00,S2,2,0\nTnight,25:10:00,25:10:00,S/A?%,1,0\nTnight,25:20:00,25:20:00,S2,2,0\nTnoPickup,10:00:00,10:00:00,S/A?%,1,1\nTnoPickup,10:10:00,10:10:00,S2,2,0\n',
    'calendar.txt': 'service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date\nWEEK,1,1,1,1,1,1,1,20261001,20261031\n',
    'calendar_dates.txt': 'service_id,date,exception_type\nWEEK,20261005,2\nSPECIAL,20261005,1\n',
    ...overrides,
  };
  const result = spawnSync('python3', ['-c', 'import json,sys,zipfile\nwith zipfile.ZipFile(sys.argv[1], "w", zipfile.ZIP_DEFLATED) as z:\n for name,body in json.load(sys.stdin).items(): z.writestr(name,body)\n', file],
    { input: JSON.stringify(files), encoding: 'utf8' });
  assert.equal(result.status, 0, result.stderr);
}

test('real import + API: dates, multi-agency identity, overnight, pagination and immutable versions', async (t) => {
  const dir = await mkdtemp(path.join(tmpdir(), 'gtfs-api-test-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const zipPath = path.join(dir, 'feed.zip');
  const dataDir = path.join(dir, 'data');
  makeZip(zipPath);
  const first = await importGtfs({ zipPath, dataDir, networkId: 'STAR' });
  const options = { dataDir, networkId: 'STAR' };
  const base = '/v1/networks/STAR';
  const query = (resource, params = {}) => queryApi(options, `${base}/${resource}?${new URLSearchParams(params)}`);

  assert.equal(query('manifest').version, first.version);
  assert.equal(query('route', { route_id: 'RA' }).route.route_id, 'RA');
  assert.throws(() => query('route', { route_id: 'unknown' }), error => error.code === 'route_not_found');
  assert.equal(query('trip-service', { trip_id: 'Tnormal', service_date: '2026-10-05' }).runs, false);
  assert.equal(query('trip-service', { trip_id: 'Tnormal', service_date: '2026-10-06' }).runs, true);
  assert.equal(query('trip-service', { trip_id: 'T/one%2?', service_date: '2026-10-05' }).runs, true);
  assert.throws(() => query('trip-service', { trip_id: 'absent', service_date: '2026-10-05' }), error => error.code === 'trip_not_found');
  const service = query('trip-calendar', { trip_id: 'Tnormal' });
  assert.equal(service.calendar.service_id, 'WEEK');
  assert.equal(service.calendarDates[0].exception_type, 2);
  const routes = query('routes').items;
  assert.deepEqual(query('route-patterns', { route_id: 'RB' }).items.map(row => row.trip_id), ['T/one%2?']);
  assert.deepEqual(routes.map(r => [r.route_id, r.agency_id, r.route_short_name]), [['RA', 'A', '1'], ['RB', 'B', '1']]);
  assert.equal(query('routes', { limit: '1' }).hasMore, true);
  assert.equal(query('routes', { limit: '1', offset: '1' }).items[0].route_id, 'RB');
  assert.equal(query('stops', { query: 'First' }).items[0].stop_id, 'S/A?%');
  assert.equal(query('stops', { query: '%' }).items.length, 0);

  const monday = query('departures', { stop_id: 'S/A?%', service_date: '2026-10-05' });
  assert.deepEqual(monday.items.map(x => x.trip_id), ['T/one%2?', 'Tnight']);
  assert.equal(monday.items[1].departure_time, '25:10:00');
  assert.equal(monday.items[1].departure_seconds, 25 * 3600 + 600);
  assert.equal(monday.items[1].service_date, '2026-10-05');
  assert.deepEqual(query('departures', { stop_id: 'S/A?%', service_date: '2026-10-06' }).items.map(x => x.trip_id), ['Tnormal']);
  assert.deepEqual(query('departures', { stop_id: 'S/A?%', service_date: '2026-10-05', from: '24:00:00' }).items.map(x => x.trip_id), ['Tnight']);
  assert.equal(query('trips', { route_id: 'RB', service_date: '2026-10-05', direction_id: '1' }).items[0].trip_id, 'T/one%2?');
  const detail = query(`trips/${encodeURIComponent('T/one%2?')}`);
  assert.deepEqual(query('trip', { trip_id: 'T/one%2?' }), detail);
  assert.equal(detail.trip.route_id, 'RB');
  assert.equal(detail.stopTimes[0].stop_id, 'S/A?%');
  assert.deepEqual(detail.stopTimes.map(x => x.stop_sequence), [1, 2]);
  // A missing trip is a valid search miss, unlike an unavailable pinned feed.
  assert.throws(() => query('trip', { trip_id: 'unknown' }),
    (err) => err.status === 404 && err.code === 'trip_not_found');
  assert.throws(() => query('trip', { trip_id: 'Tnormal', version: 'a'.repeat(64) }),
    (err) => err.status === 404 && err.code === 'version_unavailable');

  for (const [resource, params, status] of [
    ['departures', { stop_id: 'unknown', service_date: '2026-10-05' }, 404],
    ['departures', { stop_id: 'S2', service_date: '2026-02-30' }, 400],
    ['departures', { stop_id: 'S2', service_date: '2026-10-05', from: '08:99:00' }, 400],
    ['routes', { limit: '1000000' }, 400],
    ['routes', { version: '../current' }, 400],
    ['routes', { version: 'a'.repeat(64) }, 404],
    ['trips/unknown', {}, 404],
  ]) assert.throws(() => query(resource, params), (err) => err.status === status);
  assert.throws(() => queryApi(options, `${base}/routes?limit=1&limit=2`), (err) => err.status === 400);
  assert.throws(() => queryApi(options, '/v1/networks/OTHER/routes'), (err) => err.status === 404);

  makeZip(zipPath, true);
  const second = await importGtfs({ zipPath, dataDir, networkId: 'STAR' });
  assert.notEqual(first.version, second.version);
  assert.equal(query('routes').items[0].route_long_name, 'Updated A');
  assert.equal(query('routes', { version: first.version }).items[0].route_long_name, 'Line A');
  assert.equal(JSON.parse(await readFile(path.join(dataDir, 'current.json'), 'utf8')).version, second.version);
});

test('query-based detail IDs preserve dot segments for trips and shapes', async (t) => {
  const dir = await mkdtemp(path.join(tmpdir(), 'gtfs-api-dot-id-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const zipPath = path.join(dir, 'feed.zip');
  const dataDir = path.join(dir, 'data');
  makeZip(zipPath, false, {
    'trips.txt': 'route_id,service_id,trip_id,shape_id\nRA,WEEK,.,.\nRA,WEEK,..,..\n',
    'stop_times.txt': 'trip_id,arrival_time,departure_time,stop_id,stop_sequence\n.,08:00:00,08:00:00,S2,1\n.,08:10:00,08:10:00,S/A?%,2\n..,09:00:00,09:00:00,S2,1\n..,09:10:00,09:10:00,S/A?%,2\n',
    'shapes.txt': 'shape_id,shape_pt_lat,shape_pt_lon,shape_pt_sequence\n.,48.1,-1.6,1\n.,48.2,-1.7,2\n..,48.1,-1.6,1\n..,48.2,-1.7,2\n',
  });
  await importGtfs({ zipPath, dataDir, networkId: 'STAR' });
  for (const id of ['.', '..']) {
    const options = { dataDir, networkId: 'STAR' };
    const trip = queryApi(options, `/v1/networks/STAR/trip?${new URLSearchParams({ trip_id: id })}`);
    assert.equal(trip.trip.trip_id, id);
    assert.equal(trip.stopTimes.length, 2);
    const shape = queryApi(options, `/v1/networks/STAR/shape?${new URLSearchParams({ shape_id: id })}`);
    assert.deepEqual(shape.items.map(row => row.shape_id), [id, id]);
  }
});

test('health is independent from data, missing snapshot never pretends to be an empty timetable', () => {
  const options = { dataDir: path.join(tmpdir(), 'gtfs-no-such-prototype-data'), networkId: 'STAR' };
  assert.equal(queryApi(options, '/health').status, 'ok');
  assert.throws(() => queryApi(options, '/v1/networks/STAR/departures?stop_id=x&service_date=2026-10-05'), (err) => err.status === 503);
});

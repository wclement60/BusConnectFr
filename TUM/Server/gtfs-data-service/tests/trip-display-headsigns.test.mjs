import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { DatabaseSync } from 'node:sqlite';
import { importGtfs } from '../src/importer.mjs';
import { queryApi } from '../src/api.mjs';
import { enrichTripDisplayHeadsigns, isGenericDestination, usableIDFMHeadsign, createIDFMHeadsignResolver, registerIDFMDestinationFunction,
  IDFM_DISPLAY_HEADSIGN_SQL } from '../src/trip-display-headsigns.mjs';

async function setup(t, networkId = 'IDFM') {
  const root = await mkdtemp(path.join(tmpdir(), 'gtfs-trip-destinations-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  const zipPath = path.join(root, 'source.zip'), dataDir = path.join(root, 'data');
  const files = {
    'agency.txt': 'agency_id,agency_name,agency_url,agency_timezone\nA,Agency,https://example.test,Europe/Paris\n',
    'routes.txt': 'route_id,agency_id,route_short_name,route_long_name,route_type\nR,A,B,B,2\nV,A,V2,V2,3\nG,A,V3,V3 Aller <> Retour,3\n',
    'stops.txt': 'stop_id,stop_name,stop_lat,stop_lon\nSTART,Châtelet - Les Halles,48.85,2.34\nEND,Robinson,48.78,2.28\nOTHER,Massy - Palaiseau,48.72,2.25\nBUS,Avara - Gymnase Vallée aux Renards,48.77,2.31\n',
    'trips.txt': 'route_id,service_id,trip_id,trip_headsign,trip_short_name,direction_id\n'
      + 'R,DAY,SCAL,SCAL,SCAL46,0\nR,DAY,SCAR,SCAR,SCAR48,0\nR,INACTIVE,EADO,EADO,EADO01,0\n'
      + 'R,DAY,REVERSE,EAGE,EAGE02,1\nR,DAY,UNKNOWN,EAST,EAST03,1\n'
      + 'V,DAY,OUT,Aller,,0\nV,DAY,BACK,Retour,,1\nV,DAY,TEXT,Chemin du Retour,,1\n'
      + 'G,DAY,GENERIC,V3 Sens Aller,,0\n',
    'stop_times.txt': 'trip_id,arrival_time,departure_time,stop_id,stop_sequence\n',
    'calendar_dates.txt': 'service_id,date,exception_type\nDAY,20261008,1\nINACTIVE,20261009,1\n',
  };
  for (const [id, end] of [['SCAL','END'],['SCAR','END'],['EADO','OTHER'],['REVERSE','START'],['UNKNOWN','END'],['OUT','BUS'],['BACK','START'],['TEXT','START'],['GENERIC','BUS']]) {
    files['stop_times.txt'] += `${id},08:00:00,08:01:00,START,3\n${id},08:10:00,08:10:00,${end},19\n`;
  }
  execFileSync('python3', ['-c', 'import json,sys,zipfile\nwith zipfile.ZipFile(sys.argv[1],"w",zipfile.ZIP_DEFLATED) as z:\n for name,body in json.load(sys.stdin).items(): z.writestr(name,body)', zipPath], { input: JSON.stringify(files) });
  const manifest = await importGtfs({ zipPath, dataDir, networkId });
  const options = { dataDir, networkId, cityLookup: () => null };
  const query = (resource, params = {}) => queryApi(options,
    `/v1/networks/${networkId}/${resource}?${new URLSearchParams({ version: manifest.version, ...params })}`);
  const database = path.join(dataDir, 'versions', `${manifest.version}.sqlite`);
  return { query, database };
}

test('generic direction labels require complete matches and real place names survive', () => {
  for (const value of ['Aller', ' RETOUR ', 'Aller <> Retour', 'Sens aller', 'V2 Aller', 'Ligne V2 Retour', 'V2 - Sens Aller', 'Retour V2', 'V2', '', '128']) {
    assert.equal(isGenericDestination(value, 'V2'), true, value);
  }
  for (const value of ['Chemin du Retour', 'Alleray', 'Gare de Lyon', 'Retour vers Paris', 'V20 Gare', 'Aéroport CDG 2']) {
    assert.equal(isGenericDestination(value, 'V2'), false, value);
  }
  assert.equal(usableIDFMHeadsign('Gare de Lyon', '1', 109), 'Gare de Lyon');
  assert.equal(usableIDFMHeadsign('Aller', '1', 109), null);
});

test('display resolver memoizes exact repeated tuples within entry and byte limits', () => {
  const resolve = createIDFMHeadsignResolver({ maxEntries: 3, maxBytes: 1200 });
  for (let index = 0; index < 1000; index++) {
    assert.equal(resolve('Aller', 'V2', 3), null);
    assert.equal(resolve('Châtelet - Les Halles', '1', 109), 'Châtelet - Les Halles');
  }
  assert.equal(resolve.stats().calculations, 2); assert.equal(resolve.stats().hits, 1998);
  // These tuples collide with an unescaped delimiter-concatenated key.
  for (const tuple of [['A|B', 'C', 3], ['A', 'B|C', 3], ['A', null, 3], ['A', 'null', 3], ['V2', 'V2', 3], ['V2', 'V3', 3]]) {
    assert.equal(resolve(...tuple), usableIDFMHeadsign(...tuple));
    assert.ok(resolve.stats().entries <= 3); assert.ok(resolve.stats().bytes <= 1200);
  }
  const before = resolve.stats();
  for (let index = 0; index < 1000; index++) assert.equal(resolve(`MISSION${index}`, 'B', 2), null);
  assert.equal(resolve.stats().entries, before.entries); assert.equal(resolve.stats().railBypasses, 1000);
  const long = 'Gare '.repeat(1000);
  assert.equal(resolve(long, 'L', 3), long.trim());
  assert.ok(resolve.stats().entries <= 3); assert.ok(resolve.stats().bytes <= 1200);
  const whitespaceKeys = createIDFMHeadsignResolver({ maxEntries: 3, maxBytes: 1200 });
  assert.equal(whitespaceKeys(' '.repeat(1000), 'V2', 3), null);
  assert.equal(whitespaceKeys('Gare', ' '.repeat(1000), 3), 'Gare');
  assert.equal(whitespaceKeys.stats().entries, 0, 'oversized raw whitespace keys must not fit after trimming');
  const isolated = createIDFMHeadsignResolver();
  assert.equal(isolated.stats().entries, 0, 'another connection has an independent cache');
  assert.equal(isolated('Aller', 'V2', 3), null); assert.equal(isolated.stats().calculations, 1);
});

test('directions expose unique exact railway destinations including inactive branches without changing raw mission names', async t => {
  const { query } = await setup(t);
  const directions = query('directions', { route_id: 'R' }).items;
  assert.deepEqual(directions, [
    { direction_id: 0, terminus_names: ['EADO', 'SCAL', 'SCAR'], display_terminus_names: ['Massy - Palaiseau', 'Robinson'] },
    { direction_id: 1, terminus_names: ['EAGE', 'EAST'], display_terminus_names: ['Châtelet - Les Halles', 'Robinson'] },
  ]);
  const first = query('directions', { route_id: 'R', limit: 1 });
  assert.equal(first.hasMore, true); assert.deepEqual(first.items, [directions[0]]);
  assert.deepEqual(query('directions', { route_id: 'R', limit: 1, offset: 1 }).items, [directions[1]]);
});

test('every public course projection carries display text while mission, direction, service, stops and times stay raw', async t => {
  const { query } = await setup(t);
  const expected = { SCAL: 'Robinson', SCAR: 'Robinson', REVERSE: 'Châtelet - Les Halles', UNKNOWN: 'Robinson',
    OUT: 'Avara - Gymnase Vallée aux Renards', BACK: 'Châtelet - Les Halles', TEXT: 'Chemin du Retour', GENERIC: 'Avara - Gymnase Vallée aux Renards' };
  const service = { service_date: '2026-10-08' };
  const rows = [
    ...query('trips', { route_id: 'R', ...service }).items,
    ...query('route-patterns', { route_id: 'R' }).items.filter(row => row.trip_id !== 'EADO'),
    query('trip', { trip_id: 'SCAL' }).trip,
    query('trips/SCAL').trip,
    ...query('departures', { stop_id: 'START', ...service }).items,
    ...query('next-route-trips', { route_id: 'R', limit: 20, lookahead_days: 0, ...service }).items,
    ...query('planner-timetable', { stop_id: 'START', from: '07:00:00', until: '09:00:00', ...service }).trips,
    ...query('planner-departures', { stop_id: 'START', days: 0, ...service }).items,
    ...query('itineraries', { origin_stop_id: 'START', destination_stop_id: 'END', from: '07:00:00', ...service }).items.flatMap(item => item.segments),
  ];
  for (const row of rows) assert.equal(row.trip_display_headsign, expected[row.trip_id], row.trip_id);
  const trip = query('trip', { trip_id: 'SCAL' });
  assert.equal(trip.trip.trip_headsign, 'SCAL'); assert.equal(trip.trip.trip_short_name, 'SCAL46');
  assert.equal(trip.trip.direction_id, 0); assert.equal(trip.trip.service_id, 'DAY');
  assert.deepEqual(trip.stopTimes.map(row => [row.stop_id, row.stop_sequence, row.departure_time]), [['START', 3, '08:01:00'], ['END', 19, '08:10:00']]);
  const page = query('trips', { route_id: 'R', limit: 1, ...service });
  assert.equal(page.items.length, 1); assert.equal(page.hasMore, true);
});

test('V2 Aller/Retour labels resolve from exact final calls for directions, courses and route titles', async t => {
  const { query } = await setup(t);
  const directions = query('directions', { route_id: 'V' }).items;
  assert.deepEqual(directions[0], { direction_id: 0, terminus_names: ['Aller'], display_terminus_names: ['Avara - Gymnase Vallée aux Renards'] });
  assert.deepEqual(directions[1].display_terminus_names, ['Chemin du Retour', 'Châtelet - Les Halles']);
  const route = query('route', { route_id: 'G' }).route;
  assert.equal(route.route_long_name, 'V3 Aller <> Retour');
  assert.equal(route.route_display_name, 'Avara - Gymnase Vallée aux Renards');
  assert.equal(query('trip', { trip_id: 'OUT' }).trip.trip_display_headsign, 'Avara - Gymnase Vallée aux Renards');
});

test('missing final names stay explicitly unknown; no mission or previous stop is substituted', async t => {
  const { query, database } = await setup(t);
  const db = new DatabaseSync(database);
  db.exec("INSERT INTO stops(stop_id, stop_name) VALUES('UNKNOWN', ' '); UPDATE stop_times SET stop_id='UNKNOWN' WHERE trip_id='UNKNOWN' AND stop_sequence=19");
  db.close();
  const trip = query('trip', { trip_id: 'UNKNOWN' }).trip;
  assert.equal(trip.trip_headsign, 'EAST'); assert.equal(trip.trip_display_headsign, '');
  assert.deepEqual(query('directions', { route_id: 'R' }).items[1].display_terminus_names, ['Châtelet - Les Halles']);
});

test('other networks retain the old wire contract and do not perform IDFM queries', async t => {
  const raw = [{ trip_id: 'T', trip_headsign: 'EADO' }];
  assert.equal(enrichTripDisplayHeadsigns({ prepare() { throw new Error('must not query'); } }, 'STAR', raw), raw);
  const { query } = await setup(t, 'STAR');
  const trip = query('trip', { trip_id: 'SCAL' }).trip;
  assert.equal(trip.trip_headsign, 'SCAL'); assert.equal('trip_display_headsign' in trip, false);
  assert.ok(query('directions', { route_id: 'R' }).items.every(row => !('display_terminus_names' in row)));
});

test('terminal lookup uses the trip/sequence index and trip enrichment is paged/bounded', async t => {
  const { database } = await setup(t);
  const db = new DatabaseSync(database, { readOnly: true });
  t.after(() => db.close()); registerIDFMDestinationFunction(db);
  const plan = db.prepare(`EXPLAIN QUERY PLAN SELECT ${IDFM_DISPLAY_HEADSIGN_SQL} FROM trips t JOIN routes r ON r.route_id=t.route_id WHERE t.trip_id=?`).all('SCAL');
  assert.ok(plan.some(row => /SEARCH st USING INDEX .*\(trip_id=\?\)/.test(row.detail)), JSON.stringify(plan));
  assert.ok(!plan.some(row => /SCAN st\b/.test(row.detail)), JSON.stringify(plan));
  const rows = Array.from({ length: 1000 }, () => ({ trip_id: 'SCAL', trip_headsign: 'SCAL' }));
  const output = enrichTripDisplayHeadsigns(db, 'IDFM', rows);
  assert.equal(output.length, 1000); assert.ok(output.every(row => row.trip_display_headsign === 'Robinson'));
  assert.ok(rows.every(row => !('trip_display_headsign' in row)), 'input rows remain untouched');
  assert.throws(() => enrichTripDisplayHeadsigns(db, 'IDFM', Array(10001).fill(rows[0])), RangeError);
});

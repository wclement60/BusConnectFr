import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, mkdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { enrichRouteDisplayNames } from '../src/route-display-names.mjs';
import { queryApi } from '../src/api.mjs';
import { immutableQueryKey, RESPONSE_CACHE_NAMESPACE } from '../src/immutable-cache.mjs';

async function fixture(t, { networkId = 'IDFM', version = 'a'.repeat(64), destination = 'La Défense' } = {}) {
  const dataDir = await mkdtemp(path.join(tmpdir(), 'gtfs-route-names-'));
  await mkdir(path.join(dataDir, 'versions'));
  const file = path.join(dataDir, 'versions', `${version}.sqlite`);
  const manifest = { schemaVersion: 1, networkId, version, generatedAt: '2026-10-08T00:00:00Z' };
  await writeFile(path.join(dataDir, 'versions', `${version}.json`), JSON.stringify(manifest));
  const db = new DatabaseSync(file);
  db.exec(`CREATE TABLE routes(route_id TEXT PRIMARY KEY,agency_id TEXT,route_short_name TEXT,route_long_name TEXT,route_type INTEGER);
    CREATE TABLE trips(trip_id TEXT PRIMARY KEY,route_id TEXT,trip_headsign TEXT,direction_id INTEGER);
    CREATE INDEX trips_route_service ON trips(route_id);
    CREATE TABLE stops(stop_id TEXT PRIMARY KEY,stop_name TEXT);
    CREATE TABLE stop_times(trip_id TEXT,stop_id TEXT,stop_sequence INTEGER);
    CREATE UNIQUE INDEX stop_times_identity ON stop_times(trip_id,stop_sequence);`);
  const addRoute = (id, short, long, type = 3) => db.prepare('INSERT INTO routes VALUES(?,?,?,?,?)').run(id, 'agency', short, long, type);
  db.prepare('INSERT INTO stops VALUES(?,?)').run('COMMON', 'Common');
  let sequence = 0;
  const addTrip = (route, headsign, last, direction = 0) => {
    const id = `TRIP${++sequence}`, stop = `STOP${sequence}`;
    db.prepare('INSERT INTO trips VALUES(?,?,?,?)').run(id, route, headsign, direction);
    db.prepare('INSERT INTO stops VALUES(?,?)').run(stop, last);
    db.prepare('INSERT INTO stop_times VALUES(?,?,?)').run(id, 'COMMON', 0);
    db.prepare('INSERT INTO stop_times VALUES(?,?,?)').run(id, stop, 42);
    return id;
  };
  addRoute('M', '1', '1', 1);
  addTrip('M', 'Château de Vincennes', 'Different physical name');
  addTrip('M', destination, 'Other physical name', 1);
  addTrip('M', `  ${destination}  `, 'Duplicate physical name', 1);
  addRoute('R', 'A', 'A', 2);
  for (let i = 0; i < 6; i++) addTrip('R', `MISSION${i}`, `Branch ${i}`, i % 2);
  addTrip('R', 'SECOND_MISSION', 'Branch 0');
  addRoute('X', 'H', 'H', 101); addTrip('X', 'ZEKU', 'Pontoise');
  addRoute('B', '35', '35'); addTrip('B', "Mairie d'Aubervilliers", 'André Karman'); addTrip('B', 'Gare du Nord', 'Gare du Nord', 1);
  addRoute('E', 'Z', 'Z'); addTrip('E', 'Z', 'Real terminal');
  addRoute('F', '7', null); addTrip('F', '  ', 'Last nonblank stop');
  addRoute('N', '8', '8'); addTrip('N', '9999', 'Numeric headsign replacement');
  addRoute('NULLSHORT', null, null); addTrip('NULLSHORT', 'Town centre', 'Physical end');
  addRoute('EMPTY', '0', '0'); addTrip('EMPTY', null, ' ');
  addRoute('VALID', '2', 'Existing useful name'); addTrip('VALID', 'Must not replace long name', 'End');
  t.after(async () => { db.close(); await rm(dataDir, { recursive: true, force: true }); });
  const query = (resource, params = {}) => queryApi({ dataDir, networkId }, `/v1/networks/${networkId}/${resource}?${new URLSearchParams({ ...params, version })}`);
  return { dataDir, db, query, manifest, addRoute };
}

test('IDFM route display names keep raw metadata, textual headsigns and every railway destination', async t => {
  const { query, db } = await fixture(t);
  const rows = query('routes').items;
  const byId = new Map(rows.map(row => [row.route_id, row]));
  assert.equal(byId.get('M').route_display_name, 'Château de Vincennes ↔ La Défense');
  assert.equal(byId.get('M').route_long_name, '1');
  assert.equal(byId.get('M').route_short_name, '1');
  assert.equal(byId.get('M').agency_id, 'agency');
  assert.equal(byId.get('B').route_display_name, "Gare du Nord ↔ Mairie d'Aubervilliers");
  assert.equal(byId.get('R').route_display_name, 'Branch 0 / Branch 1 / Branch 2 / Branch 3 / Branch 4 / Branch 5');
  assert.equal(byId.get('R').route_display_name.includes('MISSION'), false);
  assert.equal(byId.get('X').route_display_name, 'Pontoise');
  assert.equal(byId.get('E').route_display_name, 'Real terminal');
  assert.equal(byId.get('F').route_display_name, 'Last nonblank stop');
  assert.equal(byId.get('N').route_display_name, 'Numeric headsign replacement');
  assert.equal(byId.get('NULLSHORT').route_display_name, 'Town centre');
  assert.equal(byId.get('EMPTY').route_display_name, undefined, 'never invent an unavailable destination');
  assert.equal(byId.get('VALID').route_display_name, undefined);
  assert.equal(byId.get('VALID').route_long_name, 'Existing useful name');
  assert.equal(db.prepare('SELECT route_long_name FROM routes WHERE route_id=?').get('M').route_long_name, '1');
});

test('the four route APIs expose consistent enrichment after pagination, including duplicate batch associations', async t => {
  const { query } = await fixture(t);
  const route = query('route', { route_id: 'M' }).route;
  assert.equal(route.route_display_name, 'Château de Vincennes ↔ La Défense');
  const all = query('stop-routes', { stop_id: 'COMMON' });
  assert.deepEqual(all.items.find(row => row.route_id === 'M'), route);
  const first = query('routes', { limit: 1 });
  assert.equal(first.items.length, 1); assert.equal(first.hasMore, true);
  const second = query('routes', { limit: 1, offset: 1 });
  assert.notEqual(first.items[0].route_id, second.items[0].route_id);
  const batch = queryApi({ dataDir: (await fixture(t)).dataDir, networkId: 'IDFM' },
    `/v1/networks/IDFM/stop-routes-batch?stop_id=COMMON&stop_id=STOP1&limit=1000&version=${'a'.repeat(64)}`);
  for (const stop of batch.items) assert.deepEqual(stop.routes.find(row => row.route_id === 'M'), route);
  const page = query('stop-routes-batch', { stop_id: 'COMMON', limit: 1 });
  assert.equal(page.items[0].routes.length, 1); assert.equal(page.hasMore, true);
  const next = query('stop-routes-batch', { stop_id: 'COMMON', limit: 1, offset: 1 });
  assert.notEqual(page.items[0].routes[0].route_id, next.items[0].routes[0].route_id);
});

test('a maximum-size catalogue page enriches 1000 rows and excludes the hasMore sentinel', async t => {
  const { addRoute, query } = await fixture(t);
  for (let i = 0; i < 1001; i++) addRoute(`A${String(i).padStart(4, '0')}`, String(i), String(i));
  const page = query('routes', { limit: 1000 });
  assert.equal(page.items.length, 1000); assert.equal(page.hasMore, true);
  assert.equal(page.items.at(-1).route_id, 'A0999');
  assert.equal(query('routes', { limit: 1000, offset: 1000 }).items[0].route_id, 'A1000');
});

test('other networks and useful long names never invoke IDFM name derivation', async t => {
  const raw = [{ route_id: 'M', route_short_name: '1', route_long_name: '1' }];
  const forbidden = { prepare() { throw new Error('must not query'); } };
  assert.equal(enrichRouteDisplayNames(forbidden, 'STAR', raw), raw);
  const useful = [{ ...raw[0], route_long_name: 'Town centre – Station' }];
  assert.equal(enrichRouteDisplayNames(forbidden, 'IDFM', useful), useful);
  const { query } = await fixture(t, { networkId: 'STAR' });
  assert.equal(query('route', { route_id: 'M' }).route.route_display_name, undefined);
});

test('changed snapshots use current destinations and a new response namespace', async t => {
  const first = await fixture(t);
  const next = await fixture(t, { version: 'b'.repeat(64), destination: 'Updated terminal' });
  assert.equal(first.query('route', { route_id: 'M' }).route.route_display_name, 'Château de Vincennes ↔ La Défense');
  assert.equal(next.query('route', { route_id: 'M' }).route.route_display_name, 'Château de Vincennes ↔ Updated terminal');
  assert.equal(RESPONSE_CACHE_NAMESPACE, 'busconnect-gtfs-response-v5');
  const snapshot = { bytes: 1234, sha256: 'c'.repeat(64) };
  assert.notEqual(immutableQueryKey('/v1/networks/IDFM/routes', { ...first.manifest, snapshot }),
    immutableQueryKey('/v1/networks/IDFM/routes', { ...next.manifest, snapshot }));
});

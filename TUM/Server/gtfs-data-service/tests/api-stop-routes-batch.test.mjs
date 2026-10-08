import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { importGtfs } from '../src/importer.mjs';
import { queryApi } from '../src/api.mjs';

async function setup(t, routeCount = 2) {
  const dir = await mkdtemp(path.join(os.tmpdir(), 'gtfs-batch-api-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const options = { dataDir: path.join(dir, 'data'), networkId: 'MULTI' };
  const zipPath = path.join(dir, 'feed.zip');
  const routeIds = Array.from({ length: routeCount }, (_, i) => `R${String(i).padStart(5, '0')}`);
  const files = {
    'agency.txt': 'agency_id,agency_name,agency_url,agency_timezone\nA,Agency A,https://a.example,Europe/Paris\nB,Agency B,https://b.example,Europe/Paris\n',
    'routes.txt': 'route_id,agency_id,route_short_name,route_type\n' + routeIds.map((id, i) => `${id},${i % 2 ? 'B' : 'A'},1,3\n`).join(''),
    'stops.txt': 'stop_id,stop_name,stop_lat,stop_lon,location_type\n.,First,48,-2,0\n..,Second,49,-1,0\nA/+%?é,Special,50,0,0\nEMPTY,Unused,47,-3,0\nNOCOORDS,No coordinates,,,1\n',
    'trips.txt': 'route_id,service_id,trip_id,direction_id\n' + routeIds.map((id, i) => `${id},WK,T${i},0\n`).join(''),
    'calendar.txt': 'service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date\nWK,1,1,1,1,1,1,1,20261001,20261031\n',
    'stop_times.txt': 'trip_id,arrival_time,departure_time,stop_id,stop_sequence\n' + routeIds.map((_, i) =>
      `T${i},09:00:00,09:00:00,.,0\nT${i},09:01:00,09:01:00,..,1\nT${i},09:02:00,09:02:00,A/+%?é,2\nT${i},09:03:00,09:03:00,.,3\n`).join(''),
  };
  const publish = async () => {
    execFileSync('python3', ['-c', 'import json,sys,zipfile\nwith zipfile.ZipFile(sys.argv[1],"w",zipfile.ZIP_DEFLATED) as z:\n for name,body in json.load(sys.stdin).items(): z.writestr(name,body)', zipPath], { input: JSON.stringify(files) });
    return importGtfs({ zipPath, ...options });
  };
  const manifest = await publish();
  const query = (ids, extra = {}) => {
    const params = new URLSearchParams({ version: manifest.version, ...extra });
    for (const id of ids) params.append('stop_id', id);
    return queryApi(options, `/v1/networks/MULTI/stop-routes-batch?${params}`);
  };
  return { options, manifest, query, files, publish };
}

test('batch keeps exact identifiers, empty groups, duplicate visits and same-number agencies', async t => {
  const { query, manifest } = await setup(t);
  const result = query(['A/+%?é', '.', '..', 'EMPTY', '.']);
  assert.equal(result.version, manifest.version);
  assert.equal(result.networkId, 'MULTI');
  assert.equal(result.hasMore, false);
  assert.deepEqual(result.items.map(row => row.stop_id), ['.', '..', 'A/+%?é', 'EMPTY']);
  assert.deepEqual(result.items.at(-1).routes, []);
  for (const item of result.items.slice(0, -1)) {
    assert.deepEqual(item.routes.map(row => [row.route_id, row.agency_id, row.route_short_name]),
      [['R00000', 'A', '1'], ['R00001', 'B', '1']]);
    assert.equal(item.routes.some(row => Object.hasOwn(row, 'stop_id')), false);
  }
});

test('batch pages associations rather than stops and returns empty groups until their page', async t => {
  const { query } = await setup(t);
  const pages = [0, 2, 4].map(offset => query(['.', '..', 'A/+%?é', 'EMPTY'], { limit: 2, offset }));
  assert.deepEqual(pages.map(page => page.hasMore), [true, true, false]);
  assert.equal(pages.every(page => page.items.length === 4), true);
  assert.deepEqual(pages[0].items.find(row => row.stop_id === '..').routes, []);
  assert.deepEqual(pages.flatMap(page => page.items.flatMap(group => group.routes.map(route => [group.stop_id, route.route_id]))),
    [['.', 'R00000'], ['.', 'R00001'], ['..', 'R00000'], ['..', 'R00001'], ['A/+%?é', 'R00000'], ['A/+%?é', 'R00001']]);
  const empty = query(['EMPTY']);
  assert.equal(empty.hasMore, false);
  assert.deepEqual(empty.items, [{ stop_id: 'EMPTY', routes: [] }]);
});

test('large hub is bounded to the requested route page without silent truncation', async t => {
  const { query } = await setup(t, 1005);
  const first = query(['.'], { limit: 1000 });
  assert.equal(first.items[0].routes.length, 1000);
  assert.equal(first.hasMore, true);
  const second = query(['.'], { limit: 1000, offset: 1000 });
  assert.equal(second.items[0].routes.length, 5);
  assert.equal(second.hasMore, false);
  assert.equal(new Set([...first.items[0].routes, ...second.items[0].routes].map(row => row.route_id)).size, 1005);
});

test('batch rejects malformed, oversized and missing identifiers before returning a partial result', async t => {
  const { query } = await setup(t);
  for (const ids of [[], [''], ['x'.repeat(1025)], Array(101).fill('.')]) {
    assert.throws(() => query(ids), error => error.status === 400);
  }
  for (const extra of [{ limit: 0 }, { limit: 1001 }, { offset: -1 }]) {
    assert.throws(() => query(['.'], extra), error => error.status === 400);
  }
  assert.throws(() => query(['.', 'UNKNOWN']), error => error.status === 404);
  assert.throws(() => query(['.'], { version: 'f'.repeat(64) }), error => error.status === 404);
});

test('batch remains pinned when a new feed changes route identities', async t => {
  const { query, files, publish, manifest } = await setup(t);
  const old = query(['.']);
  files['routes.txt'] = files['routes.txt'].replaceAll('R00001', 'RNEW');
  files['trips.txt'] = files['trips.txt'].replaceAll('R00001', 'RNEW');
  const current = await publish();
  assert.notEqual(current.version, manifest.version);
  assert.deepEqual(query(['.']), old);
  assert.deepEqual(query(['.'], { version: current.version }).items[0].routes.map(row => row.route_id), ['R00000', 'RNEW']);
});

test('stop bounds preserve the catalogue centre without sending every stop and handle empty coordinates', async t => {
  const { options, manifest, files, publish } = await setup(t);
  const bounds = queryApi(options, `/v1/networks/MULTI/stop-bounds?version=${manifest.version}`);
  assert.deepEqual(bounds, { networkId: 'MULTI', version: manifest.version, generatedAt: manifest.generatedAt,
    count: 4, minLat: 47, maxLat: 50, minLon: -3, maxLon: 0, centerLat: 48.5, centerLon: -1.5 });
  files['stops.txt'] = 'stop_id,stop_name,stop_lat,stop_lon,location_type\n.,First,,,1\n..,Second,,,1\nA/+%?é,Special,,,1\nEMPTY,Unused,,,1\n';
  const current = await publish();
  const empty = queryApi(options, `/v1/networks/MULTI/stop-bounds?version=${current.version}`);
  assert.equal(empty.count, 0);
  for (const name of ['minLat', 'maxLat', 'minLon', 'maxLon', 'centerLat', 'centerLon']) assert.equal(empty[name], null);
  assert.deepEqual(queryApi(options, `/v1/networks/MULTI/stop-bounds?version=${manifest.version}`), bounds);
});

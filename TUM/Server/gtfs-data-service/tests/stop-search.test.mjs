import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { importGtfs } from '../src/importer.mjs';
import { queryApi } from '../src/api.mjs';

async function setup(t) {
  const directory = await mkdtemp(path.join(os.tmpdir(), 'gtfs-stop-search-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  const zipPath = path.join(directory, 'source.zip');
  const options = { dataDir: path.join(directory, 'data'), networkId: 'STAR' };
  const stops = [
    ['raw:/é?x=%25', 'École', 'Saint-Grégoire', 'A_%', '48', '-1', '0'],
    ['A-prefix', 'École Sud', 'Rennes', 'B', '48.1', '-1.1', '0'],
    ['station', 'École station', 'Rennes', 'ST', '48.2', '-1.2', '1'],
    ['unlocated', 'École invisible', 'Rennes', 'U', '', '', '0'],
    ['german', 'Straße', 'Town', '', '48', '-1', '0'],
    ['ligature', 'ﬀ', 'Town', '', '48', '-1', '0'],
    ['fullwidth', 'ＡＢ', 'Town', '', '48', '-1', '0'],
    ['apostrophe', "L’Hôpital", 'Cesson-Sévigné', '', '48', '-1', '0'],
    ['short', 'C', 'Town', '', '48', '-1', '0'],
    ...Array.from({ length: 205 }, (_, i) => [`B${String(i).padStart(3, '0')}`, `Broad ${String(i).padStart(3, '0')}`, 'Town', '', '48', '-1', '0']),
  ];
  const files = {
    'agency.txt': 'agency_id,agency_name,agency_url,agency_timezone\nA,Agency,https://a.example,Europe/Paris\n',
    'routes.txt': 'route_id,agency_id,route_type\nR,A,3\n',
    'stops.txt': 'stop_id,stop_name,stop_desc,stop_code,stop_lat,stop_lon,location_type\n' + stops.map(row => row.join(',')).join('\n') + '\n',
    'trips.txt': 'route_id,service_id,trip_id\nR,D,T\n',
    'stop_times.txt': 'trip_id,arrival_time,departure_time,stop_id,stop_sequence\nT,08:00:00,08:00:00,A-prefix,0\n',
    'calendar_dates.txt': 'service_id,date,exception_type\nD,20261005,1\n',
  };
  execFileSync('python3', ['-c', 'import json,sys,zipfile\nwith zipfile.ZipFile(sys.argv[1],"w",zipfile.ZIP_DEFLATED) as z:\n for name,body in json.load(sys.stdin).items(): z.writestr(name,body)', zipPath], { input: JSON.stringify(files) });
  const manifest = await importGtfs({ zipPath, ...options });
  const query = parameters => queryApi(options, `/v1/networks/STAR/stop-search?${new URLSearchParams({ version: manifest.version, ...parameters })}`);
  return { query, options, manifest };
}

test('map suggestions preserve accent-insensitive multiword name/code/city matching and exact IDs', async t => {
  const { query } = await setup(t);
  const result = query({ query: 'ECOLE gregoire' });
  assert.deepEqual(result.items.map(row => row.stop_id), ['raw:/é?x=%25']);
  assert.equal(result.items[0].stop_desc, 'Saint-Grégoire');
  assert.equal(result.items[0].stop_code, 'A_%');
  assert.deepEqual(query({ query: 'gregoire École' }).items, result.items);
  assert.deepEqual(query({ query: 'Saint-Grégoire' }).items, result.items);
  assert.deepEqual(query({ query: 'A_%' }).items, result.items); // Literal, not SQL wildcard.
  assert.deepEqual(query({ query: 'hopital sevigne' }).items.map(row => row.stop_id), ['apostrophe']);
  assert.ok(query({ query: 'C' }).items.some(row => row.stop_id === 'short'));
  assert.deepEqual(query({ query: 'ecole' }).items.map(row => row.stop_id), ['raw:/é?x=%25', 'A-prefix', 'station']);
  assert.equal(result.items.some(row => 'search_rank' in row), false);
});

test('itinerary suggestions match a name phrase only and keep usable platforms', async t => {
  const { query } = await setup(t);
  assert.deepEqual(query({ query: 'ÉCOLE', mode: 'name' }).items.map(row => row.stop_id), ['raw:/é?x=%25', 'A-prefix']);
  assert.deepEqual(query({ query: 'gregoire', mode: 'name' }).items, []);
  assert.deepEqual(query({ query: 'ecole rennes', mode: 'name' }).items, []);
  assert.deepEqual(query({ query: 'STRASSE', mode: 'name' }).items.map(row => row.stop_id), ['german']);
  assert.deepEqual(query({ query: 'ff', mode: 'name' }).items.map(row => row.stop_id), ['ligature']);
  assert.deepEqual(query({ query: 'AB', mode: 'name' }).items, []); // Width was not folded by the Swift field.
});

test('suggestion pages are bounded, stable, and never masquerade as a full catalogue', async t => {
  const { query, manifest } = await setup(t);
  const first = query({ query: 'Broad', limit: '200' });
  const rest = query({ query: 'Broad', limit: '200', offset: '200' });
  assert.equal(first.version, manifest.version);
  assert.equal(first.items.length, 200);
  assert.equal(first.hasMore, true);
  assert.equal(rest.items.length, 5);
  assert.equal(rest.hasMore, false);
  assert.equal(new Set([...first.items, ...rest.items].map(row => row.stop_id)).size, 205);
  assert.deepEqual(query({ query: 'nevermatch' }).items, []);
  for (const parameters of [{}, { query: ' ' }, { query: 'x'.repeat(257) }, { query: 'x', mode: 'other' },
    { query: 'x', limit: '201' }, { query: 'x', limit: '0' }]) {
    assert.throws(() => query(parameters), error => error.status === 400);
  }
});

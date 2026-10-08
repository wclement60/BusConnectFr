import assert from 'node:assert/strict';
import test from 'node:test';
import { IDFM_TRAFFIC_ALERTS_URL, IDFMTrafficError, normalizeIDFMTrafficAlerts, loadIDFMTrafficAlerts, idfmSingleBusNumber } from '../functions/_shared/idfmTrafficAlerts.ts';

const NOW = Date.parse('2026-10-08T01:18:00Z');
const iso = offset => new Date(NOW + offset).toISOString();
const routes = [
  { routeId: 'IDFM:C01420', shortName: 'N12', routeType: 3, agencyId: 'IDFM:Operator_100' },
  { routeId: 'IDFM:C01421', shortName: 'N13', routeType: 3, agencyId: 'IDFM:Operator_100' },
  { routeId: 'IDFM:C01371', shortName: '1', routeType: 1, agencyId: 'IDFM:Operator_100' },
  { routeId: 'IDFM:C01729', shortName: 'B', routeType: 2, agencyId: 'IDFM:Operator_200' },
];
const alert = (changes = {}) => ({ id: 'public-alert', title: 'Information trafic', description: '<p>Un arrêt est reporté.</p>',
  activePeriods: [{ start: iso(-60000), end: iso(60000) }], informedEntities: [{ routeId: 'IDFM:C01420' }], ...changes });
const envelope = (alerts = [alert()], changes = {}) => ({ source: 'idfm-gtfs-alerts', fetchedAt: iso(-1000),
  expiresAt: iso(119000), feedTimestamp: iso(-5000), alerts, ...changes });
const normalize = (value, catalogue = routes, now = NOW) => normalizeIDFMTrafficAlerts(value, catalogue, now);

test('exact IDFM route selectors target supplied catalogue identities, never another line with same label', () => {
 const body = envelope([alert({ informedEntities: [{ routeId: 'IDFM:C01371' }, { routeId: 'IDFM:C99999' }, { routeId: 'C01371' }] })]);
 const result = normalize(body, [...routes, { routeId: 'OTHER:C01371', shortName: '1', routeType: 1 }]);
 assert.deepEqual(result.disruptions[0].routeIds, ['IDFM:C01371']);
 assert.deepEqual(result.disruptions[0].lineNumbers, ['1']);
 assert.equal(result.disruptions[0].externalId, 'public-alert');
 assert.equal(result.expiresAt, body.expiresAt);
});

test('line plus stop/trip/direction scope keeps the precise message without widening to other routes', () => {
 const item = normalize(envelope([alert({ description: 'Seul Hôtel de Ville est concerné vers La Défense.', informedEntities: [
  { routeId: 'IDFM:C01371', stopId: 'IDFM:22091', directionId: 1, agencyId: 'IDFM:Operator_100', routeType: 1,
    tripId: 'IDFM:RATP:COU_RATP_01DIADELAIDE_2026_Vinc02Vinc01-2' },
 ] })])).disruptions[0];
 assert.deepEqual(item.routeIds, ['IDFM:C01371']); assert.equal(item.message, 'Seul Hôtel de Ville est concerné vers La Défense.');
});

test('stop/agency/trip-only selectors never infer a line or target every agency route', () => {
 for (const selector of [{ stopId: 'IDFM:22091' }, { agencyId: 'IDFM:Operator_100' }, { tripId: 'IDFM:RATP:trip' }, { routeType: 1 }]) {
  assert.deepEqual(normalize(envelope([alert({ informedEntities: [selector] })])).disruptions, []);
 }
});

test('malformed or contradictory selector restrictions cannot be discarded to widen its audience', () => {
 for (const changes of [{ stopId: 'bad' }, { tripId: 'bad' }, { agencyId: 'bad' }, { agencyId: 'IDFM:Operator_200' },
  { routeType: 1 }, { routeType: '3' }, { directionId: 2 }, { directionId: null }, { unknownScope: 'restricted' }]) {
  assert.deepEqual(normalize(envelope([alert({ informedEntities: [{ routeId: 'IDFM:C01420', ...changes }] })])).disruptions, []);
 }
 const missingMode = routes.map(({ routeType, agencyId, ...rest }) => rest);
 assert.deepEqual(normalize(envelope([alert({ informedEntities: [{ routeId: 'IDFM:C01420', routeType: 3 }] })]), missingMode).disruptions, []);
 assert.deepEqual(normalize(envelope([alert({ informedEntities: [{ routeId: 'IDFM:C01420', agencyId: 'IDFM:Operator_100' }] })]), missingMode).disruptions, []);
});

test('unambiguous Bus N12 producer heading narrows broad supplied selectors like iOS', () => {
 const entities = routes.map(route => ({ routeId: route.routeId }));
 for (const title of ['Bus N12 : Travaux - Arrêt(s) non desservi(s)', 'Bus N12 - Travaux à venir', 'Bus n12 — Arrêt reporté']) {
  const items = normalize(envelope([alert({ title, informedEntities: entities })])).disruptions;
  assert.deepEqual(items[0].routeIds, ['IDFM:C01420']);
 }
 assert.deepEqual(normalize(envelope([alert({ title: 'Bus N12 : Travaux', informedEntities: [{ routeId: 'IDFM:C01421' }] })])).disruptions, []);
});

test('general or multi-line headings never create a single-bus restriction', () => {
 for (const title of ['N12 travaux', 'Bus N12 / N13 : Travaux', 'Bus N12 - N13', 'Bus N12 : travaux. Bus N13 : travaux', 'RER B : travaux']) {
  assert.equal(idfmSingleBusNumber(title), undefined);
 }
 const entities = [{ routeId: 'IDFM:C01420' }, { routeId: 'IDFM:C01421' }];
 assert.deepEqual(normalize(envelope([alert({ title: 'Bus N12 / N13 : Travaux', informedEntities: entities })])).disruptions[0].routeIds, ['IDFM:C01420', 'IDFM:C01421']);
});

test('duplicate selectors deduplicate while ambiguous catalogue identities are excluded', () => {
 const result = normalize(envelope([alert({ informedEntities: [{ routeId: 'IDFM:C01420' }, { routeId: 'IDFM:C01420', stopId: 'IDFM:1' }] })]));
 assert.deepEqual(result.disruptions[0].routeIds, ['IDFM:C01420']);
 assert.deepEqual(normalize(envelope(), [...routes, routes[0]]).disruptions, []);
});

test('active and forthcoming publications remain eligible, expired intervals are exclusive', () => {
 const active = normalize(envelope()).disruptions[0]; assert.equal(active.start, iso(-60000)); assert.equal(active.end, iso(60000));
 const future = normalize(envelope([alert({ activePeriods: [{ start: iso(3600000), end: iso(7200000) }] })])).disruptions[0];
 assert.equal(future.start, iso(3600000));
 assert.deepEqual(normalize(envelope([alert({ activePeriods: [{ start: iso(-10000), end: iso(0) }] })])).disruptions, []);
 assert.equal(normalize(envelope([alert({ activePeriods: [{ start: iso(0), end: iso(1000) }] })])).disruptions.length, 1);
});

test('multiple application periods never become one continuous date range or new notification identities', () => {
 const periods = [{ start: iso(-60000), end: iso(-1000) }, { start: iso(3600000), end: iso(7200000) }];
 const item = normalize(envelope([alert({ activePeriods: periods })])).disruptions[0];
 assert.equal(item.start, ''); assert.equal(item.end, ''); assert.equal(item.externalId, 'public-alert');
 const refreshed = normalize(envelope([alert({ activePeriods: periods.slice(1) })])).disruptions[0];
 assert.equal(refreshed.externalId, item.externalId, 'proxy pruning ended periods does not manufacture another publication');
 assert.equal(normalize(envelope([alert({ activePeriods: periods })]), routes, NOW + 1).disruptions.length, 1, 'future publication remains eligible during a gap');
});

test('explicitly unbounded intervals remain supported without inventing start or end dates', () => {
 for (const periods of [[], [{}], [{ start: iso(-10000) }], [{ end: iso(10000) }]]) {
  const [item] = normalize(envelope([alert({ activePeriods: periods })])).disruptions;
  assert.ok(item); assert.equal(item.start, periods[0]?.start ?? ''); assert.equal(item.end, periods[0]?.end ?? '');
 }
});

test('invalid application periods fail the snapshot and never turn into an all-time alert', () => {
 for (const period of [{ start: 'bad' }, { start: null }, { end: '2026-02-30T01:00:00Z' },
  { start: iso(5000), end: iso(5000) }, { start: iso(5000), end: iso(0) }, { unknown: true }]) {
  assert.throws(() => normalize(envelope([alert({ activePeriods: [period] })])), IDFMTrafficError);
 }
});

test('HTML and numeric entities become plain text while supplied cause selects the label', () => {
 const item = normalize(envelope([alert({ title: '<p>Travaux &#201;v&#233;nement</p>',
  description: 'Arr&#234;t &amp; travaux<br/>d&#233;viation &apos;ligne&apos; &#x1F68D;', cause: 10 })])).disruptions[0];
 assert.equal(item.title, 'Travaux Événement'); assert.equal(item.message, "Arrêt & travaux déviation 'ligne' 🚍"); assert.equal(item.typeLabel, 'Travaux');
 assert.equal(normalize(envelope()).disruptions[0].typeLabel, 'Information trafic');
});

test('stale/future timestamps, wrong source, expired snapshots and excessive cache validity fail closed', () => {
 for (const change of [{ source: 'other' }, { feedTimestamp: iso(-600000) }, { feedTimestamp: iso(1001) },
  { fetchedAt: iso(1001) }, { expiresAt: iso(0) }, { expiresAt: iso(120000) },
  { feedTimestamp: iso(-599000), expiresAt: iso(2000) }, { fetchedAt: 'not a date' }]) {
  assert.throws(() => normalize(envelope(undefined, change)), IDFMTrafficError);
 }
});

test('duplicate alert IDs and malformed or excessive collections reject incomplete snapshots', () => {
 for (const value of [envelope([alert(), alert()]), envelope(Array.from({ length: 10001 }, (_, i) => alert({ id: String(i) }))),
  envelope([alert({ id: '' })]), envelope([alert({ id: 'nul\u0000id' })]), envelope([alert({ id: 'a'.repeat(513) })]), envelope([alert({ title: 'a'.repeat(16001) })]),
  envelope([alert({ informedEntities: [] })]), envelope([alert({ informedEntities: Array.from({ length: 10001 }, () => ({ routeId: 'IDFM:C01420' })) })]),
  envelope([alert({ activePeriods: Array.from({ length: 1001 }, () => ({})) })])]) assert.throws(() => normalize(value), IDFMTrafficError);
});

test('loader uses fixed public HTTPS GET without credentials or redirects', async () => {
 const calls = [];
 const result = await loadIDFMTrafficAlerts(routes, { now: () => NOW, fetcher: async (url, options) => {
  calls.push({ url, options }); return Response.json(envelope());
 } });
 assert.equal(calls.length, 1); assert.equal(calls[0].url, IDFM_TRAFFIC_ALERTS_URL);
 assert.equal(new URL(calls[0].url).search, ''); assert.equal(calls[0].options.method, 'GET');
 assert.equal(calls[0].options.redirect, 'error'); assert.deepEqual(calls[0].options.headers, { Accept: 'application/json' });
 assert.ok(calls[0].options.signal instanceof AbortSignal); assert.equal(result.disruptions.length, 1);
});

test('HTTP errors, redirects, bad JSON, invalid UTF8 and oversized bodies never provide stale or partial results', async () => {
 for (const response of [() => new Response('offline', { status: 503 }), () => new Response(null, { status: 307, headers: { Location: 'https://other.invalid' } }),
  () => new Response('{'), () => new Response(new Uint8Array([0xff])),
  () => new Response('x', { headers: { 'Content-Length': String(4 * 1024 * 1024 + 1) } }),
  () => new Response(' '.repeat(4 * 1024 * 1024 + 1))]) {
  await assert.rejects(loadIDFMTrafficAlerts(routes, { now: () => NOW, fetcher: async () => response() }), IDFMTrafficError);
 }
 await assert.rejects(loadIDFMTrafficAlerts(routes, { now: () => NOW, fetcher: async () => { throw Error('private error'); } }), error => error.message === 'IDFM traffic alerts unavailable');
});

test('freshness is evaluated after download and no earlier successful snapshot is reused on failure', async () => {
 let now = NOW, count = 0;
 const options = { now: () => now, fetcher: async () => { count++; return count === 1 ? Response.json(envelope()) : new Response('offline', { status: 503 }); } };
 assert.equal((await loadIDFMTrafficAlerts(routes, options)).disruptions.length, 1);
 await assert.rejects(loadIDFMTrafficAlerts(routes, options), IDFMTrafficError);
 await assert.rejects(loadIDFMTrafficAlerts(routes, { now: () => now, fetcher: async () => { now = NOW + 120000; return Response.json(envelope()); } }), IDFMTrafficError);
});


test('baseline seed includes valid unmapped publications so a later mapping does not make them new', () => {
 const body = envelope([
  alert({ id: 'known' }),
  alert({ id: 'unknown', informedEntities: [{ routeId: 'IDFM:C99999' }] }),
  alert({ id: 'stop-only', informedEntities: [{ stopId: 'IDFM:22091' }] }),
  alert({ id: 'expired', activePeriods: [{ end: iso(-1) }] }),
 ]);
 const snapshot = normalize(body);
 assert.deepEqual(snapshot.disruptions.map(row => row.externalId), ['known']);
 assert.deepEqual(snapshot.seedAlerts.map(row => row.external_id), ['known', 'unknown', 'stop-only']);
 assert.deepEqual(snapshot.seedAlerts.map(row => row.line_numbers), [['N12'], [], []]);
 assert.ok(snapshot.seedAlerts.every(row => row.title === 'Information trafic'));
 const later = normalize(body, [...routes, { routeId: 'IDFM:C99999', shortName: '999', routeType: 3 }]);
 assert.ok(later.disruptions.some(row => row.externalId === 'unknown'));
 assert.ok(snapshot.seedAlerts.some(row => row.external_id === 'unknown'));
});

test('unusable oversized display labels do not violate baseline metadata limits', () => {
 const snapshot = normalize(envelope(), [{ routeId: 'IDFM:C01420', shortName: 'x'.repeat(201), routeType: 3 }]);
 assert.deepEqual(snapshot.disruptions, []);
 assert.deepEqual(snapshot.seedAlerts[0].line_numbers, []);
});

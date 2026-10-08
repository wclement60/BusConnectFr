import assert from 'node:assert/strict';
import test from 'node:test';
import { GTFSNotificationResolver, createGTFSNotificationResolver, gtfsDepartureInstant } from '../functions/_shared/gtfsNotificationContext.ts';
import { externalFavoriteCandidates } from '../functions/_shared/gtfsFavoriteCandidates.ts';
const version='a'.repeat(64);
const network={networkId:'NEW',name:'Nouveau réseau',version,timezone:'Europe/Paris'};
function api({managed=['NEW'],networks=[network],tripId='..',time='25:15:00',runs=true,override}={}) {
 const calls=[];
 const fetcher=async(url,init)=>{
  calls.push({url:new URL(url),init});
  const u=new URL(url),endpoint=u.pathname.split('/').at(-1);
  const custom=override?.(u); if(custom) return custom;
  if(endpoint==='networks') return Response.json({schemaVersion:1,managedNetworkIds:managed,networks});
  assert.equal(u.searchParams.get('version'),version);
  const base={networkId:'NEW',version};
  if(endpoint==='manifest') return Response.json({...base,schemaVersion:1,timezone:'Europe/Paris'});
  if(endpoint==='trip') return Response.json({...base,trip:{trip_id:tripId,route_id:'000/+',direction_id:null},stopTimes:[{trip_id:tripId,stop_id:'a/+',stop_sequence:0,departure_time:time,stop_name:'Quai'}, {trip_id:tripId,stop_id:'a/+',stop_sequence:1,departure_time:'26:30:00',stop_name:'Quai retour'}]});
  if(endpoint==='route') return Response.json({...base,route:{route_id:'000/+',route_short_name:'C1'}});
  if(endpoint==='trip-service') return Response.json({...base,tripId,serviceDate:u.searchParams.get('service_date'),runs});
  throw Error(`Unexpected path ${u.pathname}`);
 };
 return {resolver:new GTFSNotificationResolver('https://fixture.invalid',fetcher),calls};
}
test('new registry network, exact IDs and pinned snapshots without SQL',async()=>{
 const {resolver,calls}=api();
 const [first,second]=await Promise.all([resolver.trip('NEW','..'),resolver.trip('NEW','..')]);
 assert.strictEqual(first,second); assert.equal(first.trip.trip_id,'..');assert.equal(first.stopTimes[0].departure_time,'25:15:00');assert.equal(first.stopTimes[0].stop_sequence,0);
 assert.equal(await resolver.runs('NEW','..','2026-10-05'),true);
 assert.equal(calls.filter(c=>c.url.pathname.endsWith('/trip')).length,1);
 assert.ok(calls.every(c=>c.init.redirect==='error'));
 assert.equal(calls.find(c=>c.url.pathname.endsWith('/route')).url.searchParams.get('route_id'),'000/+');
 assert.equal(await resolver.trip('LEGACY','trip'),null);
});
test('registry outage, disabled historical network, mismatched version all fail closed',async()=>{
 for(const options of [{override:u=>u.pathname==='/v1/networks'?new Response('unavailable',{status:503}):null},{networks:[]},{override:u=>u.pathname.endsWith('/trip')?Response.json({networkId:'NEW',version:'b'.repeat(64),trip:{},stopTimes:[]}):null}]) {
  const {resolver}=api(options); await assert.rejects(resolver.trip('NEW','..'),error=>error.status===503);
 }
 const {resolver}=api({override:u=>u.pathname.endsWith('/trip')?Response.json({error:{code:'trip_not_found'}},{status:404}):null});
 await assert.rejects(resolver.trip('NEW','..'),error=>error.code==='trip_not_found');
});
test('service-day validation and >24h times follow GTFS noon minus twelve elapsed hours',()=>{
 assert.equal(new Date(gtfsDepartureInstant('2026-10-05','25:15:00','Europe/Paris')).toISOString(),'2026-10-05T23:15:00.000Z');
 assert.equal(new Date(gtfsDepartureInstant('2026-03-29','03:00:00','Europe/Paris')).toISOString(),'2026-03-29T01:00:00.000Z');
 assert.equal(new Date(gtfsDepartureInstant('2026-10-25','00:00:00','Europe/Paris')).toISOString(),'2026-10-24T23:00:00.000Z');
 assert.throws(()=>gtfsDepartureInstant('2026-02-30','25:15:00','Europe/Paris'));
});
const favorite={id:'f',user_id:'u',network_id:'NEW',trip_id:'..',route_id:'000/+',route_short_name:null,departure_stop_id:'a/+',departure_stop_name:null,arrival_stop_id:'last',direction_id:null,scheduled_departure_time:'25:15:00',alert_preferences:{weekdays:[1]}};
function database(raw=[favorite],tables={}) {
 const calls=[];
 return {calls,async rpc(name,args){calls.push(name);assert.equal(name,'favorite_trip_external_subscriptions_v1');assert.deepEqual(args.p_networks,['NEW']);return {data:args.p_offset===0?raw:[],error:null};},from(table){
  calls.push(table);assert.ok(['cancelled_trips','manual_stop_suppressions','favorite_trip_alert_delivery'].includes(table));
  const q={select(){return this;},eq(){return this;},lte(){return this;},gte(){return this;},order(){return this;},range(){return this;},then(resolve,reject){return Promise.resolve(tables[table]?.error?{error:{message:'offline'}}:{data:tables[table]??[],error:null}).then(resolve,reject);}};return q;
 }};
}
test('favorite yesterday service day, repeated stop selected by raw time, no SQL GTFS reads',async()=>{
 const db=database();const {resolver}=api();
 const result=await externalFavoriteCandidates(db,resolver,new Date('2026-10-05T23:10:00Z'));
 assert.equal(result.favorites.length,1);const f=result.favorites[0];
 assert.equal(f.service_date,'2026-10-05');assert.equal(f.departure_sequence,0);assert.equal(f.scheduled_departure_at,'2026-10-05T23:15:00.000Z');assert.equal(f.route_short_name,'C1');
 assert.equal(result.patterns.values().next().value.length,2);
});
test('manual cancellation, sequenced suppression, delivery receipt and calendar exception block only eligible favorite',async()=>{
 for(const tables of [{cancelled_trips:[{trip_id:'..'}]},{manual_stop_suppressions:[{trip_id:'..',stop_id:'a/+',stop_sequence:0}]},{favorite_trip_alert_delivery:[{user_id:'u',trip_id:'..',departure_stop_id:'a/+',kind:'bus_approaching'}]}]) {
  assert.equal((await externalFavoriteCandidates(database([favorite],tables),api().resolver,new Date('2026-10-05T23:10:00Z'))).favorites.length,0);
 }
 assert.equal((await externalFavoriteCandidates(database([favorite],{manual_stop_suppressions:[{trip_id:'..',stop_id:'a/+',stop_sequence:1}]}),api().resolver,new Date('2026-10-05T23:10:00Z'))).favorites.length,1);
 assert.equal((await externalFavoriteCandidates(database(),api({runs:false}).resolver,new Date('2026-10-05T23:10:00Z'))).favorites.length,0);
 await assert.rejects(externalFavoriteCandidates(database([favorite],{cancelled_trips:{error:true}}),api().resolver,new Date('2026-10-05T23:10:00Z')),/Manual favorite state/);
});
test('ambiguous repeated stop rejected, tomorrow service is checked before midnight',async()=>{
 assert.equal((await externalFavoriteCandidates(database([{...favorite,scheduled_departure_time:null}]),api().resolver,new Date('2026-10-05T23:10:00Z'))).favorites.length,0);
 const next={...favorite,scheduled_departure_time:'00:15:00',alert_preferences:{weekdays:[2]}};
 const result=await externalFavoriteCandidates(database([next]),api({time:'00:15:00'}).resolver,new Date('2026-10-05T21:50:00Z'));
 assert.equal(result.favorites.length,1);assert.equal(result.favorites[0].service_date,'2026-10-06');
});
test('managed API outage never falls back to user-database trip data',async()=>{
 const db=database();await assert.rejects(externalFavoriteCandidates(db,api({override:u=>u.pathname.endsWith('/manifest')?new Response('offline',{status:503}):null}).resolver,new Date('2026-10-05T23:10:00Z')));
 assert.deepEqual(db.calls,['favorite_trip_external_subscriptions_v1']);
});


test('notification registry opts into IDFM static trips while preserving STAR and exact service identity', async () => {
 const { idfmNotificationGTFS, IDFM_TRIP, IDFM_ROUTE, STAR_TRIP, SERVICE_DAY } = await import('./fixtures/idfm-notification-gtfs.mjs');
 const { resolver, calls } = idfmNotificationGTFS();
 const idfm = await resolver.trip('IDFM', IDFM_TRIP);
 assert.equal(idfm.trip.trip_id, IDFM_TRIP); assert.equal(idfm.route.route_id, IDFM_ROUTE);
 assert.equal(idfm.route.route_short_name, '1'); assert.equal(idfm.stopTimes[0].stop_sequence, 0);
 assert.equal(idfm.stopTimes[0].departure_time, '05:30:00');
 assert.equal(await resolver.runs('IDFM', IDFM_TRIP, SERVICE_DAY), true);
 const star = await resolver.trip('STAR', STAR_TRIP);
 assert.equal(star.trip.trip_id, STAR_TRIP); assert.equal(star.route.route_short_name, 'C1');
 assert.equal(calls.filter(url => url.pathname === '/v1/networks').length, 1);
 assert.equal(calls[0].search, '?idfm_static=1');
 assert.equal(await resolver.trip('LEGACY', 'trip'), null);
});

test('managed disabled IDFM and registry outage remain errors rather than unmanaged results', async () => {
 const { idfmNotificationGTFS, IDFM_TRIP } = await import('./fixtures/idfm-notification-gtfs.mjs');
 for (const options of [{ disabled: true }, { offline: true }]) {
  const { resolver, calls } = idfmNotificationGTFS(options);
  await assert.rejects(resolver.trip('IDFM', IDFM_TRIP), error => error.status === 503);
  assert.deepEqual(calls.map(url => url.pathname), ['/v1/networks']);
 }
});

test('notification resolver default and environment factory use direct VPS without requiring redirects', async () => {
 const previousFetch = globalThis.fetch, previousDeno = globalThis.Deno;
 const { idfmNotificationGTFS, IDFM_TRIP } = await import('./fixtures/idfm-notification-gtfs.mjs');
 const source = idfmNotificationGTFS();
 let configured;
 globalThis.Deno = { env: { get: key => key === 'GTFS_SERVICE_URL' ? configured : undefined } };
 globalThis.fetch = source.fetcher;
 try {
  await new GTFSNotificationResolver(undefined, source.fetcher).trip('IDFM', IDFM_TRIP);
  await createGTFSNotificationResolver().trip('IDFM', IDFM_TRIP);
  assert.ok(source.calls.every(url => url.origin === 'https://gtfs.busconnect.fr'));
  configured = 'https://custom.fixture.invalid'; source.calls.length = 0;
  await createGTFSNotificationResolver().trip('IDFM', IDFM_TRIP);
  assert.ok(source.calls.every(url => url.origin === configured));
 } finally { globalThis.fetch = previousFetch; globalThis.Deno = previousDeno; }
});

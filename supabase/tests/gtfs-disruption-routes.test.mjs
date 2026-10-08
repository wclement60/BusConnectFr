import assert from 'node:assert/strict';
import test from 'node:test';
import { readFile } from 'node:fs/promises';
import { stripTypeScriptTypes } from 'node:module';
import { GTFSNotificationResolver } from '../functions/_shared/gtfsNotificationContext.ts';
import { publishedDisruptionRoutes } from '../functions/_shared/gtfsDisruptionRoutes.ts';
const version='a'.repeat(64);
function fixture({disabled=false,offline=false,wrongVersion=false,secondPageFailure=false}={}) {
 const calls=[];
 const fetcher=async(url,options)=> {
  const u=new URL(url); calls.push(u);
  assert.equal(options.redirect,'error'); assert.equal(options.headers.Authorization,undefined);
  if(offline)throw Error('offline');
  if(u.pathname==='/v1/networks')return Response.json({schemaVersion:1,managedNetworkIds:['NEW'],networks:disabled?[]:[{networkId:'NEW',name:'N',version,timezone:'Europe/Paris'}]});
  assert.equal(u.searchParams.get('version'),version);
  if(u.pathname.endsWith('/manifest'))return Response.json({networkId:'NEW',version,schemaVersion:1,timezone:'Europe/Paris'});
  if(secondPageFailure && u.searchParams.get('offset')==='1000')return Response.json({error:{code:'unavailable'}},{status:503});
  const items=secondPageFailure?Array.from({length:1000},(_,i)=>({route_id:String(i),route_short_name:String(i)})):[{route_id:'../route?#+é',route_short_name:' C1 '}];
  return Response.json({networkId:'NEW',version:wrongVersion?'b'.repeat(64):version,items,hasMore:secondPageFailure});
 };
 return {calls,fetcher,resolver:new GTFSNotificationResolver('https://fixture.invalid',fetcher)};
}
test('published disruption route IDs remain literal and requests pin one snapshot',async()=>{
 const {resolver,fetcher,calls}=fixture();
 assert.deepEqual(await publishedDisruptionRoutes(resolver,'NEW','https://fixture.invalid',fetcher),[{routeId:'../route?#+é',shortName:'C1'}]);
 assert.equal(calls.at(-1).pathname,'/v1/networks/NEW/routes');
 assert.equal(calls.at(-1).searchParams.get('version'),version);
});
test('only a healthy registry selects legacy; disabled/outage/version/pagination errors throw',async()=>{
 const normal=fixture();
 assert.equal(await publishedDisruptionRoutes(normal.resolver,'LEGACY','https://fixture.invalid',normal.fetcher),null);
 assert.equal(normal.calls.length,1);
 for(const opts of [{disabled:true},{offline:true},{wrongVersion:true},{secondPageFailure:true}]) {
  const {resolver,fetcher}=fixture(opts);
  await assert.rejects(publishedDisruptionRoutes(resolver,'NEW','https://fixture.invalid',fetcher));
 }
});
test('published lookup failure does not mark a disruption seen or notify from old routes',async()=>{
 const source=await readFile(new URL('../functions/notify-line-disruptions/index.ts',import.meta.url),'utf8');
 const start=source.indexOf('async function processSource('),end=source.indexOf('// ─── Handler',start);
 const marked=[],notified=[];const {resolver,fetcher}=fixture({offline:true});
 globalThis.__disruptionTest={isSourceSeeded:async()=>true,fetchSeenIds:async()=>new Set(),markSeen:async(...args)=>marked.push(args),loadRoutesForNetwork:async(_db,id)=>publishedDisruptionRoutes(resolver,id,'https://fixture.invalid',fetcher),matchRouteIds:()=>[],fetchFavoriteUsersForRoutes:async()=>new Map(),notifyUsers:async()=>{notified.push(1);return 1;}};
 const text='const {isSourceSeeded,fetchSeenIds,markSeen,loadRoutesForNetwork,matchRouteIds,fetchFavoriteUsersForRoutes,notifyUsers}=globalThis.__disruptionTest;\n'+stripTypeScriptTypes(source.slice(start,end))+'\nexport {processSource};';
 const {processSource}=await import('data:text/javascript;base64,'+Buffer.from(text).toString('base64'));
 await assert.rejects(processSource({},'oisemob',[{externalId:'alert',tumNetworkHint:'NEW',lineNumbers:['C1']}],new Map(),{ametis:null,ilevia:null},resolver));
 assert.deepEqual(marked,[]);assert.deepEqual(notified,[]);
 delete globalThis.__disruptionTest;
});


test('published disruption default fetch goes directly to VPS and still permits configured endpoint', async () => {
 const previousDeno = globalThis.Deno;
 let configured;
 globalThis.Deno = { env: { get: key => key === 'GTFS_SERVICE_URL' ? configured : undefined } };
 try {
  const first = fixture();
  await publishedDisruptionRoutes(first.resolver, 'NEW', undefined, first.fetcher);
  assert.equal(first.calls.at(-1).origin, 'https://gtfs.busconnect.fr');
  configured = 'https://custom.fixture.invalid';
  const second = fixture();
  await publishedDisruptionRoutes(second.resolver, 'NEW', undefined, second.fetcher);
  assert.equal(second.calls.at(-1).origin, configured);
 } finally { globalThis.Deno = previousDeno; }
});

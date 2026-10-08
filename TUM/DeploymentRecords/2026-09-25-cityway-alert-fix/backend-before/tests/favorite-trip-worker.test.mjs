import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { stripTypeScriptTypes } from 'node:module';
import test from 'node:test';

const load=async(path,prelude='')=> {
  const source=await readFile(new URL(path,import.meta.url),'utf8');
  return import('data:text/javascript;base64,'+Buffer.from(prelude+'\n'+stripTypeScriptTypes(source.replace(/^import[\s\S]*?;\s*\n/gm,''))).toString('base64'));
};
const {authorizeFavoriteAlertRequest}=await load('../functions/_shared/favoriteTripAuthorization.ts');
const policy=await load('../functions/_shared/favoriteTripAlerts.ts');
const secret='test-secret-for-local-tests-only-32-chars';
let sequence=0;

async function worker(dependencies) {
  let handler;
  globalThis.__workerDependencies={authorizeFavoriteAlertRequest,...dependencies};
  globalThis.Deno={env:{get:(name)=>name==='TRIP_ALERT_CRON_SECRET'?secret:'test-only'},serve(fn){handler=fn;}};
  await load('../functions/notify-bus-approaching/index.ts',`// fixture ${sequence++}\nconst {
    createClient,authorizeFavoriteAlertRequest,dedupeTokensByUserDevice,fetchDeviceTokensForUsers,sendPushToDevice,
    evaluateFavorite,favoriteEventKey,fetchCitywaySnapshot,fetchProvider,parseAdminVehicles,providerEndpoints
  }=globalThis.__workerDependencies;`);
  return handler;
}

test('public GET diagnostics, missing and wrong secrets are rejected before any IO',async()=> {
  let io=0;
  const handler=await worker({createClient:()=>({rpc(){io++;throw new Error('unexpected IO');},from(){io++;throw new Error('unexpected IO');}})});
  for(const [request,status] of [
    [new Request('https://example.test/?test_push=1&user_id=someone'),405],
    [new Request('https://example.test',{method:'POST'}),401],
    [new Request('https://example.test',{method:'POST',headers:{'x-trip-alert-secret':'wrong'}}),401],
  ]) assert.equal((await handler(request)).status,status);
  assert.equal(io,0);
  assert.equal(authorizeFavoriteAlertRequest(new Request('https://example.test',{method:'POST'}),undefined).status,503);
});

test('multiple users share one network fetch; batched claims/tokens deliver one event per account',async()=> {
  const now=Date.now()/1000;
  const day=new Intl.DateTimeFormat('en-CA',{timeZone:'Europe/Paris'}).format(new Date());
  const favorite={network_id:'TOHM',trip_id:'trip',route_id:'A',departure_stop_id:'stop',departure_sequence:1,
    direction_id:0,service_date:day,scheduled_departure_at:new Date(Date.now()+180000).toISOString(),alert_preferences:{approaching:true,live_started:true}};
  const favorites=['one','two','three'].map(user_id=>({...favorite,user_id}));
  const rpcCalls=[];const sourceCalls=[];const deviceUsers=[];const delivered=[];
  let acknowledged=[];
  const database={
    async rpc(name,args){
      rpcCalls.push(name);
      if(name==='favorite_trip_alert_candidates_v1') return {data:favorites,error:null};
      if(name==='claim_favorite_trip_alerts_v1') return {data:args.p_events.map(e=>({...e,notification_id:`inbox-${e.user_id}`,badge:1,lease_token:'lease'})),error:null};
      if(name==='finish_favorite_trip_alerts_v1'){acknowledged=args.p_results;return {error:null};}
      throw new Error(`Unexpected RPC ${name}`);
    },
    from(table){
      const data=table==='networks'?[{network_id:'TOHM'}]:[];
      const query={select(){return this;},eq(){return this;},gte(){return this;},in(){return this;},limit(){return this;},order(){return this;},range(){return this;},
        then(resolve,reject){return Promise.resolve({data,error:null}).then(resolve,reject);}};
      return query;
    },
  };
  const handler=await worker({
    createClient:()=>database,evaluateFavorite:policy.evaluateFavorite,favoriteEventKey:policy.favoriteEventKey,
    providerEndpoints:()=>[{url:'https://operator.example/shared',type:'gtfs'}],
    fetchProvider:async(endpoint)=>{sourceCalls.push(endpoint.url);return[{source:'gtfs',tripId:'trip',routeId:'A',timestamp:now,
      vehiclePresent:false,calls:[{stopId:'stop',expected:now+120}]}];},
    parseAdminVehicles:()=>[],fetchCitywaySnapshot:async()=>[],
    fetchDeviceTokensForUsers:async(db,users)=>{deviceUsers.push(users);return users.map(user_id=>({user_id,token:user_id,platform:'ios'}));},
    dedupeTokensByUserDevice:(rows)=>new Map(rows.map(row=>[row.user_id,[row]])),
    sendPushToDevice:async(token,platform,title,body,data)=>{delivered.push({token,data});return true;},
  });
  const response=await handler(new Request('https://example.test',{method:'POST',headers:{'x-trip-alert-secret':secret}}));
  assert.equal(response.status,200);const result=await response.json();
  assert.equal(result.checked,3);assert.equal(result.provider_fetches,1);assert.equal(result.claimed,3);assert.equal(result.sent,3);
  assert.equal(sourceCalls.length,1);assert.deepEqual(deviceUsers,[['one','two','three']]);
  assert.deepEqual(rpcCalls,['favorite_trip_alert_candidates_v1','claim_favorite_trip_alerts_v1','finish_favorite_trip_alerts_v1']);
  assert.equal(acknowledged.length,3);assert.ok(acknowledged.every(e=>e.delivered));
  assert.ok(delivered.every(e=>e.data.notification_id===`inbox-${e.token}`&&Number(e.data.expires_at)<=Date.now()/1000+121));
});

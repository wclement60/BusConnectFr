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
  globalThis.__workerDependencies={createGTFSNotificationResolver:()=>({registry:async()=>({managedNetworkIds:[],networks:[]})}), externalFavoriteCandidates:async()=>({favorites:[],patterns:new Map()}), GTFSNotificationError:class extends Error {}, authorizeFavoriteAlertRequest,fetchCitywayLineCatalog:async()=>[],citywayCatalogLineId:()=>null,...dependencies};
  globalThis.Deno={env:{get:(name)=>name==='TRIP_ALERT_CRON_SECRET'?secret:'test-only'},serve(fn){handler=fn;}};
  await load('../functions/notify-bus-approaching/index.ts',`// fixture ${sequence++}\nconst {
    createGTFSNotificationResolver,externalFavoriteCandidates,GTFSNotificationError,createClient,authorizeFavoriteAlertRequest,dedupeTokensByUserDevice,fetchDeviceTokensForUsers,sendPushToDevice,
    evaluateFavorite,favoriteEventKey,fetchCitywayLineCatalog,citywayCatalogLineId,fetchCitywaySnapshot,fetchCitywaySchedule,resolveCitywayFavorites,citywayScheduleObservations,fetchProvider,parseAdminVehicles,providerEndpoints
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
      if(name==='favorite_trip_alert_candidates_legacy_v2') return {data:favorites,error:null};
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
  assert.deepEqual(rpcCalls,['favorite_trip_alert_candidates_legacy_v2','claim_favorite_trip_alerts_v1','finish_favorite_trip_alerts_v1']);
  assert.equal(acknowledged.length,3);assert.ok(acknowledged.every(e=>e.delivered));
  assert.ok(delivered.every(e=>e.data.notification_id===`inbox-${e.token}`&&Number(e.data.expires_at)<=Date.now()/1000+121));
});

for(const {mode,failedOpposite=false,eligible=true} of [
  {mode:'daily'},{mode:'daily',failedOpposite:true},{mode:'route'},
  {mode:'catalog'},{mode:'missing',eligible:false},{mode:'ambiguous-route',eligible:false},
  {mode:'wrong-route',eligible:false},{mode:'ambiguous-catalog',eligible:false},
  {mode:'unknown-provider',eligible:false},{mode:'instant-system',eligible:false},
]) test(`A2 verified alias/shared stop threshold with ${mode}${failedOpposite?' and failed opposite direction':''}`,async()=>{
  const providers=await load('../functions/_shared/favoriteTripSources.ts',`const epochSeconds=${policy.epochSeconds.toString()}; const GtfsRealtimeBindings={}; const unzipSync=()=>({});`);
  const clock=new Intl.DateTimeFormat('sv-SE',{timeZone:'Europe/Paris',year:'numeric',month:'2-digit',day:'2-digit',hour:'2-digit',minute:'2-digit',second:'2-digit',hourCycle:'h23'});
  const departure=new Date(Date.now()+600_000),arrival=new Date(Date.now()+840_000);
  const departureText=clock.format(departure).replace(' ','T'),arrivalText=clock.format(arrival).replace(' ','T');
  const day=departureText.slice(0,10);
  const foreign=['unknown-provider','instant-system'].includes(mode),network=foreign?'UNRELATED':'TOHM';
  const favorite={network_id:network,trip_id:'2655',route_id:'A2',route_short_name:'A2',direction_id:0,
    departure_stop_id:'PSMMBR1',departure_stop_name:'Marie Bray',departure_sequence:91,
    arrival_stop_id:'PSMCOA1',arrival_stop_name:'Collège Aubrac',cityway_vjourney_id:126785654,
    scheduled_departure_at:departure.toISOString(),scheduled_departure_time:departureText.slice(11),scheduled_arrival_time:arrivalText.slice(11),
    service_date:day,alert_preferences:{approaching:true,lead_minutes:1,stops_before:1}};
  const favorites=['one','two','three'].map(user_id=>({...favorite,user_id}));
  if(failedOpposite) favorites.push({...favorite,user_id:'opposite',direction_id:1});
  const counts={schedule:0,snapshot:0,catalog:0,routeMap:0,stopMap:0}; const sends=[];
  const grid={stopHours:[
    {order:8,stop:{id:64441,code:'PSMMBR1',name:'Marie Bray'},hours:[{dateTime:departureText,realDateTime:departureText,destination:{vehicleJourneyId:126785654}}]},
    {order:12,stop:{id:64451,code:'PSMCOA1',name:'Collège Aubrac'},hours:[{dateTime:arrivalText,realDateTime:arrivalText,destination:{vehicleJourneyId:126785654}}]},
  ]};
  const database={
    async rpc(name,args){
      if(name==='favorite_trip_alert_candidates_legacy_v2') return {data:favorites,error:null};
      if(name==='claim_favorite_trip_alerts_v1') return {data:args.p_events.map(e=>({...e,notification_id:`inbox-${e.user_id}`,badge:1,lease_token:'lease'})),error:null};
      if(name==='finish_favorite_trip_alerts_v1') return {error:null};
      throw new Error(`Unexpected RPC ${name}`);
    },
    from(table){
      if(table==='stop_times') throw new Error('Cityway raw progress must not fetch GTFS pattern or compare its ranks');
      if(table==='cityway_route_map') counts.routeMap++;
      if(table==='cityway_stop_map') counts.stopMap++;
      const routeRow={network_id:network,route_id:'A2',cityway_line_id:76551};
      const routeRows=mode==='route'?[routeRow]:mode==='ambiguous-route'?[routeRow,{...routeRow,cityway_line_id:999}]:
        mode==='wrong-route'?[{...routeRow,route_id:'B'},{...routeRow,network_id:'OTHER'}]:[];
      const data=table==='networks'?[{network_id:network}]:
        table==='agency'?[{cityway_base_url:foreign?null:'https://api.oisemob.cityway.fr',network_code:67,network_type:mode==='instant-system'?'Instant System':null}]:
        table==='cityway_route_map'?routeRows:
        table==='cityway_vj_trip_map'&&!foreign?[{trip_id:'2655',route_id:'A2',service_date:day,v_journey_id:125793805,cityway_line_id:mode==='daily'?76551:null}]:[];
      return {select(){return this;},eq(field,value){if(table==='cityway_route_map'){assert.equal(field,'network_id');assert.equal(value,network);}return this;},gte(){return this;},
        in(field,values){if(table==='cityway_route_map'){assert.equal(field,'route_id');assert.deepEqual(values,['A2']);}return this;},limit(){return this;},order(){return this;},range(){return this;},
        then(resolve,reject){return Promise.resolve({data,error:null}).then(resolve,reject);}};
    },
  };
  const handler=await worker({
    createClient:()=>database,evaluateFavorite:policy.evaluateFavorite,favoriteEventKey:policy.favoriteEventKey,
    providerEndpoints:()=>[],fetchProvider:async()=>{throw new Error('No unrelated feed expected');},parseAdminVehicles:()=>[],
    resolveCitywayFavorites:providers.resolveCitywayFavorites,citywayScheduleObservations:providers.citywayScheduleObservations,
    citywayCatalogLineId:providers.citywayCatalogLineId,
    fetchCitywayLineCatalog:async(base,network,code)=>{
      counts.catalog++;assert.equal(base,'https://api.oisemob.cityway.fr');assert.equal(network,'TOHM');assert.equal(code,67);
      const line={id:76551,number:'A2',code:'A2'};
      return mode==='catalog'?[line]:mode==='ambiguous-catalog'?[line,{...line,id:999}]:[];
    },
    fetchCitywaySchedule:async(base,line,direction,date)=>{
      counts.schedule++;assert.equal(line,76551);assert.equal(date,day);
      if(direction===1&&failedOpposite) throw new Error('Fixture opposite direction unavailable');
      assert.equal(direction,0);
      return providers.parseCitywaySchedule(grid,direction,date);
    },
    fetchCitywaySnapshot:async(base,mappings,stops)=>{
      counts.snapshot++;assert.equal(mappings.length,1);assert.equal(mappings[0].vJourneyId,126785654);assert.equal(mappings[0].bindings.length,1);
      return [providers.parseCityway({VJourneyId:126785654,LineId:76551,Direction:1,VehicleAtStop:false,
        RecordedAtTime:new Date().toISOString(),Latitude:49.29,Longitude:2.60,
        StopTimeList:[{StopPointId:64441,StopPointOrder:8,AimedTime:departureText,ExpectedTime:departureText,IsMonitored:true}]},mappings[0],stops,76551)];
    },
    fetchDeviceTokensForUsers:async(db,users)=>users.map(user_id=>({user_id,token:user_id,platform:'ios'})),
    dedupeTokensByUserDevice:rows=>new Map(rows.map(row=>[row.user_id,[row]])),
    sendPushToDevice:async(token,platform,title,body,data)=>{sends.push({token,data});return true;},
  });
  const response=await handler(new Request('https://example.test',{method:'POST',headers:{'x-trip-alert-secret':secret}}));
  const result=await response.json(); assert.equal(response.status,200);assert.equal(result.sent,eligible?3:0);assert.equal(result.claimed,eligible?3:0);
  assert.deepEqual(counts,{schedule:eligible?(failedOpposite?2:1):0,snapshot:eligible?1:0,
    catalog:['daily','route','ambiguous-route','unknown-provider','instant-system'].includes(mode)?0:1,routeMap:mode==='daily'?0:1,stopMap:eligible?1:0});
  assert.deepEqual(result.source_errors,[]);
  assert.ok(sends.every(({data})=>data.stops_remaining==='1'&&Number(data.eta_minutes)>1&&data.type==='bus_approaching'));
});

test('managed network worker excludes SQL patterns and Cityway, while preserving delivery/auth',async()=>{
 const now=Date.now()/1000;
 const f={id:'f',user_id:'u',network_id:'NEW',trip_id:'..',route_id:'001/+',departure_stop_id:'s',departure_sequence:0,direction_id:0,service_date:'2026-10-05',scheduled_departure_at:new Date(Date.now()+180000).toISOString(),alert_preferences:{approaching:true}};
 const reads=[],sends=[];
 const db={async rpc(name,args){
  if(name==='favorite_trip_alert_candidates_legacy_v2'){assert.deepEqual(args.p_excluded_networks,['NEW']);return {data:[],error:null};}
  if(name==='claim_favorite_trip_alerts_v1')return {data:args.p_events.map(e=>({...e,notification_id:'notification',badge:1,lease_token:'lease'})),error:null};
  if(name==='finish_favorite_trip_alerts_v1')return {error:null};
  throw Error(`unexpected RPC ${name}`);
 },from(table){reads.push(table);assert.ok(['networks','admin_trip_live_gps'].includes(table));
  const q={select(){return this;},eq(){return this;},gte(){return this;},in(){return this;},order(){return this;},range(){return this;},then(resolve,reject){return Promise.resolve({data:table==='networks'?[{network_id:'NEW'}]:[],error:null}).then(resolve,reject);}};return q;
 }};
 const handler=await worker({createClient:()=>db,
  createGTFSNotificationResolver:()=>({registry:async()=>({managedNetworkIds:['NEW'],networks:[]})}),
  externalFavoriteCandidates:async()=>({favorites:[f],patterns:new Map([[JSON.stringify(['NEW','..']),[{stopId:'s',sequence:0}]]])}),
  evaluateFavorite:policy.evaluateFavorite,favoriteEventKey:policy.favoriteEventKey,
  providerEndpoints:()=>[{url:'https://operator.fixture.invalid',type:'gtfs'}],
  fetchProvider:async()=>[{source:'gtfs',tripId:'..',routeId:'001/+',timestamp:now,vehiclePresent:true,stopId:'s',stopSequence:0,calls:[{stopId:'s',stopSequence:0,expected:now+120}]}],
  parseAdminVehicles:()=>[],fetchDeviceTokensForUsers:async()=>[{user_id:'u',token:'offline',platform:'ios'}],
  dedupeTokensByUserDevice:rows=>new Map([['u',rows]]),sendPushToDevice:async(...args)=>{sends.push(args);return true;},
 });
 const result=await handler(new Request('https://offline.invalid',{method:'POST',headers:{'x-trip-alert-secret':secret}}));
 assert.equal(result.status,200);assert.equal((await result.json()).sent,1);assert.equal(sends[0][4].trip_id,'..');
 assert.ok(!reads.includes('stop_times'));assert.ok(!reads.includes('agency'));
});

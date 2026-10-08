import assert from 'node:assert/strict';
import test from 'node:test';
import { readFile } from 'node:fs/promises';
import { stripTypeScriptTypes } from 'node:module';

const read = (path) => readFile(new URL(path, import.meta.url), 'utf8');
const js = (source) => 'data:text/javascript;base64,' + Buffer.from(stripTypeScriptTypes(source)).toString('base64');
const policyURL = js(await read('../functions/_shared/favoriteTripAlerts.ts'));
const policy = await import(policyURL);
const sourceText = (await read('../functions/_shared/favoriteTripSources.ts'))
  .replace(/^import GtfsRealtimeBindings[^\n]*\n/m, 'const GtfsRealtimeBindings = {};\n')
  .replace(/^import \{ unzipSync \}[^\n]*\n/m, 'const unzipSync = () => ({});\n')
  .replace('"./favoriteTripAlerts.ts"', JSON.stringify(policyURL));
const source = await import(js(sourceText));

const now = Date.parse('2026-09-25T10:00:00Z') / 1000;
const favorite = {
  user_id: 'user', network_id: 'TOHM', trip_id: 'trip-A', route_id: 'A', departure_stop_id: 'board',
  departure_sequence: 9, direction_id: 0, service_date: '2026-09-25',
  scheduled_departure_at: '2026-09-25T10:05:00Z', alert_preferences: { approaching:true, live_started:true },
};
const pattern = [{stopId:'origin',sequence:1},{stopId:'upstream',sequence:4},{stopId:'board',sequence:9}];
const vehicle = { source:'gtfs',tripId:'trip-A',routeId:'A',directionId:0,timestamp:now-20,vehiclePresent:true,
  stopId:'upstream',stopSequence:4,currentStatus:'STOPPED_AT' };
const evaluate = (f=favorite, observations=[vehicle], p=pattern) => policy.evaluateFavorite(f,observations,p,now);

test('legacy preferences do not silently opt into new availability pushes; empty weekdays pauses everything', () => {
  assert.equal(policy.alertPreferences(null).live_started,false);
  assert.deepEqual(policy.alertPreferences(null).weekdays,[1,2,3,4,5,6,7]);
  assert.deepEqual(evaluate({...favorite,alert_preferences:{weekdays:[]}}),[]);
  assert.deepEqual(evaluate({...favorite,alert_preferences:{weekdays:[1,2]}}),[]);
  assert.equal(evaluate({...favorite,alert_preferences:{weekdays:[5]}})[0].kind,'bus_approaching');
});

test('never replace the chosen course by another bus, direction, service day or namespace', () => {
  for (const override of [{tripId:'other'},{routeId:'B'},{directionId:1},{serviceDate:'2026-09-24'}]) {
    assert.deepEqual(evaluate(favorite,[{...vehicle,...override}]),[]);
  }
  assert.equal(policy.sameTrip('A:7','B:7'),false);
  assert.equal(policy.sameTrip('A:7','7'),false);
  assert.equal(policy.sameTrip('O:Trip:7:LOC','7'),true);
  assert.equal(policy.sameTrip('O:Trip:7:LOC','P:Trip:7:LOC'),false);
  assert.equal(policy.sameTrip('clock:08:00:LOC','00'),false);
});

test('stale, missing and future timestamps cannot trigger either alert', () => {
  for (const timestamp of [null,now-181,now+61,0]) assert.deepEqual(evaluate(favorite,[{...vehicle,timestamp}]),[]);
  assert.equal(evaluate(favorite,[{...vehicle,timestamp:now-180}]).length,1);
  assert.equal(policy.epochSeconds(now*1000),now);
  assert.equal(policy.epochSeconds('2026-09-25T10:00:00Z'),now);
  assert.equal(policy.epochSeconds(2),null);
});

test('remaining stops use ordered ranks, not numeric sequence gaps or GPS proximity', () => {
  assert.equal(evaluate()[0].stops,1);
  assert.equal(evaluate(favorite,[{...vehicle,currentStatus:'IN_TRANSIT_TO'}])[0].stops,2);
  assert.equal(evaluate(favorite,[{...vehicle,currentStatus:'2'}])[0].stops,2);
  const gpsOnly = { ...vehicle,stopId:null,stopSequence:null };
  assert.deepEqual(evaluate(favorite,[gpsOnly]),[{kind:'trip_live_started',source:'gtfs',minutes:null,stops:null}]);
  assert.equal(policy.stopsRemaining({...vehicle,stopId:'board',stopSequence:9,currentStatus:'IN_TRANSIT_TO'},favorite,pattern),1);
});

test('looping stop IDs require a unique sequence; skipped/past boarding cannot produce approach', () => {
  const loop = [...pattern,{stopId:'board',sequence:12}];
  assert.equal(policy.stopsRemaining(vehicle,{...favorite,departure_sequence:null},loop),null);
  assert.equal(policy.stopsRemaining(vehicle,favorite,loop),1);
  const unknownCurrent = {...vehicle,stopId:'board',stopSequence:null};
  assert.equal(policy.stopsRemaining(unknownCurrent,favorite,loop),null);
  const past = {...vehicle,calls:[{stopId:'board',expected:now-10}]};
  assert.equal(evaluate(favorite,[past]).some((a)=>a.kind==='bus_approaching'),false);
});

test('real stop ETA works without GPS, triggers either configured threshold, and prefers minutes in copy', () => {
  const updates = {...vehicle,vehiclePresent:false,stopId:null,stopSequence:null,calls:[{stopId:'board',expected:now+241}]};
  assert.deepEqual(evaluate(favorite,[updates]),[{kind:'bus_approaching',source:'gtfs',minutes:5,stops:null}]);
  assert.deepEqual(evaluate(favorite,[{...updates,calls:[{stopId:'board',expected:now+301}]}]),[]);
  assert.equal(evaluate(favorite,[{...vehicle,calls:[{stopId:'board',expected:now+600}]}])[0].minutes,10,'stop threshold may fire before minute threshold');
  const delay = {...updates,calls:[{stopId:'board',expected:null,delay:0}]};
  assert.equal(evaluate(favorite,[delay])[0].minutes,5);
});

test('cancellation from another fresh source suppresses approach and live availability', () => {
  for (const cancelled of [{...vehicle,cancelled:true},{...vehicle,calls:[{stopId:'board',expected:null,cancelled:true}]}]) {
    assert.deepEqual(evaluate(favorite,[vehicle,{...cancelled,source:'cityway'}]),[]);
  }
  assert.equal(evaluate(favorite,[vehicle,{...vehicle,cancelled:true,timestamp:now-181}]).length,1);
});

test('availability and approach are never sent together; delivered approach suppresses later availability', () => {
  assert.equal(evaluate().length,1);
  assert.equal(evaluate()[0].kind,'bus_approaching');
  assert.deepEqual(evaluate({...favorite,approaching_delivered:true}),[]);
  assert.deepEqual(evaluate({...favorite,live_started_delivered:true},[{...vehicle,stopId:null,stopSequence:null}]),[]);
});

test('event identity distinguishes date, network, stop and event kind without depending on user copy', async () => {
  const key = await policy.favoriteEventKey(favorite,'bus_approaching');
  assert.equal(await policy.favoriteEventKey({...favorite,departure_stop_name:'renamed',user_id:'another'},'bus_approaching'),key);
  for (const change of [{service_date:'2026-09-26'},{network_id:'OTHER'},{departure_stop_id:'other'},{trip_id:'other'}]) {
    assert.notEqual(await policy.favoriteEventKey({...favorite,...change},'bus_approaching'),key);
  }
  assert.notEqual(await policy.favoriteEventKey(favorite,'trip_live_started'),key);
});

test('GTFS adapters retain authoritative timestamp, cancellation and real absolute ETA/delay', () => {
  const rows = source.parseGTFS({header:{timestamp:now},entity:[
    {vehicle:{trip:{trip_id:'trip-A',route_id:'A',start_date:'20260925'},timestamp:now-2,position:{latitude:49,longitude:2},current_stop_sequence:4,current_status:2}},
    {trip_update:{trip:{trip_id:'trip-A',route_id:'A'},stop_time_update:[{stop_id:'board',departure:{time:now+180}}]}},
    {tripUpdate:{trip:{tripId:'canceled',scheduleRelationship:3}}},
  ]});
  assert.equal(rows[0].timestamp,now-2); assert.equal(rows[0].serviceDate,'2026-09-25');
  assert.equal(rows[1].calls[0].expected,now+180); assert.equal(rows[1].vehiclePresent,false);
  assert.equal(rows[2].cancelled,true);
  const undated = source.parseGTFS({header:{timestamp:now},entity:[{vehicle:{trip:{tripId:'x'},position:{latitude:49,longitude:2}}}]});
  assert.equal(undated[0].timestamp,null,'a fresh feed must not launder an undated GPS position');
});

test('protobuf inherited defaults never become direction, freshness or a theoretical zero-delay ETA', () => {
  const trip=Object.assign(Object.create({directionId:0,scheduleRelationship:0}),{tripId:'trip-A',routeId:'A'});
  const departure=Object.create({time:0,delay:0});
  const update=Object.assign(Object.create({timestamp:0}),{trip,stopTimeUpdate:[{stopId:'board',departure}]});
  const row=source.parseGTFS({header:{timestamp:now},entity:[{tripUpdate:update}]})[0];
  assert.equal(row.directionId,null);assert.equal(row.timestamp,now);assert.equal(row.calls[0].delay,null);
  assert.deepEqual(evaluate({...favorite,direction_id:1},[row]),[]);
  assert.equal(source.parseGTFS({entity:[{tripUpdate:{trip:{tripId:'x',scheduleRelationship:7}}}]})[0].cancelled,true);
});

test('SIRI journey frame timestamp overrides a newer envelope publication time', () => {
  const xml=`<Siri><ResponseTimestamp>2026-09-25T10:00:00Z</ResponseTimestamp><EstimatedJourneyVersionFrame><RecordedAtTime>2026-09-25T08:00:00Z</RecordedAtTime><EstimatedVehicleJourney><DatedVehicleJourneyRef>trip-A</DatedVehicleJourneyRef><EstimatedCall><StopPointRef>board</StopPointRef><ExpectedDepartureTime>2026-09-25T10:03:00Z</ExpectedDepartureTime></EstimatedCall></EstimatedVehicleJourney></EstimatedJourneyVersionFrame></Siri>`;
  const rows=source.parseSIRI(xml);
  assert.equal(rows[0].timestamp,now-7200);assert.deepEqual(evaluate(favorite,rows),[]);
});

test('a skipped unrelated SIRI call is not a cancelled entire journey', () => {
  const xml=`<Siri><ResponseTimestamp>2026-09-25T10:00:00Z</ResponseTimestamp><EstimatedVehicleJourney><DatedVehicleJourneyRef>trip-A</DatedVehicleJourneyRef><EstimatedCalls><EstimatedCall><StopPointRef>other</StopPointRef><Cancellation>true</Cancellation></EstimatedCall><EstimatedCall><StopPointRef>board</StopPointRef><ExpectedDepartureTime>2026-09-25T10:03:00Z</ExpectedDepartureTime></EstimatedCall></EstimatedCalls></EstimatedVehicleJourney></Siri>`;
  const rows=source.parseSIRI(xml);assert.equal(rows[0].cancelled,false);assert.equal(evaluate(favorite,rows)[0].kind,'bus_approaching');
});

test('admin override expires after25s and preserves independently fresh operator ETA', () => {
  const operator={...vehicle,calls:[{stopId:'board',expected:now+180}]};
  const admin={...vehicle,source:'admin',stopId:null,stopSequence:null,timestamp:now-10};
  assert.deepEqual(evaluate(favorite,[operator,admin]),[{kind:'bus_approaching',source:'gtfs',minutes:3,stops:null}]);
  assert.equal(evaluate(favorite,[vehicle,admin])[0].kind,'trip_live_started','admin owns progress; no operator ETA must not borrow operator position');
  assert.equal(evaluate(favorite,[{...operator,timestamp:now-181},admin])[0].kind,'trip_live_started','GPS does not refresh old operator ETA');
  assert.deepEqual(evaluate(favorite,[{...operator,cancelled:true},admin]),[],'fresh cancellation remains authoritative');
  assert.equal(evaluate(favorite,[operator,{...admin,timestamp:now-26}])[0].kind,'bus_approaching');
  assert.deepEqual(evaluate(favorite,[{...admin,timestamp:now-26}]),[]);
});

test('namespaced SIRI VM and ET parse actual timestamps and call predictions', () => {
  const xml = `<s:Siri><s:ResponseTimestamp>2026-09-25T10:00:00Z</s:ResponseTimestamp><s:VehicleActivity><s:RecordedAtTime>2026-09-25T09:59:40Z</s:RecordedAtTime><s:DatedVehicleJourneyRef>trip-A</s:DatedVehicleJourneyRef><s:LineRef>A</s:LineRef><s:Latitude>49</s:Latitude><s:Longitude>2</s:Longitude></s:VehicleActivity><s:EstimatedVehicleJourney><s:DatedVehicleJourneyRef>trip-A</s:DatedVehicleJourneyRef><s:EstimatedCall><s:StopPointRef>board</s:StopPointRef><s:ExpectedDepartureTime>2026-09-25T10:03:00Z</s:ExpectedDepartureTime></s:EstimatedCall></s:EstimatedVehicleJourney></s:Siri>`;
  const rows = source.parseSIRI(xml);
  assert.equal(rows.length,2); assert.equal(rows[0].vehiclePresent,true); assert.equal(rows[0].timestamp,now-20);
  assert.equal(rows[1].calls[0].expected,now+180); assert.equal(rows[1].vehiclePresent,false);
});

test('admin activation comes from active admin_trip_live_gps with true updated_at and service date', () => {
  const rows = source.parseAdminVehicles([
    {trip_id:'trip-A',route_id:'A',is_active:true,updated_at:'2026-09-25T09:59:40Z',service_date:'2026-09-25',latitude:49,longitude:2},
    {trip_id:'trip-A',is_active:false,updated_at:'2026-09-25T10:00:00Z',latitude:49,longitude:2},
  ]);
  assert.equal(rows.length,1); assert.equal(rows[0].timestamp,now-20); assert.equal(rows[0].serviceDate,'2026-09-25');
  assert.deepEqual(evaluate(favorite,rows),[{kind:'trip_live_started',source:'admin',minutes:null,stops:null}]);
});

test('Cityway accepts authoritative channel over wrong payload line, maps ETA and respects civil timezone', () => {
  const mapping = {tripId:'trip-A',routeId:'A',serviceDate:'2026-09-25',vJourneyId:123,lineId:42};
  const payload = {VJourneyId:123,LineId:999,Direction:1,Latitude:49,Longitude:2,RecordedAtTime:'2026-09-25T11:59:40',
    StopTimeList:[{StopPointId:7,ExpectedTime:'2026-09-25T12:03:00',IsMonitored:true}]};
  const row = source.parseCityway(payload,mapping,new Map([['7','board']]),42);
  assert.equal(row.timestamp,now-20); assert.equal(row.calls[0].expected,now+180);
  assert.equal(source.parseCityway(payload,mapping,new Map(),41),null);
  assert.equal(source.citywayEpoch(`/Date(${now*1000})/`),now);
  assert.equal(source.citywayEpoch('2026-01-25T12:00:00'),Date.parse('2026-01-25T11:00:00Z')/1000);
  assert.equal(source.citywayEpoch('2026-10-25T02:30:00'),null,'ambiguous DST fold must not fabricate freshness');
  assert.equal(source.citywayEpoch('2026-03-29T02:30:00'),null,'nonexistent civil time');
});

test('identical realtime endpoints are deduplicated and use existing proxy route paths', () => {
  const config = {has_gtfs_rt_api:true,gtfs_rt_url:'https://operator.example/feed',requires_api_key:true,
    subnetworks:[{realtime:{url:'https://operator.example/feed',type:'gtfs-rt',requiresApiKey:true}}]};
  const endpoints = source.providerEndpoints(config,'https://proxy.example/api');
  assert.equal(endpoints.length,1);
  assert.ok(endpoints[0].url.startsWith('https://proxy.example/api/gtfs-rt/trip-updates?'));
  assert.equal(source.providerEndpoints({has_siri_api:true,siri_api_url:'http://insecure.invalid'},'')[0],undefined);
});

const a2Now=Date.parse('2026-09-25T14:09:30Z')/1000;
const a2Favorite={...favorite,trip_id:'2655',route_id:'A2',departure_stop_id:'PSMMBR1',departure_stop_name:'Marie Bray',
  departure_sequence:91,arrival_stop_id:'PSMCOA1',arrival_stop_name:'Collège Aubrac',
  scheduled_departure_at:'2026-09-25T14:10:00Z',scheduled_departure_time:'16:10:00',scheduled_arrival_time:'16:14:00',
  cityway_vjourney_id:126785654,alert_preferences:{approaching:true,lead_minutes:1,stops_before:1}};
const a2Mapping={tripId:'2655',routeId:'A2',serviceDate:'2026-09-25',vJourneyId:125793805,lineId:76551};
// Reduced operator response received on25September: no account/device data.
const a2Grid={stopHours:[
  {order:8,stop:{id:64441,logicalId:70805,code:'PSMMBR1',name:'Marie Bray',isTimeout:true},hours:[
    {dateTime:'2026-09-25T16:10:00',realDateTime:'2026-09-25T16:10:00',destination:{id:10065667,vehicleJourneyId:126785654},isCanceled:false}]},
  {order:12,stop:{id:64451,logicalId:77864,code:'PSMCOA1',name:'Collège Aubrac',isTimeout:true},hours:[
    {dateTime:'2026-09-25T16:14:00',realDateTime:'2026-09-25T16:14:00',destination:{id:10065667,vehicleJourneyId:126785654},isCanceled:false}]},
]};
const a2Calls=()=>source.parseCitywaySchedule(a2Grid,0,'2026-09-25');
const resolveA2=(f=a2Favorite,calls=a2Calls())=>source.resolveCitywayFavorites([f],[a2Mapping],calls,new Map(),76551);

test('real A2 stale daily alias resolves only the published saved segment; no stop map required',()=>{
  const mappings=resolveA2(); assert.equal(mappings.length,1); assert.equal(mappings[0].vJourneyId,126785654);
  assert.equal(mappings[0].bindings[0].departureOrder,8); assert.equal(mappings[0].bindings[0].sequence,91);
  const observations=source.citywayScheduleObservations(mappings,a2Now);
  assert.equal(observations[0].calls[0].expected,Date.parse('2026-09-25T14:10:00Z')/1000);
  assert.equal(policy.evaluateFavorite(a2Favorite,observations,[],a2Now)[0].minutes,1);
  assert.deepEqual(resolveA2({...a2Favorite,scheduled_arrival_time:'16:16:00'}),[],'nearby course/time is never substituted');
  assert.deepEqual(resolveA2({...a2Favorite,direction_id:1}),[],'wrong direction is suppressed');
  const withoutMap=source.resolveCitywayFavorites([a2Favorite],[],a2Calls(),new Map(),76551);
  assert.equal(withoutMap[0].vJourneyId,126785654,'validated saved alias does not require old GTFS mapping to be trusted');
  const noId=structuredClone(a2Grid); for(const r of noId.stopHours) delete r.hours[0].destination.vehicleJourneyId;
  assert.deepEqual(source.parseCitywaySchedule(noId,0,'2026-09-25'),[],'destination id is not a vehicle journey id');
});

test('exact segment recovery rejects ambiguity, repeated passages and an arrival before boarding',()=>{
  const other=a2Calls().map(c=>({...c,journeyId:999}));
  assert.deepEqual(resolveA2({...a2Favorite,cityway_vjourney_id:null},[...a2Calls(),...other]),[]);
  assert.equal(resolveA2(a2Favorite,[...a2Calls(),...other])[0].vJourneyId,126785654,'explicit saved identity is verified against exact segment');
  assert.deepEqual(resolveA2(a2Favorite,[...a2Calls(),{...a2Calls()[0],order:9}]),[],'repeated same boarding time is ambiguous');
  assert.deepEqual(resolveA2(a2Favorite,a2Calls().map(c=>c.stopId===64451?{...c,order:1}:c)),[]);
  assert.equal(source.citywayServiceClock('2026-09-25','25:10:00'),Date.parse('2026-09-25T23:10:00Z')/1000);
});

test('Cityway next stop produces threshold1 using actual grid rank, not GTFS sequence nor GPS proximity',()=>{
  const mapping=resolveA2()[0];
  const payload={VJourneyId:126785654,LineId:76551,Direction:1,RecordedAtTime:'2026-09-25T16:09:20',VehicleAtStop:false,
    Latitude:49.29,Longitude:2.60,StopTimeList:[{StopPointId:64441,StopPointOrder:8,AimedTime:'2026-09-25T16:10:00',
      ExpectedTime:'2026-09-25T16:15:00',IsMonitored:true}]};
  const observation=source.parseCityway(payload,mapping,new Map(),76551);
  assert.equal(policy.stopsRemaining(observation,a2Favorite,[]),1);
  assert.equal(observation.calls[0].stopSequence,91,'bind to saved passage without comparing raw order8 to GTFS91');
  const alerts=policy.evaluateFavorite(a2Favorite,[observation],[],a2Now);
  assert.equal(alerts[0].kind,'bus_approaching');assert.equal(alerts[0].stops,1);assert.equal(alerts[0].minutes,6,'stops threshold fires despite ETA above lead1');
  assert.deepEqual(policy.evaluateFavorite({...a2Favorite,alert_preferences:{...a2Favorite.alert_preferences,weekdays:[]}},[observation],[],a2Now),[]);
  const stale={...observation,timestamp:a2Now-181}; assert.deepEqual(policy.evaluateFavorite(a2Favorite,[stale],[],a2Now),[]);
  const missingTime={...observation,timestamp:null}; assert.deepEqual(policy.evaluateFavorite(a2Favorite,[missingTime],[],a2Now),[]);
  const other=source.parseCityway({...payload,VJourneyId:125793805},mapping,new Map(),76551); assert.equal(other,null);
  const noProgress=source.parseCityway({...payload,VehicleAtStop:undefined},mapping,new Map(),76551);
  assert.deepEqual(policy.evaluateFavorite(a2Favorite,[noProgress],[],a2Now),[],'no vehicle status is not progress evidence');
  const unmapped=source.parseCityway({...payload,StopTimeList:[{...payload.StopTimeList[0],StopPointId:999}]},mapping,new Map(),76551);
  assert.deepEqual(policy.evaluateFavorite(a2Favorite,[unmapped],[],a2Now),[],'wrong stop cannot become a rank');
});

test('Cityway SDH does not redate REST forecast; cancelled or passed saved segment does not approach',()=>{
  const mapping=resolveA2()[0];
  const payload={VJourneyId:126785654,LineId:76551,Direction:1,RecordedAtTime:'2026-09-25T16:09:20',VehicleAtStop:false,
    StopTimeList:[{StopPointId:64441,StopPointOrder:8,AimedTime:'2026-09-25T16:10:00'}]};
  const row=source.parseCityway(payload,mapping,new Map(),76551);
  assert.equal(row.calls[0].expected,null,'GPS/aimed-only message never copies prior REST expected into its fresh stamp');
  assert.equal(policy.evaluateFavorite(a2Favorite,[row],[],a2Now)[0].stops,1,'explicit live progress can approach without an ETA');
  const cancelled=source.parseCityway({...payload,StopTimeList:[{...payload.StopTimeList[0],IsCancelled:true,IsMonitored:false}]},mapping,new Map(),76551);
  assert.deepEqual(policy.evaluateFavorite(a2Favorite,[cancelled],[],a2Now),[],'unmonitored cancellation still authoritative');
  const passed=source.parseCityway({...payload,StopTimeList:[{StopPointId:64451,StopPointOrder:12,AimedTime:'2026-09-25T16:14:00'},
    {...payload.StopTimeList[0],ExpectedTime:'2026-09-25T16:15:00'}]},mapping,new Map(),76551);
  assert.equal(policy.stopsRemaining(passed,a2Favorite,[]),-1);
  assert.deepEqual(policy.evaluateFavorite(a2Favorite,[passed],[],a2Now),[],'authoritative progress beyond boarding defeats stale future ETA');
});

test('Cityway REST uses official date/query contract and rejects stale response cache',async()=>{
  const original=globalThis.fetch; const urls=[];
  try {
    globalThis.fetch=async(url,options)=>{urls.push(new URL(url));assert.equal(options.cache,'no-store');return Response.json(a2Grid);};
    const rows=await source.fetchCitywaySchedule('https://api.oisemob.cityway.fr',76551,0,'2026-09-25');
    assert.equal(rows.length,2);assert.equal(urls[0].searchParams.get('date'),'2026-09-25_00-00');
    assert.equal(urls[0].searchParams.get('direction'),'1');assert.equal(urls[0].searchParams.get('realTime'),'true');
    globalThis.fetch=async()=>Response.json(a2Grid,{headers:{Age:'180'}});
    await assert.rejects(source.fetchCitywaySchedule('https://api.oisemob.cityway.fr',76551,0,'2026-09-25'),/Stale/);
  } finally {globalThis.fetch=original;}
});

test('shared boarding stop with different alighting favorites keeps ETA/progress and cancellations separate',()=>{
  const second={...a2Favorite,user_id:'other-user',arrival_stop_id:'other-end',arrival_stop_name:'Autre arrivée',scheduled_arrival_time:'16:18:00'};
  const calls=[...a2Calls(),{journeyId:126785654,directionId:0,order:20,stopId:70000,logicalId:null,code:'other-end',name:'Autre arrivée',
    aimed:source.citywayEpoch('2026-09-25T16:18:00'),expected:source.citywayEpoch('2026-09-25T16:18:00'),cancelled:false}];
  const mappings=source.resolveCitywayFavorites([a2Favorite,second],[a2Mapping],calls,new Map(),76551);
  assert.equal(mappings.length,1);assert.equal(mappings[0].bindings.length,2);
  const payload={VJourneyId:126785654,LineId:76551,Direction:1,RecordedAtTime:'2026-09-25T16:09:20',VehicleAtStop:false,
    StopTimeList:[{StopPointId:64441,StopPointOrder:8,AimedTime:'2026-09-25T16:10:00',ExpectedTime:'2026-09-25T16:15:00'}]};
  const observation=source.parseCityway(payload,mappings[0],new Map(),76551);
  for(const f of [a2Favorite,second]) assert.equal(policy.evaluateFavorite(f,[observation],[],a2Now)[0].stops,1);
  const withCancellation=source.parseCityway({...payload,StopTimeList:[...payload.StopTimeList,
    {StopPointId:70000,StopPointOrder:20,AimedTime:'2026-09-25T16:18:00',IsCancelled:true}]},mappings[0],new Map(),76551);
  assert.equal(policy.evaluateFavorite(a2Favorite,[withCancellation],[],a2Now)[0].stops,1);
  assert.deepEqual(policy.evaluateFavorite(second,[withCancellation],[],a2Now),[],'other arrival cancellation must not cancel every user boarding at same stop');
  const forecasts=source.citywayScheduleObservations(mappings,a2Now);
  for(const f of [a2Favorite,second]) assert.equal(policy.evaluateFavorite(f,forecasts,[],a2Now)[0].minutes,1);
});

test('fresh SDH passed-boarding evidence suppresses concurrent REST future ETA',()=>{
  const mapping=resolveA2()[0];
  const forecasts=source.citywayScheduleObservations([mapping],a2Now);
  const passed=source.parseCityway({VJourneyId:126785654,LineId:76551,Direction:1,RecordedAtTime:'2026-09-25T16:09:20',VehicleAtStop:false,
    StopTimeList:[{StopPointId:64451,StopPointOrder:12,AimedTime:'2026-09-25T16:14:00'}]},mapping,new Map(),76551);
  assert.deepEqual(policy.evaluateFavorite(a2Favorite,[...forecasts,passed],[],a2Now),[]);
  assert.equal(policy.evaluateFavorite(a2Favorite,[...forecasts,{...passed,timestamp:a2Now-181}],[],a2Now)[0].minutes,1,
    'stale progress is not allowed to suppress a fresh explicit forecast');
});

test('Cityway SDH must not apply a different or malformed aimed day even with matching stop and order',()=>{
  const mapping=resolveA2()[0];
  for(const aimed of ['2026-09-26T16:10:00','not-a-date']) {
    const observation=source.parseCityway({VJourneyId:126785654,LineId:76551,Direction:1,RecordedAtTime:'2026-09-25T16:09:20',VehicleAtStop:false,
      StopTimeList:[{StopPointId:64441,StopPointOrder:8,AimedTime:aimed,ExpectedTime:'2026-09-25T16:15:00'}]},mapping,new Map(),76551);
    assert.deepEqual(policy.evaluateFavorite(a2Favorite,[observation],[],a2Now),[]);
    assert.equal(observation.boardingProgress,undefined); assert.deepEqual(observation.calls,[]);
  }
});

test('legacy favorite without arrival clock still requires the saved arrival in correct order on exact mapped course',()=>{
  const legacy={...a2Favorite,scheduled_arrival_time:null};
  const current={...a2Mapping,vJourneyId:126785654};
  assert.equal(source.resolveCitywayFavorites([legacy],[current],a2Calls(),new Map(),76551).length,1);
  assert.deepEqual(source.resolveCitywayFavorites([legacy],[current],a2Calls().filter(c=>c.order===8),new Map(),76551),[],
    'exact boarding alone is not sufficient for a branch omitting the requested arrival');
  assert.deepEqual(source.resolveCitywayFavorites([legacy],[current],a2Calls().map(c=>c.order===12?{...c,order:1}:c),new Map(),76551),[]);
  assert.deepEqual(resolveA2(legacy),[],'a missing arrival clock cannot discover a substitute journey from boarding alone');
});

test('admin GPS preserves fresh Cityway forecast but never refreshes it or hides cancellation/passed boarding',()=>{
  const mapping=resolveA2()[0],forecasts=source.citywayScheduleObservations([mapping],a2Now);
  const admin={source:'admin',tripId:'2655',routeId:'A2',serviceDate:'2026-09-25',timestamp:a2Now-10,vehiclePresent:true};
  assert.equal(policy.evaluateFavorite(a2Favorite,[...forecasts,admin],[],a2Now)[0].kind,'bus_approaching');
  assert.deepEqual(policy.evaluateFavorite(a2Favorite,[...forecasts.map(o=>({...o,timestamp:a2Now-181})),admin],[],a2Now),[]);
  const cancelled={...forecasts[0],calls:forecasts[0].calls.map(c=>({...c,cancelled:true}))};
  assert.deepEqual(policy.evaluateFavorite(a2Favorite,[cancelled,admin],[],a2Now),[]);
  const passed={...forecasts[0],calls:[],boardingProgress:[{stopId:'PSMMBR1',arrivalStopId:'PSMCOA1',stopSequence:91,remaining:-1}]};
  assert.deepEqual(policy.evaluateFavorite(a2Favorite,[...forecasts,admin,passed],[],a2Now),[]);
});

// Reduced public GetOperators/GetLines response recorded 2026-09-25. No account/device data.
const publicOperator={Code:'TOHM',Id:17};
const publicLine={Id:76551,Number:'A2',Code:'A2',NetworkId:67,IsPublished:true,IsDeleted:false,IsCancelled:false};
test('official Cityway catalog scopes TOHM/67, coalesces concurrent reads and caches warm results',async()=>{
  const saved=globalThis.fetch,requests=[];
  globalThis.fetch=async input=>{
    const url=new URL(input);requests.push(url);
    await new Promise(resolve=>setImmediate(resolve));
    assert.equal(url.hostname,'catalog-test.cityway.fr');
    if(url.pathname.includes('GetOperators')) return Response.json({Data:[publicOperator,{Code:'OTHER',Id:99}]});
    assert.equal(url.pathname,'/api/transport/v3/line/GetLines/json');
    assert.ok(url.search==='?OperatorIds=17'||url.search==='?NetworkIds=67');
    return Response.json({Data:[publicLine,{...publicLine,Id:888,NetworkId:68},
      {...publicLine,Id:889,IsDeleted:true},{...publicLine,Id:890,IsPublished:false}]});
  };
  try{
    const results=await Promise.all(Array.from({length:6},()=>source.fetchCitywayLineCatalog('https://catalog-test.cityway.fr','TOHM',67)));
    for(const rows of results) assert.deepEqual(rows,[{id:76551,number:'A2',code:'A2'}]);
    assert.equal(source.citywayCatalogLineId(results[0],' a2 '),76551);
    await source.fetchCitywayLineCatalog('https://catalog-test.cityway.fr','TOHM',67);
    assert.equal(requests.length,3); // one operator catalog + two explicit scopes, irrespective of users
  }finally{globalThis.fetch=saved;}
});
test('catalog line identity requires a unique exact number or code, including cross-field ambiguity',()=>{
  const line={id:76551,number:'A2',code:'A2'};
  assert.equal(source.citywayCatalogLineId([line],'A'),null);
  assert.equal(source.citywayCatalogLineId([line],'2'),null);
  assert.equal(source.citywayCatalogLineId([line],null),null);
  assert.equal(source.citywayCatalogLineId([line,{id:2,number:'A2',code:'OTHER'}],'A2'),null);
  assert.equal(source.citywayCatalogLineId([line,{id:2,number:'OTHER',code:'A2'}],'A2'),null);
  assert.equal(source.citywayCatalogLineId([{id:3,number:'',code:'A2'}],'A2'),3);
});
test('unknown/ambiguous operators never query an unscoped line catalog and cache does not cross networks',async()=>{
  const saved=globalThis.fetch,requests=[];
  globalThis.fetch=async input=>{
    const url=new URL(input);requests.push(url);
    if(url.pathname.includes('GetOperators')) return Response.json({Data:[publicOperator,{Code:'AMB',Id:1},{Code:'AMB',Id:2}]});
    assert.equal(url.search,'?NetworkIds=68');
    return Response.json({Data:[{...publicLine,Id:55,NetworkId:68}]});
  };
  try{
    const base='https://catalog-scope-test.cityway.fr';
    assert.deepEqual(await source.fetchCitywayLineCatalog(base,'UNKNOWN'),[]);
    assert.deepEqual(await source.fetchCitywayLineCatalog(base,'AMB'),[]);
    assert.deepEqual(await source.fetchCitywayLineCatalog(base,'OTHER',68),[{id:55,number:'A2',code:'A2'}]);
    assert.equal(requests.length,2);
    assert.deepEqual(await source.fetchCitywayLineCatalog('https://untrusted.example','TOHM',67),[]);
    assert.equal(requests.length,2);
  }finally{globalThis.fetch=saved;}
});
test('failed operator catalog can use configured network only; failed line reads are retried',async()=>{
  const saved=globalThis.fetch;let lineRequests=0;
  globalThis.fetch=async input=>{
    const url=new URL(input);
    if(url.pathname.includes('GetOperators')) return new Response('',{status:503});
    assert.equal(url.search,'?NetworkIds=67');lineRequests++;
    return lineRequests===1?new Response('',{status:500}):Response.json({Data:[publicLine]});
  };
  try{
    const base='https://catalog-retry-test.cityway.fr';
    await assert.rejects(source.fetchCitywayLineCatalog(base,'TOHM',67),/HTTP 500/);
    assert.equal(source.citywayCatalogLineId(await source.fetchCitywayLineCatalog(base,'TOHM',67),'A2'),76551);
    assert.equal(lineRequests,2);
    await assert.rejects(source.fetchCitywayLineCatalog(base,'UNKNOWN'),/HTTP 503/);
  }finally{globalThis.fetch=saved;}
});

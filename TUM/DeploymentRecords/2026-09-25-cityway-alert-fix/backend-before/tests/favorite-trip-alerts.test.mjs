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

test('admin override expires after25s and does not inherit a concurrent operator ETA', () => {
  const operator={...vehicle,calls:[{stopId:'board',expected:now+180}]};
  const admin={...vehicle,source:'admin',stopId:null,stopSequence:null,timestamp:now-10};
  assert.equal(evaluate(favorite,[operator,admin])[0].kind,'trip_live_started');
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

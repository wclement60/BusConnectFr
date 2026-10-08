/* eslint-disable @typescript-eslint/no-require-imports -- Pure, provider-evidence stop progression with real AXO fixtures. */
const {test}=require('node:test'),assert=require('node:assert/strict'),{readFileSync}=require('node:fs'),{runInNewContext}=require('node:vm'),ts=require('typescript');
function load(file,imports={}){const exports={};runInNewContext(ts.transpileModule(readFileSync(file,'utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2022}}).outputText,{exports,require:n=>{if(n in imports)return imports[n];throw Error(n);}});return exports;}
const presentation=load('src/lib/interactiveMap/journeyPresentation.ts');
const distance=load('src/lib/interactiveMap/journeyDistance.ts',{'./journeyPresentation':presentation});
const {journeyProgress}=load('src/lib/interactiveMap/journeyProgress.ts',{'./journeyPresentation':presentation,'./journeyDistance':distance});
const now=Date.parse('2026-10-07T14:35:09Z');
const vehicle={networkId:'N',id:'bus',journeyId:'trip',source:'gtfs-rt',recordedAt:new Date(now).toISOString(),stopId:'B',currentStopSequence:2,stopStatus:'in-transit'};
const stops=['A','B','C'].map((id,i)=>({id,name:id,sequence:i+1,cancelled:false}));
const journey={networkId:'N',vehicleId:'bus',journeyId:'trip',source:'gtfs-rt',status:'ready',fullJourney:true,paths:[],stops};
const empty={status:'unavailable',reason:'missing-shape',metersToNext:null,metersByStop:[null,null,null],timelinePosition:null,segmentProgress:null,totalJourneyMeters:null,traveledJourneyMeters:null,stopJourneyMeters:[null,null,null]};
const progress=(changes={})=>journeyProgress({vehicle,journey,stops,distance:empty,now,...changes});

test('real AXO A/B/C1/C2 samples progress using only their same-frame provider prefix',()=>{
 const samples=JSON.parse(readFileSync('tests/fixtures/axo-stop-progress-samples.json','utf8'));
 assert.deepEqual([...new Set(samples.map(s=>s.vehicle.line))].sort(),['A','B','C1','C2']);
 for(const sample of samples){
  const input={...sample,stops:sample.journey.stops,distance:{...empty,metersByStop:sample.journey.stops.map(()=>null)},now:Date.parse(sample.vehicle.recordedAt)};
  const before=journeyProgress(input);
  assert.equal(before.mode,'stops',sample.vehicle.id);assert.ok(before.completion>0&&before.completion<100);assert.ok(before.timelinePosition>=0);
  const next={...sample.vehicle,stopId:sample.vehicle.upcomingStopVisits[1].id,upcomingStopVisits:sample.vehicle.upcomingStopVisits.slice(1)};
  const after=journeyProgress({...input,vehicle:next});assert.ok(after.completion>before.completion,sample.vehicle.id);assert.ok(after.timelinePosition>before.timelinePosition);
  assert.equal(sample.journey.paths.length,0);
 }
});
test('a current visit proves only earlier stops passed; terminal completion requires explicit at-stop',()=>{
 const before=progress();assert.equal(before.timelinePosition,0);assert.equal(before.passedStops,1);assert.equal(before.totalStops,3);
 const terminal={...vehicle,currentStopSequence:3,stopId:'C'};
 const approaching=progress({vehicle:terminal});assert.equal(approaching.timelinePosition,1);assert.ok(approaching.completion<100);
 const arrived=progress({vehicle:{...terminal,stopStatus:'at-stop'}});assert.equal(arrived.timelinePosition,2);assert.equal(arrived.completion,100);assert.equal(arrived.passedStops,2);assert.equal(arrived.confirmedStops,3);
 const first=progress({vehicle:{...vehicle,currentStopSequence:1,stopId:'A'}});assert.equal(first.completion,0);assert.equal(first.timelinePosition,null);
});
test('measured distance and an already-confirmed metric drawing have priority',()=>{
 const measured=progress({distance:{...empty,totalJourneyMeters:1000,traveledJourneyMeters:250,timelinePosition:.4,stopJourneyMeters:[0,625,1000]}});
 assert.equal(measured.mode,'distance');assert.equal(measured.completion,25);assert.equal(measured.timelinePosition,.4);
 const partial=progress({distance:{...empty,timelinePosition:.7}});assert.equal(partial.mode,'stops');assert.equal(partial.timelinePosition,.7);
});
test('unknown identity, stale frames, ETA-only passage flags and ambiguous visits cannot create progress',()=>{
 for(const input of [
  {journey:{...journey,networkId:'other'}},{journey:{...journey,journeyId:'other'}},{journey:{...journey,source:'siri'}},{journey:{...journey,fullJourney:false}},
  {vehicle:{...vehicle,recordedAt:null}},{vehicle:{...vehicle,recordedAt:new Date(now-120001).toISOString()}},
  {vehicle:{...vehicle,currentStopSequence:null,stopId:null},journey:{...journey,stops:stops.map((s,i)=>({...s,passed:i<2}))}},
  {vehicle:{...vehicle,currentStopSequence:999}},
  {vehicle:{...vehicle,currentStopSequence:null},journey:{...journey,stops:[stops[1],stops[0],stops[1]]},stops:[stops[1],stops[0],stops[1]]}
 ])assert.equal(progress(input).completion,null);
});
test('manual cancellation and removed or skipped visits never count as service',()=>{
 assert.equal(progress({journey:{...journey,cancelled:true}}).completion,null);
 const cancelled=stops.map((stop,i)=>({...stop,cancelled:i===0}));
 const result=progress({stops:cancelled,journey:{...journey,stops:cancelled}});assert.equal(result.passedStops,0);assert.equal(result.totalStops,2);assert.equal(result.timelinePosition,null);
 const removed=[stops[0],stops[2]];
 assert.equal(progress({stops:removed,journey:{...journey,stops:removed,stopListRestricted:true}}).completion,null);
 const retained=progress({vehicle:{...vehicle,currentStopSequence:3,stopId:'C'},stops:removed,journey:{...journey,stops:removed,stopListRestricted:true}});assert.equal(retained.totalStops,2);assert.equal(retained.passedStops,1);
});


test('a partial course retains measured local placement without claiming a whole-course percentage',()=>{
 const partial=progress({journey:{...journey,fullJourney:false},distance:{...empty,timelinePosition:.5}});
 assert.equal(partial.timelinePosition,.5);assert.equal(partial.completion,null);assert.equal(partial.mode,'unknown');
});
test('SIRI uses the same-frame monotone prefix, never the independent ETA list',()=>{
 const siriJourney={...journey,source:'siri'};
 const siri={...vehicle,source:'siri',currentStopSequence:undefined,upcomingStopVisits:[{id:'B',sequence:null},{id:'C',sequence:null}]};
 assert.equal(progress({journey:siriJourney,vehicle:siri}).mode,'stops');
 assert.equal(progress({journey:siriJourney,vehicle:{...siri,upcomingStopVisits:undefined}}).completion,null);
});

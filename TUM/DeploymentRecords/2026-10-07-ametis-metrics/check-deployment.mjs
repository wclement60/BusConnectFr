import fs from 'node:fs/promises';
import assert from 'node:assert/strict';
import {execFile} from 'node:child_process';
import {promisify} from 'node:util';
const run=promisify(execFile),host=process.argv[2],label=process.argv[3]||'candidate',publicHost='https://www.busconnect.fr';
const cli='/Users/weibel/.npm/_npx/69f9afb961c37556/node_modules/vercel/dist/vc.js';
async function get(path){
 if(host===publicHost){const response=await fetch(host+path,{signal:AbortSignal.timeout(25000)});assert.equal(response.status,200);return response.json();}
 const {stdout}=await run(process.execPath,[cli,'curl',path,'--deployment',host,'--scope','busconnect','--','--silent','--show-error','--max-time','25','--write-out','\n%{http_code}'],{cwd:'/private/tmp/busconnect-website-vps/site',maxBuffer:8*1024*1024});
 const split=stdout.lastIndexOf('\n');assert.equal(Number(stdout.slice(split+1)),200);return JSON.parse(stdout.slice(0,split));
}
const proofs=[];
for(const [network,line]of [['KEOL','N3'],['KEOL','7'],['STAR','C1']]){
 const fleet=await(await fetch(publicHost+'/api/plan-interactif/vehicles?network='+network)).json();
 const vehicles=fleet.vehicles.filter(v=>v.line===line&&v.journeyId&&Date.now()-Date.parse(v.recordedAt)<90000).slice(0,4);
 let proof;for(const v of vehicles){
  const q=new URLSearchParams({network,vehicle:v.id,journey:v.journeyId,source:v.source,route:v.routeId,recorded:v.recordedAt});if(v.serviceDate)q.set('date',v.serviceDate);if(v.tripStartTime)q.set('start',v.tripStartTime);
  const journey=await get('/api/plan-interactif/vehicle-journey?'+q);assert.equal(journey.status,'ready');if(journey.sourceVersion)q.set('version',journey.sourceVersion);
  const begin=performance.now(),live=await get('/api/plan-interactif/vehicle-stops?'+q);
  if(live.status!=='ready')continue;const real=live.stops.filter(s=>s.timeKind==='realtime'&&s.expectedAt);if(!real.some(s=>Date.parse(s.expectedAt)>Date.now()))continue;
  assert(Date.now()-Date.parse(live.recordedAt)<120000);assert.equal(live.sourceVersion,journey.sourceVersion);assert.equal(live.remainingOnly,false);
  for(const s of real)assert(journey.stops.some(t=>t.id===s.id&&t.sequence===s.sequence));
  proof={network,line,vehicle:v.id,journeyId:v.journeyId,sourceVersion:live.sourceVersion,status:live.status,recordedAt:live.recordedAt,scheduledStops:journey.stops.length,realtimeStops:real.length,elapsedMs:Math.round(performance.now()-begin),examples:real.filter(s=>Date.parse(s.expectedAt)>Date.now()).slice(0,2).map(s=>({name:s.name,scheduled:s.scheduledAt,expected:s.expectedAt}))};break;
 }
 assert(proof,'No live exact-course prediction for '+network+'/'+line);proofs.push(proof);
}
const result={host,verifiedAt:new Date().toISOString(),proofs};await fs.writeFile('/private/tmp/busconnect-ametis-metrics/'+label+'-validation.json',JSON.stringify(result,null,2));console.log(JSON.stringify(result,null,2));

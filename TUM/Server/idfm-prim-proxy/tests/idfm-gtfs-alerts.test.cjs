const {test}=require('node:test');
const assert=require('node:assert/strict');
const {readFileSync}=require('node:fs');
const {runInNewContext}=require('node:vm');
const ts=require('typescript'), binding=require('gtfs-realtime-bindings');
const api={}; const transpile=p=>ts.transpileModule(readFileSync(p,'utf8'),{compilerOptions:{module:ts.ModuleKind.CommonJS,target:ts.ScriptTarget.ES2022}}).outputText;
const globals={URL,Request,Response,Headers,Date,AbortSignal,TextEncoder,Uint8Array,Map,Set,Promise,fetch};
runInNewContext(transpile('lib/idfmGTFSAlertsServer.ts'),{...globals,exports:api,require:()=>binding});
const G=binding.transit_realtime, NOW=Date.parse('2026-10-08T00:20:00Z');
const source=()=>({header:{gtfsRealtimeVersion:'2.0',timestamp:NOW/1000},entity:[{id:'works',alert:{
 headerText:{translation:[{language:'en',text:'Works'},{language:'fr',text:'Travaux'}]},descriptionText:{translation:[{text:'Arrêt reporté'}]},
 activePeriod:[{start:NOW/1000-60,end:NOW/1000+60},{start:NOW/1000+3600,end:NOW/1000+7200}],
 informedEntity:[{routeId:'IDFM:C01420',stopId:'IDFM:1234'},{routeId:'IDFM:C01421'}],cause:10,effect:1}}]});
const encode=s=>G.FeedMessage.encode(G.FeedMessage.fromObject(s)).finish();
const normalize=s=>api.normalizeIDFMAlerts(G.FeedMessage.decode(encode(s)),NOW);
const plain=x=>JSON.parse(JSON.stringify(x));
test('preserves French message, exact route+stop selector conjunction and application period gaps',()=>{
 const out=normalize(source()); assert.equal(out.source,'idfm-gtfs-alerts'); assert.equal(out.alerts[0].title,'Travaux');
 assert.equal(out.alerts[0].activePeriods.length,2); assert.equal(out.alerts[0].cause,10);assert.equal(out.alerts[0].effect,1);
 assert.deepEqual(plain(out.alerts[0].informedEntities),[{routeId:'IDFM:C01420',stopId:'IDFM:1234'},{routeId:'IDFM:C01421'}]);
 assert.equal(Date.parse(out.expiresAt)-NOW,120000);
});
test('expired, deleted, invalid periods cannot become an all-time alert',()=>{
 for(const edit of [s=>s.entity[0].isDeleted=true,s=>s.entity[0].alert.activePeriod=[{end:NOW/1000}],s=>s.entity[0].alert.activePeriod=[{start:NOW/1000+60,end:NOW/1000}]]){
  const s=source();edit(s);assert.equal(normalize(s).alerts.length,0);
 }
 const s=source();delete s.entity[0].alert.activePeriod;assert.equal(normalize(s).alerts[0].activePeriods.length,0);
});
test('malformed selectors never lose their scope and widen to another line',()=>{
 for(const selector of [{routeId:'IDFM:C01420',stopId:'bad id'},{routeId:'IDFM:C01420',agencyId:'bad'},{routeId:'IDFM:C01420',trip:{tripId:'other'}},{routeId:'IDFM:C01420',trip:{tripId:'IDFM:123',routeId:'IDFM:C999'}}]){
  const s=source();s.entity[0].alert.informedEntity=[selector];assert.equal(normalize(s).alerts.length,0);
 }
});
test('old, future, differential and absent feed timestamps fail closed',()=>{
 for(const edit of [s=>s.header.timestamp-=601,s=>s.header.timestamp+=2,s=>delete s.header.timestamp,s=>s.header.incrementality=1]){
  const s=source();edit(s);assert.throws(()=>normalize(s));
 }
});
test('unsafe links stripped; defaults are not explicit effect or cause',()=>{
 const s=source();delete s.entity[0].alert.cause;delete s.entity[0].alert.effect;s.entity[0].alert.url={translation:[{text:'javascript:evil()'}]};
 const alert=normalize(s).alerts[0];assert.equal(alert.url,undefined);assert.equal(alert.cause,undefined);assert.equal(alert.effect,undefined);
});
test('one full-network fetch serves concurrent callers and cache hits, refreshes when expired',async()=>{
 let count=0, now=NOW;const load=api.createIDFMAlertsLoader({now:()=>now,fetch:async(url,opts)=>{count++;assert.equal(url,'http://gtfsidfm.clarifygdps.com/gtfs-rt-alerts-idfm');assert.equal(opts.redirect,'error');return new Response(encode(source()));}});
 const many=await Promise.all(Array.from({length:20},()=>load()));assert.ok(many.every(x=>x.status===200));assert.equal(count,1);
 await load();assert.equal(count,1);now+=120001;assert.equal((await load()).status,200);assert.equal(count,2);
});
test('expired snapshot never returned on network failure; cooldown avoids repeated upstream hits',async()=>{
 let now=NOW,count=0;const load=api.createIDFMAlertsLoader({now:()=>now,fetch:async()=>{count++;if(count>1)throw Error('offline');return new Response(encode(source()));}});
 assert.equal((await load()).status,200);now+=120001;assert.equal((await load()).status,503);assert.equal((await load()).status,503);assert.equal(count,2);
});
test('byte bounds, bad protobuf and stale publication return unavailable',async()=>{
 for(const response of [()=>new Response('bad'),()=>new Response('x',{headers:{'content-length':String(9*1024*1024)}}),()=>{const s=source();s.header.timestamp-=601;return new Response(encode(s));}]){
  const load=api.createIDFMAlertsLoader({now:()=>NOW,fetch:async()=>response()});assert.equal((await load()).status,503);
 }
});
test('endpoint only accepts GET without parameters and shares successful response through CDN',async()=>{
 const exports={};runInNewContext(transpile('api/idfm/alerts.ts'),{...globals,exports,require:()=>({loadIDFMAlerts:async()=>({status:200,body:{...normalize(source()),expiresAt:new Date(Date.now()+120000).toISOString()}})})});
 const handle=exports.default.fetch;
 assert.equal((await handle(new Request('https://test.invalid/?routeId=IDFM:C1'))).status,400);
 assert.equal((await handle(new Request('https://test.invalid/',{method:'POST'}))).status,405);
 const good=await handle(new Request('https://test.invalid/'));assert.equal(good.status,200);assert.match(good.headers.get('cache-control'),/s-maxage=1(19|20)/);
});

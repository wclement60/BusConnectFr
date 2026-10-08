import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import test from 'node:test';
const {PGlite}=await import(process.env.PGLITE_MODULE || '@electric-sql/pglite');
const original=await readFile(new URL('./audited-manual-notification-v1.sql',import.meta.url),'utf8');
const migration=await readFile(new URL('../migrations/20261005123000_manual_notification_gtfs_v2.sql',import.meta.url),'utf8');
const rollback=await readFile(new URL('../scripts/rollback-manual-notification-gtfs-v2.sql',import.meta.url),'utf8');
const ADMIN='00000000-0000-0000-0000-000000000011';
const uid=n=>'00000000-0000-0000-0000-'+String(n).padStart(12,'0');
async function setup() {
 const db=new PGlite();
 await db.exec(`
 CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role;
 CREATE SCHEMA auth;
 CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql AS $$ SELECT '${ADMIN}'::uuid $$;
 CREATE FUNCTION public.user_has_permission(id uuid,p text) RETURNS boolean LANGUAGE sql AS $$ SELECT id='${ADMIN}'::uuid $$;
 CREATE TABLE public.networks(network_id text primary key);
 CREATE TABLE public.routes(network_id text,route_id text);
 CREATE TABLE public.device_tokens(id bigint primary key,user_id uuid,token text,platform text,device_id text,updated_at timestamptz);
 CREATE TABLE public.user_preferences(user_id uuid,notify_network_alerts boolean);
 CREATE TABLE public.favorite_lines(user_id uuid,network_id text,line_id text);
 CREATE TABLE public.favorite_networks(user_id uuid,network_id text);
 CREATE TABLE public.user_notifications(id uuid primary key default gen_random_uuid(),user_id uuid,title text,body text,type text,network_id text,route_id text,is_read boolean,created_at timestamptz,event_key text);
 CREATE TABLE public.user_badge(user_id uuid primary key,count integer);
 CREATE TABLE public.manual_notification_campaigns(id uuid primary key,created_by uuid,title text,body text,audience jsonb,created_at timestamptz default now(),status text default 'pending',recipient_count integer,device_count integer,ios_count integer,android_count integer);
 CREATE TABLE public.manual_notification_deliveries(id uuid primary key default gen_random_uuid(),campaign_id uuid,user_id uuid,notification_id uuid,notification_created_at timestamptz,token text,platform text,badge integer);
 INSERT INTO networks VALUES ('NEW'),('new'),('TEST_A'),('TESTXA'),('LEGACY');
 INSERT INTO routes VALUES ('LEGACY','old');
 INSERT INTO device_tokens VALUES (1,'${uid(1)}','ios-new','ios','device1',now()),(2,'${uid(1)}','android-new','android','device2',now()),(3,'${uid(2)}','ios-lower','ios','device3',now()),(4,'${uid(3)}','ios-underscore','ios','device4',now()),(5,'${uid(4)}','ios-other','ios','device5',now()),(6,'${uid(5)}','ios-legacy','ios','device6',now()),(7,'${uid(6)}','ios-optout','ios','device7',now()),(8,'${uid(1)}','old-token','ios','device1',now()-interval '1 day');
 INSERT INTO favorite_lines VALUES ('${uid(1)}','NEW',' 000|/.. '),('${uid(2)}','new',' 000|/.. '),('${uid(3)}','TEST_A','x'),('${uid(4)}','TESTXA','x'),('${uid(5)}','LEGACY:child','old'),('${uid(6)}','NEW',' 000|/.. ');
 INSERT INTO favorite_networks VALUES ('${uid(1)}','NEW'),('${uid(2)}','new'),('${uid(3)}','TEST_A'),('${uid(4)}','TESTXA');
 INSERT INTO user_preferences VALUES ('${uid(6)}',false);
 `);
 await db.exec(original);
 await db.exec(migration);
 return db;
}
const audience=(network='NEW',lines=[' 000|/.. '])=>({mode:'selected',networks:[{networkId:network,lineIds:lines}]});
async function normalize(db,a=audience(),external=['NEW']) { return (await db.query('SELECT normalize_manual_notification_audience_v2($1,$2::text[]) AS value',[JSON.stringify(a),external])).rows[0].value; }
test('v2 is idempotent, private to service_role and requires exact admin/network/route provenance',async()=>{
 const db=await setup();
 try {
  await db.exec(migration);
  for(const role of ['anon','authenticated']) {
   const r=await db.query(`SELECT has_function_privilege($1,'public.preview_manual_notification_audience_v2(jsonb,uuid,text[])','EXECUTE') AS allowed`,[role]);assert.equal(r.rows[0].allowed,false);
   await db.exec('SET ROLE '+role);
   await assert.rejects(db.query('SELECT normalize_manual_notification_audience_v2($1,$2::text[])',[JSON.stringify(audience()),['NEW']]),/permission denied/);
   await db.exec('RESET ROLE');
  }
  await assert.rejects(db.query('SELECT preview_manual_notification_audience_v2($1,$2,$3::text[])',[JSON.stringify(audience()),uid(1),['NEW']]),/Accès refusé/);
  await assert.rejects(normalize(db,audience('MISSING'),['MISSING']),/Réseau inconnu/);
  await assert.rejects(normalize(db,audience(),[]),/Ligne inconnue/);
  await assert.rejects(normalize(db,audience(),['NEW','OTHER']),/Provenance/);
  await assert.rejects(normalize(db,{mode:'selected',networks:[{networkId:'NEW',lineIds:[],identityMode:'exact'}]},['NEW']),/Sélection/);
  const normalized=await normalize(db);assert.equal(normalized.networks[0].networkId,'NEW');assert.deepEqual(normalized.networks[0].lineIds,[' 000|/.. ']);assert.equal(normalized.networks[0].identityMode,'exact');
 } finally {await db.close();}
});
test('exact NEW/new and TEST_A/TESTXA stay distinct, device dedup and opt-outs preserved, v1 aliases retained',async()=>{
 const db=await setup();
 try {
  for(const [network,expected] of [['NEW',uid(1)],['new',uid(2)],['TEST_A',uid(3)],['TESTXA',uid(4)]]) {
   const norm=await normalize(db,audience(network,[]),[network]);
   const rows=(await db.query('SELECT * FROM manual_notification_targets($1)',[JSON.stringify(norm)])).rows;
   assert.deepEqual([...new Set(rows.map(x=>x.user_id))],[expected]);
   assert.ok(rows.every(x=>x.token!=='old-token'));
  }
  const preview=(await db.query('SELECT preview_manual_notification_audience_v2($1,$2,$3::text[]) AS p',[JSON.stringify(audience()),ADMIN,['NEW']])).rows[0].p;
  assert.deepEqual(preview,{users:1,devices:2,ios:1,android:1});
  const old=(await db.query('SELECT normalize_manual_notification_audience($1) AS a',[JSON.stringify(audience('LEGACY',['old']))])).rows[0].a;
  const oldTargets=(await db.query('SELECT * FROM manual_notification_targets($1)',[JSON.stringify(old)])).rows;
  assert.equal(oldTargets.length,1);assert.equal(oldTargets[0].user_id,uid(5));
  assert.equal((await normalize(db,audience('LEGACY',['old']),[])).networks[0].networkId,'LEGACY');
 } finally {await db.close();}
});
test('enqueue v2 preserves raw push context, idempotency, badges, queue and rollback does not rewrite data',async()=>{
 const db=await setup();
 try {
  const campaign=uid(90),args=[campaign,ADMIN,'Message','Contenu',JSON.stringify(audience()),['NEW']];
  const sql='SELECT enqueue_manual_notification_campaign_v2($1,$2,$3,$4,$5,$6::text[]) AS c';
  const first=(await db.query(sql,args)).rows[0].c;assert.equal(first.recipient_count,1);assert.equal(first.device_count,2);
  assert.deepEqual((await db.query(sql,args)).rows[0].c,first);
  const inbox=(await db.query('SELECT network_id,route_id,event_key FROM user_notifications')).rows;
  assert.deepEqual(inbox,[{network_id:'NEW',route_id:' 000|/.. ',event_key:'manual:'+campaign}]);
  assert.equal((await db.query('SELECT count FROM user_badge')).rows[0].count,1);
  await assert.rejects(db.query(sql,[campaign,ADMIN,'Different','Contenu',JSON.stringify(audience()),['NEW']]),/déjà utilisé/);
  await db.exec(rollback);
  assert.equal((await db.query('SELECT count(*)::int AS n FROM manual_notification_deliveries')).rows[0].n,2);
  assert.equal((await db.query('SELECT count(*)::int AS n FROM manual_notification_targets($1)',[JSON.stringify(first.audience)])).rows[0].n,2);
  assert.equal((await db.query("SELECT to_regprocedure('public.enqueue_manual_notification_campaign(uuid,uuid,text,text,jsonb)') IS NOT NULL AS exists")).rows[0].exists,true);
 } finally {await db.close();}
});
test('migration refuses to overwrite a concurrently changed recipient rule',async()=>{
 const db=await setup();
 try {
  const definition=(await db.query("SELECT pg_get_functiondef('public.manual_notification_targets(jsonb)'::regprocedure) AS definition")).rows[0].definition;
  await db.exec(definition.replace('and d.user_id is not null','and d.user_id is not null AND false'));
  await assert.rejects(db.exec(migration),/changed since the audited baseline/);
  await db.exec('ROLLBACK');
  const current=(await db.query("SELECT pg_get_functiondef('public.manual_notification_targets(jsonb)'::regprocedure) AS definition")).rows[0].definition;
  assert.ok(current.includes('AND false'));
 } finally {await db.close();}
});

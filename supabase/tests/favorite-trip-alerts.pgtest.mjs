import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test from 'node:test';

// Real PostgreSQL execution in PGlite; no hosted database is contacted.
// PGLITE_MODULE=/absolute/path/to/@electric-sql/pglite/dist/index.js node --test this-file
const { PGlite } = await import(process.env.PGLITE_MODULE ?? '@electric-sql/pglite');
const migration = await readFile(new URL('../migrations/20260925120000_favorite_trip_alerts.sql', import.meta.url), 'utf8');
const cronMigration = await readFile(new URL('../migrations/20260925120100_favorite_trip_alert_cron.sql', import.meta.url), 'utf8');
const user = '00000000-0000-0000-0000-000000000001';
const otherUser = '00000000-0000-0000-0000-000000000002';

async function setup() {
  const db = new PGlite();
  await db.exec(`
    CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role;
    CREATE TABLE favorite_trips(id uuid DEFAULT gen_random_uuid() PRIMARY KEY, user_id uuid, network_id text,
      trip_id text, route_id text, route_short_name text, departure_stop_id text, departure_stop_name text,
      arrival_stop_id text, direction_id integer, scheduled_departure_time text, cityway_vjourney_id bigint);
    CREATE TABLE user_preferences(user_id uuid PRIMARY KEY, notify_bus_approaching boolean);
    CREATE TABLE users(id uuid PRIMARY KEY, connect_plus_expires_at timestamptz);
    CREATE TABLE trips(network_id text, trip_id text, service_id text, PRIMARY KEY(network_id,trip_id));
    CREATE TABLE calendar(network_id text, service_id text, start_date date, end_date date,
      monday boolean, tuesday boolean, wednesday boolean, thursday boolean, friday boolean, saturday boolean, sunday boolean);
    CREATE TABLE calendar_dates(network_id text, service_id text, date date, exception_type integer);
    CREATE TABLE stop_times(network_id text, trip_id text, stop_id text, stop_sequence integer, departure_time text);
    CREATE TABLE cancelled_trips(network_id text, trip_id text, cancellation_date date);
    CREATE TABLE user_notifications(id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL,
      title text NOT NULL, body text NOT NULL, type text, network_id text, route_id text, trip_id text,
      is_read boolean NOT NULL DEFAULT false, event_key text, service_date date,
      UNIQUE(user_id,event_key));
    CREATE TABLE user_badge(user_id uuid PRIMARY KEY, count integer NOT NULL DEFAULT 0);
    CREATE FUNCTION increment_user_badge(p_user_id uuid) RETURNS integer LANGUAGE plpgsql AS $$
      DECLARE result integer;
      BEGIN INSERT INTO user_badge(user_id,count) VALUES(p_user_id,1)
        ON CONFLICT(user_id) DO UPDATE SET count=user_badge.count+1 RETURNING count INTO result;
        RETURN result;
      END; $$;
    INSERT INTO users VALUES('${user}','2100-01-01'),('${otherUser}','2100-01-01');
    INSERT INTO user_preferences VALUES('${user}',true),('${otherUser}',true);
    INSERT INTO trips VALUES('N','trip','service');
    INSERT INTO calendar VALUES('N','service','2026-01-01','2100-01-01',true,true,true,true,true,true,true);
    INSERT INTO stop_times VALUES('N','trip','start',10,'07:00:00'),('N','trip','board',20,'07:30:00');
    INSERT INTO favorite_trips(user_id,network_id,trip_id,route_id,departure_stop_id,arrival_stop_id,scheduled_departure_time)
      VALUES('${user}','N','trip','route','board','end','07:30:00');
  `);
  try { await db.exec(migration); }
  catch (error) { await db.close(); throw error; }
  return db;
}
async function candidates(db, now='2026-09-25T05:25:00Z') {
  return (await db.query('SELECT * FROM favorite_trip_alert_candidates_v1($1)', [now])).rows.map((row) => row.favorite_trip_alert_candidates_v1);
}
async function prefs(db, value) {
  await db.query('UPDATE favorite_trips SET alert_preferences=$1::jsonb', [JSON.stringify(value)]);
}

test('additive migration is executable, retry-safe and preserves old favorites', async () => {
  const db = await setup();
  try {
    const secret = (await db.query('SELECT invocation_secret FROM favorite_trip_alert_worker_config')).rows[0].invocation_secret;
    await db.exec(migration);
    assert.equal((await db.query('SELECT invocation_secret FROM favorite_trip_alert_worker_config')).rows[0].invocation_secret,secret,
      'Reapplying migration cannot rotate the deployed worker secret');
    const old = (await db.query('SELECT alert_preferences FROM favorite_trips')).rows;
    assert.deepEqual(old, [{alert_preferences:null}]);
    for (const value of [null, {}, {weekdays:[]}, {weekdays:[1,5,7],approaching:true,live_started:false,delay:false,cancellation:true,lead_minutes:30,stops_before:5}]) {
      assert.equal((await db.query('SELECT valid_favorite_trip_alert_preferences($1::jsonb) AS valid',[value === null ? null : JSON.stringify(value)])).rows[0].valid,true);
    }
    for (const value of [true, [], {weekdays:[0]}, {weekdays:[8]}, {weekdays:['1']}, {weekdays:null}, {approaching:'true'}, {live_started:null}, {lead_minutes:0}, {lead_minutes:31}, {stops_before:6}]) {
      assert.equal((await db.query('SELECT valid_favorite_trip_alert_preferences($1::jsonb) AS valid',[JSON.stringify(value)])).rows[0].valid,false,JSON.stringify(value));
    }
    await assert.rejects(prefs(db,{weekdays:[8]}), /favorite_trip_alert_preferences_valid/);
    const privileges = (await db.query(`SELECT
      has_function_privilege('anon','favorite_trip_alert_candidates_v1(timestamptz,integer,integer)','EXECUTE') AS anon,
      has_function_privilege('authenticated','claim_favorite_trip_alerts_v1(jsonb)','EXECUTE') AS authenticated,
      has_function_privilege('service_role','claim_favorite_trip_alerts_v1(jsonb)','EXECUTE') AS service,
      has_table_privilege('authenticated','favorite_trip_alert_delivery','SELECT') AS receipts,
      has_table_privilege('anon','favorite_trip_alert_worker_config','SELECT') AS anon_secret,
      has_table_privilege('authenticated','favorite_trip_alert_worker_config','SELECT') AS user_secret,
      has_table_privilege('service_role','favorite_trip_alert_worker_config','SELECT') AS service_secret`)).rows[0];
    assert.deepEqual(privileges,{anon:false,authenticated:false,service:true,receipts:false,anon_secret:false,user_secret:false,service_secret:true});
    assert.equal((await db.query("SELECT relrowsecurity FROM pg_class WHERE oid='favorite_trip_alert_worker_config'::regclass")).rows[0].relrowsecurity,true);
  } finally { await db.close(); }
});

test('cron replacement keeps one job and reads its private secret at execution time', async () => {
  const db = await setup();
  try {
    await db.exec(`
      CREATE SCHEMA cron; CREATE SCHEMA net;
      CREATE TABLE cron.job(jobid bigserial PRIMARY KEY,jobname text,schedule text,command text);
      CREATE TABLE cron_edge_function_config(key text PRIMARY KEY,value text);
      INSERT INTO cron_edge_function_config VALUES('notify_bus_approaching_url','https://example.invalid/worker'),('notify_bus_approaching_key','public-test-key');
      CREATE TABLE net.captured_requests(url text,headers jsonb,body jsonb,timeout_milliseconds integer);
      CREATE FUNCTION cron.unschedule(name text) RETURNS boolean LANGUAGE plpgsql AS $$ BEGIN DELETE FROM cron.job WHERE jobname=name; RETURN FOUND; END; $$;
      CREATE FUNCTION cron.schedule(name text,sched text,cmd text) RETURNS bigint LANGUAGE sql AS $$ INSERT INTO cron.job(jobname,schedule,command) VALUES(name,sched,cmd) RETURNING jobid; $$;
      CREATE FUNCTION net.http_post(url text,headers jsonb,body jsonb,timeout_milliseconds integer) RETURNS bigint LANGUAGE plpgsql AS $$ BEGIN INSERT INTO net.captured_requests VALUES(url,headers,body,timeout_milliseconds); RETURN 1; END; $$;
    `);
    await db.exec(cronMigration);
    await db.exec(cronMigration);
    const jobs = (await db.query('SELECT * FROM cron.job')).rows;
    assert.equal(jobs.length,1); assert.equal(jobs[0].schedule,'* * * * *');
    const secret = (await db.query('SELECT invocation_secret FROM favorite_trip_alert_worker_config')).rows[0].invocation_secret;
    assert.ok(!jobs[0].command.includes(secret),'The job definition does not embed the secret');
    await db.exec(jobs[0].command);
    const request = (await db.query('SELECT * FROM net.captured_requests')).rows[0];
    assert.equal(request.url,'https://example.invalid/worker');
    assert.equal(request.headers.Authorization,'Bearer public-test-key');
    assert.equal(request.headers['x-trip-alert-secret'],secret);
    assert.equal(request.timeout_milliseconds,120000);
    assert.deepEqual(request.body,{});
  } finally { await db.close(); }
});

test('candidates respect selected weekdays, actual calendar exceptions, global switch, subscription and windows', async () => {
  const db = await setup();
  try {
    assert.equal((await candidates(db)).length,1,'Legacy favorite remains eligible');
    await prefs(db,{weekdays:[5], approaching:true});
    assert.equal((await candidates(db)).length,1);
    await prefs(db,{weekdays:[1], approaching:true});
    assert.equal((await candidates(db)).length,0);
    await prefs(db,{weekdays:[], approaching:true});
    assert.equal((await candidates(db)).length,0,'Pause means no candidates');
    await prefs(db,{weekdays:[5], approaching:false,live_started:false});
    assert.equal((await candidates(db)).length,0);
    await prefs(db,{weekdays:[5], approaching:false,live_started:true});
    assert.equal((await candidates(db)).length,1,'GPS-start only still polls until its event');
    await db.exec('UPDATE user_preferences SET notify_bus_approaching=false');
    assert.equal((await candidates(db)).length,0);
    await db.exec("UPDATE user_preferences SET notify_bus_approaching=true; UPDATE users SET connect_plus_expires_at='2026-01-01'");
    assert.equal((await candidates(db)).length,0);
    await db.exec("UPDATE users SET connect_plus_expires_at='2100-01-01'; UPDATE calendar SET friday=false");
    assert.equal((await candidates(db)).length,0);
    await db.exec("INSERT INTO calendar_dates VALUES('N','service','2026-09-25',1)");
    assert.equal((await candidates(db)).length,1,'Added service date overrides regular Friday');
    await db.exec("INSERT INTO calendar_dates VALUES('N','service','2026-09-25',2)");
    assert.equal((await candidates(db)).length,0,'Removed date is authoritative');
    await db.exec("DELETE FROM calendar_dates WHERE exception_type=2; INSERT INTO cancelled_trips VALUES('N','trip','2026-09-25')");
    assert.equal((await candidates(db)).length,0);
    await db.exec('DELETE FROM cancelled_trips');
    assert.equal((await candidates(db,'2026-09-25T00:00:00Z')).length,0,'Do not poll hours before departure');
    assert.equal((await candidates(db,'2026-09-25T08:00:00Z')).length,0,'Do not poll hours after departure');
    const recipients = (await db.query("SELECT * FROM favorite_trip_event_recipients_v1('N','trip','2026-09-25','delay')")).rows;
    assert.deepEqual(recipients,[{user_id:user}]);
    await prefs(db,{weekdays:[5],delay:false});
    assert.equal((await db.query("SELECT * FROM favorite_trip_event_recipients_v1('N','trip','2026-09-25','delay')")).rows.length,0);
  } finally { await db.close(); }
});

test('overnight windows use the chosen service weekday and Paris civil time across DST', async () => {
  const db = await setup();
  try {
    await db.exec("UPDATE stop_times SET departure_time='25:15:00' WHERE stop_id='board'");
    await prefs(db,{weekdays:[5]});
    const normal = await candidates(db,'2026-09-25T23:10:00Z');
    assert.equal(normal.length,1);
    assert.equal(normal[0].service_date,'2026-09-25');
    assert.equal(Date.parse(normal[0].scheduled_departure_at),Date.parse('2026-09-25T23:15:00Z'));
    await prefs(db,{weekdays:[6]});
    assert.equal((await candidates(db,'2026-09-25T23:10:00Z')).length,0,'Calendar is Friday service, not Saturday wall clock');
    await db.exec("UPDATE stop_times SET departure_time='27:15:00' WHERE stop_id='board'");
    const spring = await candidates(db,'2026-03-29T01:10:00Z');
    assert.equal(spring.length,1);
    assert.equal(spring[0].service_date,'2026-03-28');
    assert.equal(Date.parse(spring[0].scheduled_departure_at),Date.parse('2026-03-29T01:15:00Z'));
    const autumn = await candidates(db,'2026-10-25T02:10:00Z');
    assert.equal(autumn.length,1);
    assert.equal(Date.parse(autumn[0].scheduled_departure_at),Date.parse('2026-10-25T02:15:00Z'));
  } finally { await db.close(); }
});

test('a loop boarding stop resolves only the saved occurrence, never the first arbitrary match', async () => {
  const db = await setup();
  try {
    await db.exec("INSERT INTO stop_times VALUES('N','trip','board',30,'08:30:00')");
    let rows = await candidates(db);
    assert.equal(rows.length,1); assert.equal(rows[0].departure_sequence,20);
    await db.exec("UPDATE favorite_trips SET scheduled_departure_time='08:30:00'");
    rows = await candidates(db,'2026-09-25T06:25:00Z');
    assert.equal(rows.length,1); assert.equal(rows[0].departure_sequence,30);
    await db.exec('UPDATE favorite_trips SET scheduled_departure_time=NULL');
    assert.equal((await candidates(db)).length,0,'An old ambiguous loop favorite gets no guessed alert');
    await db.exec("UPDATE favorite_trips SET scheduled_departure_time='08:30:00'; INSERT INTO stop_times VALUES('N','trip','board',40,'08:30:00')");
    assert.equal((await candidates(db,'2026-09-25T06:25:00Z')).length,0,'Two same-time occurrences remain ambiguous');
  } finally { await db.close(); }
});

test('event leases, inbox and badges are transactional and retry-safe', async () => {
  const db = await setup();
  try {
    const today = (await db.query('SELECT current_date::text AS day')).rows[0].day;
    const event = {user_id:user,event_key:'bus_approaching:v1:'+'a'.repeat(64),network_id:'N',route_id:'route',trip_id:'trip',departure_stop_id:'board',service_date:today,kind:'bus_approaching',title:'Bus',body:'5 min'};
    const claim = async (events=[event]) => (await db.query('SELECT * FROM claim_favorite_trip_alerts_v1($1::jsonb)',[JSON.stringify(events)])).rows.map((row)=>row.claim_favorite_trip_alerts_v1);
    const initial = await Promise.all([claim(),claim()]);
    assert.equal(initial.flat().length,1,'Concurrent caller requests acquire one lease');
    const first = initial.flat()[0];
    assert.equal(first.badge,1); assert.ok(first.notification_id); assert.ok(first.lease_token);
    assert.equal((await claim()).length,0,'An overlapping cron cannot claim the same event');
    await db.exec('UPDATE favorite_trip_alert_delivery SET lease_until=now()-interval \'1 second\'');
    const retry = (await claim())[0];
    assert.equal(retry.notification_id,first.notification_id); assert.equal(retry.badge,1);
    assert.notEqual(retry.lease_token,first.lease_token);
    await db.query('SELECT finish_favorite_trip_alerts_v1($1::jsonb)',[JSON.stringify([{...event,lease_token:first.lease_token,delivered:true}])]);
    assert.equal((await db.query('SELECT delivered FROM favorite_trip_alert_delivery')).rows[0].delivered,false,'An old worker cannot finish a new lease');
    await db.query('SELECT finish_favorite_trip_alerts_v1($1::jsonb)',[JSON.stringify([{...event,lease_token:retry.lease_token,delivered:true}])]);
    assert.equal((await claim()).length,0,'A delivered event cannot be replayed');
    assert.equal((await db.query('SELECT count(*)::int AS n FROM user_notifications')).rows[0].n,1);
    assert.equal((await db.query('SELECT count FROM user_badge')).rows[0].count,1);
    await db.exec(`CREATE OR REPLACE FUNCTION increment_user_badge(p_user_id uuid) RETURNS integer LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'badge failure'; END; $$`);
    await assert.rejects(claim([{...event,event_key:'trip_live_started:v1:'+'b'.repeat(64),kind:'trip_live_started'}]), /badge failure/);
    assert.equal((await db.query('SELECT count(*)::int AS n FROM user_notifications')).rows[0].n,1,'Failed badge rolls back the inbox');
    assert.equal((await db.query('SELECT count(*)::int AS n FROM favorite_trip_alert_delivery')).rows[0].n,1,'Failed badge rolls back delivery receipt');
  } finally { await db.close(); }
});

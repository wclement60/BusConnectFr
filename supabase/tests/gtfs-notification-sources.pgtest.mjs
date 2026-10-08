import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test from 'node:test';

// Real PostgreSQL execution in PGlite; no hosted database is contacted.
// PGLITE_MODULE=/absolute/path/to/@electric-sql/pglite/dist/index.js node --test this-file
const { PGlite } = await import(process.env.PGLITE_MODULE ?? '@electric-sql/pglite');
const migration = await readFile(new URL('../migrations/20261005115000_gtfs_notification_prerequisites.sql', import.meta.url), 'utf8');
const cronMigration = await readFile(new URL('../migrations/20260925120100_favorite_trip_alert_cron.sql', import.meta.url), 'utf8');
const externalMigration = await readFile(new URL('../migrations/20261005120000_gtfs_notification_sources.sql', import.meta.url), 'utf8');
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
  // Simulate the deployed preference-only hotfix, without any alert RPC/table.
  await db.exec("ALTER TABLE favorite_trips ADD COLUMN alert_preferences jsonb");
  try { await db.exec(migration); await db.exec(externalMigration); }
  catch (error) { await db.close(); throw error; }
  return db;
}
async function candidates(db, now='2026-09-25T05:25:00Z') {
  return (await db.query('SELECT * FROM favorite_trip_alert_candidates_v1($1)', [now])).rows.map((row) => row.favorite_trip_alert_candidates_v1);
}
async function prefs(db, value) {
  await db.query('UPDATE favorite_trips SET alert_preferences=$1::jsonb', [JSON.stringify(value)]);
}


test('external migration is additive, retry-safe and service_role only',async()=>{
 const db=await setup();try {
  await db.exec(externalMigration);
  const rows=(await db.query("SELECT count(*)::int AS n FROM favorite_trips")).rows;
  assert.equal(rows[0].n,1);
  const rights=(await db.query(`SELECT
   has_function_privilege('anon','favorite_trip_external_subscriptions_v1(text[],timestamptz,integer,integer)','EXECUTE') AS anon,
   has_function_privilege('authenticated','favorite_trip_external_recipients_v1(text,text,date,text)','EXECUTE') AS authenticated,
   has_function_privilege('service_role','favorite_trip_external_recipients_v1(text,text,date,text)','EXECUTE') AS service`)).rows[0];
  assert.deepEqual(rights,{anon:false,authenticated:false,service:true});
  assert.equal((await candidates(db)).length,1,'Old RPC is intact for rollback');
 }finally{await db.close();}
});
test('legacy candidates exclude managed GTFS; raw subscriptions survive removal of static rows',async()=>{
 const db=await setup();try{
  let rows=await db.query("SELECT * FROM favorite_trip_alert_candidates_legacy_v2(ARRAY['N'],'2026-09-25T05:25Z')");
  assert.equal(rows.rows.length,0);
  rows=await db.query("SELECT * FROM favorite_trip_alert_candidates_legacy_v2(ARRAY[]::text[],'2026-09-25T05:25Z')");
  assert.equal(rows.rows.length,1);
  await db.exec('DELETE FROM stop_times; DELETE FROM trips; DELETE FROM calendar; DELETE FROM calendar_dates');
  const raw=()=>db.query("SELECT * FROM favorite_trip_external_subscriptions_v1(ARRAY['N'],'2026-09-25T05:25Z')");
  assert.equal((await raw()).rows.length,1);
  await prefs(db,{weekdays:[]});assert.equal((await raw()).rows.length,0);
  await prefs(db,{weekdays:[1]});assert.equal((await raw()).rows.length,1,'Worker checks the actual service weekday');
  await db.exec('UPDATE user_preferences SET notify_bus_approaching=false');assert.equal((await raw()).rows.length,0);
  await db.exec("UPDATE user_preferences SET notify_bus_approaching=true; UPDATE users SET connect_plus_expires_at='2026-01-01'");assert.equal((await raw()).rows.length,0);
 }finally{await db.close();}
});
test('external recipients retain date-specific preferences without legacy service calendar',async()=>{
 const db=await setup();try{
  await db.exec('DELETE FROM trips; DELETE FROM calendar');
  await prefs(db,{weekdays:[5],delay:true,cancellation:false});
  assert.equal((await db.query("SELECT * FROM favorite_trip_external_recipients_v1('N','trip','2026-09-25','delay')")).rows.length,1);
  assert.equal((await db.query("SELECT * FROM favorite_trip_external_recipients_v1('N','trip','2026-09-25','cancellation')")).rows.length,0);
  assert.equal((await db.query("SELECT * FROM favorite_trip_external_recipients_v1('N','trip','2026-09-26','delay')")).rows.length,0);
  assert.equal((await db.query("SELECT * FROM favorite_trip_external_recipients_v1('N','trip','2026-09-25','unknown')")).rows.length,0);
  const rollback=await readFile(new URL('../scripts/rollback-gtfs-notification-sources.sql',import.meta.url),'utf8');await db.exec(rollback);
  assert.equal((await db.query('SELECT count(*)::int n FROM favorite_trips')).rows[0].n,1);
  assert.equal((await db.query("SELECT to_regprocedure('public.favorite_trip_alert_candidates_v1(timestamptz,integer,integer)') IS NOT NULL present")).rows[0].present,true);
 }finally{await db.close();}
});

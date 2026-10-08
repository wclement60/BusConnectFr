import assert from 'node:assert/strict';
import test from 'node:test';
import { readFile } from 'node:fs/promises';
const { PGlite } = await import(process.env.PGLITE_MODULE ?? '@electric-sql/pglite');
const migration=await readFile(new URL('../migrations/20261005121000_decouple_manual_gtfs_foreign_keys.sql',import.meta.url),'utf8');
const rollback=await readFile(new URL('../scripts/rollback-manual-gtfs-foreign-keys.sql',import.meta.url),'utf8');
async function fixture(){const db=new PGlite();await db.exec(`
 CREATE TABLE networks(network_id text PRIMARY KEY);INSERT INTO networks VALUES('N');
 CREATE TABLE trips(trip_id text,network_id text,PRIMARY KEY(trip_id,network_id));INSERT INTO trips VALUES('legacy','N');
 CREATE TABLE stops(stop_id text,network_id text,PRIMARY KEY(stop_id,network_id));INSERT INTO stops VALUES('legacy','N');
 CREATE TABLE cancelled_trips(id serial PRIMARY KEY,trip_id text,network_id text REFERENCES networks(network_id) ON DELETE CASCADE,
  CONSTRAINT cancelled_trips_trip_id_network_id_fkey FOREIGN KEY(trip_id,network_id) REFERENCES trips(trip_id,network_id) ON DELETE CASCADE);
 CREATE TABLE admin_trip_notifications(trip_id text,network_id text,
  CONSTRAINT admin_trip_notifications_trip_id_network_id_fkey FOREIGN KEY(trip_id,network_id) REFERENCES trips(trip_id,network_id) ON DELETE CASCADE);
 CREATE TABLE exceptional_departures(network_id text,exceptional_departure_stop_id text,original_departure_stop_id text,
  CONSTRAINT exceptional_departures_exceptional_departure_stop_id_netwo_fkey FOREIGN KEY(exceptional_departure_stop_id,network_id) REFERENCES stops(stop_id,network_id),
  CONSTRAINT exceptional_departures_original_departure_stop_id_network__fkey FOREIGN KEY(original_departure_stop_id,network_id) REFERENCES stops(stop_id,network_id));
 CREATE TABLE exceptional_terminus(network_id text,exceptional_terminus_stop_id text,original_terminus_stop_id text,
  CONSTRAINT exceptional_terminus_exceptional_terminus_stop_id_network__fkey FOREIGN KEY(exceptional_terminus_stop_id,network_id) REFERENCES stops(stop_id,network_id),
  CONSTRAINT exceptional_terminus_original_terminus_stop_id_network_id_fkey FOREIGN KEY(original_terminus_stop_id,network_id) REFERENCES stops(stop_id,network_id));
 ALTER TABLE trips ADD UNIQUE(network_id,trip_id);ALTER TABLE stops ADD UNIQUE(network_id,stop_id);
 CREATE TABLE routes(network_id text,route_id text,PRIMARY KEY(network_id,route_id));
 CREATE TABLE user_reports(network_id text,route_id text,stop_id text,trip_id text,
  CONSTRAINT user_reports_network_id_route_id_fkey FOREIGN KEY(network_id,route_id) REFERENCES routes(network_id,route_id),
  CONSTRAINT user_reports_network_id_stop_id_fkey FOREIGN KEY(network_id,stop_id) REFERENCES stops(network_id,stop_id),
  CONSTRAINT user_reports_network_id_trip_id_fkey FOREIGN KEY(network_id,trip_id) REFERENCES trips(network_id,trip_id));
 ALTER TABLE cancelled_trips ENABLE ROW LEVEL SECURITY;
 CREATE POLICY same_existing_policy ON cancelled_trips USING(false);
 INSERT INTO cancelled_trips(trip_id,network_id) VALUES('legacy','N');
 `);return db;}
test('nine audited constraints decouple new IDs, preserve old rows/network FK/RLS and rollback without deletions',async()=>{
 const db=await fixture();try{
  const before=(await db.query("SELECT tablename,policyname,qual FROM pg_policies")).rows;
  await assert.rejects(db.exec("INSERT INTO cancelled_trips(trip_id,network_id) VALUES('new','N')"),/foreign key/);
  await db.exec(migration);await db.exec(migration);
  await db.exec("INSERT INTO cancelled_trips(trip_id,network_id) VALUES('new','N');INSERT INTO admin_trip_notifications VALUES('new','N');INSERT INTO exceptional_departures VALUES('N','new','old-new');INSERT INTO exceptional_terminus VALUES('N','new','old-new');INSERT INTO user_reports VALUES('N','new','new','new')");
  await assert.rejects(db.exec("INSERT INTO cancelled_trips(trip_id,network_id) VALUES('new','unknown')"),/foreign key/);
  assert.deepEqual((await db.query('SELECT tablename,policyname,qual FROM pg_policies')).rows,before);
  assert.equal((await db.query("SELECT relrowsecurity FROM pg_class WHERE oid='cancelled_trips'::regclass")).rows[0].relrowsecurity,true);
  await db.exec('DELETE FROM trips');assert.equal((await db.query('SELECT count(*)::int n FROM cancelled_trips')).rows[0].n,2,'GTFS deletion must not cascade manual cancellations');
  await db.exec(rollback);await db.exec(rollback);
  assert.equal((await db.query('SELECT count(*)::int n FROM cancelled_trips')).rows[0].n,2);
  assert.equal((await db.query("SELECT count(*)::int n FROM pg_constraint WHERE contype='f' AND NOT convalidated")).rows[0].n,9);
  await assert.rejects(db.exec("INSERT INTO cancelled_trips(trip_id,network_id) VALUES('other','N')"),/foreign key/);
 }finally{await db.close();}
});
test('unexpected audited definition aborts instead of weakening an unrelated constraint',async()=>{
 const db=await fixture();try{
  await db.exec('ALTER TABLE cancelled_trips DROP CONSTRAINT cancelled_trips_trip_id_network_id_fkey;ALTER TABLE cancelled_trips ADD CONSTRAINT cancelled_trips_trip_id_network_id_fkey FOREIGN KEY(trip_id,network_id) REFERENCES trips(trip_id,network_id)');
  await assert.rejects(db.exec(migration),/Unexpected constraint definition/);await db.exec('ROLLBACK');
  assert.equal((await db.query("SELECT count(*)::int n FROM pg_constraint WHERE contype='f'")).rows[0].n,10,'Transaction restores earlier drops');
 }finally{await db.close();}
});

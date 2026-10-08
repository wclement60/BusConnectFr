import assert from 'node:assert/strict';import test from 'node:test';import {readFile} from 'node:fs/promises';
const {PGlite}=await import(process.env.PGLITE_MODULE??'@electric-sql/pglite');
const apply=await readFile(new URL('../scripts/connect-gtfs-alert-cron.sql',import.meta.url),'utf8');
const rollback=await readFile(new URL('../scripts/rollback-gtfs-alert-cron.sql',import.meta.url),'utf8');
test('cron gains private header without duplicate, schedule/timeout/endpoint change or exposing its secret',async()=>{
 const db=new PGlite();try{
 await db.exec(`CREATE SCHEMA cron;CREATE TABLE cron.job(jobid bigint PRIMARY KEY,jobname text,schedule text,active boolean,command text);
 CREATE TABLE favorite_trip_alert_worker_config(singleton boolean PRIMARY KEY,invocation_secret text);INSERT INTO favorite_trip_alert_worker_config VALUES(true,repeat('s',64));
 CREATE FUNCTION cron.alter_job(job_id bigint,command text) RETURNS void LANGUAGE sql AS $$ UPDATE cron.job SET command=$2 WHERE jobid=$1; $$;`);
 const original=`SELECT net.http_post(url := (SELECT value FROM cron_edge_function_config WHERE key='notify_bus_approaching_url'), headers := jsonb_build_object('Authorization','Bearer '||(SELECT value FROM cron_edge_function_config WHERE key='notify_bus_approaching_key')),body := '{}'::jsonb,timeout_milliseconds := 150000);`;
 await db.query("INSERT INTO cron.job VALUES(22,'notify-bus-approaching','* * * * *',true,$1)",[original]);
 await db.exec(apply);await db.exec(apply);
 const rows=(await db.query('SELECT * FROM cron.job')).rows;assert.equal(rows.length,1);const job=rows[0];
 assert.equal(job.jobid,22);assert.equal(job.schedule,'* * * * *');assert.equal(job.active,true);assert.ok(job.command.includes('150000'));assert.ok(job.command.includes('favorite_trip_alert_worker_config'));assert.ok(!job.command.includes('s'.repeat(64)));
 assert.equal((job.command.match(/x-trip-alert-secret/g)??[]).length,1);
 await db.exec(rollback);assert.equal((await db.query('SELECT command FROM cron.job')).rows[0].command,original);
 }finally{await db.close();}
});

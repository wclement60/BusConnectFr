import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test from 'node:test';

// PostgreSQL engine in an isolated in-memory database; no account/network access.
// PGlite serializes its one connection, so real multi-session contention is not
// simulated here. The production transaction uses a database advisory xact lock.
const { PGlite } = await import(process.env.PGLITE_MODULE ?? '@electric-sql/pglite');
const migration = await readFile(new URL('../migrations/20261008030000_seed_idfm_traffic_notifications.sql', import.meta.url), 'utf8');
const fn = 'public.seed_idfm_traffic_notifications(jsonb)';
const alert = (id = 'source-alert', overrides = {}) => ({ external_id: id, title: 'Bus N12 : Travaux', line_numbers: ['N12'], ...overrides });
const seed = async (db, alerts) => (await db.query('SELECT public.seed_idfm_traffic_notifications($1::jsonb) AS initialized', [JSON.stringify(alerts)])).rows[0].initialized;
const rows = async db => (await db.query('SELECT source,external_id,network_id,title,line_numbers,notified_at FROM public.seen_traffic_disruptions ORDER BY source,external_id')).rows;

async function setup() {
    const db = new PGlite();
    await db.exec(`
        CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role;
        CREATE TABLE public.seen_traffic_disruptions (
            id bigserial PRIMARY KEY, source text NOT NULL, external_id text NOT NULL,
            network_id text, title text, line_numbers text[] NOT NULL DEFAULT '{}',
            first_seen_at timestamptz NOT NULL DEFAULT now(), notified_at timestamptz,
            UNIQUE(source, external_id)
        );
        ALTER TABLE public.seen_traffic_disruptions ENABLE ROW LEVEL SECURITY;
        CREATE POLICY service_only ON public.seen_traffic_disruptions FOR ALL
            TO service_role USING (true) WITH CHECK (true);
        GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;
        GRANT SELECT, INSERT, UPDATE ON public.seen_traffic_disruptions TO service_role;
        GRANT USAGE, SELECT ON SEQUENCE public.seen_traffic_disruptions_id_seq TO service_role;
        CREATE TABLE public.user_notifications (id integer PRIMARY KEY, is_read boolean, body text);
        INSERT INTO public.user_notifications VALUES (1,true,'Existing inbox is untouched');
        INSERT INTO public.seen_traffic_disruptions(source,external_id,network_id,title,line_numbers,notified_at)
            VALUES ('oisemob','source-alert','AXO','Original Oise notice',ARRAY['A'],'2026-10-01T12:00Z');
    `);
    // Hosted public schemas can grant table privileges by default. The private
    // config must revoke these defaults, not merely rely on its RLS policy.
    await db.exec('ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT ALL ON TABLES TO anon, authenticated, service_role');
    await db.exec(migration);
    return db;
}

test('migration is additive/idempotent, security invoker and service_role only; seed never writes notifications', async () => {
    const db = await setup();
    try {
        await db.exec(migration);
        assert.deepEqual((await db.query(`SELECT
            has_function_privilege('anon',$1,'EXECUTE') AS anon,
            has_function_privilege('authenticated',$1,'EXECUTE') AS authenticated,
            has_function_privilege('service_role',$1,'EXECUTE') AS service`, [fn])).rows[0],
            {anon:false,authenticated:false,service:true});
        const definition = (await db.query(`SELECT prosecdef,prosrc,proconfig FROM pg_proc WHERE oid=$1::regprocedure`, [fn])).rows[0];
        assert.equal(definition.prosecdef,false);
        assert.ok(definition.proconfig.some(value => value.startsWith('search_path=')));
        assert.ok(definition.prosrc.includes('pg_catalog.pg_advisory_xact_lock'));
        for (const role of ['anon','authenticated']) {
            await db.exec('SET ROLE '+role);
            await assert.rejects(seed(db,[alert()]),/permission denied/);
            await db.exec('RESET ROLE');
        }
        await db.exec('SET ROLE service_role');
        assert.equal(await seed(db,[alert()]),false);
        await db.exec('RESET ROLE');
        const result = await rows(db);
        assert.equal(result.length,3);
        assert.deepEqual(result.find(row=>row.source==='idfm'),{
            source:'idfm',external_id:'source-alert',network_id:'IDFM',title:'Bus N12 : Travaux',line_numbers:['N12'],notified_at:null,
        });
        assert.equal(result.find(row=>row.source==='oisemob').title,'Original Oise notice');
        assert.deepEqual((await db.query('SELECT * FROM public.user_notifications')).rows,
            [{id:1,is_read:true,body:'Existing inbox is untouched'}]);
    } finally { await db.close(); }
});

test('first seed covers a full 1000-alert snapshot with raw IDs; later calls never seed or rewrite history',async()=>{
    const db=await setup();
    try {
        const alerts=Array.from({length:1000},(_,i)=>alert('IDFM:alert /'+i,{line_numbers:i%2?[]:['N12','71']}));
        assert.equal(await seed(db,alerts),false);
        assert.equal((await rows(db)).filter(row=>row.source==='idfm').length,1000);
        const previous=await rows(db);
        assert.equal(await seed(db,[alert('new-later-alert')]),true);
        assert.equal(await seed(db,[alert('IDFM:alert /0',{title:'Changed upstream title'})]),true);
        assert.deepEqual(await rows(db),previous);
    } finally { await db.close(); }
});

test('valid empty snapshot is initialized; existing partial seed rows are preserved while all missing rows are seeded',async()=>{
    const db=await setup();
    try {
        assert.equal(await seed(db,[]),false);
        assert.equal(await seed(db,[alert()]),true);
        assert.equal((await rows(db)).filter(row=>row.source==='idfm').length,0);
        await db.exec("DELETE FROM public.seen_traffic_disruptions WHERE source='idfm_seed'");
        await db.exec("INSERT INTO public.seen_traffic_disruptions(source,external_id,title,notified_at) VALUES('idfm','existing','Original metadata','2026-10-01T12:00Z')");
        const original=(await rows(db)).find(row=>row.external_id==='existing');
        assert.equal(await seed(db,[alert('existing'),alert('missing')]),false);
        assert.deepEqual((await rows(db)).find(row=>row.external_id==='existing'),original);
        assert.equal((await rows(db)).filter(row=>row.source==='idfm').length,2);
    } finally { await db.close(); }
});

test('malformed, duplicate and oversized snapshots cannot partially seed or install a marker',async()=>{
    const db=await setup();
    try {
        const baseline=await rows(db);
        const invalid=[null,{},[null],[1],[alert('')],[alert(' ')],[alert('x\n')],
            [alert('a',{external_id:1})],[alert('a',{title:null})],[alert('a',{line_numbers:null})],
            [alert('a',{line_numbers:[null]})],[alert('a',{line_numbers:['']})],[alert('a',{line_numbers:['\n']})],
            [alert('a',{source:'oisemob'})],[alert('a'),alert('a')],
            [alert('x'.repeat(2049))],[alert('a',{title:'x'.repeat(16001)})],
            [alert('a',{line_numbers:['x'.repeat(201)]})],
            Array.from({length:10001},(_,i)=>alert(String(i))),
            Array.from({length:500},(_,i)=>alert(String(i),{title:'x'.repeat(9000)}))];
        for(const value of invalid) {
            await assert.rejects(seed(db,value),/Invalid IDFM|IDFM traffic seed|Duplicate IDFM/);
            assert.deepEqual(await rows(db),baseline);
        }
        await assert.rejects(db.query('SELECT public.seed_idfm_traffic_notifications(NULL)'),/Invalid IDFM/);
        assert.equal(await seed(db,[alert('valid')]),false);
        await assert.rejects(seed(db,[alert('good'),{external_id:'bad'}]),/Invalid IDFM/);
    } finally { await db.close(); }
});

test('database failure on final marker rolls back the whole seed and allows a clean retry',async()=>{
    const db=await setup();
    try {
        const baseline=await rows(db);
        await db.exec(`CREATE FUNCTION reject_seed_marker() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN IF NEW.source='idfm_seed' THEN RAISE EXCEPTION 'fixture marker failure'; END IF; RETURN NEW; END; $$;
            CREATE TRIGGER reject_seed_marker BEFORE INSERT ON public.seen_traffic_disruptions
                FOR EACH ROW EXECUTE FUNCTION reject_seed_marker();`);
        await assert.rejects(seed(db,[alert('first'),alert('second')]),/fixture marker failure/);
        assert.deepEqual(await rows(db),baseline);
        await db.exec('DROP TRIGGER reject_seed_marker ON public.seen_traffic_disruptions');
        assert.equal(await seed(db,[alert('first'),alert('second')]),false);
        assert.equal((await rows(db)).filter(row=>row.source==='idfm').length,2);
    } finally { await db.close(); }
});

test('overlapping callers on the isolated connection observe one seed winner and one already-initialized result',async()=>{
    const db=await setup();
    try {
        const results=await Promise.all([seed(db,[alert('same')]),seed(db,[alert('same')])]);
        assert.deepEqual(results.sort(),[false,true]);
        assert.equal((await rows(db)).filter(row=>row.source==='idfm').length,1);
        assert.equal((await rows(db)).filter(row=>row.source==='idfm_seed').length,1);
    } finally { await db.close(); }
});

test('invocation gate and singleton are private; migration never rotates the generated secret',async()=>{
    const db=await setup();
    try {
        const gate='public.idfm_traffic_invocation_allowed(text)';
        const original=(await db.query('SELECT invocation_secret FROM public.idfm_traffic_notification_config')).rows[0].invocation_secret;
        assert.match(original,/^[0-9a-f]{64}$/);
        await db.exec(migration);
        assert.equal((await db.query('SELECT invocation_secret FROM public.idfm_traffic_notification_config')).rows[0].invocation_secret,original);
        for(const role of ['anon','authenticated']) {
            assert.equal((await db.query('SELECT has_function_privilege($1,$2,\'EXECUTE\') AS allowed',[role,gate])).rows[0].allowed,false);
            await db.exec('SET ROLE '+role);
            await assert.rejects(db.query('SELECT public.idfm_traffic_invocation_allowed($1)',[original]),/permission denied/);
            await assert.rejects(db.query('SELECT invocation_secret FROM public.idfm_traffic_notification_config'),/permission denied/);
            await db.exec('RESET ROLE');
        }
        await db.exec('SET ROLE service_role');
        for(const value of [null,'','wrong','0'.repeat(64),original+'x']) {
            assert.equal((await db.query('SELECT public.idfm_traffic_invocation_allowed($1) AS allowed',[value])).rows[0].allowed,false);
        }
        assert.equal((await db.query('SELECT public.idfm_traffic_invocation_allowed($1) AS allowed',[original])).rows[0].allowed,true);
        await assert.rejects(db.query("UPDATE public.idfm_traffic_notification_config SET invocation_secret=repeat('0',64)"),/permission denied/);
        await db.exec('RESET ROLE');
        await assert.rejects(db.query('INSERT INTO public.idfm_traffic_notification_config(singleton) VALUES(false)'),/check constraint/);
    } finally { await db.close(); }
});

const connectCron=await readFile(new URL('../scripts/connect-idfm-traffic-cron.sql',import.meta.url),'utf8');
const originalCron=`SELECT net.http_post(
  url := (SELECT value FROM public.cron_edge_function_config WHERE key='notify_line_disruptions_url'),
  headers := jsonb_build_object('Content-Type','application/json','Authorization','Bearer ' || (SELECT value FROM public.cron_edge_function_config WHERE key='notify_line_disruptions_key')),
  body := '{}'::jsonb, timeout_milliseconds := 120000
);`;
async function setupCron(db,command=originalCron) {
    await db.exec(`CREATE SCHEMA cron; CREATE TABLE cron.job(jobid bigint PRIMARY KEY,jobname text,schedule text,active boolean,command text);
        CREATE FUNCTION cron.alter_job(job_id bigint,command text) RETURNS void LANGUAGE sql AS $$ UPDATE cron.job SET command=$2 WHERE jobid=$1; $$;`);
    await db.query("INSERT INTO cron.job VALUES(27,'notify-line-disruptions','30 seconds',false,$1)",[command]);
    await db.query("INSERT INTO cron.job VALUES(28,'unrelated','*/5 * * * *',true,'SELECT 1')");
}

test('cron connector adds only a private header, preserves full job metadata and literal command remainder, and is idempotent',async()=>{
    const db=await setup();
    try {
        await setupCron(db);
        const before=(await db.query('SELECT * FROM cron.job ORDER BY jobid')).rows;
        const secret=(await db.query('SELECT invocation_secret FROM public.idfm_traffic_notification_config')).rows[0].invocation_secret;
        await db.exec(connectCron);await db.exec(connectCron);
        const after=(await db.query('SELECT * FROM cron.job ORDER BY jobid')).rows;
        assert.equal(after.length,before.length);
        const command=after[0].command;
        const insertion="'x-idfm-traffic-secret',(SELECT invocation_secret FROM public.idfm_traffic_notification_config WHERE singleton),";
        assert.equal(command.replace(insertion,''),originalCron);
        assert.deepEqual({...after[0],command:originalCron},before[0]);
        assert.deepEqual(after[1],before[1]);
        assert.equal((command.match(/x-idfm-traffic-secret/g)??[]).length,1);
        assert.ok(!command.includes(secret));
        assert.deepEqual((await db.query('SELECT previous_cron_command,previous_cron_job_id FROM public.idfm_traffic_notification_config')).rows,
            [{previous_cron_command:originalCron,previous_cron_job_id:27}]);
    } finally { await db.close(); }
});

test('cron connector refuses unknown or ambiguous commands and rolls back without changing jobs or backup',async()=>{
    for(const scenario of ['wrong-body','unknown-header','duplicate','missing-config']) {
        const db=await setup();
        try {
            let command=scenario==='wrong-body'?'SELECT 1':originalCron;
            if(scenario==='unknown-header')command=originalCron.replace("'Content-Type'","'x-idfm-traffic-secret','unknown','Content-Type'");
            await setupCron(db,command);
            if(scenario==='duplicate')await db.query("INSERT INTO cron.job VALUES(29,'notify-line-disruptions','30 seconds',true,$1)",[command]);
            if(scenario==='missing-config')await db.exec('DELETE FROM public.idfm_traffic_notification_config');
            const before=(await db.query('SELECT * FROM cron.job ORDER BY jobid')).rows;
            await assert.rejects(db.exec(connectCron),/Expected exactly|Unexpected existing|Private IDFM/);
            await db.exec('ROLLBACK');
            assert.deepEqual((await db.query('SELECT * FROM cron.job ORDER BY jobid')).rows,before);
            if(scenario!=='missing-config')assert.equal((await db.query('SELECT previous_cron_command FROM public.idfm_traffic_notification_config')).rows[0].previous_cron_command,null);
        } finally { await db.close(); }
    }
});

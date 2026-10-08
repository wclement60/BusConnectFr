import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test from 'node:test';

// Optional PostgreSQL engine test: use @electric-sql/pglite 0.5.8, or set
// PGLITE_MODULE to its local dist/index.js. No live database is contacted.
const { PGlite } = await import(process.env.PGLITE_MODULE ?? '@electric-sql/pglite');
const migration = await readFile(new URL('../migrations/20260911_trip_notification_events.sql', import.meta.url), 'utf8');
const user = '00000000-0000-0000-0000-000000000001';
const otherUser = '00000000-0000-0000-0000-000000000002';

async function setup(constraintOwned) {
  const db = new PGlite();
  await db.exec(`
    CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role;
    CREATE TABLE public.user_notifications (
      id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL,
      title text NOT NULL, body text NOT NULL, type text, network_id text, route_id text, trip_id text,
      is_read boolean NOT NULL DEFAULT false, created_at timestamptz NOT NULL DEFAULT now(),
      ticket_id text, ticket_number text, banner_alert_id integer, external_disruption_id text
    );
    ${constraintOwned
      ? 'ALTER TABLE public.user_notifications ADD CONSTRAINT user_notifications_user_trip_unique UNIQUE(user_id,trip_id);'
      : 'CREATE UNIQUE INDEX user_notifications_user_trip_unique ON public.user_notifications(user_id,trip_id);'}
    CREATE UNIQUE INDEX user_notifications_user_banner_alert_unique ON public.user_notifications(user_id,banner_alert_id);
    CREATE UNIQUE INDEX user_notifications_user_disruption_unique ON public.user_notifications(user_id,external_disruption_id);
    CREATE TABLE public.user_badge (user_id uuid PRIMARY KEY, count integer NOT NULL DEFAULT 0);
    CREATE FUNCTION public.increment_user_badge(p_user_id uuid) RETURNS integer LANGUAGE plpgsql AS $$
    DECLARE result integer;
    BEGIN
      INSERT INTO public.user_badge(user_id,count) VALUES(p_user_id,1)
      ON CONFLICT(user_id) DO UPDATE SET count=public.user_badge.count+1 RETURNING count INTO result;
      RETURN result;
    END; $$;
  `);
  await db.query(`INSERT INTO public.user_notifications(user_id,title,body,type,network_id,trip_id,is_read,created_at)
    VALUES($1,'Ancien retard','Texte conservé','trip_delay','TOHM','trip-A1',true,'2026-09-01T08:00:00Z')`, [user]);
  return db;
}

async function store(db, overrides = {}) {
  const input = {
    key: 'trip_delay:v1:' + 'a'.repeat(64), date: '2026-09-11', user,
    title: 'TOHM - Ligne A1', body: 'Retard manuel', type: 'trip_delay', network: 'TOHM', route: 'A1', trip: 'trip-A1',
    ...overrides,
  };
  const { rows } = await db.query('SELECT public.store_trip_notification_event_v1($1,$2,$3,$4,$5,$6,$7,$8,$9) AS result',
    [input.key, input.date, input.user, input.title, input.body, input.type, input.network, input.route, input.trip]);
  return rows[0].result;
}

for (const constraintOwned of [true, false]) {
  test(`migration preserves history and supports distinct/idempotent events (${constraintOwned ? 'constraint-owned' : 'standalone'} legacy index)`, async () => {
    const db = await setup(constraintOwned);
    try {
      const original = (await db.query('SELECT * FROM public.user_notifications')).rows[0];
      await db.exec(migration);
      await db.exec(migration); // deployment retry must remain safe
      const legacy = (await db.query('SELECT * FROM public.user_notifications WHERE id=$1', [original.id])).rows[0];
      assert.deepEqual(legacy, { ...original, event_key: null, service_date: null });
      assert.equal((await db.query("SELECT to_regclass('public.user_notifications_user_trip_unique') AS idx")).rows[0].idx, null);
      assert.ok((await db.query("SELECT to_regclass('public.user_notifications_user_legacy_trip_unique') AS idx")).rows[0].idx);
      assert.ok((await db.query("SELECT to_regclass('public.user_notifications_user_banner_alert_unique') AS idx")).rows[0].idx);
      assert.ok((await db.query("SELECT to_regclass('public.user_notifications_user_disruption_unique') AS idx")).rows[0].idx);
      await assert.rejects(db.query(`INSERT INTO public.user_notifications(user_id,title,body,type,network_id,trip_id)
        VALUES($1,'Bus approaching','Legacy duplicate','bus_approaching','TOHM','trip-A1')`, [user]), /duplicate key/);

      const first = await store(db);
      assert.equal(first.created, true); assert.equal(first.badge, 1);
      await db.query('UPDATE public.user_notifications SET is_read=true WHERE id=$1', [first.id]);
      const replay = await store(db, { body: 'Texte modifié dans un webhook rejoué' });
      assert.deepEqual(replay, { id: first.id, created: false, badge: 1 });
      const row = (await db.query('SELECT body,is_read FROM public.user_notifications WHERE id=$1', [first.id])).rows[0];
      assert.deepEqual(row, { body: 'Retard manuel', is_read: true });
      const nextDay = await store(db, { key: 'trip_delay:v1:' + 'b'.repeat(64), date: '2026-09-12' });
      assert.notEqual(nextDay.id, first.id); assert.equal(nextDay.badge, 2);
      const cancellation = await store(db, { key: 'trip_cancellation:v1:' + 'c'.repeat(64), type: 'trip_cancellation' });
      assert.notEqual(cancellation.id, first.id); assert.equal(cancellation.badge, 3);
      const other = await store(db, { user: otherUser });
      assert.notEqual(other.id, first.id); assert.equal(other.badge, 1);
      assert.equal((await db.query('SELECT count(*)::int AS n FROM public.user_notifications')).rows[0].n, 5);

      const privileges = (await db.query(`SELECT
        has_function_privilege('anon','public.store_trip_notification_event_v1(text,date,uuid,text,text,text,text,text,text)','EXECUTE') AS anon,
        has_function_privilege('authenticated','public.store_trip_notification_event_v1(text,date,uuid,text,text,text,text,text,text)','EXECUTE') AS authenticated,
        has_function_privilege('service_role','public.store_trip_notification_event_v1(text,date,uuid,text,text,text,text,text,text)','EXECUTE') AS service_role`)).rows[0];
      assert.deepEqual(privileges, { anon: false, authenticated: false, service_role: true });
      await assert.rejects(store(db, { type: 'ticket' }), /Invalid trip notification event/);

      await db.exec(`CREATE OR REPLACE FUNCTION public.increment_user_badge(p_user_id uuid) RETURNS integer LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'simulated badge failure'; END; $$;`);
      await assert.rejects(store(db, { key: 'trip_delay:v1:' + 'd'.repeat(64) }), /simulated badge failure/);
      assert.equal((await db.query('SELECT count(*)::int AS n FROM public.user_notifications')).rows[0].n, 5, 'failed badge increment must roll back its inbox insert');
    } finally { await db.close(); }
  });
}

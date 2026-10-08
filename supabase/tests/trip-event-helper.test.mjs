import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { stripTypeScriptTypes } from 'node:module';
import test from 'node:test';

const source = await readFile(new URL('../functions/_shared/tripNotificationEvents.ts', import.meta.url), 'utf8');
const api = await import('data:text/javascript;base64,' + Buffer.from(stripTypeScriptTypes(source.replace(/^import[\s\S]*?;\s*\n/gm, ''))).toString('base64'));

test('event identity is stable, scoped by source/date/type/network, and does not depend on mutable copy', async () => {
  const record = { id: 1, network_id: 'TOHM', trip_id: 'A1:0730', delay_date: '2026-09-11' };
  const first = await api.buildTripNotificationEvent('trip_delay', record);
  assert.deepEqual(await api.buildTripNotificationEvent('trip_delay', { ...record, reason: 'updated copy', delay_minutes: 30 }), first);
  for (const variant of [{ id: 2 }, { network_id: 'OTHER' }, { trip_id: 'A1:0800' }, { delay_date: '2026-09-12' }]) {
    assert.notEqual((await api.buildTripNotificationEvent('trip_delay', { ...record, ...variant })).eventKey, first.eventKey);
  }
  assert.notEqual((await api.buildTripNotificationEvent('trip_cancellation', { ...record, cancellation_date: record.delay_date })).eventKey, first.eventKey);
  const legacy = await api.buildTripNotificationEvent('trip_delay', { network_id: 'TOHM', trip_id: 'A1:0730', created_at: '2026-09-11T09:30:00Z' });
  assert.equal(legacy.serviceDate, '2026-09-11');
});

test('recipient work is bounded to 40 accounts and later batches continue after an isolated failure', async () => {
  let release;
  const gate = new Promise(resolve => { release = resolve; });
  const started = [];
  const pending = api.mapTripRecipientsInBatches(Array.from({ length: 81 }, (_, id) => id), async (id) => {
    started.push(id);
    if (id < 40) await gate;
    if (id === 4) throw new Error('one unavailable account');
    return id;
  });
  await new Promise(setImmediate);
  assert.equal(started.length, 40);
  release();
  const results = await pending;
  assert.equal(started.length, 81);
  assert.equal(results.filter(result => result.status === 'fulfilled').length, 80);
  assert.equal(results[80].value, 80);
});

test('migration schema-cache gap retries the new RPC when the old conflict target disappears', async () => {
  let rpcCalls = 0;
  const database = {
    async rpc() {
      rpcCalls++;
      return rpcCalls === 1
        ? { data: null, error: { code: 'PGRST202', message: 'store_trip_notification_event_v1 not in schema cache' } }
        : { data: { id: 'persisted-event-id', created: true, badge: 3 }, error: null };
    },
    from() {
      return {
        upsert() { return this; }, select() { return this; }, maybeSingle() { return this; },
        then(resolve) { return Promise.resolve({ data: null, error: { code: '42P10', message: 'no matching unique constraint' } }).then(resolve); },
      };
    },
  };
  const saved = await api.storeTripNotificationEvent(database, {
    userId: 'subscriber', title: 'Delay', body: 'Body', type: 'trip_delay',
    networkId: 'TOHM', routeId: 'A1', tripId: 'trip', event: { eventKey: 'key', serviceDate: '2026-09-11' },
  });
  assert.deepEqual(saved, { id: 'persisted-event-id', created: true, badge: 3 });
  assert.equal(rpcCalls, 2);
});

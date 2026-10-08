import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import { test } from 'node:test';

const root = new URL('../functions/', import.meta.url);
const raw = readFileSync(new URL('notify-network-banner-alert/index.ts', root), 'utf8');
const clean = (source) => stripTypeScriptTypes(source)
  .replace(/^import[\s\S]*?;\n/gm, '').replace(/\bexport /g, '');
const bannerSource = clean(raw) + '\nglobalThis.api = {sendPush, fetchTokenRowsForUsers, fetchPushTokensForUsers, detectTopicLabel};';
const sharedSource = clean(readFileSync(new URL('_shared/pushDelivery.ts', root), 'utf8'))
  + '\nglobalThis.sharedApi = {fetchDeviceTokensForUsers, dedupeTokensByUserDevice, getApnsJwt};';

function setup(options = {}) {
  let now = options.now ?? Date.now();
  const requests = [], fcmRequests = [], deleted = [], inbox = [], tokenQueries = [], identityQueries = [], favoriteQueries = [];
  const persisted = new Map((options.initialInbox ?? []).map(row => [`${row.user_id}:${row.banner_alert_id}`, { ...row }]));
  const pendingPushes = [];
  const users = options.users ?? ['one', 'two'];
  const tokens = options.tokens ?? users.map((user_id, i) => ({
    id: String(i + 1), user_id, device_id: `device-${i}`, platform: 'ios',
    token: String(i + 1).repeat(64), updated_at: '2020-01-01T00:00:00Z',
  }));
  let handler, releaseInbox;
  let nextNotificationId = persisted.size + 1;
  const sb = {
    from(table) {
      const state = { filters: {}, cursor: undefined, upsert: undefined, removing: false };
      const query = {
        select() { return query; }, order() { return query; }, range() { return query; },
        ilike(column, value) { state.ilike = { column, value }; return query; }, single() { return query; }, maybeSingle() { return query; },
        in(column, values) { state.filters[column] = values; return query; },
        eq(column, value) { state.filters[column] = value; return query; },
        gt(column, value) { assert.equal(column, 'id'); state.cursor = value; return query; },
        delete() { state.removing = true; return query; },
        upsert(rows, opts) { state.upsert = { rows, opts }; return query; },
        async then(resolve, reject) {
          try {
            let result = { data: [], error: null };
            if (table === 'apns_jwt_cache') {
              result.data = { jwt: 'offline-test-jwt', window_start: Math.floor(Math.floor(now / 1000) / 1200) * 1200 };
            } else if (table === 'favorite_networks' || table === 'favorite_lines') {
              favoriteQueries.push({ table, ...state });
              const rows = options.favoriteRows?.[table];
              result.data = rows ? rows.filter(row => row.network_id === state.filters.network_id) : users.map(user_id => ({ user_id }));
            } else if (table === 'user_preferences') {
              result.data = (options.disabled ?? []).map(user_id => ({ user_id, notify_network_alerts: false }));
            } else if (table === 'user_notifications') {
              if (state.upsert) {
                inbox.push(state.upsert);
                if (options.holdInbox || state.upsert.rows.some(row => row.user_id === options.holdInboxUser)) {
                  await new Promise(r => { releaseInbox = r; });
                }
                if (state.upsert.rows.some(row => (options.inboxErrorUsers ?? []).includes(row.user_id))) {
                  result.error = { message: 'simulated inbox persistence failure' };
                } else for (const row of state.upsert.rows) {
                  const key = `${row.user_id}:${row.banner_alert_id}`;
                  const id = persisted.get(key)?.id ?? `00000000-0000-4000-8000-${String(nextNotificationId++).padStart(12, '0')}`;
                  persisted.set(key, { ...row, id, created_at: row.created_at.replace('Z', '+00:00') });
                  if ((options.overwrittenUsers ?? []).includes(row.user_id)) {
                    persisted.get(key).created_at = new Date(Date.parse(row.created_at) + 1).toISOString();
                  }
                }
              } else {
                identityQueries.push({ ...state });
                if (state.filters.user_id.some(id => (options.identityErrorUsers ?? []).includes(id))) {
                  result.error = { message: 'simulated inbox identity read failure' };
                } else result.data = [...persisted.values()]
                  .filter(row => state.filters.user_id.includes(row.user_id)
                    && row.banner_alert_id === state.filters.banner_alert_id
                    && Date.parse(row.created_at) === Date.parse(state.filters.created_at)
                    && (state.cursor === undefined || row.id > state.cursor))
                  .sort((a, b) => a.id.localeCompare(b.id))
                  .slice(0, options.inboxPageSize ?? 1000)
                  .map(row => ({ ...row }));
              }
            } else if (table === 'device_tokens') {
              if (state.removing) deleted.push(state.filters.token);
              else {
                tokenQueries.push({ ...state });
                if (options.queryError) result.error = { message: 'database unavailable' };
                else result.data = tokens.filter(row => state.filters.user_id.includes(row.user_id)
                    && (state.cursor === undefined || row.id > state.cursor))
                  .sort((a,b) => a.id.localeCompare(b.id)).slice(0, options.pageSize ?? 1000);
              }
            } else throw new Error(`Unexpected table ${table}`);
            resolve(result);
          } catch (error) { reject(error); }
        },
      };
      return query;
    },
    async rpc() { return { data: 1, error: null }; },
  };
  const environment = {
    TextEncoder, URLSearchParams, Uint8Array, Response, Request, URL, AbortSignal,
    Date: class extends Date {
      constructor(...args) { super(...(args.length ? args : [now])); }
      static now() { return now; }
    },
    console: { log() {}, error() {}, warn() {} },
    Deno: { env: { get(key) { return key === 'GEMINI_API_KEY' ? undefined : 'offline-test'; } }, serve(value) { handler = value; } },
    setTimeout(callback) { callback(); },
    base64url: bytes => Buffer.from(bytes).toString('base64url'),
    createGTFSNotificationResolver: () => ({ registry: async () => {
      if (options.registryError) throw Error('offline registry');
      return { managedNetworkIds: options.managedNetworkIds ?? [], networks: [] };
    } }),
    createClient: () => sb,
    normalizedNetworkId: id => id.trim().toUpperCase(),
    resolveNetworkDisplayName: async () => 'TOHM',
    sendFcmPush: async (token, title, body, data) => {
      fcmRequests.push({ token, title, body, data });
      if (options.holdPushes) await new Promise(r => pendingPushes.push(r));
      return true;
    },
    async fetch(url, request) {
      requests.push({ url, request });
      if (options.holdPushes) await new Promise(r => pendingPushes.push(r));
      const step = options.responses?.[requests.length - 1] ?? options.responses?.at(-1) ?? { status: 200 };
      if (step.throws) throw new Error('offline simulated transport error');
      return new Response(JSON.stringify(step.body ?? {}), { status: step.status });
    },
  };
  const sharedContext = { ...environment };
  runInNewContext(sharedSource, sharedContext, { filename: 'shared-pushDelivery.ts' });
  Object.assign(environment, sharedContext.sharedApi);
  runInNewContext(bannerSource, environment, { filename: 'banner-index.ts' });
  return {
    ...environment.api, sb, requests, fcmRequests, deleted, inbox, tokenQueries, identityQueries, favoriteQueries, persisted,
    setNow: value => { now = value; },
    releasePushes: () => pendingPushes.splice(0).forEach(resolve => resolve()),
    releaseInbox: () => releaseInbox?.(),
    invoke: (payload = {}) => handler(new Request('https://offline.invalid/notify', {
      method: 'POST', body: JSON.stringify({ type: 'INSERT', record: {
        id: 42, etat: 1, network_id: '60TOHM', nom: 'Travaux', message: 'Travaux sur la ligne A1',
      }, ...payload }),
    })),
  };
}

test('whole-line removal remains distinct from a closed or diverted stop', () => {
  const h = setup();
  assert.equal(h.detectTopicLabel('Suppression de la ligne Aire’Bus', 'Suppression définitive de la ligne au 1er octobre'), 'LIGNE SUPPRIMÉE');
  assert.equal(h.detectTopicLabel('Arrêt modifié', 'Arrêt Saultemont non desservi dès le 1er septembre'), 'ARRÊT MODIFIÉ');
});

for (const [name, patch, message] of [
  ['disabled', { enabled: false }, 'Disabled'],
  ['future scheduled', { starts_at: new Date(Date.now() + 3600_000).toISOString() }, 'Scheduled, not started'],
  ['expired', { expires_at: new Date(Date.now() - 3600_000).toISOString() }, 'Expired'],
]) test(`${name} banner cannot notify users`, async () => {
  const h = setup();
  const response = await h.invoke({ record: { id: 42, etat: 1, network_id: '60TOHM', ...patch } });
  assert.equal(await response.text(), message);
  assert.equal(h.requests.length, 0);
});

test('only_user_id, preferences, inbox updates and response shape are preserved', async () => {
  const h = setup({ disabled: ['two'] });
  const response = await h.invoke({ only_user_id: 'one' });
  const body = await response.json();
  assert.deepEqual(Object.keys(body).sort(), ['body','chunks','inbox','sent','summary','title','users','usersWithTokens'].sort());
  assert.equal(body.users, 1);
  assert.equal(body.sent, 1);
  assert.equal(body.inbox, 1);
  assert.equal(h.inbox[0].rows[0].user_id, 'one');
  assert.equal(h.inbox[0].opts.ignoreDuplicates, false);
  assert.ok(h.inbox[0].rows[0].created_at);
  const payload = JSON.parse(h.requests[0].request.body);
  assert.equal(payload.alert_id, '42');
  assert.ok(payload.sent_at);
  assert.equal(h.requests[0].request.headers['apns-collapse-id'], `42-${payload.sent_at}`);
  assert.equal(payload.aps['content-available'], 1);
  assert.equal(payload.aps['mutable-content'], undefined);
});

test('all devices remain eligible despite old refresh dates and token pagination reads a small server page limit', async () => {
  const tokens = ['a', 'b', 'c'].map((id, i) => ({ id, user_id: 'one', device_id: id,
    token: String(i + 1).repeat(64), platform: 'ios', updated_at: '2020-01-01T00:00:00Z' }));
  const h = setup({ users: ['one'], tokens, pageSize: 1 });
  const body = await (await h.invoke()).json();
  assert.equal(body.sent, 3);
  assert.equal(h.requests.length, 3);
  assert.deepEqual(h.tokenQueries.map(q => q.cursor), [undefined, 'a', 'b', 'c']);
});

test('database failure is surfaced instead of being treated as zero devices', async () => {
  const h = setup({ queryError: true });
  await assert.rejects(h.fetchTokenRowsForUsers(h.sb, ['one']), /device_tokens fetch failed/);
});

test('a group waits for its persisted identity before sending any push', async () => {
  const h = setup({ holdInbox: true });
  const response = h.invoke();
  for (let i=0; i<100 && !h.inbox.length; i++) await Promise.resolve();
  assert.equal(h.inbox.length, 1);
  assert.equal(h.requests.length, 0);
  h.releaseInbox();
  assert.equal((await response).status, 200);
  assert.equal(h.requests.length, 2);
});

test('first group delivers promptly while a later group inbox write is held', async () => {
  const users = Array.from({ length: 81 }, (_, i) => `user-${i}`);
  const h = setup({ users, holdInboxUser: users[40] });
  const response = h.invoke();
  for (let i=0; i<1000 && h.inbox.length < 2; i++) await Promise.resolve();
  assert.equal(h.inbox.length, 2);
  assert.equal(h.requests.length, 40);
  assert.deepEqual(h.inbox.map(batch => batch.rows.length), [40, 40]);
  h.releaseInbox();
  const body = await (await response).json();
  assert.equal(body.inbox, 81);
  assert.equal(body.sent, 81);
  assert.equal(body.chunks, 3);
  assert.deepEqual(h.inbox.map(batch => batch.rows.length), [40, 40, 1]);
});

test('one invalid APNs host plus another transient host failure retains the token', async () => {
  const h = setup({ responses: [{status: 400, body: {reason: 'BadDeviceToken'}}, {status: 503}] });
  assert.equal(await h.sendPush('apns-token', 'ios', 'Title', 'Body', {alert_id:'42', sent_at:'1'}, h.sb), false);
  assert.deepEqual(h.deleted, []);
  assert.equal(h.requests.length, 4);
});

test('both APNs hosts definitively reject before the device token is deleted', async () => {
  const h = setup({ responses: [{status: 400, body: {reason: 'BadDeviceToken'}}, {status: 410, body: {reason:'Unregistered'}}] });
  assert.equal(await h.sendPush('apns-token', 'ios', 'Title', 'Body', {}, h.sb), false);
  assert.deepEqual(h.deleted, ['apns-token']);
});

test('sandbox success after production rejection preserves the device', async () => {
  const h = setup({ responses: [{status: 400, body: {reason: 'BadDeviceToken'}}, {status: 200}] });
  assert.equal(await h.sendPush('apns-token', 'ios', 'Title', 'Body', {}, h.sb), true);
  assert.deepEqual(h.deleted, []);
});


test('APNs provider-token rate limit does not resend or invalidate the device', async () => {
  const h = setup({ responses: [{ status: 429, body: { reason: 'TooManyProviderTokenUpdates' } }] });
  assert.equal(await h.sendPush('a'.repeat(64), 'ios', 'Test', 'Test', { alert_id: '42', sent_at: 'once' }, h.sb), false);
  assert.equal(h.requests.length, 1);
  assert.equal(h.deleted.length, 0);
});

test('every iOS and Android device receives its own persisted inbox identity concurrently', async () => {
  const tokens = [
    { id: '1', user_id: 'one', device_id: 'phone', platform: 'ios', token: 'a'.repeat(64) },
    { id: '2', user_id: 'one', device_id: 'tablet', platform: 'ios', token: 'b'.repeat(64) },
    { id: '3', user_id: 'one', device_id: 'android', platform: 'android', token: 'android-one' },
    { id: '4', user_id: 'two', device_id: 'phone', platform: 'ios', token: 'c'.repeat(64) },
  ];
  const h = setup({ tokens, holdPushes: true });
  const response = h.invoke();
  for (let i=0; i<1000 && h.requests.length + h.fcmRequests.length < 4; i++) await Promise.resolve();
  assert.equal(h.requests.length, 3);
  assert.equal(h.fcmRequests.length, 1);
  const rowOne = h.persisted.get('one:42');
  const rowTwo = h.persisted.get('two:42');
  assert.notEqual(rowOne.id, rowTwo.id);
  for (const { url, request } of h.requests) {
    const row = url.endsWith('c'.repeat(64)) ? rowTwo : rowOne;
    const data = JSON.parse(request.body);
    assert.equal(data.notification_id, row.id);
    assert.equal(data.notification_created_at, row.created_at);
    assert.equal(data.alert_id, '42');
    assert.equal(request.headers['apns-collapse-id'], `42-${data.sent_at}`);
  }
  assert.equal(h.fcmRequests[0].data.notification_id, rowOne.id);
  assert.equal(h.fcmRequests[0].data.notification_created_at, rowOne.created_at);
  h.releasePushes();
  const body = await (await response).json();
  assert.equal(body.sent, 4);
  assert.equal(body.inbox, 2);
});

test('republishing a banner reuses the persisted UUID with its new occurrence timestamp', async () => {
  const h = setup({ users: ['one'], now: Date.parse('2026-09-12T01:31:55Z'), initialInbox: [{
    id: 'c63f481a-23ca-4868-9da0-c4e1a812411b', user_id: 'one', banner_alert_id: 42,
    created_at: '2026-09-11T00:00:00+00:00', is_read: true,
  }] });
  assert.equal((await h.invoke()).status, 200);
  const first = JSON.parse(h.requests[0].request.body);
  h.setNow(Date.parse('2026-09-12T01:36:09Z'));
  assert.equal((await h.invoke({ type: 'UPDATE', old_record: { etat: 0 } })).status, 200);
  const second = JSON.parse(h.requests[1].request.body);
  assert.equal(first.notification_id, 'c63f481a-23ca-4868-9da0-c4e1a812411b');
  assert.equal(second.notification_id, first.notification_id);
  assert.equal(first.notification_created_at, '2026-09-12T01:31:55.000+00:00');
  assert.equal(second.notification_created_at, h.persisted.get('one:42').created_at);
  assert.notEqual(second.notification_created_at, first.notification_created_at);
  assert.notEqual(second.sent_at, first.sent_at);
  assert.equal(h.persisted.get('one:42').is_read, false);
  assert.equal(h.persisted.size, 1);
});

test('an already active banner update still sends nothing', async () => {
  const h = setup();
  assert.equal(await (await h.invoke({ type: 'UPDATE', old_record: { etat: 1 } })).text(), 'Already active, no publish event');
  assert.equal(h.inbox.length, 0);
  assert.equal(h.requests.length, 0);
});

test('a capped inbox identity query returns every recipient across all groups', async () => {
  const users = Array.from({ length: 45 }, (_, i) => `user-${i}`);
  const h = setup({ users, inboxPageSize: 3 });
  const response = await h.invoke();
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.equal(body.inbox, 45);
  assert.equal(body.sent, 45);
  assert.equal(body.chunks, 2);
  assert.equal(h.identityQueries.length, 18); // 14 + empty, then 2 + empty
  const actualIds = h.requests.map(({ request }) => JSON.parse(request.body).notification_id);
  assert.equal(new Set(actualIds).size, 45);
  assert.deepEqual(new Set(actualIds), new Set([...h.persisted.values()].map(row => row.id)));
});

for (const [name, option] of [
  ['persistence failure', 'inboxErrorUsers'],
  ['identity read failure', 'identityErrorUsers'],
]) test(`${name} is visible and does not block later groups or send an unidentified push`, async () => {
  const users = Array.from({ length: 41 }, (_, i) => `user-${i}`);
  const h = setup({ users, [option]: [users[0]] });
  const response = await h.invoke();
  assert.equal(response.status, 500);
  const body = await response.json();
  assert.equal(body.failedUsers, 40);
  assert.equal(body.sent, 1);
  assert.equal(body.inbox, 1);
  assert.equal(body.users, 41);
  const payload = JSON.parse(h.requests[0].request.body);
  assert.equal(payload.notification_id, h.persisted.get(`${users[40]}:42`).id);
});

test('an overlapping republication cannot attach a push to the wrong occurrence', async () => {
  const h = setup({ overwrittenUsers: ['one'] });
  const response = await h.invoke();
  assert.equal(response.status, 500);
  const body = await response.json();
  assert.equal(body.failedUsers, 1);
  assert.equal(body.inbox, 1);
  assert.equal(body.sent, 1);
  const payload = JSON.parse(h.requests[0].request.body);
  assert.equal(payload.notification_id, h.persisted.get('two:42').id);
  assert.equal(payload.notification_created_at, h.persisted.get('two:42').created_at);
});


for (const networkId of ['TEST_A', 'NEW']) test(`published banner targets only literal network ${networkId}`, async () => {
  const other = networkId === 'TEST_A' ? 'TESTXA' : 'new';
  const rows = [{ user_id: 'one', network_id: networkId }, { user_id: 'two', network_id: other }];
  const h = setup({ managedNetworkIds: [networkId, other], favoriteRows: { favorite_networks: rows, favorite_lines: rows } });
  const response = await h.invoke({ record: { id: 42, etat: 1, network_id: networkId, nom: 'Travaux', message: 'Travaux' } });
  assert.equal(response.status, 200);
  assert.equal((await response.json()).users, 1);
  assert.equal(h.favoriteQueries.length, 2);
  assert.ok(h.favoriteQueries.every(query => query.filters.network_id === networkId && query.ilike === undefined));
  assert.equal(h.inbox[0].rows[0].network_id, networkId);
  const payload = JSON.parse(h.requests[0].request.body);
  assert.equal(payload.network_id, networkId);
});
test('banner registry outage stops before audience, inbox and push writes', async () => {
  const h = setup({ registryError: true });
  assert.equal((await h.invoke()).status, 503);
  assert.equal(h.favoriteQueries.length, 0); assert.equal(h.inbox.length, 0); assert.equal(h.requests.length, 0);
});

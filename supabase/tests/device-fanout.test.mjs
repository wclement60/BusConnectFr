import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { stripTypeScriptTypes } from 'node:module';
import test from 'node:test';

// Exercise the production TypeScript locally; external imports are supplied by
// explicit fixtures, so tests never contact Supabase/APNs/FCM.
async function loadTypeScript(relativePath, prelude = '') {
  const source = await readFile(new URL(relativePath, import.meta.url), 'utf8');
  const withoutImports = source.replace(/^import[\s\S]*?;\s*\n/gm, '');
  const javascript = stripTypeScriptTypes(withoutImports);
  return import('data:text/javascript;base64,' + Buffer.from(prelude + '\n' + javascript).toString('base64'));
}

const delivery = await loadTypeScript('../functions/_shared/pushDelivery.ts');
const oldDate = '2025-01-01T00:00:00Z';
const newDate = '2026-09-11T00:00:00Z';
const phone = 'a'.repeat(64);
const rotatedPhone = 'b'.repeat(64);
const tablet = 'c'.repeat(64);

test('all registered devices remain eligible after 60 days without opening the app', () => {
  const rows = [
    { user_id: 'user', device_id: 'phone', platform: 'ios', token: phone, updated_at: oldDate },
    { user_id: 'user', device_id: 'tablet', platform: 'ios', token: tablet, updated_at: oldDate },
    { user_id: 'user', device_id: 'android', platform: 'android', token: 'fcm-phone', updated_at: newDate },
  ];
  const expected = [phone, tablet, 'fcm-phone'];
  assert.deepEqual(delivery.dedupeTokensByUserDevice(rows).get('user').map(r => r.token), expected);
  assert.deepEqual(delivery.dedupeTokenTargets(rows).map(r => r.token), expected);
  assert.deepEqual(delivery.pickLatestTokenPerUser(rows).get('user').map(r => r.token), expected);
});

test('Apple tokens are opaque variable-length bytes, not a 64/160-character contract', () => {
  for (const length of [32, 64, 96, 160, 192]) assert.equal(delivery.isValidIosApnsToken('ab'.repeat(length / 2)), true);
  for (const invalid of ['', 'abc', 'zz', 'ab cd', '<abcd>']) assert.equal(delivery.isValidIosApnsToken(invalid), false);
});

test('rotation and legacy duplicate rows still produce one push per physical device/token', () => {
  const rows = [
    { user_id: 'user', device_id: 'phone', platform: 'ios', token: phone, updated_at: oldDate },
    { user_id: 'user', device_id: 'phone', platform: 'ios', token: rotatedPhone, updated_at: newDate },
    { user_id: 'user', device_id: null, platform: 'ios', token: rotatedPhone, updated_at: oldDate },
    { user_id: 'user', device_id: 'android-old-id', platform: 'android', token: 'fcm-phone', updated_at: oldDate },
    { user_id: 'user', device_id: 'android-new-id', platform: 'android', token: 'fcm-phone', updated_at: newDate },
    { user_id: 'another-user', device_id: 'tablet', platform: 'ios', token: tablet, updated_at: oldDate },
  ];
  const targets = delivery.dedupeTokensByUserDevice(rows);
  assert.deepEqual(targets.get('user').map(r => r.token), [rotatedPhone, 'fcm-phone']);
  assert.deepEqual(targets.get('another-user').map(r => r.token), [tablet]);
  assert.deepEqual(delivery.dedupeTokenTargets(rows.filter(r => r.user_id === 'user')).map(r => r.token), [rotatedPhone, 'fcm-phone']);
});

function tokenDatabase(rows, failPage = -1, maxRows = 1000) {
  const calls = [];
  return {
    calls,
    from(table) {
      assert.equal(table, 'device_tokens');
      const query = { users: [], platforms: [], start: 0, end: 0, afterId: undefined };
      return {
        select() { return this; },
        in(field, values) {
          if (field === 'user_id') query.users = values;
          if (field === 'platform') query.platforms = values;
          return this;
        },
        order(field, options) { assert.equal(field, 'id'); assert.equal(options.ascending, true); return this; },
        range(start, end) { query.start = start; query.end = end; return this; },
        gt(field, value) { assert.equal(field, 'id'); query.afterId = value; return this; },
        then(resolve, reject) {
          calls.push(query);
          const eligible = rows.filter(row => query.users.includes(row.user_id) && query.platforms.includes(row.platform) && (query.afterId === undefined || row.id > query.afterId));
          eligible.sort((a, b) => a.id - b.id);
          const result = calls.length === failPage
            ? { data: null, error: { message: 'simulated page failure' } }
            : { data: eligible.slice(query.start, Math.min(query.end + 1, query.start + maxRows)), error: null };
          return Promise.resolve(result).then(resolve, reject);
        },
      };
    },
  };
}

test('pagination retains a device beyond 1000 legacy rows and handles over 200 accounts', async () => {
  const users = Array.from({ length: 201 }, (_, i) => `user-${i}`);
  const rows = Array.from({ length: 1000 }, (_, i) => ({
    id: i, user_id: users[0], token: phone, platform: 'ios', device_id: `legacy-${i}`, updated_at: oldDate,
  }));
  rows.push({ id: 1001, user_id: users[0], token: tablet, platform: 'ios', device_id: 'tablet', updated_at: oldDate });
  rows.push({ id: 1002, user_id: users[200], token: 'last-account', platform: 'android', device_id: 'android', updated_at: newDate });
  rows.reverse(); // database must actually apply the requested stable ordering
  const db = tokenDatabase(rows);
  const fetched = await delivery.fetchDeviceTokensForUsers(db, [...users, users[0]]);
  assert.equal(fetched.length, 1002);
  assert.deepEqual(db.calls.map(c => [c.users.length, c.afterId]), [[200, undefined], [200, 999], [200, 1001], [1, undefined], [1, 1002]]);
  const targets = delivery.dedupeTokensByUserDevice(fetched);
  assert.deepEqual(targets.get(users[0]).map(r => r.token), [phone, tablet]);
  assert.deepEqual(targets.get(users[200]).map(r => r.token), ['last-account']);
});

test('pagination also drains projects with a lower response row cap', async () => {
  const rows = Array.from({ length: 201 }, (_, id) => ({ id, user_id: 'user', token: `token-${id}`, platform: 'android' }));
  const db = tokenDatabase(rows, -1, 100);
  const fetched = await delivery.fetchDeviceTokensForUsers(db, ['user']);
  assert.equal(fetched.length, 201);
  assert.equal(db.calls.length, 4);
  assert.equal(fetched[200].token, 'token-200');
});

test('exactly 1000 records require an empty final page; empty users require no query', async () => {
  const db = tokenDatabase(Array.from({ length: 1000 }, (_, id) => ({ id, user_id: 'user', platform: 'ios', token: phone })));
  assert.equal((await delivery.fetchDeviceTokensForUsers(db, ['user'])).length, 1000);
  assert.equal(db.calls.length, 2);
  const emptyDb = tokenDatabase([]);
  assert.deepEqual(await delivery.fetchDeviceTokensForUsers(emptyDb, []), []);
  assert.equal(emptyDb.calls.length, 0);
});

test('a failed later page rejects rather than reporting a partial device list', async () => {
  const db = tokenDatabase(Array.from({ length: 1001 }, (_, id) => ({ id, user_id: 'user', platform: 'ios', token: phone })), 2);
  await assert.rejects(delivery.fetchDeviceTokensForUsers(db, ['user']), /simulated page failure/);
});

test('line disruption test sends concurrently to every device and isolates one device failure', async () => {
  const rows = [
    { id: 1, device_id: 'phone', platform: 'ios', token: phone, updated_at: oldDate },
    { id: 2, device_id: 'android', platform: 'android', token: 'fcm-phone', updated_at: newDate },
    { id: 3, device_id: 'legacy-id', platform: 'android', token: 'fcm-phone', updated_at: oldDate },
  ];
  let handler;
  let inboxWrites = 0;
  let badgeIncrements = 0;
  let releasePhone;
  const firstDelivery = new Promise(resolve => { releasePhone = resolve; });
  const started = [];
  const supabase = {
    from(table) {
      const result = table === 'device_tokens' ? rows : table === 'favorite_lines' ? { line_id: 'A1' } : null;
      let afterId;
      const builder = {
        select() { return this; }, eq() { return this; }, in() { return this; },
        limit() { return this; }, order() { return this; }, range() { return this; }, maybeSingle() { return this; },
        gt(field, value) { afterId = value; return this; },
        upsert() { inboxWrites++; return this; },
        then(resolve, reject) { return Promise.resolve({ data: Array.isArray(result) && afterId !== undefined ? result.filter(r => r.id > afterId) : result, error: null }).then(resolve, reject); },
      };
      return builder;
    },
    async rpc(name) { assert.equal(name, 'increment_user_badge'); badgeIncrements++; return { data: 4 }; },
  };
  globalThis.__fanoutTest = {
    createGTFSNotificationResolver: () => ({}),
    createClient: () => supabase,
    resolveNetworkDisplayName: async () => 'TOHM',
    dedupeTokensByUserDevice: delivery.dedupeTokensByUserDevice,
    fetchDeviceTokensForUsers: delivery.fetchDeviceTokensForUsers,
    isValidIosApnsToken: delivery.isValidIosApnsToken,
    geminiReformulateLineDisruption: async () => null,
    sendApnsPush: async (token, title, body, data, client, badge) => {
      started.push(token); assert.equal(badge, 4);
      await firstDelivery;
      return { ok: true, host: 'production' };
    },
    sendFcmPush: async (token) => { started.push(token); throw new Error('simulated network failure'); },
  };
  globalThis.Deno = { env: { get: () => 'test-only' }, serve(fn) { handler = fn; } };
  await loadTypeScript('../functions/notify-line-disruptions/index.ts',
    'const {createGTFSNotificationResolver, createClient, resolveNetworkDisplayName, dedupeTokensByUserDevice, fetchDeviceTokensForUsers, isValidIosApnsToken, geminiReformulateLineDisruption, sendApnsPush, sendFcmPush} = globalThis.__fanoutTest;');
  const pending = handler(new Request('https://example.test/?user_id=user&test_push=1&network_id=TOHM&line=A1'));
  try {
    for (let i = 0; i < 10 && started.length < 2; i++) await new Promise(setImmediate);
    assert.deepEqual(started, [phone, 'fcm-phone'], 'both providers must start before the first response returns');
  } finally {
    releasePhone();
  }
  const response = await pending;
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.equal(body.results.length, 2);
  assert.deepEqual(body.results.map(r => r.ok), [true, false]);
  assert.match(body.results[1].error, /simulated network failure/);
  assert.equal(inboxWrites, 1);
  assert.equal(badgeIncrements, 1);
  delete globalThis.__fanoutTest;
  delete globalThis.Deno;
});

test('bus approach event delivery deduplicates registrations and fans out with one isolated failure', async () => {
  const iosTokens = ['a', 'b', 'c', 'd'].map(char => char.repeat(64));
  const rows = Array.from({ length: 226 }, (_, id) => ({
    id, user_id: 'user', token: iosTokens[id % 4], device_id: `legacy-${id}`, platform: 'ios', updated_at: oldDate,
  }));
  rows.push({ id: 226, user_id: 'user', token: 'android', device_id: 'android', platform: 'android', updated_at: oldDate });
  const database = tokenDatabase(rows);
  let finished;
  database.rpc=async(name,args)=> {
    if(name==='claim_favorite_trip_alerts_v1') return {data:args.p_events.map(event=>({...event,notification_id:'inbox',lease_token:'lease',badge:1})),error:null};
    assert.equal(name,'finish_favorite_trip_alerts_v1'); finished=args.p_results; return {error:null};
  };
  const started=[];
  let release;
  const pendingProvider = new Promise(resolve => { release=resolve; });
  globalThis.__busTest={createClient:()=>database,fetchDeviceTokensForUsers:delivery.fetchDeviceTokensForUsers,
    dedupeTokensByUserDevice:delivery.dedupeTokensByUserDevice,
    sendPushToDevice:async(token)=>{ started.push(token); if(token==='android') throw new Error('isolated'); await pendingProvider; return true; },
  };
  globalThis.Deno={env:{get:()=> 'test-only'},serve(){}};
  const worker=await loadTypeScript('../functions/notify-bus-approaching/index.ts',
    'const {createClient, fetchDeviceTokensForUsers, dedupeTokensByUserDevice, sendPushToDevice}=globalThis.__busTest;');
  const pending=worker.deliver([{user_id:'user',event_key:'key',kind:'bus_approaching',title:'Title',body:'Body',
    network_id:'TOHM',route_id:'A',trip_id:'trip',departure_stop_id:'stop',service_date:'2026-09-25',source:'gtfs',expires_at:Math.floor(Date.now()/1000)+120}]);
  try {
    for(let i=0;i<10&&started.length<5;i++) await new Promise(setImmediate);
    assert.deepEqual(started,[...iosTokens,'android']);
  } finally { release(); }
  assert.deepEqual(await pending,{claimed:1,sent:4});
  assert.equal(finished[0].delivered,true);assert.equal(finished[0].lease_token,'lease');
  delete globalThis.__busTest;delete globalThis.Deno;
});

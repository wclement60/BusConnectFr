import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import { test } from 'node:test';

const functions = new URL('../functions/', import.meta.url);
const clean = source => stripTypeScriptTypes(source).replace(/^import[\s\S]*?;\n/gm, '').replace(/\bexport /g, '');
const worker = clean(readFileSync(new URL('notify-line-disruptions/index.ts', functions), 'utf8'))
  + '\nglobalThis.api = {processIDFMSource, processAuthorizedIDFMSource, notifyUsers};';
const shared = clean(readFileSync(new URL('_shared/pushDelivery.ts', functions), 'utf8'))
  + '\nglobalThis.delivery = {fetchDeviceTokensForUsers, dedupeTokensByUserDevice, isValidIosApnsToken};';
const plain = value => JSON.parse(JSON.stringify(value));
const NOW = Date.parse('2026-10-08T10:00:00Z');
const BUS = 'IDFM:C01680', METRO = 'IDFM:C01371';
const routes = [{ routeId: BUS, shortName: '1', routeType: 3 }, { routeId: METRO, shortName: '1', routeType: 1 }];
function alert(id = 'incident-1', routeIds = [BUS]) {
  return { externalId: id, title: 'Bus 1 : arrêt déplacé', message: 'Arrêt Mairie déplacé du 8 au 10 octobre.',
    typeLabel: 'Information trafic', routeIds, lineNumbers: ['1'], start: '2026-10-08T00:00:00Z', end: '2026-10-11T00:00:00Z' };
}
function snapshot(disruptions = [alert()], seedAlerts = disruptions.map(item => ({ external_id: item.externalId, title: item.title, line_numbers: item.lineNumbers }))) {
  return { expiresAt: new Date(NOW + 120000).toISOString(), disruptions, seedAlerts };
}
const normalized = item => ({ ...item, source: 'idfm', citywayNetworkId: null, tumNetworkHint: 'IDFM' });

function setup(options = {}) {
  let now = NOW, markerExists = options.markerExists ?? false, seeded = options.seeded ?? true, currentSnapshot = options.snapshot ?? snapshot(), nextIdentity = 1;
  const favoriteRows = options.favorites ?? [{ user_id: 'one', network_id: 'IDFM', line_id: BUS }];
  const users = [...new Set(favoriteRows.map(row => row.user_id))];
  const tokens = options.tokens ?? users.map((user_id, index) => ({ id: String(index + 1).padStart(6, '0'), user_id,
    device_id: 'phone', platform: 'ios', token: String(index + 1).padStart(64, 'a'), updated_at: '2020-01-01T00:00:00Z' }));
  const persisted = new Map((options.initialInbox ?? []).map(row => [`${row.user_id}:${row.external_disruption_id}`, { ...row }]));
  const seen = new Map((options.initialSeen ?? []).map((id, index) => [id, { id: index + 1, source: 'idfm', external_id: id }]));
  const calls = { catalog: [], feed: [], seed: [], authorization: [], favorites: [], prefs: [], inbox: [], seenReads: [], marks: [], tokens: [], pushes: [], badges: [] };
  let releaseInbox, handler;
  const inboxGate = options.holdInbox ? new Promise(resolve => { releaseInbox = resolve; }) : null;
  const failure = label => ({ data: null, error: { message: `offline ${label}` } });
  const sb = {
    from(table) {
      const state = { filters: {}, order: null, range: null, after: undefined, upsert: null, selected: null };
      const query = {
        select(columns) { state.selected = columns; return query; },
        maybeSingle() { return query; },
        eq(column, value) { state.filters[column] = value; return query; },
        in(column, values) { state.filters[column] = [...values]; return query; },
        order(column) { state.order = column; return query; },
        range(start, end) { state.range = [start, end]; return query; },
        gt(column, value) { assert.equal(column, 'id'); state.after = value; return query; },
        upsert(rows, opts) { state.upsert = { rows: plain(rows), opts: plain(opts) }; return query; },
        async then(resolve, reject) {
          try {
            let result = { data: [], error: null };
            const filtered = rows => rows.filter(row => Object.entries(state.filters).every(([column, value]) =>
              Array.isArray(value) ? value.includes(row[column]) : row[column] === value));
            const page = rows => state.range ? rows.slice(state.range[0], state.range[1] + 1) : rows;
            if (table === 'favorite_lines') {
              calls.favorites.push(plain(state));
              result = options.favoriteError ? failure('favorites') : { data: page(filtered(favoriteRows)), error: null };
              options.onFavorites?.(() => { now = NOW + 120001; });
            } else if (table === 'user_preferences') {
              calls.prefs.push(plain(state));
              result = options.preferenceError ? failure('preferences') : { data: filtered((options.disabled ?? []).map(user_id => ({ user_id, notify_network_alerts: false }))), error: null };
            } else if (table === 'user_notifications') {
              assert.ok(state.upsert, 'IDFM uses one returning upsert, never rereads somebody else’s notification');
              calls.inbox.push(plain(state));
              if (inboxGate) await inboxGate;
              assert.deepEqual(state.upsert.opts, { onConflict: 'user_id,external_disruption_id', ignoreDuplicates: true });
              assert.equal(state.selected, 'id,user_id,created_at');
              if (options.inboxError || state.upsert.rows.some(row => (options.inboxErrorUsers ?? []).includes(row.user_id))) result = failure('inbox');
              else {
                const inserted = [];
                // Atomic UNIQUE conflict handling: ON CONFLICT DO NOTHING
                // RETURNING contains only rows inserted by THIS invocation.
                for (const row of state.upsert.rows) {
                  const key = `${row.user_id}:${row.external_disruption_id}`;
                  if (persisted.has(key)) continue;
                  const saved = { ...row, id: `00000000-0000-4000-8000-${String(nextIdentity++).padStart(12, '0')}`,
                    created_at: new Date(now).toISOString() };
                  persisted.set(key, saved);
                  inserted.push({ id: saved.id, user_id: saved.user_id, created_at: saved.created_at });
                }
                result.data = options.missingInsertedRows ? null : inserted;
              }
            } else if (table === 'seen_traffic_disruptions') {
              if (state.filters.source === 'idfm_seed') {
                assert.equal(state.filters.external_id, 'v1');
                result = options.markerError ? failure('seed marker') : { data: markerExists ? { id: 9999 } : null, error: null };
              } else if (state.upsert) {
                calls.marks.push(plain(state.upsert));
                if (options.markError) result = failure('seen write');
                else {
                  assert.equal(state.upsert.opts.ignoreDuplicates, true);
                  const row = state.upsert.rows;
                  if (!seen.has(row.external_id)) seen.set(row.external_id, { ...row, id: seen.size + 1 });
                }
              } else {
                calls.seenReads.push(plain(state));
                result = options.seenError ? failure('seen read') : { data: page(filtered([...seen.values()].sort((a, b) => a.id - b.id))), error: null };
              }
            } else if (table === 'device_tokens') {
              calls.tokens.push(plain(state));
              result = options.tokenError ? failure('tokens') : { data: page(filtered(tokens).filter(row => state.after === undefined || row.id > state.after)
                .sort((a, b) => a.id.localeCompare(b.id))), error: null };
            } else throw new Error(`Unexpected SQL table: ${table}`);
            resolve(result);
          } catch (error) { reject(error); }
        },
      };
      return query;
    },
    async rpc(name, args) {
      if (name === 'idfm_traffic_invocation_allowed') {
        calls.authorization.push(plain(args));
        if (options.authorizationError) return failure('invocation authorization');
        return { data: 'authorizationResult' in options ? options.authorizationResult : args.p_secret === 'offline-cron-secret', error: null };
      }
      if (name === 'seed_idfm_traffic_notifications') {
        calls.seed.push(plain(args));
        if (options.seedError) return failure('seed');
        if ('seedResult' in options) return { data: options.seedResult, error: null };
        markerExists = true;
        if (!seeded) {
          for (const row of args.p_alerts) if (!seen.has(row.external_id)) seen.set(row.external_id, { ...plain(row), source: 'idfm', id: seen.size + 1, notified_at: null });
          seeded = true;
          return { data: false, error: null };
        }
        return { data: true, error: null };
      }
      if (name === 'increment_user_badge') { calls.badges.push(plain(args)); return { data: 1, error: null }; }
      throw new Error(`Unexpected RPC: ${name}`);
    },
  };
  const environment = {
    Map, Set, Date: class extends Date { constructor(...args) { super(...(args.length ? args : [now])); } static now() { return now; } },
    URL, URLSearchParams, Request, Response, TextEncoder, TextDecoder, Uint8Array, AbortSignal,
    console: { log() {}, warn() {}, error() {} },
    Deno: { env: { get() { return 'offline-test'; } }, serve(value) { handler = value; } },
    createClient: () => sb, createGTFSNotificationResolver: () => ({}),
    async fetch() { throw Error('No network access permitted in worker tests'); },
    async publishedDisruptionRoutes(resolver, networkId) {
      calls.catalog.push(networkId); assert.equal(networkId, 'IDFM');
      if (options.catalogError) throw Error('offline catalogue');
      return options.unmanaged ? null : routes;
    },
    async loadIDFMTrafficAlerts(actualRoutes) { calls.feed.push(plain(actualRoutes)); if (options.feedError) throw Error('offline feed'); return plain(currentSnapshot); },
    async resolveNetworkDisplayName(client, networkId) { assert.equal(client, sb); assert.equal(networkId, 'IDFM'); return 'Île-de-France Mobilités'; },
    async geminiReformulateLineDisruption() { throw Error('IDFM traffic must not use AI rewriting'); },
    async sendApnsPush(token, title, body, data, client, badge) { assert.equal(client, sb); calls.pushes.push({ platform: 'ios', token, title, body, data: plain(data), badge }); return { ok: true, host: 'test' }; },
    async sendFcmPush(token, title, body, data, client, badge) { assert.equal(client, sb); calls.pushes.push({ platform: 'android', token, title, body, data: plain(data), badge }); return true; },
  };
  const sharedContext = { ...environment };
  runInNewContext(shared, sharedContext, { filename: 'idfm-shared-pushDelivery.ts' });
  Object.assign(environment, sharedContext.delivery);
  runInNewContext(worker, environment, { filename: 'idfm-notify-line-disruptions.ts' });
  const run = () => environment.api.processIDFMSource(sb, {});
  const notify = (userRoute = new Map([['one', BUS]]), item = alert()) => environment.api.notifyUsers(sb, userRoute, 'IDFM', normalized(item), item.lineNumbers.join(', '));
  const authorized = secret => environment.api.processAuthorizedIDFMSource(new Request('https://offline.invalid/notify', {
    headers: secret === undefined ? {} : { 'x-idfm-traffic-secret': secret },
  }), sb, {});
  const replay = () => handler(new Request('https://offline.invalid/notify?user_id=one&replay=1&source=idfm&external_id=incident-1'));
  return { run, notify, authorized, replay, calls, persisted, seen, options, releaseInbox: () => releaseInbox?.(), setSnapshot: value => { currentSnapshot = value; }, setNow: value => { now = value; } };
}
async function waitFor(condition) {
  for (let i = 0; i < 1000 && !condition(); i++) await Promise.resolve();
  assert.ok(condition(), 'asynchronous operation did not reach expected checkpoint');
}

// First run must seed all producer messages, even those currently unmappable,
// so a later catalogue change cannot notify users about an old publication.
test('first valid IDFM feed seeds active and unmappable publications without inboxes or push', async () => {
  const item = alert(), historical = { external_id: 'unmapped-old', title: 'Existing publication', line_numbers: [] };
  const initial = snapshot([item], [...snapshot([item]).seedAlerts, historical]);
  const h = setup({ seeded: false, snapshot: initial });
  assert.deepEqual(plain(await h.run()), { newCount: 0, notified: 0, seeded: false, observed: 1 });
  assert.deepEqual(h.calls.seed[0].p_alerts, initial.seedAlerts);
  assert.equal(h.calls.favorites.length, 0); assert.equal(h.calls.inbox.length, 0); assert.equal(h.calls.pushes.length, 0); assert.equal(h.calls.marks.length, 0);
  assert.equal(h.seen.size, 2);
  h.setSnapshot(snapshot([item, alert('unmapped-old')]));
  const retry = await h.run();
  assert.equal(retry.newCount, 0); assert.equal(h.calls.pushes.length, 0);
});

for (const [label, options, reachedSeed] of [
  ['catalogue failure', { catalogError: true }, false], ['unmanaged catalogue', { unmanaged: true }, false],
  ['feed failure', { feedError: true }, false], ['expired feed', { snapshot: { ...snapshot(), expiresAt: new Date(NOW).toISOString() } }, false],
  ['seed marker failure', { markerError: true }, false],
  ['seed SQL failure', { seedError: true }, true], ['invalid seed result', { seedResult: null }, true],
]) test(`${label} cannot create an inbox, push, or mark an alert seen`, async () => {
  const h = setup(options); await assert.rejects(h.run());
  assert.equal(h.calls.seed.length, reachedSeed ? 1 : 0);
  assert.equal(h.calls.favorites.length, 0); assert.equal(h.calls.inbox.length, 0);
  assert.equal(h.calls.pushes.length, 0); assert.equal(h.calls.marks.length, 0); assert.equal(h.seen.size, 0);
});

test('favorites match exact IDFM route IDs even when bus and metro share the same public number', async () => {
  const h = setup({ favorites: [
    { user_id: 'bus', network_id: 'IDFM', line_id: BUS },
    { user_id: 'metro', network_id: 'IDFM', line_id: METRO },
    { user_id: 'wrong-network', network_id: 'OTHER', line_id: BUS },
    { user_id: 'number-only', network_id: 'IDFM', line_id: '1' },
  ] });
  const result = await h.run();
  assert.equal(result.newCount, 1); assert.equal(result.notified, 1);
  assert.deepEqual(h.calls.favorites[0].filters, { network_id: 'IDFM', line_id: [BUS] });
  assert.equal(h.persisted.size, 1);
  assert.equal([...h.persisted.values()][0].user_id, 'bus');
  assert.equal(h.calls.pushes[0].data.route_id, BUS); assert.equal(h.calls.pushes[0].data.network_id, 'IDFM');
  assert.equal(h.calls.pushes[0].data.source, 'idfm'); assert.equal(h.calls.pushes[0].data.disruption_id, 'incident-1');
  assert.match(h.calls.pushes[0].body, /du 8 au 10 octobre/);
  assert.equal(h.calls.marks.length, 1);
  await h.run(); assert.equal(h.calls.pushes.length, 1, 'seen alert does not send again');
});

test('an opted-out favorite receives neither inbox nor push', async () => {
  const h = setup({ disabled: ['one'] });
  const result = await h.run(); assert.equal(result.notified, 0);
  assert.equal(h.calls.inbox.length, 0); assert.equal(h.calls.pushes.length, 0); assert.equal(h.calls.badges.length, 0);
});
for (const [label, option] of [['preferences', 'preferenceError'], ['favorite lookup', 'favoriteError'], ['seen history', 'seenError']]) {
  test(`${label} error fails closed without push or seen update`, async () => {
    const h = setup({ [option]: true }); await assert.rejects(h.run());
    assert.equal(h.calls.inbox.length, 0); assert.equal(h.calls.pushes.length, 0); assert.equal(h.calls.marks.length, 0);
  });
}

test('expiration while resolving favorites stops before persistence and delivery', async () => {
  const h = setup({ onFavorites: expire => expire() });
  await assert.rejects(h.run(), /expired/);
  assert.equal(h.calls.favorites.length, 1); assert.equal(h.calls.inbox.length, 0); assert.equal(h.calls.pushes.length, 0); assert.equal(h.calls.marks.length, 0);
});

test('two concurrent deliveries atomically create one inbox and one push for each device', async () => {
  const tokens = [
    { id: '1', user_id: 'one', device_id: 'phone', platform: 'ios', token: 'a'.repeat(64), updated_at: '2026-10-07T00:00:00Z' },
    { id: '2', user_id: 'one', device_id: 'phone', platform: 'ios', token: 'b'.repeat(64), updated_at: '2026-10-08T00:00:00Z' },
    { id: '3', user_id: 'one', device_id: 'tablet', platform: 'android', token: 'android-token', updated_at: '2020-01-01T00:00:00Z' },
  ];
  const h = setup({ holdInbox: true, tokens });
  const first = h.notify(), second = h.notify();
  await waitFor(() => h.calls.inbox.length === 2);
  assert.equal(h.calls.pushes.length, 0, 'push must wait for its INSERT RETURNING identity');
  h.releaseInbox();
  const sent = await Promise.all([first, second]);
  assert.equal(sent[0] + sent[1], 2); assert.ok(sent.includes(0));
  assert.equal(h.persisted.size, 1); assert.equal(h.calls.pushes.length, 2); assert.equal(h.calls.badges.length, 1);
  assert.deepEqual(h.calls.pushes.map(row => row.token).sort(), ['b'.repeat(64), 'android-token'].sort());
  const row = [...h.persisted.values()][0];
  assert.ok(h.calls.pushes.every(push => push.data.notification_id === row.id && push.data.sent_at === row.created_at));
  assert.ok(h.calls.inbox.every(query => query.upsert.opts.ignoreDuplicates === true));
});

test('replayed inbox identity preserves the user’s read state and does not resend', async () => {
  const original = { id: 'existing', user_id: 'one', external_disruption_id: 'idfm:incident-1',
    created_at: '2026-10-07T09:00:00Z', is_read: true, title: 'Already read', body: 'Original text' };
  const h = setup({ initialInbox: [original] });
  assert.equal(await h.notify(), 0);
  assert.deepEqual([...h.persisted.values()], [original]);
  assert.equal(h.calls.pushes.length, 0); assert.equal(h.calls.tokens.length, 0); assert.equal(h.calls.badges.length, 0);
});

test('inbox error does not send or mark seen, and a successful retry can still notify', async () => {
  const h = setup({ inboxError: true });
  await assert.rejects(h.run(), /inbox persistence/);
  assert.equal(h.persisted.size, 0); assert.equal(h.calls.pushes.length, 0); assert.equal(h.calls.marks.length, 0);
  h.options.inboxError = false;
  assert.equal((await h.run()).notified, 1);
  assert.equal(h.persisted.size, 1); assert.equal(h.calls.pushes.length, 1); assert.equal(h.calls.marks.length, 1);
});

test('missing INSERT RETURNING identities never sends an unidentified push or marks seen', async () => {
  const h = setup({ missingInsertedRows: true });
  await assert.rejects(h.run(), /identities unavailable/);
  assert.equal(h.calls.pushes.length, 0); assert.equal(h.calls.marks.length, 0);
});

test('seen write failure retries without resetting inbox read state or duplicating delivery', async () => {
  const h = setup({ markError: true });
  await assert.rejects(h.run(), /history write/);
  assert.equal(h.calls.pushes.length, 1); assert.equal(h.seen.size, 0);
  const row = [...h.persisted.values()][0]; row.is_read = true;
  h.options.markError = false;
  assert.equal((await h.run()).notified, 0);
  assert.equal(h.calls.pushes.length, 1); assert.equal(row.is_read, true); assert.equal(h.seen.size, 1);
});

test('each run processes at most 25 new alerts and leaves the rest eligible for the next poll', async () => {
  const items = Array.from({ length: 28 }, (_, i) => alert(`incident-${i}`));
  const h = setup({ favorites: [], snapshot: snapshot(items), initialSeen: ['incident-0'] });
  const first = await h.run();
  assert.equal(first.newCount, 25); assert.equal(h.calls.marks.length, 25); assert.equal(h.seen.size, 26);
  const second = await h.run();
  assert.equal(second.newCount, 2); assert.equal(h.seen.size, 28); assert.equal(h.calls.pushes.length, 0);
  assert.ok(h.calls.seenReads.every(query => query.filters.source === 'idfm' && query.order === 'id'));
});


test('existing seed marker skips the large seed RPC but still processes new exact-route alerts', async () => {
  const h = setup({ markerExists: true });
  const result = await h.run();
  assert.equal(result.seeded, true); assert.equal(result.notified, 1);
  assert.equal(h.calls.seed.length, 0); assert.equal(h.calls.pushes.length, 1);
});


for (const [label, secret, rpcCount] of [
  ['missing', undefined, 0], ['wrong', 'not-the-cron-secret', 1], ['oversized', 'x'.repeat(129), 0],
]) test(`${label} invocation secret skips IDFM before reading the catalogue or seed`, async () => {
  const h = setup();
  assert.deepEqual(plain(await h.authorized(secret)), { newCount: 0, notified: 0, skipped: 'unauthorized' });
  assert.equal(h.calls.authorization.length, rpcCount);
  assert.equal(h.calls.catalog.length, 0); assert.equal(h.calls.feed.length, 0); assert.equal(h.calls.seed.length, 0);
  assert.equal(h.calls.inbox.length, 0); assert.equal(h.calls.pushes.length, 0);
});

test('invocation authorization RPC failure or a nonboolean response never enters IDFM processing', async () => {
  const failed = setup({ authorizationError: true });
  await assert.rejects(failed.authorized('offline-cron-secret'), /validation unavailable/);
  const malformed = setup({ authorizationResult: 'true' });
  assert.equal((await malformed.authorized('offline-cron-secret')).skipped, 'unauthorized');
  for (const h of [failed, malformed]) {
    assert.equal(h.calls.catalog.length, 0); assert.equal(h.calls.seed.length, 0); assert.equal(h.calls.pushes.length, 0);
  }
});

test('accepted cron secret invokes the normal IDFM process exactly once', async () => {
  const h = setup({ markerExists: true });
  const result = await h.authorized('offline-cron-secret');
  assert.equal(result.notified, 1);
  assert.equal(h.calls.authorization.length, 1); assert.equal(h.calls.catalog.length, 1); assert.equal(h.calls.feed.length, 1);
  assert.equal(h.calls.pushes.length, 1); assert.equal(h.calls.marks.length, 1);
});

test('public replay cannot bypass IDFM initialization or notification idempotency', async () => {
  const h = setup();
  const response = await h.replay();
  assert.equal(response.status, 400);
  assert.deepEqual(await response.json(), { error: 'unsupported_replay_source' });
  assert.equal(h.calls.authorization.length, 0); assert.equal(h.calls.catalog.length, 0); assert.equal(h.calls.feed.length, 0);
  assert.equal(h.calls.inbox.length, 0); assert.equal(h.calls.pushes.length, 0);
});

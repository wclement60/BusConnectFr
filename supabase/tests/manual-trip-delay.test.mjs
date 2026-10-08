import assert from 'node:assert/strict';
import { generateKeyPairSync } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { stripTypeScriptTypes } from 'node:module';
import test from 'node:test';
import { GTFSNotificationResolver, GTFSNotificationError, civilDate } from '../functions/_shared/gtfsNotificationContext.ts';

// Execute the real handler and shared APNs/FCM code with a local database model
// and intercepted provider requests. No real credentials or network are used.
const privateKey = generateKeyPairSync('rsa', { modulusLength: 2048 }).privateKey.export({ type: 'pkcs8', format: 'pem' });
const iosPhone = 'a'.repeat(64);
const iosTablet = 'b'.repeat(96);
let moduleSequence = 0;

async function loadSource(relative, prelude = '') {
  const source = await readFile(new URL(relative, import.meta.url), 'utf8');
  const javascript = stripTypeScriptTypes(source.replace(/^import[\s\S]*?;\s*\n/gm, ''));
  return import('data:text/javascript;base64,' + Buffer.from(`${prelude}\n${javascript}\n// fixture ${++moduleSequence}`).toString('base64'));
}

function manualRecord(overrides = {}) {
  return {
    id: 901, trip_id: 'TOHM:A1:course-0730', network_id: 'TOHM',
    delay_date: '2026-09-10', delay_minutes: 20,
    reason: 'Retard saisi manuellement par un administrateur', delayed_by: 'admin-user',
    ...overrides,
  };
}

async function fixture({ holdProviders = false, oldInbox = [], legacy = false, rpcError = null, citywayResponse, databaseErrors = {}, gtfsResolver } = {}) {
  const tables = {
    trips: [{ network_id: 'TOHM', trip_id: 'TOHM:A1:course-0730', route_id: 'route-A1' }],
    cityway_vj_trip_map: [],
    agency: [{ network_id: 'TOHM', network_code: 67, cityway_base_url: 'https://api.oisemob.cityway.fr' }],
    routes: [{ network_id: 'TOHM', route_id: 'route-A1', route_short_name: 'A1' }],
    favorite_trip_recipients: [],
    favorite_lines: [{ network_id: 'TOHM', line_id: 'route-A1', user_id: 'subscriber' }],
    user_preferences: [{ user_id: 'subscriber', notify_trip_delay: true, notify_trip_cancelled: true }],
    stop_times: [
      { network_id: 'TOHM', trip_id: 'TOHM:A1:course-0730', stop_sequence: 1, departure_time: '07:30:00', stops: { stop_name: 'Gare' } },
      { network_id: 'TOHM', trip_id: 'TOHM:A1:course-0730', stop_sequence: 2, departure_time: '08:00:00', stops: { stop_name: 'Mairie' } },
    ],
    device_tokens: [
      { id: 1, user_id: 'subscriber', device_id: 'phone', token: iosPhone, platform: 'ios', updated_at: '2026-09-10T10:00:00Z' },
      { id: 2, user_id: 'subscriber', device_id: 'legacy-phone', token: iosPhone, platform: 'ios', updated_at: '2026-09-10T10:00:00Z' },
      { id: 3, user_id: 'subscriber', device_id: 'tablet', token: iosTablet, platform: 'ios', updated_at: '2026-09-10T10:00:00Z' },
      { id: 4, user_id: 'subscriber', device_id: 'android', token: 'test-fcm-android', platform: 'android', updated_at: '2026-09-10T10:00:00Z' },
    ],
    apns_jwt_cache: [{ id: 1, jwt: 'offline-cached-apns-jwt', window_start: Math.floor(Date.now() / 1000 / 1200) * 1200 }],
    user_notifications: oldInbox.map(row => ({ ...row })),
    user_badge: [],
  };
  let badge = 0;
  let inboxUpserts = 0;
  const tableReads = [];
  const database = {
    from(table) {
      tableReads.push(table);
      assert.ok(table in tables, `unexpected table ${table}`);
      const filters = [];
      let range, limit, sort, single = false, upsert;
      const builder = {
        select() { return this; },
        eq(field, value) { filters.push(row => row[field] === value); return this; },
        in(field, values) { filters.push(row => values.includes(row[field])); return this; },
        gt(field, value) { filters.push(row => row[field] > value); return this; },
        order(field, options = {}) { sort = { field, ascending: options.ascending !== false }; return this; },
        range(start, end) { range = [start, end]; return this; },
        limit(value) { limit = value; return this; },
        single() { single = true; return this; },
        maybeSingle() { single = true; return this; },
        upsert(value, options) { upsert = { value, options }; return this; },
        then(resolve, reject) {
          try {
            if (databaseErrors[table]) return Promise.resolve({ data: null, error: { message: databaseErrors[table] } }).then(resolve, reject);
            if (upsert) {
              assert.equal(table, 'user_notifications');
              inboxUpserts++;
              const conflictKeys = upsert.options.onConflict.split(',');
              const existing = tables[table].find(row => conflictKeys.every(key => row[key] === upsert.value[key]));
              let inserted = null;
              if (!existing) {
                inserted = { ...upsert.value, id: `inbox-${tables[table].length + 1}` };
                tables[table].push(inserted);
              }
              else if (!upsert.options.ignoreDuplicates) Object.assign(existing, upsert.value);
              return Promise.resolve({ data: inserted, error: null }).then(resolve, reject);
            }
            let rows = tables[table].filter(row => filters.every(filter => filter(row)));
            if (sort) rows.sort((a, b) => (a[sort.field] < b[sort.field] ? -1 : a[sort.field] > b[sort.field] ? 1 : 0) * (sort.ascending ? 1 : -1));
            if (range) rows = rows.slice(range[0], range[1] + 1);
            if (limit) rows = rows.slice(0, limit);
            return Promise.resolve({ data: single ? rows[0] ?? null : rows, error: null }).then(resolve, reject);
          } catch (error) { return Promise.reject(error).then(resolve, reject); }
        },
      };
      return builder;
    },
    rpc(name, args) {
      if (name === 'favorite_trip_event_recipients_v1' || name === 'favorite_trip_external_recipients_v1') {
        return this.from('favorite_trip_recipients').eq('network_id',args.p_network).eq('trip_id',args.p_trip).eq('kind',args.p_kind);
      }
      if (name === 'store_trip_notification_event_v1') {
        const failure = typeof rpcError === 'function' ? rpcError(args) : rpcError;
        if (failure) return { data: null, error: failure };
        if (legacy) return { data: null, error: { code: 'PGRST202', message: 'Could not find public.store_trip_notification_event_v1 in schema cache' } };
        inboxUpserts++;
        const existing = tables.user_notifications.find(row => row.user_id === args.p_user_id && row.event_key === args.p_event_key);
        if (existing) return { data: { id: existing.id, created: false, badge }, error: null };
        const notification = {
          id: `inbox-${tables.user_notifications.length + 1}`,
          user_id: args.p_user_id, title: args.p_title, body: args.p_body, type: args.p_type,
          network_id: args.p_network_id, route_id: args.p_route_id, trip_id: args.p_trip_id,
          service_date: args.p_service_date, event_key: args.p_event_key, is_read: false,
        };
        tables.user_notifications.push(notification);
        badge++;
        return { data: { id: notification.id, created: true, badge }, error: null };
      }
      assert.equal(name, 'increment_user_badge'); assert.equal(args.p_user_id, 'subscriber');
      badge++;
      tables.user_badge = [{ user_id: args.p_user_id, count: badge }];
      return { data: badge };
    },
  };
  const previousFetch = globalThis.fetch;
  const previousDeno = globalThis.Deno;
  let handler;
  let release;
  const providerGate = new Promise(resolve => { release = resolve; });
  if (!holdProviders) release();
  const providerRequests = [];
  const citywayRequests = [];
  let allStarted;
  const allProviderRequestsStarted = new Promise(resolve => { allStarted = resolve; });
  globalThis.fetch = async (url, init) => {
    url = String(url);
    if (url.startsWith('https://api.oisemob.cityway.fr/')) {
      citywayRequests.push({ url, signal: init.signal });
      assert.ok(citywayResponse, 'unexpected Cityway request');
      return citywayResponse(new URL(url), init);
    }
    if (url === 'https://oauth2.googleapis.com/token') return Response.json({ access_token: 'offline-access', expires_in: 3600 });
    assert.ok(url.startsWith('https://api.push.apple.com/3/device/') || url.startsWith('https://fcm.googleapis.com/v1/projects/offline/'));
    providerRequests.push({ url, headers: init.headers, payload: JSON.parse(init.body) });
    if (providerRequests.length >= 3) allStarted();
    await providerGate;
    return new Response(null, { status: 200 });
  };
  const settings = {
    SUPABASE_URL: 'https://offline.example.invalid', SB_SERVICE_KEY: 'offline',
    APNS_BUNDLE_ID: 'example.offline', APNS_KEY_ID: 'offline', APNS_TEAM_ID: 'offline', APNS_PRIVATE_KEY: 'offline',
    FCM_SERVICE_ACCOUNT_JSON: JSON.stringify({ client_email: 'test@example.invalid', private_key: privateKey, project_id: 'offline' }),
  };
  globalThis.Deno = { env: { get: key => settings[key] }, serve: callback => { handler = callback; } };
  const shared = await loadSource('../functions/_shared/pushDelivery.ts', 'const base64url = bytes => Buffer.from(bytes).toString("base64url");');
  const events = await loadSource('../functions/_shared/tripNotificationEvents.ts');
  const context = await loadSource('../functions/_shared/tripDelayContext.ts');
  const favorites = await loadSource('../functions/_shared/favoriteTripRecipients.ts');
  globalThis.__manualDelayFixture = {
    createGTFSNotificationResolver: () => gtfsResolver ?? ({ trip: async () => null }),
    GTFSNotificationError, civilDate,
    createClient: () => database,
    resolveNetworkDisplayName: async () => 'TOHM',
    dedupeTokensByUserDevice: shared.dedupeTokensByUserDevice,
    fetchDeviceTokensForUsers: shared.fetchDeviceTokensForUsers,
    sendPushToDevice: shared.sendPushToDevice,
    buildTripNotificationEvent: events.buildTripNotificationEvent,
    mapTripRecipientsInBatches: events.mapTripRecipientsInBatches,
    storeTripNotificationEvents: events.storeTripNotificationEvents,
    resolveTripDelayContext: context.resolveTripDelayContext,
    TripDelayLookupError: context.TripDelayLookupError,
    favoriteTripRecipients: favorites.favoriteTripRecipients,
  };
  await loadSource('../functions/notify-trip-delay/index.ts',
    'const {createGTFSNotificationResolver, GTFSNotificationError, civilDate, favoriteTripRecipients, createClient, resolveNetworkDisplayName, dedupeTokensByUserDevice, fetchDeviceTokensForUsers, sendPushToDevice, buildTripNotificationEvent, storeTripNotificationEvents, mapTripRecipientsInBatches, resolveTripDelayContext, TripDelayLookupError} = globalThis.__manualDelayFixture;');
  const delayHandler = handler;
  await loadSource('../functions/notify-trip-cancellation/index.ts',
    'const {createGTFSNotificationResolver, GTFSNotificationError, civilDate, favoriteTripRecipients, createClient, resolveNetworkDisplayName, dedupeTokensByUserDevice, fetchDeviceTokensForUsers, sendPushToDevice, buildTripNotificationEvent, storeTripNotificationEvents, mapTripRecipientsInBatches} = globalThis.__manualDelayFixture;');
  const cancellationHandler = handler;
  return {
    tables, tableReads, providerRequests, citywayRequests, allProviderRequestsStarted, release,
    get badge() { return badge; }, get inboxUpserts() { return inboxUpserts; },
    dispatch(record, type = 'INSERT', old_record) {
      return delayHandler(new Request('https://offline.example.invalid/notify-trip-delay', {
        method: 'POST', body: JSON.stringify({ type, table: 'delayed_trips', schema: 'public', record, old_record }),
      }));
    },
    cancel(record) {
      return cancellationHandler(new Request('https://offline.example.invalid/notify-trip-cancellation', {
        method: 'POST', body: JSON.stringify({ type: 'INSERT', table: 'cancelled_trips', schema: 'public', record }),
      }));
    },
    cleanup() {
      release(); globalThis.fetch = previousFetch; globalThis.Deno = previousDeno; delete globalThis.__manualDelayFixture;
    },
  };
}

test('manual delayed_trips INSERT creates inbox and sends APNs+iOS tablet+FCM concurrently', async () => {
  const app = await fixture({ holdProviders: true });
  let timeout;
  try {
    const pending = app.dispatch(manualRecord());
    await Promise.race([app.allProviderRequestsStarted, new Promise((_, reject) => { timeout = setTimeout(() => reject(new Error('fanout did not start every provider')), 3000); })]);
    assert.equal(app.providerRequests.length, 3);
    assert.equal(app.tables.user_notifications.length, 1);
    app.release();
    const response = await pending;
    assert.equal(response.status, 200);
    assert.equal((await response.json()).sent, 3);
    const apple = app.providerRequests.filter(request => request.url.includes('push.apple.com'));
    assert.equal(apple.length, 2);
    assert.ok(apple.every(request => request.headers['apns-push-type'] === 'alert'));
    assert.ok(apple.every(request => request.payload.type === 'trip_delay' && request.payload.aps.alert.title === 'TOHM - Ligne A1'));
    assert.match(apple[0].payload.aps.alert.body, /saisi manuellement/);
    assert.equal(app.providerRequests.find(request => request.url.includes('fcm.googleapis.com')).payload.message.data.type, 'trip_delay');
    assert.equal(app.badge, 1);
    assert.ok(app.providerRequests.every(request => (request.payload.notification_id ?? request.payload.message?.data.notification_id) === app.tables.user_notifications[0].id));
  } finally { clearTimeout(timeout); app.cleanup(); }
});

test('threshold crossing 5→15 minutes sends both platforms; exactly 10 minutes does not', async () => {
  const app = await fixture();
  try {
    assert.equal(await (await app.dispatch(manualRecord({ delay_minutes: 10 }))).text(), 'Below delay threshold');
    assert.equal(app.providerRequests.length, 0);
    await app.dispatch(manualRecord({ delay_minutes: 15 }), 'UPDATE', manualRecord({ delay_minutes: 5 }));
    assert.equal(app.providerRequests.length, 3);
    assert.equal(app.tables.user_notifications.length, 1);
  } finally { app.cleanup(); }
});

test('editing an already notified 20-minute delay to 30 minutes is suppressed for both platforms', async () => {
  const app = await fixture();
  try {
    const response = await app.dispatch(manualRecord({ delay_minutes: 30 }), 'UPDATE', manualRecord());
    assert.equal(await response.text(), 'Below delay threshold');
    assert.equal(app.providerRequests.length, 0);
  } finally { app.cleanup(); }
});

test('same trip on a later service date must create a fresh inbox notification', async () => {
  const app = await fixture();
  try {
    await app.dispatch(manualRecord());
    app.tables.user_notifications[0].is_read = true;
    await app.dispatch(manualRecord({ id: 902, delay_date: '2026-09-11' }));
    assert.equal(app.providerRequests.length, 6, 'both dates still send to both platforms');
    assert.equal(app.inboxUpserts, 2);
    assert.equal(app.tables.user_notifications.length, 2, 'each service date needs a separate inbox entry');
    assert.equal(app.tables.user_notifications[0].is_read, true);
    assert.notEqual(app.tables.user_notifications[0].id, app.tables.user_notifications[1].id);
  } finally { app.cleanup(); }
});

test('new manual source record and cancellation on the same trip/day each create a distinct event', async () => {
  const app = await fixture();
  try {
    await app.dispatch(manualRecord());
    await app.dispatch(manualRecord({ id: 902 }));
    await app.cancel(manualRecord({ cancellation_date: '2026-09-10' }));
    assert.equal(app.tables.user_notifications.length, 3);
    assert.equal(new Set(app.tables.user_notifications.map(row => row.event_key)).size, 3);
    assert.equal(app.badge, 3);
    assert.equal(app.providerRequests.length, 9);
  } finally { app.cleanup(); }
});

test('sequential and concurrent duplicate webhooks reuse the inbox ID without resetting read state or badge', async () => {
  const app = await fixture();
  try {
    await app.dispatch(manualRecord());
    const initial = { ...app.tables.user_notifications[0], is_read: true };
    app.tables.user_notifications[0].is_read = true;
    await Promise.all([app.dispatch(manualRecord()), app.dispatch(manualRecord())]);
    assert.deepEqual(app.tables.user_notifications, [initial]);
    assert.equal(app.badge, 1);
    assert.equal(app.providerRequests.length, 9, 'inbox persistence must not suppress a transport retry');
    assert.ok(app.providerRequests.every(request => (request.payload.notification_id ?? request.payload.message?.data.notification_id) === initial.id));
  } finally { app.cleanup(); }
});

test('pre-migration fallback remains usable and reuses the actual legacy inbox ID', async () => {
  const app = await fixture({ legacy: true });
  try {
    await app.dispatch(manualRecord());
    app.tables.user_notifications[0].is_read = true;
    await app.dispatch(manualRecord());
    assert.equal(app.tables.user_notifications.length, 1);
    assert.equal(app.tables.user_notifications[0].is_read, true);
    assert.equal(app.badge, 1);
    assert.equal(app.providerRequests.length, 6);
    assert.ok(app.providerRequests.every(request => (request.payload.notification_id ?? request.payload.message?.data.notification_id) === app.tables.user_notifications[0].id));
  } finally { app.cleanup(); }
});

test('RPC permission/internal errors are not treated as schema absence', async () => {
  for (const rpcError of [
    { code: '42501', message: 'permission denied' },
    { code: '42883', message: 'function increment_user_badge does not exist' },
  ]) {
    const app = await fixture({ rpcError });
    try {
      const response = await app.dispatch(manualRecord());
      assert.equal(response.status, 503);
      assert.equal((await response.json()).inbox_failed, 1);
      assert.equal(app.tables.user_notifications.length, 0);
      assert.equal(app.providerRequests.length, 0);
    } finally { app.cleanup(); }
  }
});

test('one recipient inbox error does not block delivery to other recipients', async () => {
  const app = await fixture({ rpcError: args => args.p_user_id === 'unavailable-user' ? { code: '23503', message: 'recipient removed' } : null });
  try {
    app.tables.favorite_lines.push({ network_id: 'TOHM', line_id: 'route-A1', user_id: 'unavailable-user' });
    app.tables.user_preferences.push({ user_id: 'unavailable-user', notify_trip_delay: true });
    app.tables.device_tokens.push({ id: 5, user_id: 'unavailable-user', device_id: 'other-phone', token: 'other-token', platform: 'android' });
    const response = await app.dispatch(manualRecord());
    assert.equal(response.status, 503);
    const result = await response.json();
    assert.equal(result.sent, 3);
    assert.equal(result.inbox_failed, 1);
    assert.equal(app.providerRequests.length, 3);
    assert.equal(app.tables.user_notifications.length, 1);
  } finally { app.cleanup(); }
});

const incidentSchedules = JSON.parse(await readFile(new URL('./fixtures/tohm-a2-2026-09-11.json', import.meta.url), 'utf8'));
const a2Catalogue = {
  StatusCode: 200,
  Data: [{ Id: 76551, Number: 'A2', NetworkId: 67, LineDirections: [{ Direction: 1 }, { Direction: 2 }] }],
};

function incidentRecord(trip_id = '125793054', overrides = {}) {
  return manualRecord({ id: Number(trip_id), trip_id, delay_date: '2026-09-11', ...overrides });
}

async function citywayFixture({ catalogue = a2Catalogue, schedules = incidentSchedules, scheduleResponse, ...options } = {}) {
  const app = await fixture({
    ...options,
    citywayResponse(url, init) {
      assert.ok(init.signal instanceof AbortSignal, 'all lookups have a bounded abort signal');
      if (url.pathname === '/api/transport/v3/line/GetLines/json') {
        assert.equal(url.searchParams.get('NetworkIds'), '67');
        return Response.json(catalogue);
      }
      assert.equal(url.pathname, '/media/api/v1/fr/Schedules/Line/76551');
      assert.equal(url.searchParams.get('date'), '2026-09-11_00-00');
      assert.equal(url.searchParams.get('vehicleJourneyId'), 'null');
      return scheduleResponse?.(url) ?? Response.json(schedules[url.searchParams.get('direction')] ?? { stopHours: [] });
    },
  });
  app.tables.routes.push({ network_id: 'TOHM', route_id: 'route-A2', route_short_name: 'A2' });
  app.tables.favorite_lines.push({ network_id: 'TOHM', line_id: 'route-A2', user_id: 'subscriber' });
  return app;
}

test('real unmapped TOHM A2 Cityway journeys at 15 and 20 minutes send the exact departure on APNs and FCM', async () => {
  const app = await citywayFixture();
  try {
    for (const [id, minutes] of [['125793054', 15], ['125793055', 20]]) {
      const response = await app.dispatch(incidentRecord(id, { delay_minutes: minutes }));
      assert.equal(response.status, 200);
      assert.equal((await response.json()).sent, 3);
    }
    assert.equal(app.tables.user_notifications.length, 2);
    assert.equal(app.providerRequests.length, 6);
    const [outbound, inbound] = app.tables.user_notifications;
    assert.equal(outbound.trip_id, '125793054', 'retain the source Cityway identity');
    assert.equal(inbound.trip_id, '125793055');
    assert.equal(outbound.title, 'TOHM - Ligne A2');
    assert.equal(inbound.title, 'TOHM - Ligne A2');
    assert.match(outbound.body, /16:17 : "Collège Aubrac" vers "Gare"/);
    assert.match(inbound.body, /16:48 : "Gare" vers "Collège Aubrac"/);
    for (const request of app.providerRequests) {
      const data = request.payload.message?.data ?? request.payload;
      assert.equal(data.route_id, 'route-A2');
      assert.ok(['125793054', '125793055'].includes(data.trip_id));
      assert.equal(data.service_date, '2026-09-11');
    }
  } finally { app.cleanup(); }
});

test('exact network and date journey map uses canonical GTFS stop times without querying Cityway', async () => {
  const app = await fixture();
  try {
    app.tables.cityway_vj_trip_map.push({ network_id: 'TOHM', service_date: '2026-09-11', v_journey_id: 125793054, trip_id: 'TOHM:A1:course-0730', route_id: 'route-A1' });
    const response = await app.dispatch(incidentRecord());
    assert.equal(response.status, 200);
    assert.equal(app.citywayRequests.length, 0);
    assert.match(app.tables.user_notifications[0].body, /07:30 : "Gare" vers "Mairie"/);
    assert.equal(app.tables.user_notifications[0].trip_id, '125793054');
  } finally { app.cleanup(); }
});

test('maps from another network/date and stale canonical trips cannot route a current Cityway delay', async () => {
  const app = await citywayFixture();
  try {
    app.tables.cityway_vj_trip_map.push(
      { network_id: 'OTHER', service_date: '2026-09-11', v_journey_id: 125793054, trip_id: 'TOHM:A1:course-0730', route_id: 'route-A1' },
      { network_id: 'TOHM', service_date: '2026-09-10', v_journey_id: 125793054, trip_id: 'TOHM:A1:course-0730', route_id: 'route-A1' },
      { network_id: 'TOHM', service_date: '2026-09-11', v_journey_id: 125793054, trip_id: 'deleted-canonical-trip', route_id: 'route-A1' },
    );
    app.tables.trips.push({ network_id: 'OTHER', trip_id: 'deleted-canonical-trip', route_id: 'route-A1' });
    const response = await app.dispatch(incidentRecord());
    assert.equal(response.status, 200);
    assert.equal(app.tables.user_notifications[0].route_id, 'route-A2');
  } finally { app.cleanup(); }
});

test('a mapping with a conflicting route is revalidated through the exact live journey', async () => {
  const app = await citywayFixture();
  try {
    app.tables.cityway_vj_trip_map.push({ network_id: 'TOHM', service_date: '2026-09-11', v_journey_id: 125793054, trip_id: 'TOHM:A1:course-0730', route_id: 'route-A2' });
    const response = await app.dispatch(incidentRecord());
    assert.equal(response.status, 200);
    assert.match(app.tables.user_notifications[0].body, /16:17/);
  } finally { app.cleanup(); }
});

test('same-named Cityway lines from another network are never queried or notified', async () => {
  const catalogue = structuredClone(a2Catalogue);
  catalogue.Data[0].NetworkId = 999;
  const app = await citywayFixture({ catalogue });
  try {
    const response = await app.dispatch(incidentRecord());
    assert.equal(response.status, 404);
    assert.equal(app.citywayRequests.length, 1);
    assert.equal(app.tables.user_notifications.length, 0);
    assert.equal(app.providerRequests.length, 0);
  } finally { app.cleanup(); }
});

test('ambiguous route short names do not select an arbitrary favorite line', async () => {
  const app = await citywayFixture();
  try {
    app.tables.routes.push({ network_id: 'TOHM', route_id: 'another-A2', route_short_name: 'A2' });
    const response = await app.dispatch(incidentRecord());
    assert.equal(response.status, 404);
    assert.equal(app.citywayRequests.length, 1);
    assert.equal(app.tables.user_notifications.length, 0);
  } finally { app.cleanup(); }
});

test('unrelated journeys, destination IDs, and wrong-date hours never produce a notification', async () => {
  for (const invalid of ['wrong journey', 'destination id only', 'previous date', 'next morning']) {
    const schedules = structuredClone(incidentSchedules);
    for (const direction of ['1', '2']) for (const row of schedules[direction].stopHours) for (const hour of row.hours) {
      if (invalid === 'previous date') hour.dateTime = hour.dateTime.replace('2026-09-11', '2026-09-10');
      else if (invalid === 'next morning') hour.dateTime = hour.dateTime.replace('2026-09-11T16:', '2026-09-12T08:').replace('2026-09-11T17:', '2026-09-12T09:');
      else {
        hour.destination.id = 125793054;
        if (invalid === 'destination id only') delete hour.destination.vehicleJourneyId;
        else hour.destination.vehicleJourneyId = 999999999;
      }
    }
    const app = await citywayFixture({ schedules });
    try {
      const response = await app.dispatch(incidentRecord());
      assert.equal(response.status, 404, invalid);
      assert.equal(app.tables.user_notifications.length, 0, invalid);
      assert.equal(app.providerRequests.length, 0, invalid);
    } finally { app.cleanup(); }
  }
});

test('a course starting on the service date may arrive after midnight', async () => {
  const schedules = { 1: { stopHours: [] }, 2: { stopHours: [
    { order: 1, stop: { name: 'Origin' }, hours: [{ dateTime: '2026-09-11T23:50:00', destination: { vehicleJourneyId: 125793054 } }] },
    { order: 2, stop: { name: 'Terminus' }, hours: [{ dateTime: '2026-09-12T00:25:00', destination: { vehicleJourneyId: 125793054 } }] },
  ] } };
  const app = await citywayFixture({ schedules });
  try {
    const response = await app.dispatch(incidentRecord());
    assert.equal(response.status, 200);
    assert.match(app.tables.user_notifications[0].body, /23:50 : "Origin" vers "Terminus"/);
  } finally { app.cleanup(); }
});

test('Cityway timetable requests run with at most four lookups in flight', async () => {
  const catalogue = structuredClone(a2Catalogue);
  catalogue.Data[0].LineDirections = Array.from({ length: 12 }, (_, index) => ({ Direction: index + 1 }));
  let active = 0, peak = 0;
  const app = await citywayFixture({ catalogue, scheduleResponse: async () => {
    active++; peak = Math.max(peak, active);
    await new Promise(resolve => setTimeout(resolve, 5));
    active--;
    return Response.json({ stopHours: [] });
  } });
  try {
    const response = await app.dispatch(incidentRecord());
    assert.equal(response.status, 404);
    assert.equal(peak, 4);
    assert.equal(app.citywayRequests.length, 13);
    assert.equal(app.providerRequests.length, 0);
  } finally { app.cleanup(); }
});

test('a provider failure does not suppress an exact journey found in the other direction', async () => {
  const app = await citywayFixture({ scheduleResponse: url => url.searchParams.get('direction') === '1' ? new Response(null, { status: 500 }) : undefined });
  try {
    const response = await app.dispatch(incidentRecord());
    assert.equal(response.status, 200);
    assert.equal(app.tables.user_notifications[0].route_id, 'route-A2');
    assert.equal(app.providerRequests.length, 3);
  } finally { app.cleanup(); }
});

test('failed provider and database lookups return 503 rather than acknowledging a lost notification', async () => {
  const fixtures = [
    () => citywayFixture({ scheduleResponse: () => new Response(null, { status: 500 }) }),
    ...['trips', 'cityway_vj_trip_map', 'agency', 'routes'].map(table => () => citywayFixture({ databaseErrors: { [table]: 'offline lookup failure' } })),
  ];
  for (const build of fixtures) {
    const app = await build();
    try {
      const response = await app.dispatch(incidentRecord());
      assert.equal(response.status, 503);
      assert.equal(app.tables.user_notifications.length, 0);
      assert.equal(app.providerRequests.length, 0);
    } finally { app.cleanup(); }
  }
});

test('GTFS stop-time query errors return 503 before creating any notification', async () => {
  const app = await fixture({ databaseErrors: { stop_times: 'offline lookup failure' } });
  try {
    const response = await app.dispatch(manualRecord());
    assert.equal(response.status, 503);
    assert.equal(app.tables.user_notifications.length, 0);
    assert.equal(app.providerRequests.length, 0);
  } finally { app.cleanup(); }
});


test('trip-only delay subscriber receives one event and the union deduplicates the line audience', async () => {
  const app=await fixture();
  try {
    app.tables.favorite_lines=[];
    app.tables.favorite_trip_recipients.push({user_id:'subscriber',network_id:'TOHM',trip_id:'TOHM:A1:course-0730',kind:'delay'});
    const response=await app.dispatch(manualRecord());
    assert.equal(response.status,200);assert.equal(app.tables.user_notifications.length,1);assert.equal(app.providerRequests.length,3);
    app.tables.favorite_lines.push({network_id:'TOHM',line_id:'route-A1',user_id:'subscriber'});
    await app.dispatch(manualRecord({id:902,delay_date:'2026-09-11'}));
    assert.equal(app.tables.user_notifications.length,2);assert.equal(app.providerRequests.length,6);
  } finally {app.cleanup();}
});

test('global delay and cancellation opt-outs remain authoritative for favorite-trip recipients', async () => {
  const app=await fixture();
  try {
    app.tables.favorite_lines=[];
    for(const kind of ['delay','cancellation']) app.tables.favorite_trip_recipients.push({user_id:'subscriber',network_id:'TOHM',trip_id:'TOHM:A1:course-0730',kind});
    app.tables.user_preferences[0].notify_trip_delay=false;
    app.tables.user_preferences[0].notify_trip_cancelled=false;
    await app.dispatch(manualRecord());
    await app.cancel({...manualRecord(),cancellation_date:'2026-09-10'});
    assert.equal(app.tables.user_notifications.length,0);assert.equal(app.providerRequests.length,0);
  } finally {app.cleanup();}
});

function managedResolver(fail=false) {
 const version='c'.repeat(64), tripId='TOHM:A1:course-0730';
 return new GTFSNotificationResolver('https://gtfs.fixture.invalid',async(url)=>{
  const u=new URL(url), name=u.pathname.split('/').at(-1), base={networkId:'TOHM',version};
  if(fail) return new Response('offline',{status:503});
  if(name==='networks') return Response.json({schemaVersion:1,managedNetworkIds:['TOHM'],networks:[{...base,name:'TOHM API',timezone:'Europe/Paris'}]});
  assert.equal(u.searchParams.get('version'),version);
  if(name==='manifest') return Response.json({...base,schemaVersion:1,timezone:'Europe/Paris'});
  if(name==='trip') return Response.json({...base,trip:{trip_id:tripId,route_id:'route-A1'},stopTimes:[{trip_id:tripId,stop_id:'first',stop_sequence:0,departure_time:'25:30:00',stop_name:'Départ API'},{trip_id:tripId,stop_id:'last',stop_sequence:1,departure_time:'26:00:00',stop_name:'Terminus API'}]});
  if(name==='route') return Response.json({...base,route:{route_id:'route-A1',route_short_name:'A1 API'}});
  if(name==='trip-service') return Response.json({...base,tripId,serviceDate:u.searchParams.get('service_date'),runs:true});
  throw Error('unexpected GTFS endpoint');
 });
}
test('migrated delay and cancellation use exact API context, preserve inbox IDs/dates and never read SQL GTFS',async()=>{
 const f=await fixture({gtfsResolver:managedResolver()});
 try {
  assert.equal((await f.dispatch(manualRecord())).status,200);
  assert.equal((await f.cancel(manualRecord({cancellation_date:'2026-09-10'}))).status,200);
  assert.equal(f.tables.user_notifications.length,2);
  assert.ok(f.tables.user_notifications.every(n=>n.service_date==='2026-09-10'&&n.body.includes('01:30')&&n.body.includes('Départ API')&&n.title.includes('A1 API')));
  assert.ok(!f.tableReads.some(table=>['trips','stop_times','routes','agency'].includes(table)));
  assert.equal(f.providerRequests.length,6,'APNs/FCM remain intercepted offline test doubles');
 }finally{f.cleanup();}
});
test('GTFS registry failure returns retryable status before inbox or push, with no SQL fallback',async()=>{
 const f=await fixture({gtfsResolver:managedResolver(true)});
 try {
  assert.equal((await f.dispatch(manualRecord())).status,503);
  assert.equal((await f.cancel(manualRecord({cancellation_date:'2026-09-10'}))).status,503);
  assert.equal(f.inboxUpserts,0);assert.equal(f.providerRequests.length,0);assert.equal(f.tableReads.length,0);
 }finally{f.cleanup();}
});


test('IDFM cancellation and delay resolve the opted-in VPS catalogue before creating exact notifications', async () => {
 const { idfmNotificationGTFS, IDFM_TRIP, IDFM_ROUTE, SERVICE_DAY } = await import('./fixtures/idfm-notification-gtfs.mjs');
 const source = idfmNotificationGTFS();
 const f = await fixture({ gtfsResolver: source.resolver });
 try {
  f.tables.favorite_lines = [{ network_id: 'IDFM', line_id: IDFM_ROUTE, user_id: 'subscriber' }];
  const record = manualRecord({ network_id: 'IDFM', trip_id: IDFM_TRIP, delay_date: SERVICE_DAY, cancellation_date: SERVICE_DAY });
  assert.equal((await f.cancel(record)).status, 200);
  assert.equal((await f.dispatch(record)).status, 200);
  assert.equal(f.tables.user_notifications.length, 2);
  assert.ok(f.tables.user_notifications.every(row => row.network_id === 'IDFM' && row.route_id === IDFM_ROUTE
    && row.trip_id === IDFM_TRIP && row.service_date === SERVICE_DAY
    && row.title === 'Île-de-France Mobilités - Ligne 1' && row.body.includes('05:30')
    && row.body.includes('Hôtel de Ville') && row.body.includes('La Défense')));
  assert.ok(!f.tableReads.some(table => ['trips', 'stop_times', 'routes', 'agency'].includes(table)));
  assert.equal(f.providerRequests.length, 6, 'push requests are exclusively offline fixture transports');
  assert.equal(source.calls[0].search, '?idfm_static=1');
 } finally { f.cleanup(); }
});

test('disabled or unavailable IDFM cannot fall back to SQL or create any notification', async () => {
 const { idfmNotificationGTFS, IDFM_TRIP, SERVICE_DAY } = await import('./fixtures/idfm-notification-gtfs.mjs');
 for (const options of [{ disabled: true }, { offline: true }]) {
  const f = await fixture({ gtfsResolver: idfmNotificationGTFS(options).resolver });
  try {
   const record = manualRecord({ network_id: 'IDFM', trip_id: IDFM_TRIP, delay_date: SERVICE_DAY, cancellation_date: SERVICE_DAY });
   assert.equal((await f.cancel(record)).status, 503); assert.equal((await f.dispatch(record)).status, 503);
   assert.equal(f.inboxUpserts, 0); assert.equal(f.providerRequests.length, 0);
   assert.deepEqual(f.tableReads, []);
  } finally { f.cleanup(); }
 }
});

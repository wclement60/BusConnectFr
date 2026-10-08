import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

// Exercise the shared source directly; all provider calls remain mocked.
const sourcePath = process.env.PUSH_DELIVERY_SOURCE ?? new URL('../functions/_shared/pushDelivery.ts', import.meta.url);
const source = stripTypeScriptTypes(readFileSync(sourcePath, 'utf8'))
  .replace(/^import .*;\n/gm, '')
  .replace(/\bexport /g, '') + '\nglobalThis.api = { sendApnsPush, sendFcmPush };';

async function providerIdentifiers(data) {
  const fcmRequests = [], apnsRequests = [];
  const fixedNow = Date.parse('2026-09-11T12:00:00Z');
  const env = {
    APNS_KEY_ID: 'test-key', APNS_TEAM_ID: 'test-team', APNS_PRIVATE_KEY: 'AA==',
    APNS_BUNDLE_ID: 'test.invalid.application',
    FCM_SERVICE_ACCOUNT_JSON: JSON.stringify({
      client_email: 'test@example.invalid', private_key: 'AA==', project_id: 'test-project',
    }),
  };
  const supabase = {
    from(table) {
      assert.equal(table, 'apns_jwt_cache');
      return {
        select() { return this; }, eq() { return this; },
        async maybeSingle() {
          return { data: { jwt: 'offline-apns-jwt', window_start: Math.floor(fixedNow / 1000 / 1200) * 1200 } };
        },
      };
    },
  };
  const ctx = {
    TextEncoder, Uint8Array, URLSearchParams, AbortSignal, setTimeout,
    Date: class extends Date { static now() { return fixedNow; } },
    console: { log() {}, error() {} },
    Deno: { env: { get: (key) => env[key] } },
    base64url: (bytes) => Buffer.from(bytes).toString('base64url'),
    atob: (value) => Buffer.from(value, 'base64').toString('binary'),
    crypto: { subtle: { async importKey() { return {}; }, async sign() { return new Uint8Array([0]).buffer; } } },
    async fetch(url, request) {
      if (url === 'https://oauth2.googleapis.com/token') {
        return Response.json({ access_token: 'offline-fcm-token', expires_in: 3600 });
      }
      if (url === 'https://api.push.apple.com/3/device/' + 'a'.repeat(64)) {
        apnsRequests.push(request);
        return new Response(null, { status: 200 });
      }
      assert.equal(url, 'https://fcm.googleapis.com/v1/projects/test-project/messages:send');
      fcmRequests.push(request);
      return Response.json({ name: 'offline-fcm-message' });
    },
  };
  runInNewContext(source, ctx, { filename: String(sourcePath) });
  assert.equal((await ctx.api.sendApnsPush('a'.repeat(64), 'TOHM - Ligne A1', 'Retard manuel', data, supabase, 2)).ok, true);
  assert.equal(await ctx.api.sendFcmPush('test-fcm-device', 'TOHM - Ligne A1', 'Retard manuel', data, supabase, 2), true);
  assert.equal(apnsRequests.length, 1);
  assert.equal(fcmRequests.length, 1);
  const fcm = JSON.parse(fcmRequests[0].body).message;
  const apns = JSON.parse(apnsRequests[0].body);
  if (data.notification_id !== undefined) {
    assert.equal(fcm.data.notification_id, data.notification_id);
    assert.equal(apns.notification_id, data.notification_id);
  }
  return {
    apnsCollapseId: apnsRequests[0].headers['apns-collapse-id'],
    fcmTag: fcm.android.notification.tag,
    fcmCollapseKey: fcm.android.collapse_key,
  };
}

test('notification_id identifies a manual-delay event before its trip_id', async () => {
  const notificationId = 'e940769f-4cc7-45d0-b2e3-95e4d05bd74f';
  const actual = await providerIdentifiers({ type: 'trip_delay', trip_id: 'same-recurring-trip', notification_id: notificationId });
  const expected = `trip_delay:${notificationId}`;
  assert.deepEqual(actual, { apnsCollapseId: expected, fcmTag: expected, fcmCollapseKey: expected });
});

test('notification_id identifies a cancellation event before its trip_id', async () => {
  const notificationId = '3bdc0477-0f03-4f76-adc1-e95c3aa66ec6';
  const actual = await providerIdentifiers({ type: 'trip_cancellation', trip_id: 'same-recurring-trip', notification_id: notificationId });
  const expected = `trip_cancellation:${notificationId}`;
  assert.deepEqual(actual, { apnsCollapseId: expected, fcmTag: expected, fcmCollapseKey: expected });
});

test('two inbox notifications for the same recurring trip cannot overwrite each other', async () => {
  const first = await providerIdentifiers({ type: 'trip_delay', trip_id: 'same-recurring-trip', notification_id: 'event-one' });
  const second = await providerIdentifiers({ type: 'trip_delay', trip_id: 'same-recurring-trip', notification_id: 'event-two' });
  for (const providerField of Object.keys(first)) {
    assert.notEqual(first[providerField], second[providerField], `${providerField} must change for the next event`);
  }
});

test('replaying the same notification uses stable provider identities even if copy changes', async () => {
  const first = await providerIdentifiers({ type: 'trip_delay', trip_id: 'trip', notification_id: 'event-one', reason: 'traffic' });
  const replay = await providerIdentifiers({ type: 'trip_delay', trip_id: 'trip', notification_id: 'event-one', reason: 'updated explanation' });
  assert.deepEqual(replay, first);
});

test('notification_id takes priority when other legacy event identifiers are also present', async () => {
  const actual = await providerIdentifiers({ type: 'trip_delay', trip_id: 'trip', disruption_id: 'legacy-disruption', alert_id: 'legacy-alert', notification_id: 'inbox-event' });
  const expected = 'trip_delay:inbox-event';
  assert.deepEqual(actual, { apnsCollapseId: expected, fcmTag: expected, fcmCollapseKey: expected });
});

test('legacy trip and disruption payloads retain their provider identities', async () => {
  for (const data of [
    { type: 'trip_delay', trip_id: 'trip' },
    { type: 'trip_cancellation', trip_id: 'trip' },
    { type: 'line_disruption', disruption_id: 'disruption', trip_id: 'trip' },
  ]) {
    const expected = `${data.type}:${data.disruption_id ?? data.trip_id}`;
    assert.deepEqual(await providerIdentifiers(data), { apnsCollapseId: expected, fcmTag: expected, fcmCollapseKey: expected });
  }
});

test('legacy route-only and empty payload fallback behavior is unchanged', async () => {
  assert.deepEqual(await providerIdentifiers({ type: 'bus_approaching', route_id: 'A1' }), {
    apnsCollapseId: 'bus_approaching:A1', fcmTag: 'bus_approaching:A1', fcmCollapseKey: 'bus_approaching',
  });
  assert.deepEqual(await providerIdentifiers({}), {
    apnsCollapseId: undefined, fcmTag: 'default', fcmCollapseKey: 'default',
  });
});

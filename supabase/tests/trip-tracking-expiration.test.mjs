import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { stripTypeScriptTypes } from 'node:module';
import { runInNewContext } from 'node:vm';
import test from 'node:test';

// Exercise the shared source directly; all provider calls remain mocked.
const sourcePath = process.env.PUSH_DELIVERY_SOURCE ?? new URL('../functions/_shared/pushDelivery.ts', import.meta.url);
const source = stripTypeScriptTypes(readFileSync(sourcePath, 'utf8'))
  .replace(/^import .*;\n/gm, '')
  .replace(/\bexport /g, '') + '\nglobalThis.api = { sendApnsPush, sendFcmPush, transitPushExpiration };';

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
    apnsExpiration: apnsRequests[0].headers['apns-expiration'],
    fcmTTL: fcm.android.ttl,
    defaultExpiration: ctx.api.transitPushExpiration({ type: data.type }),
    oldExpiration: ctx.api.transitPushExpiration({ type: data.type, expires_at: String(fixedNow / 1000 - 10) }),
    apnsCollapseId: apnsRequests[0].headers['apns-collapse-id'],
    fcmTag: fcm.android.notification.tag,
    fcmCollapseKey: fcm.android.collapse_key,
  };
}


for (const type of ['bus_approaching', 'trip_live_started']) {
  test(`${type} expires within two minutes on both providers`, async () => {
    const now = Date.parse('2026-09-11T12:00:00Z') / 1000;
    const delivery = await providerIdentifiers({ type, notification_id: 'event', expires_at: String(now + 60) });
    assert.equal(delivery.apnsExpiration, String(now + 60));
    assert.equal(delivery.fcmTTL, '60s');
    assert.equal(delivery.defaultExpiration, now + 120);
    assert.equal(delivery.oldExpiration, now - 10);
    assert.equal(delivery.apnsCollapseId, `${type}:event`);
  });
  test(`${type} cannot extend an estimate to a day`, async () => {
    const now = Date.parse('2026-09-11T12:00:00Z') / 1000;
    const delivery = await providerIdentifiers({ type, expires_at: String(now + 86400) });
    assert.equal(delivery.apnsExpiration, String(now + 120));
    assert.equal(delivery.fcmTTL, '120s');
  });
}
test('retard, cancellation and network push delivery lifetimes remain unchanged', async () => {
  for (const type of ['trip_delay', 'trip_cancellation', 'network_banner_alert', 'ticket_reply']) {
    const delivery = await providerIdentifiers({ type, expires_at: '1999999999' });
    assert.equal(delivery.apnsExpiration, undefined);
    assert.equal(delivery.fcmTTL, undefined);
    assert.equal(delivery.defaultExpiration, null);
  }
});

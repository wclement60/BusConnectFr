import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { stripTypeScriptTypes } from "node:module";
import { runInNewContext } from "node:vm";
import { test } from "node:test";

// Run the actual shared module with Deno imports replaced by local test doubles.
// No credentials, network access, dependencies or live database are needed.
const source = stripTypeScriptTypes(readFileSync(new URL("../functions/_shared/pushDelivery.ts", import.meta.url), "utf8"))
  .replace(/^import .*;\n/gm, "")
  .replace(/\bexport /g, "") + "\nglobalThis.api = { sendFcmPush, getFcmAccessToken };";
const fcmType = "type.googleapis.com/google.firebase.fcm.v1.FcmError";
const fcmError = (status, code, message = "Request failed", type = fcmType) => ({
  status, json: { error: { status: code, message, details: [{ "@type": type, errorCode: code }] } },
});

function setup(steps = [], options = {}) {
  let now = Date.parse("2026-09-11T12:00:00Z");
  const calls = [], sleeps = [], deleted = [], timeouts = [], logs = [];
  let oauthCalls = 0;
  const sb = {
    from(table) {
      assert.equal(table, "device_tokens");
      return { delete() { return { async eq(field, value) {
        assert.equal(field, "token");
        deleted.push(value);
        if (options.cleanupThrows) throw new Error("database disconnected");
        return { error: options.cleanupError ? { message: "database unavailable" } : null };
      } }; } };
    },
  };
  const ctx = {
    TextEncoder, URLSearchParams, Uint8Array,
    Date: class extends Date { static now() { return now; } },
    Math: Object.assign(Object.create(Math), { random: () => 0 }),
    setTimeout(fn, ms) { sleeps.push(ms); now += ms; fn(); },
    console: Object.fromEntries(["error", "log"].map((key) => [key, (...args) => logs.push(args)])),
    Deno: { env: { get() { return options.unconfigured ? undefined : JSON.stringify({
      client_email: "test@example.invalid", private_key: "AA==", project_id: "offline-test",
    }); } } },
    base64url: (bytes) => Buffer.from(bytes).toString("base64url"),
    atob: (value) => Buffer.from(value, "base64").toString("binary"),
    crypto: { subtle: {
      async importKey() { if (options.signingError) throw new Error("invalid test key"); return {}; },
      async sign() { return new Uint8Array([0]).buffer; },
    } },
    AbortSignal: { timeout(ms) { timeouts.push(ms); return { timeoutMs: ms }; } },
    async fetch(url, request) {
      assert.ok(request.signal?.timeoutMs > 0);
      assert.ok(request.signal.timeoutMs <= 3000);
      if (url === "https://oauth2.googleapis.com/token") {
        oauthCalls++;
        if (options.oauthThrows) throw new Error("OAuth network disconnected");
        if (options.oauthMalformed) return new Response("not-json", { status: 200 });
        return Response.json(options.oauthJson ?? { access_token: "offline-access", expires_in: 3600 });
      }
      calls.push({ url, request, at: now });
      const step = steps[calls.length - 1] ?? steps.at(-1) ?? { status: 200 };
      if (step.elapsed) now += step.elapsed;
      if (step.throws) throw new Error("FCM network disconnected");
      const response = new Response(step.text ?? JSON.stringify(step.json ?? {}), {
        status: step.status, headers: step.headers,
      });
      return response;
    },
  };
  runInNewContext(source, ctx, { filename: "pushDelivery.ts" });
  return {
    send: (token = "device-token") => ctx.api.sendFcmPush(token, "Trafic A1", "Perturbation", {
      type: "disruption", disruption_id: "alert-a1",
    }, sb, 2),
    calls, sleeps, deleted, timeouts, logs,
    oauthCalls: () => oauthCalls,
    elapsed: () => now - Date.parse("2026-09-11T12:00:00Z"),
  };
}

test("successful pushes retain payload and reuse the OAuth token", async () => {
  const h = setup();
  assert.equal(await h.send(), true);
  assert.equal(await h.send("second-device"), true);
  assert.equal(h.oauthCalls(), 1);
  const { message } = JSON.parse(h.calls[0].request.body);
  assert.equal(message.token, "device-token");
  assert.equal(message.data.disruption_id, "alert-a1");
  assert.equal(message.data.title, "Trafic A1");
  assert.equal(message.android.notification.notification_count, 2);
  assert.equal(message.android.collapse_key, "disruption:alert-a1");
  assert.deepEqual(h.deleted, []);
});

test("parallel devices share the same in-flight OAuth refresh", async () => {
  const h = setup();
  assert.deepEqual(await Promise.all([h.send("one"), h.send("two"), h.send("three")]), [true, true, true]);
  assert.equal(h.oauthCalls(), 1);
  assert.equal(h.calls.length, 3);
});

for (const [name, response] of [
  ["invalid payload", { status: 400, json: { error: { status: "INVALID_ARGUMENT", message: "Invalid data", details: [{ "@type": "type.googleapis.com/google.rpc.BadRequest", fieldViolations: [{ field: "message.data[0].value" }] }] } } }],
  ["FCM invalid argument unrelated to registration", fcmError(400, "INVALID_ARGUMENT", "Message too big")],
  ["generic project NOT_FOUND", { status: 404, json: { error: { status: "NOT_FOUND", message: "Project does not exist" } } }],
  ["plain-text UNREGISTERED", { status: 404, text: "UNREGISTERED INVALID_ARGUMENT NOT_FOUND" }],
  ["wrong structured error type", fcmError(404, "UNREGISTERED", "Not found", "some.other.Error")],
  ["malformed JSON", { status: 400, text: "{UNREGISTERED" }],
  ["auth failure", fcmError(401, "THIRD_PARTY_AUTH_ERROR")],
]) {
  test(`${name} never deletes a token or retries a permanent failure`, async () => {
    const h = setup([response]);
    assert.equal(await h.send(), false);
    assert.equal(h.calls.length, 1);
    assert.deepEqual(h.deleted, []);
    assert.deepEqual(h.sleeps, []);
  });
}

for (const [name, response] of [
  ["verified UNREGISTERED", fcmError(404, "UNREGISTERED")],
  ["explicit invalid registration", fcmError(400, "INVALID_ARGUMENT", "The registration token is not a valid FCM registration token")],
]) {
  test(`${name} deletes only the failing token`, async () => {
    const h = setup([response]);
    assert.equal(await h.send(), false);
    assert.deepEqual(h.deleted, ["device-token"]);
    assert.equal(h.calls.length, 1);
  });
}

test("invalid-token cleanup rejection remains a local false result", async () => {
  const h = setup([fcmError(404, "UNREGISTERED")], { cleanupThrows: true });
  assert.equal(await h.send(), false);
  assert.equal(h.calls.length, 1);
});

test("transient network error retries and succeeds without deleting token", async () => {
  const h = setup([{ throws: true }, { status: 200 }]);
  assert.equal(await h.send(), true);
  assert.deepEqual(h.sleeps, [1000]);
  assert.deepEqual(h.deleted, []);
});

for (const [name, headers, expectedWait] of [
  ["numeric Retry-After", { "Retry-After": "2" }, 2000],
  ["HTTP-date Retry-After", { "Retry-After": "Fri, 11 Sep 2026 12:00:03 GMT" }, 3000],
]) {
  test(`503 honors ${name}`, async () => {
    const h = setup([{ status: 503, headers }, { status: 200 }]);
    assert.equal(await h.send(), true);
    assert.deepEqual(h.sleeps, [expectedWait]);
  });
}

for (const [name, step] of [
  ["429 without Retry-After", { status: 429 }],
  ["429 with too-short Retry-After", { status: 429, headers: { "Retry-After": "0" } }],
  ["503 with a long Retry-After", { status: 503, headers: { "Retry-After": "60" } }],
]) {
  test(`${name} returns false instead of retrying before provider permits`, async () => {
    const h = setup([step]);
    assert.equal(await h.send(), false);
    assert.equal(h.calls.length, 1);
    assert.deepEqual(h.sleeps, []);
    assert.deepEqual(h.deleted, []);
  });
}

test("500 retries are limited to three attempts with exponential backoff", async () => {
  const h = setup([{ status: 500 }]);
  assert.equal(await h.send(), false);
  assert.equal(h.calls.length, 3);
  assert.deepEqual(h.sleeps, [1000, 2000]);
  assert.deepEqual(h.deleted, []);
});

test("network failures stop when the next delay would exceed the send budget", async () => {
  const h = setup([{ throws: true, elapsed: 3000 }]);
  assert.equal(await h.send(), false);
  assert.equal(h.calls.length, 2);
  assert.equal(h.elapsed(), 7000);
  assert.deepEqual(h.sleeps, [1000]);
  assert.deepEqual(h.deleted, []);
});

test("late attempts use only the remaining request timeout", async () => {
  const h = setup([{ status: 500, elapsed: 3000 }, { status: 500, elapsed: 1000 }, { status: 200 }]);
  assert.equal(await h.send(), true);
  assert.equal(h.calls.length, 3);
  assert.equal(h.calls[2].request.signal.timeoutMs, 1000);
});

for (const [name, options] of [
  ["OAuth network failure", { oauthThrows: true }],
  ["JWT signing failure", { signingError: true }],
  ["malformed OAuth JSON", { oauthMalformed: true }],
  ["missing OAuth token", { oauthJson: { expires_in: 3600 } }],
  ["missing configuration", { unconfigured: true }],
]) {
  test(`${name} resolves false without attempting FCM`, async () => {
    const h = setup([], options);
    assert.equal(await h.send(), false);
    assert.equal(h.calls.length, 0);
    assert.deepEqual(h.deleted, []);
  });
}

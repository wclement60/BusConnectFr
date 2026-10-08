import { encode as base64url } from "https://deno.land/std@0.177.0/encoding/base64url.ts";
import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";

type ServiceAccount = {
  client_email: string;
  private_key: string;
  project_id: string;
};

const FCM_SCOPE = "https://www.googleapis.com/auth/firebase.messaging";
const FCM_MAX_ATTEMPTS = 3;
const FCM_SEND_BUDGET_MS = 8_000;
const FCM_REQUEST_TIMEOUT_MS = 3_000;

let cachedAccessToken: { token: string; expiresAt: number } | null = null;
let pendingAccessToken: Promise<string | null> | null = null;

function parseServiceAccount(): ServiceAccount | null {
  const raw = Deno.env.get("FCM_SERVICE_ACCOUNT_JSON");
  if (!raw) return null;
  try {
    return JSON.parse(raw) as ServiceAccount;
  } catch {
    console.error("FCM_SERVICE_ACCOUNT_JSON invalid JSON");
    return null;
  }
}

function pemToArrayBuffer(pem: string): ArrayBuffer {
  const body = pem.replace(/-----[^-]+-----/g, "").replace(/\s/g, "");
  const bytes = Uint8Array.from(atob(body), (c) => c.charCodeAt(0));
  return bytes.buffer;
}

async function signJwt(
  payload: Record<string, unknown>,
  privateKeyPem: string
): Promise<string> {
  const header = { alg: "RS256", typ: "JWT" };
  const enc = new TextEncoder();
  const unsigned =
    base64url(enc.encode(JSON.stringify(header))) +
    "." +
    base64url(enc.encode(JSON.stringify(payload)));

  const cryptoKey = await crypto.subtle.importKey(
    "pkcs8",
    pemToArrayBuffer(privateKeyPem),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["sign"]
  );

  const signature = await crypto.subtle.sign(
    { name: "RSASSA-PKCS1-v1_5" },
    cryptoKey,
    enc.encode(unsigned)
  );

  return unsigned + "." + base64url(new Uint8Array(signature));
}

export async function getFcmAccessToken(): Promise<string | null> {
  // Concurrent devices share one OAuth refresh instead of starting one per device.
  if (!pendingAccessToken) {
    pendingAccessToken = loadFcmAccessToken().catch((error) => {
      // A signing, OAuth or network failure must not reject the whole device batch.
      console.error("FCM OAuth failed:", error);
      return null;
    }).finally(() => {
      pendingAccessToken = null;
    });
  }
  return pendingAccessToken;
}

async function loadFcmAccessToken(): Promise<string | null> {
  const sa = parseServiceAccount();
  if (!sa) return null;

  const now = Math.floor(Date.now() / 1000);
  if (cachedAccessToken && cachedAccessToken.expiresAt > now + 60) {
    return cachedAccessToken.token;
  }

  const assertion = await signJwt(
    {
      iss: sa.client_email,
      scope: FCM_SCOPE,
      aud: "https://oauth2.googleapis.com/token",
      iat: now,
      exp: now + 3600,
    },
    sa.private_key
  );

  const res = await fetch("https://oauth2.googleapis.com/token", {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
      assertion,
    }),
    signal: AbortSignal.timeout(FCM_REQUEST_TIMEOUT_MS),
  });

  if (!res.ok) {
    console.error("FCM OAuth error:", await res.text());
    return null;
  }

  const json = await res.json();
  if (
    typeof json.access_token !== "string" || !json.access_token ||
    typeof json.expires_in !== "number" || !Number.isFinite(json.expires_in) ||
    json.expires_in <= 0
  ) {
    console.error("FCM OAuth returned an invalid access token response");
    return null;
  }
  cachedAccessToken = {
    token: json.access_token as string,
    expiresAt: now + (json.expires_in as number),
  };
  return cachedAccessToken.token;
}

function buildFcmNotificationTag(data: Record<string, string>): string {
  const type = data.type ?? "default";
  const id =
    data.notification_id ??
    data.disruption_id ??
    data.alert_id ??
    data.banner_alert_id ??
    data.trip_id ??
    data.ticket_id ??
    data.route_id ??
    "";
  return id ? `${type}:${id}` : type;
}

function buildFcmCollapseKey(data: Record<string, string>): string {
  // Une clé par alerte (pas par type) pour ne pas écraser
  // plusieurs infos trafic distinctes en une seule notif Android.
  const id =
    data.notification_id ??
    data.disruption_id ??
    data.alert_id ??
    data.banner_alert_id ??
    data.trip_id ??
    data.ticket_id ??
    "";
  if (id) return `${data.type ?? "default"}:${id}`.slice(0, 100);
  return data.type ?? "default";
}

function isInvalidFcmRegistration(status: number, responseBody: string): boolean {
  try {
    const error = JSON.parse(responseBody)?.error;
    if (!Array.isArray(error?.details)) return false;
    return error.details.some((detail: Record<string, unknown> | null) => {
      if (detail?.["@type"] !==
        "type.googleapis.com/google.firebase.fcm.v1.FcmError") return false;
      if (status === 404 && detail.errorCode === "UNREGISTERED") return true;
      // INVALID_ARGUMENT also covers invalid data, payload size, TTL, etc.
      // Only Firebase's explicit invalid-registration response proves the token is bad.
      return status === 400 && detail.errorCode === "INVALID_ARGUMENT" &&
        error.message === "The registration token is not a valid FCM registration token";
    });
  } catch {
    return false;
  }
}

function fcmRetryDelayMs(
  status: number | undefined,
  retryAfter: string | null,
  attempt: number
): number {
  let serverDelay = 0;
  if (retryAfter) {
    const seconds = Number(retryAfter);
    if (Number.isFinite(seconds) && seconds >= 0) {
      serverDelay = seconds * 1_000;
    } else {
      const retryAt = Date.parse(retryAfter);
      if (Number.isFinite(retryAt)) serverDelay = Math.max(0, retryAt - Date.now());
    }
  }
  // FCM quota errors require at least one minute: leave longer retries to the caller.
  const minimum = status === 429 ? 60_000 : 1_000;
  return Math.max(serverDelay, minimum * 2 ** (attempt - 1)) + Math.floor(Math.random() * 250);
}

// Short-lived transit estimates must not remain queued on an offline phone.
// Other notification families keep their existing provider delivery policy.
export function transitPushExpiration(data: Record<string, string>, now = Math.floor(Date.now() / 1000)): number | null {
  if (data.type !== "bus_approaching" && data.type !== "trip_live_started") return null;
  const requested = Number(data.expires_at);
  return Number.isFinite(requested) && requested > 0
    ? Math.min(Math.floor(requested), now + 120)
    : now + 120;
}

export async function sendFcmPush(
  deviceToken: string,
  title: string,
  body: string,
  data: Record<string, string>,
  supabase: SupabaseClient,
  badge = 1
): Promise<boolean> {
  const expiration = transitPushExpiration(data);
  if (expiration !== null && expiration <= Math.floor(Date.now() / 1000)) return false;
  const deadline = Date.now() + FCM_SEND_BUDGET_MS;
  const sa = parseServiceAccount();
  const accessToken = await getFcmAccessToken();
  if (!sa || !accessToken) {
    console.error("FCM not configured (FCM_SERVICE_ACCOUNT_JSON missing?)");
    return false;
  }

  const url = `https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`;
  const request = {
    method: "POST",
    headers: {
      Authorization: `Bearer ${accessToken}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      message: {
        token: deviceToken,
        notification: { title, body },
        // title/body aussi dans data : au tap Android (app fermée),
        // `notification` peut être vide et on n'aurait plus que data.
        data: {
          ...data,
          title,
          body,
        },
        android: {
          priority: "HIGH",
          ...(expiration === null ? {} : { ttl: `${Math.max(0, expiration - Math.floor(Date.now() / 1000))}s` }),
          collapse_key: buildFcmCollapseKey(data),
          notification: {
            channel_id: "busconnect_default",
            notification_count: badge,
            tag: buildFcmNotificationTag(data),
          },
        },
      },
    }),
  };

  for (let attempt = 1; attempt <= FCM_MAX_ATTEMPTS; attempt++) {
    if (expiration !== null && expiration <= Math.floor(Date.now() / 1000)) return false;
    const remaining = deadline - Date.now();
    if (remaining <= 0) return false;
    let status: number | undefined;
    let retryAfter: string | null = null;
    try {
      const res = await fetch(url, {
        ...request,
        signal: AbortSignal.timeout(Math.min(FCM_REQUEST_TIMEOUT_MS, remaining)),
      });
      if (res.ok) return true;

      status = res.status;
      retryAfter = res.headers.get("Retry-After");
      const err = await res.text();
      console.error(`FCM HTTP ${status} for token ${deviceToken.slice(0, 8)}…: ${err.slice(0, 500)}`);

      if (isInvalidFcmRegistration(status, err)) {
        try {
          const { error } = await supabase.from("device_tokens").delete().eq("token", deviceToken);
          if (error) console.error("FCM invalid token cleanup failed:", error);
        } catch (error) {
          console.error("FCM invalid token cleanup failed:", error);
        }
        return false;
      }
      if (status !== 429 && status < 500) return false;
    } catch (error) {
      console.error(`FCM request failed (try ${attempt}/${FCM_MAX_ATTEMPTS}):`, error);
    }

    if (attempt === FCM_MAX_ATTEMPTS) return false;
    const delay = fcmRetryDelayMs(status, retryAfter, attempt);
    if (Date.now() + delay >= deadline) return false;
    await sleep(delay);
  }

  return false;
}

export type ApnsSendResult = {
  ok: boolean;
  host?: "production" | "sandbox";
  error?: string;
};

const APNS_HOSTS_ORDERED = [
  "https://api.push.apple.com",
  "https://api.sandbox.push.apple.com",
] as const;

const APNS_MAX_ATTEMPTS = 3;

function sleep(ms: number): Promise<void> {
  return new Promise((r) => setTimeout(r, ms));
}

function buildApnsCollapseId(data: Record<string, string>): string | undefined {
  const id =
    data.notification_id ??
    data.disruption_id ??
    data.alert_id ??
    data.banner_alert_id ??
    data.trip_id ??
    data.ticket_id ??
    data.route_id ??
    "";
  if (!id) return data.type ? data.type.slice(0, 64) : undefined;
  return `${data.type ?? "push"}:${id}`.slice(0, 64);
}

const APNS_JWT_REFRESH_SECONDS = 45 * 60;
let pendingApnsJwt: Promise<string> | null = null;

/** Share refreshes within an isolate; the database CAS coordinates all senders. */
export async function getApnsJwt(supabase: SupabaseClient): Promise<string> {
  if (!pendingApnsJwt) {
    pendingApnsJwt = loadApnsJwt(supabase).finally(() => { pendingApnsJwt = null; });
  }
  return pendingApnsJwt;
}

async function loadApnsJwt(supabase: SupabaseClient): Promise<string> {
  const keyId = Deno.env.get("APNS_KEY_ID");
  const teamId = Deno.env.get("APNS_TEAM_ID");
  const privateKey = Deno.env.get("APNS_PRIVATE_KEY");
  if (!keyId || !teamId || !privateKey) {
    throw new Error("APNs env missing (APNS_KEY_ID / APNS_TEAM_ID / APNS_PRIVATE_KEY)");
  }

  for (let attempt = 0; attempt < 3; attempt++) {
    const now = Math.floor(Date.now() / 1000);
    const { data: row, error: readError } = await supabase
      .from("apns_jwt_cache")
      .select("jwt, window_start")
      .eq("id", 1)
      .maybeSingle();
    if (readError) throw new Error(`APNs JWT cache read failed: ${readError.message}`);

    const age = row ? now - Number(row.window_start) : Infinity;
    if (row?.jwt && Number.isFinite(age) && age >= -60 && age < APNS_JWT_REFRESH_SECONDS) {
      return row.jwt as string;
    }

    // iat is the real issue time, not a fixed clock bucket. Apple accepts a
    // token for one hour and forbids rotating it more often than every 20 min.
    const header = { alg: "ES256", kid: keyId };
    const payload = { iss: teamId, iat: now };
    const enc = new TextEncoder();
    const toSign = base64url(enc.encode(JSON.stringify(header))) + "." +
      base64url(enc.encode(JSON.stringify(payload)));
    const pemBody = privateKey.replace(/-----[^-]+-----/g, "").replace(/\s/g, "");
    const keyData = Uint8Array.from(atob(pemBody), (c) => c.charCodeAt(0));
    const cryptoKey = await crypto.subtle.importKey(
      "pkcs8", keyData.buffer, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]
    );
    const sig = await crypto.subtle.sign(
      { name: "ECDSA", hash: "SHA-256" }, cryptoKey, enc.encode(toSign)
    );
    const candidate = toSign + "." + base64url(new Uint8Array(sig));
    const value = { id: 1, jwt: candidate, window_start: now };

    let publication;
    if (row) {
      // Match both fields: a concurrent sender may have published a different
      // ES256 signature with the same issue time. Never overwrite that winner.
      let update = supabase.from("apns_jwt_cache").update(value).eq("id", 1);
      update = row.window_start == null ? update.is("window_start", null) : update.eq("window_start", row.window_start);
      update = row.jwt == null ? update.is("jwt", null) : update.eq("jwt", row.jwt);
      publication = await update.select("jwt").maybeSingle();
    } else {
      publication = await supabase.from("apns_jwt_cache")
        .upsert(value, { onConflict: "id", ignoreDuplicates: true })
        .select("jwt").maybeSingle();
    }
    if (publication.error) throw new Error(`APNs JWT cache publish failed: ${publication.error.message}`);
    if (publication.data?.jwt) return publication.data.jwt as string;
    // Another isolate won. Read its persisted token on the next iteration;
    // the unused local candidate must never be sent to Apple.
  }
  throw new Error("APNs JWT cache publication could not converge");
}

/**
 * Envoi APNs HTTP/2 unifié (prod puis sandbox).
 * - `content-available: 1` réveille l'app pour sync inbox (sans `mutable-content`
 *   pour ne pas passer par le NSE OneSignal).
 * - Token supprimé seulement si les DEUX hôtes refusent (BadDeviceToken / Unregistered).
 */
export async function sendApnsPush(
  deviceToken: string,
  title: string,
  body: string,
  data: Record<string, string>,
  supabase: SupabaseClient,
  badge = 1
): Promise<ApnsSendResult> {
  const expiration = transitPushExpiration(data);
  if (expiration !== null && expiration <= Math.floor(Date.now() / 1000)) return { ok: false, error: "Transit estimate expired" };
  const bundleId = Deno.env.get("APNS_BUNDLE_ID");
  if (!bundleId) {
    console.error("APNS_BUNDLE_ID missing");
    return { ok: false, error: "APNS_BUNDLE_ID missing" };
  }

  let jwt: string;
  try {
    jwt = await getApnsJwt(supabase);
  } catch (e) {
    console.error("APNs JWT error:", e);
    return { ok: false, error: `jwt: ${e}` };
  }

  // Pas de mutable-content : le NSE OneSignal ne doit pas toucher nos push directs.
  const payload = {
    aps: {
      alert: { title, body },
      sound: "default",
      badge,
      "content-available": 1,
    },
    ...data,
  };

  const collapseId = buildApnsCollapseId(data);
  let lastErr = "";
  let invalidHostCount = 0;

  for (const host of APNS_HOSTS_ORDERED) {
    const url = `${host}/3/device/${deviceToken}`;
    let hostInvalid = false;
    const hostLabel = host.includes("sandbox") ? "sandbox" : "production";

    for (let attempt = 1; attempt <= APNS_MAX_ATTEMPTS; attempt++) {
      if (expiration !== null && expiration <= Math.floor(Date.now() / 1000)) return { ok: false, error: "Transit estimate expired" };
      try {
        const headers: Record<string, string> = {
          authorization: `bearer ${jwt}`,
          "apns-topic": bundleId,
          "apns-push-type": "alert",
          "apns-priority": "10",
          "content-type": "application/json",
        };
        if (collapseId) headers["apns-collapse-id"] = collapseId;
        if (expiration !== null) headers["apns-expiration"] = String(expiration);

        const res = await fetch(url, {
          method: "POST",
          headers,
          body: JSON.stringify(payload),
          ...(expiration === null ? {} : {
            signal: AbortSignal.timeout(Math.min(8_000, Math.max(1, expiration * 1000 - Date.now()))),
          }),
        });
        if (res.ok) return { ok: true, host: hostLabel };

        const status = res.status;
        const err = await res.text();
        lastErr = `HTTP ${status} ${err}`.slice(0, 200);

        if (status === 429 && /TooManyProviderTokenUpdates/i.test(err)) {
          // Refreshing again or switching environments cannot clear the
          // connection's provider-token limit. Preserve the host and token.
          return { ok: false, host: hostLabel, error: lastErr };
        }

        if (/BadDeviceToken|Unregistered/i.test(err)) {
          hostInvalid = true;
          break;
        }

        if (status === 429 || status >= 500) {
          console.error(
            `APNs [${hostLabel}] transient ${status} (try ${attempt}/${APNS_MAX_ATTEMPTS})`
          );
          if (attempt < APNS_MAX_ATTEMPTS) await sleep(300 * attempt);
          continue;
        }

        console.error(`APNs [${hostLabel}] error for ${deviceToken.slice(0, 8)}…: ${lastErr}`);
        return { ok: false, host: hostLabel, error: lastErr };
      } catch (e) {
        lastErr = `fetch error: ${e}`.slice(0, 200);
        console.error(
          `APNs [${hostLabel}] ${lastErr} (try ${attempt}/${APNS_MAX_ATTEMPTS})`
        );
        if (attempt < APNS_MAX_ATTEMPTS) await sleep(300 * attempt);
      }
    }

    if (hostInvalid) {
      invalidHostCount++;
    } else {
      // Sandbox fallback is only meaningful after a device-token rejection.
      return { ok: false, host: hostLabel, error: lastErr || "host_failed" };
    }
  }

  if (invalidHostCount === APNS_HOSTS_ORDERED.length) {
    await supabase.from("device_tokens").delete().eq("token", deviceToken);
    console.log(`🗑️ Token invalide supprimé: ${deviceToken.slice(0, 8)}…`);
  }

  return { ok: false, error: lastErr || "all_hosts_failed" };
}

export async function sendPushToDevice(
  deviceToken: string,
  platform: string,
  title: string,
  body: string,
  data: Record<string, string>,
  supabase: SupabaseClient,
  badge = 1
): Promise<boolean> {
  if (platform === "android") {
    return sendFcmPush(deviceToken, title, body, data, supabase, badge);
  }
  const result = await sendApnsPush(
    deviceToken,
    title,
    body,
    data,
    supabase,
    badge
  );
  return result.ok;
}

export type DeviceTokenTarget = {
  token: string;
  platform: string;
};

export type DeviceTokenRow = {
  id?: string | number;
  token: string;
  user_id?: string;
  device_id?: string | null;
  updated_at?: string | null;
  platform?: string | null;
};

/** Fetch every registered device, including accounts with many legacy rows.
 * Chunking user IDs limits the query URL; paging is separately required for
 * PostgREST's response row limit. Failures must not look like missing devices.
 */
export async function fetchDeviceTokensForUsers(
  supabase: SupabaseClient,
  userIds: string[]
): Promise<DeviceTokenRow[]> {
  const ids = [...new Set(userIds.filter(Boolean))];
  const rows: DeviceTokenRow[] = [];
  const USER_CHUNK = 200;
  const PAGE_SIZE = 1000;
  for (let start = 0; start < ids.length; start += USER_CHUNK) {
    const userChunk = ids.slice(start, start + USER_CHUNK);
    let afterId: string | number | undefined;
    while (true) {
      let query = supabase
        .from("device_tokens")
        .select("id, token, user_id, device_id, updated_at, platform")
        .in("user_id", userChunk)
        .in("platform", ["ios", "android"])
        .order("id", { ascending: true })
        .range(0, PAGE_SIZE - 1);
      if (afterId !== undefined) query = query.gt("id", afterId);
      const { data, error } = await query;
      if (error) throw new Error(`device_tokens fetch failed: ${error.message}`);
      const page = (data ?? []) as DeviceTokenRow[];
      if (page.length === 0) break;
      rows.push(...page);
      // Cursor pagination tolerates deletions/refreshes during the scan, and
      // does not assume the project's max_rows setting equals PAGE_SIZE.
      const nextId = page[page.length - 1].id;
      if (nextId === undefined || nextId === afterId) {
        throw new Error("device_tokens fetch returned an invalid pagination cursor");
      }
      afterId = nextId;
    }
  }
  return rows;
}

/** APNs returns opaque bytes: accept non-empty hex without a fixed byte length. */
export function isValidIosApnsToken(token: string): boolean {
  return /^[0-9a-fA-F]+$/.test(token) && token.length % 2 === 0;
}

/** Un même token FCM/APNs ne doit recevoir qu'un push par envoi (device_id instables côté RN). */
export function dedupeTargetsByToken(
  targets: DeviceTokenTarget[]
): DeviceTokenTarget[] {
  const latest = new Map<string, DeviceTokenTarget>();
  for (const target of targets) {
    if (!target?.token) continue;
    latest.set(`${target.platform}:${target.token}`, target);
  }
  return [...latest.values()];
}

export function dedupeTokenTargets(rows: DeviceTokenRow[]): DeviceTokenTarget[] {
  const latestByDevice = new Map<string, DeviceTokenRow>();
  const noDevice = new Map<string, DeviceTokenRow>();

  for (const row of rows) {
    if (!row?.token) continue;
    const deviceId = row.device_id ?? null;
    if (!deviceId) {
      const cur = noDevice.get(row.token);
      const rowTime = row.updated_at ? Date.parse(row.updated_at) : 0;
      const curTime = cur?.updated_at ? Date.parse(cur.updated_at) : 0;
      if (!cur || rowTime >= curTime) noDevice.set(row.token, row);
      continue;
    }
    const current = latestByDevice.get(deviceId);
    const rowTime = row.updated_at ? Date.parse(row.updated_at) : 0;
    const curTime = current?.updated_at ? Date.parse(current.updated_at) : 0;
    if (!current || rowTime >= curTime) {
      latestByDevice.set(deviceId, row);
    }
  }

  const targets: DeviceTokenTarget[] = [];
  // updated_at sert à choisir le token courant, pas à expirer un appareil.
  // Seul un refus définitif du fournisseur invalide un token enregistré.
  for (const row of latestByDevice.values()) {
    targets.push({
      token: row.token,
      platform: row.platform ?? "ios",
    });
  }
  for (const row of noDevice.values()) {
    targets.push({
      token: row.token,
      platform: row.platform ?? "ios",
    });
  }
  return dedupeTargetsByToken(targets);
}

/** @deprecated Use dedupeTokensByUserDevice; notifications target every device. */
export function pickLatestTokenPerUser(
  rows: DeviceTokenRow[]
): Map<string, DeviceTokenTarget[]> {
  return dedupeTokensByUserDevice(rows.filter((row) => {
    if (!row?.token || !row.user_id) return false;
    return (row.platform ?? "ios").toLowerCase() !== "ios" ||
      isValidIosApnsToken(row.token);
  }));
}

export function dedupeTokensByUserDevice(
  rows: DeviceTokenRow[]
): Map<string, DeviceTokenTarget[]> {
  const latest = new Map<string, Map<string, DeviceTokenRow>>();
  for (const row of rows) {
    if (!row?.token || !row.user_id) continue;
    const key = row.device_id ? `d:${row.device_id}` : `t:${row.token}`;
    let perDevice = latest.get(row.user_id);
    if (!perDevice) {
      perDevice = new Map<string, DeviceTokenRow>();
      latest.set(row.user_id, perDevice);
    }
    const current = perDevice.get(key);
    const rowTime = row.updated_at ? Date.parse(row.updated_at) : 0;
    const curTime = current?.updated_at ? Date.parse(current.updated_at) : 0;
    if (!current || rowTime >= curTime) perDevice.set(key, row);
  }

  const result = new Map<string, DeviceTokenTarget[]>();
  for (const [userId, perDevice] of latest.entries()) {
    const targets: DeviceTokenTarget[] = [];
    for (const row of perDevice.values()) {
      targets.push({
        token: row.token,
        platform: row.platform ?? "ios",
      });
    }
    if (targets.length > 0) {
      result.set(userId, dedupeTargetsByToken(targets));
    }
  }
  return result;
}

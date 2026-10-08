import { encode as base64url } from "https://deno.land/std@0.177.0/encoding/base64url.ts";
import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";

type ServiceAccount = {
  client_email: string;
  private_key: string;
  project_id: string;
};

const FCM_SCOPE = "https://www.googleapis.com/auth/firebase.messaging";

let cachedAccessToken: { token: string; expiresAt: number } | null = null;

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
  });

  if (!res.ok) {
    console.error("FCM OAuth error:", await res.text());
    return null;
  }

  const json = await res.json();
  cachedAccessToken = {
    token: json.access_token as string,
    expiresAt: now + (json.expires_in as number),
  };
  return cachedAccessToken.token;
}

function buildFcmNotificationTag(data: Record<string, string>): string {
  const type = data.type ?? "default";
  const id =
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
    data.disruption_id ??
    data.alert_id ??
    data.banner_alert_id ??
    data.trip_id ??
    data.ticket_id ??
    "";
  if (id) return `${data.type ?? "default"}:${id}`.slice(0, 100);
  return data.type ?? "default";
}

export async function sendFcmPush(
  deviceToken: string,
  title: string,
  body: string,
  data: Record<string, string>,
  supabase: SupabaseClient,
  badge = 1
): Promise<boolean> {
  const sa = parseServiceAccount();
  const accessToken = await getFcmAccessToken();
  if (!sa || !accessToken) {
    console.error("FCM not configured (FCM_SERVICE_ACCOUNT_JSON missing?)");
    return false;
  }

  const res = await fetch(
    `https://fcm.googleapis.com/v1/projects/${sa.project_id}/messages:send`,
    {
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
            collapse_key: buildFcmCollapseKey(data),
            notification: {
              channel_id: "busconnect_default",
              notification_count: badge,
              tag: buildFcmNotificationTag(data),
            },
          },
        },
      }),
    }
  );

  if (res.ok) return true;

  const err = await res.text();
  console.error(`FCM error for token ${deviceToken.slice(0, 8)}…: ${err}`);

  if (
    err.includes("NOT_FOUND") ||
    err.includes("UNREGISTERED") ||
    err.includes("INVALID_ARGUMENT")
  ) {
    await supabase.from("device_tokens").delete().eq("token", deviceToken);
    console.log(`🗑️ FCM token invalide supprimé: ${deviceToken.slice(0, 8)}…`);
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

/** JWT APNs (ES256) caché 20 min dans `apns_jwt_cache` pour éviter TooManyProviderTokenUpdates. */
export async function getApnsJwt(supabase: SupabaseClient): Promise<string> {
  const keyId = Deno.env.get("APNS_KEY_ID");
  const teamId = Deno.env.get("APNS_TEAM_ID");
  const privateKey = Deno.env.get("APNS_PRIVATE_KEY");
  if (!keyId || !teamId || !privateKey) {
    throw new Error("APNs env missing (APNS_KEY_ID / APNS_TEAM_ID / APNS_PRIVATE_KEY)");
  }

  const now = Math.floor(Date.now() / 1000);
  const windowStart = Math.floor(now / (20 * 60)) * (20 * 60);

  const { data: row } = await supabase
    .from("apns_jwt_cache")
    .select("jwt, window_start")
    .eq("id", 1)
    .single();

  if (row && row.window_start === windowStart && row.jwt) {
    return row.jwt as string;
  }

  const header = { alg: "ES256", kid: keyId };
  const payload = { iss: teamId, iat: windowStart };
  const enc = new TextEncoder();
  const toSign =
    base64url(enc.encode(JSON.stringify(header))) +
    "." +
    base64url(enc.encode(JSON.stringify(payload)));

  const pemBody = privateKey.replace(/-----[^-]+-----/g, "").replace(/\s/g, "");
  const keyData = Uint8Array.from(atob(pemBody), (c) => c.charCodeAt(0));
  const cryptoKey = await crypto.subtle.importKey(
    "pkcs8",
    keyData.buffer,
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"]
  );
  const sig = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    cryptoKey,
    enc.encode(toSign)
  );
  const token = toSign + "." + base64url(new Uint8Array(sig));
  await supabase
    .from("apns_jwt_cache")
    .upsert({ id: 1, jwt: token, window_start: windowStart });
  return token;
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
      try {
        const headers: Record<string, string> = {
          authorization: `bearer ${jwt}`,
          "apns-topic": bundleId,
          "apns-push-type": "alert",
          "apns-priority": "10",
          "content-type": "application/json",
        };
        if (collapseId) headers["apns-collapse-id"] = collapseId;

        const res = await fetch(url, {
          method: "POST",
          headers,
          body: JSON.stringify(payload),
        });
        if (res.ok) return { ok: true, host: hostLabel };

        const status = res.status;
        const err = await res.text();
        lastErr = `HTTP ${status} ${err}`.slice(0, 200);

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

    if (hostInvalid) invalidHostCount++;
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
  token: string;
  user_id?: string;
  device_id?: string | null;
  updated_at?: string | null;
  platform?: string | null;
};

export const STALE_DEVICE_DAYS = 60;

/** APNs device tokens are variable length (64 hex on device, 160 hex on simulator). */
export function isValidIosApnsToken(token: string): boolean {
  if (!/^[0-9a-fA-F]+$/.test(token)) return false;
  return token.length === 64 || token.length === 160;
}

export function isFresh(updatedAt?: string | null): boolean {
  if (!updatedAt) return true;
  const t = Date.parse(updatedAt);
  if (Number.isNaN(t)) return true;
  return Date.now() - t <= STALE_DEVICE_DAYS * 24 * 60 * 60 * 1000;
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
  for (const row of latestByDevice.values()) {
    if (isFresh(row.updated_at)) {
      targets.push({
        token: row.token,
        platform: row.platform ?? "ios",
      });
    }
  }
  for (const row of noDevice.values()) {
    if (isFresh(row.updated_at)) {
      targets.push({
        token: row.token,
        platform: row.platform ?? "ios",
      });
    }
  }
  return dedupeTargetsByToken(targets);
}

/** One push per user: prefer the active physical device over a stale simulator token. */
export function pickLatestTokenPerUser(
  rows: DeviceTokenRow[]
): Map<string, DeviceTokenTarget[]> {
  const byUser = new Map<string, DeviceTokenRow[]>();
  for (const row of rows) {
    if (!row?.token || !row.user_id) continue;
    const platform = (row.platform ?? "ios").toLowerCase();
    if (platform === "ios" && !isValidIosApnsToken(row.token)) continue;
    if (platform === "android" && !row.token) continue;
    if (!isFresh(row.updated_at)) continue;
    const list = byUser.get(row.user_id) ?? [];
    list.push(row);
    byUser.set(row.user_id, list);
  }

  const result = new Map<string, DeviceTokenTarget[]>();
  for (const [userId, userRows] of byUser.entries()) {
    const sorted = [...userRows].sort((a, b) => {
      const ta = a.updated_at ? Date.parse(a.updated_at) : 0;
      const tb = b.updated_at ? Date.parse(b.updated_at) : 0;
      return tb - ta;
    });
    let picked = sorted[0];
    const latestIos64 = sorted.find(
      (r) => (r.platform ?? "ios").toLowerCase() === "ios" && r.token.length === 64
    );
    // Simulateur = 160 hex ; ne pas le privilégier si un token appareil récent existe.
    if (
      picked &&
      (picked.platform ?? "ios").toLowerCase() === "ios" &&
      picked.token.length === 160 &&
      latestIos64
    ) {
      const age64 = Date.now() - (latestIos64.updated_at ? Date.parse(latestIos64.updated_at) : 0);
      if (age64 <= 7 * 24 * 60 * 60 * 1000) picked = latestIos64;
    }
    if (!picked) continue;
    result.set(userId, [{
      token: picked.token,
      platform: picked.platform ?? "ios",
    }]);
  }
  return result;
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
      if (isFresh(row.updated_at)) {
        targets.push({
          token: row.token,
          platform: row.platform ?? "ios",
        });
      }
    }
    if (targets.length > 0) {
      result.set(userId, dedupeTargetsByToken(targets));
    }
  }
  return result;
}

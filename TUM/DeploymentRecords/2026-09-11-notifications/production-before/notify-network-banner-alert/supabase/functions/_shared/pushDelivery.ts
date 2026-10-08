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
    data.alert_id ??
    data.banner_alert_id ??
    data.trip_id ??
    data.ticket_id ??
    data.route_id ??
    "";
  return id ? `${type}:${id}` : type;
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
          data,
          android: {
            priority: "HIGH",
            collapse_key: data.type ?? "default",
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

export async function sendPushToDevice(
  deviceToken: string,
  platform: string,
  title: string,
  body: string,
  data: Record<string, string>,
  supabase: SupabaseClient,
  sendApns: (
    token: string,
    title: string,
    body: string,
    data: Record<string, string>,
    supabase: SupabaseClient,
    badge: number
  ) => Promise<boolean>,
  badge = 1
): Promise<boolean> {
  if (platform === "android") {
    return sendFcmPush(deviceToken, title, body, data, supabase, badge);
  }
  return sendApns(deviceToken, title, body, data, supabase, badge);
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
export const TOKEN_USER_CHUNK = 40;

function chunkIds(items: string[], size: number): string[][] {
  const out: string[][] = [];
  for (let i = 0; i < items.length; i += size) out.push(items.slice(i, i + size));
  return out;
}

/** Tokens iOS/Android pour une liste d’users, par petits paquets (évite de n’envoyer qu’aux premiers). */
export async function fetchDeviceTokenRows(
  supabase: SupabaseClient,
  userIds: string[]
): Promise<DeviceTokenRow[]> {
  const unique = [...new Set(userIds.filter(Boolean))];
  if (unique.length === 0) return [];
  if (unique.length > TOKEN_USER_CHUNK) {
    const parts = await Promise.all(
      chunkIds(unique, TOKEN_USER_CHUNK).map((ids) =>
        fetchDeviceTokenRows(supabase, ids)
      )
    );
    return parts.flat();
  }

  const rows: DeviceTokenRow[] = [];
  let offset = 0;
  while (true) {
    const { data, error } = await supabase
      .from("device_tokens")
      .select("token, user_id, device_id, updated_at, platform")
      .in("user_id", unique)
      .in("platform", ["ios", "android"])
      .range(offset, offset + 999);
    if (error) {
      if (unique.length > 10) {
        const mid = Math.ceil(unique.length / 2);
        const [a, b] = await Promise.all([
          fetchDeviceTokenRows(supabase, unique.slice(0, mid)),
          fetchDeviceTokenRows(supabase, unique.slice(mid)),
        ]);
        return [...a, ...b];
      }
      console.error("device_tokens fetch error:", error.message);
      break;
    }
    const page = (data as DeviceTokenRow[]) || [];
    rows.push(...page);
    if (page.length < 1000) break;
    offset += 1000;
  }
  return rows;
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

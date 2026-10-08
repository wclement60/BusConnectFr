// Supabase Edge Function : notify-trip-delay
// Déclenchée par un Database Webhook sur INSERT ou UPDATE dans `delayed_trips`.
// Envoie une push + entrée inbox aux utilisateurs ayant la ligne en favori,
// uniquement si delay_minutes > 10 (INSERT direct ou franchissement du seuil en UPDATE).
//
// Variables d'environnement (identiques à notify-trip-cancellation) :
//   SUPABASE_URL, SB_SERVICE_KEY, APNS_KEY_ID, APNS_TEAM_ID, APNS_PRIVATE_KEY,
//   APNS_BUNDLE_ID

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { encode as base64url } from "https://deno.land/std@0.177.0/encoding/base64url.ts";
import { resolveNetworkDisplayName } from "../_shared/networkDisplayName.ts";
import {
  dedupeTokensByUserDevice,
  fetchDeviceTokenRows,
  sendFcmPush,
  type DeviceTokenRow,
} from "../_shared/pushDelivery.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_KEY = Deno.env.get("SB_SERVICE_KEY")!;
const APNS_KEY_ID = Deno.env.get("APNS_KEY_ID")!;
const APNS_TEAM_ID = Deno.env.get("APNS_TEAM_ID")!;
const APNS_PRIVATE_KEY = Deno.env.get("APNS_PRIVATE_KEY")!;
const APNS_BUNDLE_ID = Deno.env.get("APNS_BUNDLE_ID")!;
const DELAY_THRESHOLD_MINUTES = 10;

const APNS_HOSTS_ORDERED = [
  "https://api.push.apple.com",
  "https://api.sandbox.push.apple.com",
];

// ─── JWT APNs ────────────────────────────────────────────────────────────────

let memoryJwt: { jwt: string; windowStart: number } | null = null;

async function getApnsJwt(supabase: ReturnType<typeof createClient>): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  const windowStart = Math.floor(now / (20 * 60)) * (20 * 60);

  if (memoryJwt && memoryJwt.windowStart === windowStart) {
    return memoryJwt.jwt;
  }

  const { data: row } = await supabase
    .from("apns_jwt_cache")
    .select("jwt, window_start")
    .eq("id", 1)
    .single();

  if (row && row.window_start === windowStart && row.jwt) {
    memoryJwt = { jwt: row.jwt, windowStart };
    return row.jwt;
  }

  const iat = windowStart;
  const header = { alg: "ES256", kid: APNS_KEY_ID };
  const payload = { iss: APNS_TEAM_ID, iat };

  const enc = new TextEncoder();
  const toSign =
    base64url(enc.encode(JSON.stringify(header))) +
    "." +
    base64url(enc.encode(JSON.stringify(payload)));

  const pemBody = APNS_PRIVATE_KEY.replace(/-----[^-]+-----/g, "").replace(
    /\s/g,
    ""
  );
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

  memoryJwt = { jwt: token, windowStart };
  return token;
}

// ─── Envoi APNs ──────────────────────────────────────────────────────────────

async function sendPush(
  deviceToken: string,
  platform: string,
  title: string,
  body: string,
  data: Record<string, string>,
  supabase: ReturnType<typeof createClient>,
  badge: number = 1
) {
  if (platform === "android") {
    return sendFcmPush(deviceToken, title, body, data, supabase, badge);
  }

  const jwt = await getApnsJwt(supabase);

  const payload = {
    aps: {
      alert: { title, body },
      sound: "default",
      badge,
      "mutable-content": 1,
    },
    ...data,
  };

  let tokenIsInvalid = false;

  for (const host of APNS_HOSTS_ORDERED) {
    const url = `${host}/3/device/${deviceToken}`;
    try {
      const res = await fetch(url, {
        method: "POST",
        headers: {
          authorization: `bearer ${jwt}`,
          "apns-topic": APNS_BUNDLE_ID,
          "apns-push-type": "alert",
          "apns-priority": "10",
          "content-type": "application/json",
        },
        body: JSON.stringify(payload),
      });
      if (res.ok) return true;
      const err = await res.text();
      if (err.includes("BadDeviceToken") || err.includes("Unregistered")) {
        tokenIsInvalid = true;
        continue;
      }
      console.error(`APNs [${host}] error for token ${deviceToken.slice(0, 8)}…: ${err}`);
      return false;
    } catch (e) {
      console.error(`APNs [${host}] fetch error: ${e}`);
    }
  }

  if (tokenIsInvalid) {
    await supabase.from("device_tokens").delete().eq("token", deviceToken);
    console.log(`🗑️ Token invalide supprimé: ${deviceToken.slice(0, 8)}…`);
  }

  return false;
}

/** Arrondi affichage vers le bas (ex. 7h32 → 7h30), jamais l'heure exacte saisie. */
function roundDelayDownForDisplay(minutes: number): number {
  return Math.floor(minutes / 5) * 5;
}

/** Affiche un retard en heures (ex. 450 → « 7h30 »). */
function formatDelayAsHours(totalMinutes: number): string {
  const h = Math.floor(totalMinutes / 60);
  const m = totalMinutes % 60;
  if (m === 0) return `${h}h`;
  return `${h}h${String(m).padStart(2, "0")}`;
}

/** Texte du retard : fourchette en minutes (≤ 60) ou « supérieur à XhYY » (> 60). */
function delayAnnouncement(delayMinutes: number): string {
  const d = Math.max(DELAY_THRESHOLD_MINUTES + 1, Math.round(delayMinutes));

  if (d > 60) {
    let displayed = roundDelayDownForDisplay(d);
    if (displayed <= 60) displayed = 65; // 61–64 min → 1h05
    return `sera retardé d'au moins ${formatDelayAsHours(displayed)}`;
  }

  const margin = 2;
  const low = Math.max(10, Math.floor((d - margin) / 5) * 5);
  let high = Math.ceil((d + margin) / 5) * 5;
  if (high <= low) high = low + 5;
  if (low === high) {
    return `sera retardé d'environ ${d} minutes`;
  }
  return `sera retardé d'environ ${low} à ${high} minutes`;
}

function shouldNotify(type: string, record: Record<string, unknown>, oldRecord?: Record<string, unknown>): boolean {
  const delayMinutes = Number(record.delay_minutes);
  if (!Number.isFinite(delayMinutes) || delayMinutes <= DELAY_THRESHOLD_MINUTES) {
    return false;
  }

  if (type === "INSERT") return true;

  if (type === "UPDATE") {
    const oldDelay = Number(oldRecord?.delay_minutes ?? 0);
    // Déjà notifié si le retard était déjà > 10 min
    return oldDelay <= DELAY_THRESHOLD_MINUTES;
  }

  return false;
}

type NotificationPrefColumn =
  | "notify_trip_delay"
  | "notify_bus_approaching"
  | "notify_network_alerts";

async function filterUsersByNotificationPref(
  supabase: ReturnType<typeof createClient>,
  userIds: string[],
  column: NotificationPrefColumn
): Promise<string[]> {
  if (userIds.length === 0) return [];
  const disabled = new Set<string>();
  const CHUNK = 200;
  for (let i = 0; i < userIds.length; i += CHUNK) {
    const chunk = userIds.slice(i, i + CHUNK);
    const { data: rows } = await supabase
      .from("user_preferences")
      .select(`user_id, ${column}`)
      .in("user_id", chunk);
    for (const row of rows ?? []) {
      if (row[column] === false) disabled.add(row.user_id as string);
    }
  }
  return userIds.filter((id) => !disabled.has(id));
}

/** PostgREST plafonne à 1000 lignes — pagination pour les lignes très populaires. */
async function fetchFavoriteLineUserIds(
  supabase: ReturnType<typeof createClient>,
  networkId: string,
  routeId: string
): Promise<string[]> {
  const userIds = new Set<string>();
  const PAGE = 1000;
  let offset = 0;
  while (true) {
    const { data, error } = await supabase
      .from("favorite_lines")
      .select("user_id")
      .eq("network_id", networkId)
      .eq("line_id", routeId)
      .range(offset, offset + PAGE - 1);
    if (error) {
      console.error("favorite_lines fetch error:", error.message);
      break;
    }
    for (const row of data ?? []) {
      if (row.user_id) userIds.add(row.user_id as string);
    }
    if (!data || data.length < PAGE) break;
    offset += PAGE;
  }
  return [...userIds];
}

// ─── Handler principal ────────────────────────────────────────────────────────

Deno.serve(async (req) => {
  if (req.method !== "POST") {
    return new Response("Method Not Allowed", { status: 405 });
  }

  const { type, record, old_record } = await req.json();

  if (!record || (type !== "INSERT" && type !== "UPDATE")) {
    return new Response("Ignored", { status: 200 });
  }

  if (!shouldNotify(type, record, old_record)) {
    return new Response("Below delay threshold", { status: 200 });
  }

  const { trip_id, network_id, reason, delay_date } = record as {
    trip_id?: string;
    network_id?: string;
    reason?: string;
    delay_date?: string;
  };

  if (!trip_id || !network_id) {
    return new Response("Missing fields", { status: 400 });
  }

  const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_KEY);

  const { data: tripRows } = await supabase
    .from("trips")
    .select("route_id")
    .eq("trip_id", trip_id)
    .eq("network_id", network_id)
    .limit(1);

  const routeId = tripRows?.[0]?.route_id;
  if (!routeId) {
    return new Response("Route not found", { status: 200 });
  }

  const userIds = await fetchFavoriteLineUserIds(supabase, network_id, routeId);

  if (userIds.length === 0) {
    return new Response("No matching favorites", { status: 200 });
  }

  const eligibleUserIds = await filterUsersByNotificationPref(
    supabase,
    userIds,
    "notify_trip_delay"
  );

  if (eligibleUserIds.length === 0) {
    return new Response("No eligible users", { status: 200 });
  }

  const tokenRows = await fetchDeviceTokenRows(supabase, eligibleUserIds);
  console.log(`📱 Found ${tokenRows.length} device token(s) for ${eligibleUserIds.length} user(s)`);

  if (tokenRows.length === 0) {
    console.log("⚠️ No device tokens found, skipping push but still saving notifications");
  }

  const { data: stopTimes } = await supabase
    .from("stop_times")
    .select("stop_sequence, departure_time, stops(stop_name)")
    .eq("trip_id", trip_id)
    .eq("network_id", network_id)
    .order("stop_sequence");

  const firstStop = stopTimes?.[0];
  const lastStop = stopTimes?.[stopTimes.length - 1];

  const rawTime: string = firstStop?.departure_time ?? "";
  const parts = rawTime.split(":").map(Number);
  const timeStr =
    parts.length >= 2
      ? `${String(parts[0] % 24).padStart(2, "0")}:${String(parts[1]).padStart(2, "0")}`
      : "--:--";

  const fromStop: string = (firstStop?.stops as { stop_name?: string })?.stop_name ?? "?";
  const toStop: string = (lastStop?.stops as { stop_name?: string })?.stop_name ?? "?";

  const networkDisplayName = await resolveNetworkDisplayName(supabase, network_id);

  const { data: routeRow } = await supabase
    .from("routes")
    .select("route_short_name")
    .eq("route_id", routeId)
    .eq("network_id", network_id)
    .single();

  const lineName: string = routeRow?.route_short_name ?? routeId;
  const reasonStr: string =
    reason && String(reason).trim().length > 0 ? String(reason) : "raison non précisée";

  const today = new Date().toISOString().slice(0, 10);
  let datePrefix = "Ce jour";
  if (delay_date && delay_date !== today) {
    const [y, m, d] = (delay_date as string).split("-");
    datePrefix = `Le ${d}/${m}/${y}`;
  }

  const delayMinutes = Math.round(Number(record.delay_minutes));
  const delayText = delayAnnouncement(delayMinutes);

  const title = `${networkDisplayName} - Ligne ${lineName}`;
  const body = `${datePrefix}\nLe départ de ${timeStr} : "${fromStop}" vers "${toStop}" ${delayText}.\n› "${reasonStr}"`;

  const pushData = {
    type: "trip_delay",
    network_id,
    route_id: routeId,
    trip_id,
  };

  const inboxPromise = Promise.allSettled(
    [...new Set(eligibleUserIds)].map((userId: string) =>
      supabase.from("user_notifications").upsert(
        {
          user_id: userId,
          title,
          body,
          type: "trip_delay",
          network_id,
          route_id: routeId,
          trip_id,
          is_read: false,
        },
        { onConflict: "user_id,trip_id", ignoreDuplicates: true }
      )
    )
  );

  if (tokenRows.length === 0) {
    await inboxPromise;
    console.log(`💾 Saved inbox notifications, no push sent`);
    return new Response(JSON.stringify({ sent: 0, total: 0, inbox: eligibleUserIds.length }), {
      status: 200,
      headers: { "Content-Type": "application/json" },
    });
  }

  const tokensByUser = dedupeTokensByUserDevice(tokenRows as DeviceTokenRow[]);
  const PUSH_BATCH = 40;
  let sent = 0;
  const entries = [...tokensByUser.entries()];
  for (let i = 0; i < entries.length; i += PUSH_BATCH) {
    const batch = entries.slice(i, i + PUSH_BATCH);
    const results = await Promise.allSettled(
      batch.map(async ([userId, tokens]) => {
        void supabase.rpc("increment_user_badge", { p_user_id: userId });
        const sends = await Promise.allSettled(
          tokens.map(({ token, platform }) =>
            sendPush(token, platform, title, body, pushData, supabase, 1)
          )
        );
        return sends.filter((r) => r.status === "fulfilled" && r.value).length;
      })
    );
    sent += results.reduce(
      (acc, r) => acc + (r.status === "fulfilled" ? (r.value as number) : 0),
      0
    );
  }
  await inboxPromise;
  console.log(`✅ Retard >10min : ${sent} notification(s) envoyée(s) (${tokensByUser.size} user(s))`);

  return new Response(JSON.stringify({ sent, total: tokensByUser.size }), {
    status: 200,
    headers: { "Content-Type": "application/json" },
  });
});

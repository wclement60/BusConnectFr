// Supabase Edge Function : notify-trip-cancellation
// Déclenchée par un Database Webhook sur INSERT dans `cancelled_trips`.
//
// Variables d'environnement à configurer dans Supabase Dashboard → Edge Functions :
//   SUPABASE_URL           — ex: https://feemilcayxlszizvedii.supabase.co
//   SUPABASE_SERVICE_KEY   — clé service_role (pas anon) pour bypasser RLS
//   APNS_KEY_ID            — ID de ta clé APNs p8 (ex: ABC123DEFG)
//   APNS_TEAM_ID           — ton Apple Team ID (ex: ABCDE12345)
//   APNS_PRIVATE_KEY       — contenu du fichier .p8 (avec les \n)
//   APNS_BUNDLE_ID         — bundle id de l'app (ex: com.yourcompany.TUM)
//   APNS_ENV               — "production" ou "sandbox" (dev = sandbox)

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { resolveNetworkDisplayName } from "../_shared/networkDisplayName.ts";
import { createGTFSNotificationResolver, GTFSNotificationError, civilDate } from "../_shared/gtfsNotificationContext.ts";
import { favoriteTripRecipients } from "../_shared/favoriteTripRecipients.ts";
import {
  dedupeTokensByUserDevice,
  fetchDeviceTokensForUsers,
  sendPushToDevice,
} from "../_shared/pushDelivery.ts";
import {
  buildTripNotificationEvent,
  mapTripRecipientsInBatches,
  storeTripNotificationEvents,
} from "../_shared/tripNotificationEvents.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_KEY = Deno.env.get("SB_SERVICE_KEY")!;

async function sendPush(
  deviceToken: string,
  platform: string,
  title: string,
  body: string,
  data: Record<string, string>,
  supabase: ReturnType<typeof createClient>,
  badge: number = 1
): Promise<boolean> {
  return sendPushToDevice(deviceToken, platform, title, body, data, supabase, badge);
}

type NotificationPrefColumn =
  | "notify_trip_cancelled"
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

  // Webhook Supabase envoie { type, table, record, old_record }
  let webhookPayload: unknown;
  try {
    webhookPayload = await req.json();
  } catch (e) {
    console.error("❌ Body parse error:", e);
    return new Response("Bad JSON", { status: 400 });
  }
  console.log("📥 Webhook body:", JSON.stringify(webhookPayload));

  const { type, record } = webhookPayload as { type?: string; record?: Record<string, unknown> };

  if (type !== "INSERT" || !record) {
    console.log(`⏭️ Ignored: type=${type}, record=${JSON.stringify(record)}`);
    return new Response("Ignored", { status: 200 });
  }

  const { trip_id, network_id, reason, cancellation_date } = record as {
    trip_id?: string;
    network_id?: string;
    reason?: string;
    cancellation_date?: string;
  };
  if (!trip_id || !network_id) {
    console.error(`❌ Missing fields: trip_id=${trip_id}, network_id=${network_id}`);
    return new Response("Missing fields", { status: 400 });
  }
  console.log(`🚌 Processing cancellation: trip=${trip_id}, network=${network_id}`);

  const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_KEY);

  // Resolve immutable GTFS before looking up any recipients or writing an inbox.
  const resolver = createGTFSNotificationResolver();
  let external;
  let serviceRuns: boolean | undefined;
  let routeId: string | undefined;
  try {
    external = await resolver.trip(network_id, trip_id);
    if (external) {
      if (!cancellation_date) return new Response("Missing service date", { status: 400 });
      serviceRuns = await resolver.runs(network_id, trip_id, cancellation_date);
      routeId = external.trip.route_id;
    } else {
      const { data: tripRows, error } = await supabase.from("trips").select("route_id")
        .eq("trip_id", trip_id).eq("network_id", network_id).limit(1);
      if (error) throw new Error("Trip lookup unavailable");
      routeId = tripRows?.[0]?.route_id;
    }
  } catch (error) {
    return new Response(error instanceof GTFSNotificationError ? error.message : "Journey lookup unavailable", {
      status: error instanceof GTFSNotificationError ? error.status : 503,
    });
  }
  if (!routeId) return new Response("Route not found", { status: 200 });

  // 2. Trouve les users qui ont cette ligne en favori (paginé, max 1000/page PostgREST)
  const [lineUsers, tripUsers] = await Promise.all([
    fetchFavoriteLineUserIds(supabase, network_id, routeId),
    favoriteTripRecipients(supabase, network_id, trip_id, cancellation_date, "cancellation", serviceRuns),
  ]);
  const userIds = [...new Set([...lineUsers, ...tripUsers])];

  if (userIds.length === 0) {
    console.log(`ℹ️ No favorites for network=${network_id}, line=${routeId}`);
    return new Response("No matching favorites", { status: 200 });
  }
  console.log(`👥 Found ${userIds.length} favorite(s) for line=${routeId}`);

  const eligibleUserIds = await filterUsersByNotificationPref(
    supabase,
    userIds,
    "notify_trip_cancelled"
  );

  if (eligibleUserIds.length === 0) {
    console.log(`ℹ️ All ${userIds.length} user(s) opted out of trip cancellation notifications`);
    return new Response("No eligible users", { status: 200 });
  }
  console.log(`👥 ${eligibleUserIds.length}/${userIds.length} user(s) eligible for trip cancellation`);

  // 4. Récupère les infos du trip (premier / dernier arrêt + heure départ)
  const { data: stopTimes } = external ? { data: external.stopTimes.map(row => ({ ...row, stops: { stop_name: row.stop_name } })) } : await supabase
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

  // 5. Récupère nom réseau (+ Urbain / Interurbain) + nom ligne
  const networkDisplayName = external?.network.name ?? await resolveNetworkDisplayName(supabase, network_id);

  const { data: routeRow } = external ? { data: external.route } : await supabase
    .from("routes")
    .select("route_short_name")
    .eq("route_id", routeId)
    .eq("network_id", network_id)
    .single();

  const lineName: string = routeRow?.route_short_name ?? routeId;
  const reasonStr: string =
    reason && reason.trim().length > 0 ? reason : "raison non précisée";

  // Préfixe de date : "Ce jour" si aujourd'hui, "Le JJ/MM/AAAA" sinon
  const today = civilDate(new Date(), external?.network.timezone ?? "Europe/Paris");
  let datePrefix = "Ce jour";
  if (cancellation_date && cancellation_date !== today) {
    const [y, m, d] = (cancellation_date as string).split("-");
    datePrefix = `Le ${d}/${m}/${y}`;
  }

  const title = `${networkDisplayName} - Ligne ${lineName}`;
  const body = `${datePrefix}\nLe départ de ${timeStr} : "${fromStop}" vers "${toStop}" est supprimé.\n› "${reasonStr}"`;

  const event = await buildTripNotificationEvent("trip_cancellation", record);
  const pushData = {
    type: "trip_cancellation",
    network_id,
    route_id: routeId,
    trip_id,
    ...(event.serviceDate ? { service_date: event.serviceDate } : {}),
  };

  // 6. Stocke la notification en base pour chaque user (source de vérité pour l'inbox)
  // Un événement garde son ID inbox sur rejeu ; un autre jour/type a son propre ID.
  console.log(`💾 Saving ${eligibleUserIds.length} user_notification(s)…`);
  const { notifications: inboxByUser, failedUsers: inboxFailed } = await storeTripNotificationEvents(supabase,
    eligibleUserIds.map((userId) => ({
      userId, title, body, type: "trip_cancellation", networkId: network_id,
      routeId, tripId: trip_id, event,
    }))
  );

  // 7. Incrémente le badge UNE FOIS par user, puis envoie aux appareils actifs.
  // Les tokens sont dédoublonnés par appareil pour éviter les notifs en double.
  const tokenRows = await fetchDeviceTokensForUsers(supabase, [...inboxByUser.keys()]);
  console.log(`📱 Found ${tokenRows.length} device token(s) for ${eligibleUserIds.length} user(s)`);
  const tokensByUser = dedupeTokensByUserDevice(tokenRows);

  const results = await mapTripRecipientsInBatches(
    [...tokensByUser.entries()], async ([userId, tokens]) => {
      const notification = inboxByUser.get(userId)!;
      const deviceData = { ...pushData, notification_id: notification.id };
      const sends = await Promise.allSettled(
        tokens.map(({ token, platform }) =>
          sendPush(token, platform, title, body, deviceData, supabase, notification.badge)
        )
      );
      return sends.filter((r) => r.status === "fulfilled" && r.value).length;
    }
  );

  const sent = results.reduce(
    (acc, r) => acc + (r.status === "fulfilled" ? (r.value as number) : 0),
    0
  );
  console.log(`✅ ${sent} notification(s) envoyée(s) (${tokensByUser.size} user(s))`);

  return new Response(JSON.stringify({ sent, total: tokenRows.length, inbox_failed: inboxFailed }), {
    status: inboxFailed > 0 ? 503 : 200,
    headers: { "Content-Type": "application/json" },
  });
});

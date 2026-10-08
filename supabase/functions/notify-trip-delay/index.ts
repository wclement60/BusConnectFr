// Supabase Edge Function : notify-trip-delay
// Déclenchée par un Database Webhook sur INSERT ou UPDATE dans `delayed_trips`.
// Envoie une push + entrée inbox aux utilisateurs ayant la ligne en favori,
// uniquement si delay_minutes > 10 (INSERT direct ou franchissement du seuil en UPDATE).
//
// Variables d'environnement (identiques à notify-trip-cancellation) :
//   SUPABASE_URL, SB_SERVICE_KEY, APNS_KEY_ID, APNS_TEAM_ID, APNS_PRIVATE_KEY,
//   APNS_BUNDLE_ID

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { resolveNetworkDisplayName } from "../_shared/networkDisplayName.ts";
import { createGTFSNotificationResolver, GTFSNotificationError, civilDate } from "../_shared/gtfsNotificationContext.ts";
import { favoriteTripRecipients } from "../_shared/favoriteTripRecipients.ts";
import { resolveTripDelayContext, TripDelayLookupError } from "../_shared/tripDelayContext.ts";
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
const DELAY_THRESHOLD_MINUTES = 10;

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

  let tripContext;
  let external;
  let serviceRuns: boolean | undefined;
  const resolver = createGTFSNotificationResolver();
  try {
    const serviceDate = delay_date ?? new Intl.DateTimeFormat("en-CA", { timeZone: "Europe/Paris" }).format(new Date());
    external = await resolver.trip(network_id, trip_id);
    if (external) {
      if (!delay_date) return new Response("Missing service date", { status: 400 });
      serviceRuns = await resolver.runs(network_id, trip_id, delay_date);
      tripContext = { routeId: external.trip.route_id, stopTimesTripId: undefined,
        departureTime: undefined, fromStop: undefined, toStop: undefined };
    } else tripContext = await resolveTripDelayContext(supabase, trip_id, network_id, serviceDate);
  } catch (error) {
    console.error("Delay journey lookup failed:", error instanceof Error ? error.message : String(error));
    return new Response((error instanceof TripDelayLookupError || error instanceof GTFSNotificationError) ? error.message : "Journey lookup unavailable", {
      status: (error instanceof TripDelayLookupError || error instanceof GTFSNotificationError) ? error.status : 503,
    });
  }
  const routeId = tripContext.routeId;

  const [lineUsers, tripUsers] = await Promise.all([
    fetchFavoriteLineUserIds(supabase, network_id, routeId),
    favoriteTripRecipients(supabase, network_id, trip_id, record.delay_date, "delay", serviceRuns),
  ]);
  const userIds = [...new Set([...lineUsers, ...tripUsers])];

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

  const { data: stopTimes, error: stopTimesError } = external ? { data: external.stopTimes.map(row => ({ ...row, stops: { stop_name: row.stop_name } })), error: null } : tripContext.stopTimesTripId ? await supabase
    .from("stop_times")
    .select("stop_sequence, departure_time, stops(stop_name)")
    .eq("trip_id", tripContext.stopTimesTripId)
    .eq("network_id", network_id)
    .order("stop_sequence") : { data: null, error: null };
  if (stopTimesError) {
    console.error("Delay stop times lookup failed:", stopTimesError.message);
    return new Response("Stop times lookup unavailable", { status: 503 });
  }

  const firstStop = stopTimes?.[0];
  const lastStop = stopTimes?.[stopTimes.length - 1];

  const rawTime: string = firstStop?.departure_time ?? "";
  const parts = rawTime.split(":").map(Number);
  const timeStr = tripContext.departureTime ?? (
    parts.length >= 2
      ? `${String(parts[0] % 24).padStart(2, "0")}:${String(parts[1]).padStart(2, "0")}`
      : "--:--");

  const fromStop: string = tripContext.fromStop ?? (firstStop?.stops as { stop_name?: string })?.stop_name ?? "?";
  const toStop: string = tripContext.toStop ?? (lastStop?.stops as { stop_name?: string })?.stop_name ?? "?";

  const networkDisplayName = external?.network.name ?? await resolveNetworkDisplayName(supabase, network_id);

  const { data: routeRow } = external ? { data: external.route } : await supabase
    .from("routes")
    .select("route_short_name")
    .eq("route_id", routeId)
    .eq("network_id", network_id)
    .single();

  const lineName: string = routeRow?.route_short_name ?? routeId;
  const reasonStr: string =
    reason && String(reason).trim().length > 0 ? String(reason) : "raison non précisée";

  const today = civilDate(new Date(), external?.network.timezone ?? "Europe/Paris");
  let datePrefix = "Ce jour";
  if (delay_date && delay_date !== today) {
    const [y, m, d] = (delay_date as string).split("-");
    datePrefix = `Le ${d}/${m}/${y}`;
  }

  const delayMinutes = Math.round(Number(record.delay_minutes));
  const delayText = delayAnnouncement(delayMinutes);

  const title = `${networkDisplayName} - Ligne ${lineName}`;
  const body = `${datePrefix}\nLe départ de ${timeStr} : "${fromStop}" vers "${toStop}" ${delayText}.\n› "${reasonStr}"`;

  const event = await buildTripNotificationEvent("trip_delay", record);
  const pushData = {
    type: "trip_delay",
    network_id,
    route_id: routeId,
    trip_id,
    ...(event.serviceDate ? { service_date: event.serviceDate } : {}),
  };

  const { notifications: inboxByUser, failedUsers: inboxFailed } = await storeTripNotificationEvents(supabase,
    eligibleUserIds.map((userId) => ({
      userId, title, body, type: "trip_delay", networkId: network_id,
      routeId, tripId: trip_id, event,
    }))
  );

  // Dédoublonnage par appareil + incrément du badge UNE FOIS par user.
  // L'inbox est persistée même si la récupération des tokens échoue.
  const tokenRows = await fetchDeviceTokensForUsers(supabase, [...inboxByUser.keys()]);
  console.log(`📱 Found ${tokenRows.length} device token(s) for ${eligibleUserIds.length} user(s)`);
  if (tokenRows.length === 0) {
    console.log(`💾 Saved inbox notifications, no push sent`);
    return new Response(JSON.stringify({ sent: 0, total: 0, inbox: inboxByUser.size, inbox_failed: inboxFailed }), {
      status: inboxFailed > 0 ? 503 : 200,
      headers: { "Content-Type": "application/json" },
    });
  }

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
  console.log(`✅ Retard >10min : ${sent} notification(s) envoyée(s) (${tokensByUser.size} user(s))`);

  return new Response(JSON.stringify({ sent, total: tokensByUser.size, inbox_failed: inboxFailed }), {
    status: inboxFailed > 0 ? 503 : 200,
    headers: { "Content-Type": "application/json" },
  });
});

import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";

type TripNotificationType = "trip_delay" | "trip_cancellation";

export type TripNotificationEvent = {
  eventKey: string;
  serviceDate: string | null;
};

/** Source row identity is stable on webhook retries; manual edits create a new row.
 * Keep date/network/type in the identity because trip IDs are reused between them.
 */
export async function buildTripNotificationEvent(
  type: TripNotificationType,
  record: Record<string, unknown>
): Promise<TripNotificationEvent> {
  const rawDate = type === "trip_delay" ? record.delay_date : record.cancellation_date;
  const sourceDate = typeof rawDate === "string" ? rawDate :
    typeof record.created_at === "string" ? record.created_at.slice(0, 10) : null;
  const serviceDate = sourceDate && /^\d{4}-\d{2}-\d{2}$/.test(sourceDate) ? sourceDate : null;
  const sourceId = record.id == null ? null : String(record.id);
  const identity = JSON.stringify([
    type, String(record.network_id ?? ""), String(record.trip_id ?? ""), serviceDate, sourceId,
  ]);
  const bytes = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(identity));
  const digest = [...new Uint8Array(bytes)].map((byte) => byte.toString(16).padStart(2, "0")).join("");
  return { eventKey: `${type}:v1:${digest}`, serviceDate };
}

type TripInboxInput = {
  userId: string;
  type: TripNotificationType;
  title: string;
  body: string;
  networkId: string;
  routeId: string;
  tripId: string;
  event: TripNotificationEvent;
};

export type StoredTripNotification = {
  id: string;
  badge: number;
  created: boolean;
};

/** Bound work across accounts while each account's devices remain parallel. */
export async function mapTripRecipientsInBatches<T, R>(
  recipients: T[],
  operation: (recipient: T) => Promise<R>
): Promise<PromiseSettledResult<R>[]> {
  const results: PromiseSettledResult<R>[] = [];
  const USER_BATCH_SIZE = 40;
  for (let start = 0; start < recipients.length; start += USER_BATCH_SIZE) {
    results.push(...await Promise.allSettled(recipients.slice(start, start + USER_BATCH_SIZE).map(operation)));
  }
  return results;
}

function storedNotification(data: Record<string, unknown> | null): StoredTripNotification {
  if (!data || typeof data.id !== "string" || !data.id) {
    throw new Error("Trip notification RPC returned no inbox ID");
  }
  return {
    id: data.id,
    badge: typeof data.badge === "number" && Number.isFinite(data.badge) ? data.badge : 1,
    created: data.created === true,
  };
}

function isMissingEventRpc(error: { code?: string; message?: string } | null): boolean {
  return (error?.code === "PGRST202" || error?.code === "42883") &&
    error.message?.includes("store_trip_notification_event_v1") === true;
}

/** Deploy before the migration: missing RPC falls back to the existing schema.
 * Other failures are errors, never permission to silently discard the new event.
 */
export async function storeTripNotificationEvent(
  supabase: SupabaseClient,
  input: TripInboxInput
): Promise<StoredTripNotification> {
  const rpcArgs = {
    p_event_key: input.event.eventKey,
    p_service_date: input.event.serviceDate,
    p_user_id: input.userId,
    p_title: input.title,
    p_body: input.body,
    p_type: input.type,
    p_network_id: input.networkId,
    p_route_id: input.routeId,
    p_trip_id: input.tripId,
  };
  const { data, error } = await supabase.rpc("store_trip_notification_event_v1", rpcArgs);
  if (!error) {
    return storedNotification(data);
  }
  if (!isMissingEventRpc(error)) {
    throw new Error(`Trip notification inbox failed: ${error.message}`);
  }

  const { data: inserted, error: insertError } = await supabase
    .from("user_notifications")
    .upsert({
      user_id: input.userId,
      title: input.title,
      body: input.body,
      type: input.type,
      network_id: input.networkId,
      route_id: input.routeId,
      trip_id: input.tripId,
      is_read: false,
    }, { onConflict: "user_id,trip_id", ignoreDuplicates: true })
    .select("id")
    .maybeSingle();
  if (insertError) {
    if (insertError.code === "42P10") {
      // The migration may commit between the first RPC probe and this legacy
      // insert. Give PostgREST's schema reload a bounded chance to catch up.
      for (const delay of [100, 300, 600]) {
        await new Promise((resolve) => setTimeout(resolve, delay));
        const retry = await supabase.rpc("store_trip_notification_event_v1", rpcArgs);
        if (!retry.error) return storedNotification(retry.data);
        if (!isMissingEventRpc(retry.error)) {
          throw new Error(`Trip notification inbox failed: ${retry.error.message}`);
        }
      }
    }
    throw new Error(`Legacy trip notification inbox failed: ${insertError.message}`);
  }
  let id = inserted?.id;
  const created = Boolean(id);
  if (!id) {
    const { data: existing, error: existingError } = await supabase
      .from("user_notifications")
      .select("id")
      .eq("user_id", input.userId)
      .eq("trip_id", input.tripId)
      .maybeSingle();
    if (existingError) throw new Error(`Legacy trip notification lookup failed: ${existingError.message}`);
    id = existing?.id;
  }
  if (!id) throw new Error("Legacy trip notification returned no inbox ID");

  let badge = 1;
  if (created) {
    const { data: count } = await supabase.rpc("increment_user_badge", { p_user_id: input.userId });
    badge = (count as number | null) ?? 1;
  } else {
    const { data: current } = await supabase
      .from("user_badge")
      .select("count")
      .eq("user_id", input.userId)
      .maybeSingle();
    badge = current?.count ?? 1;
  }
  return { id: String(id), badge, created };
}

/** One recipient's persistence error must not prevent other devices' delivery. */
export async function storeTripNotificationEvents(
  supabase: SupabaseClient,
  inputs: TripInboxInput[]
): Promise<{ notifications: Map<string, StoredTripNotification>; failedUsers: number }> {
  const results = await mapTripRecipientsInBatches(inputs, (input) => storeTripNotificationEvent(supabase, input));
  const notifications = new Map<string, StoredTripNotification>();
  let failedUsers = 0;
  results.forEach((result, index) => {
    if (result.status === "fulfilled") {
      notifications.set(inputs[index].userId, result.value);
    } else {
      failedUsers++;
      console.error("Trip notification inbox recipient failed:",
        result.reason instanceof Error ? result.reason.message : String(result.reason));
    }
  });
  return { notifications, failedUsers };
}

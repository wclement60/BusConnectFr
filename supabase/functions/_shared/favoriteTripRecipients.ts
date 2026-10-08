import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";

/** Add selected-trip subscribers to the existing line audience, once/user.
 * The RPC intersects recurring weekdays with the GTFS service calendar.
 * Older deployments can ship this helper before the additive migration.
 */
export async function favoriteTripRecipients(
  supabase: SupabaseClient, network: string, trip: string, date: unknown, kind: "delay" | "cancellation", externalServiceRuns?: boolean
): Promise<string[]> {
  if (typeof date !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(date)) return [];
  if (externalServiceRuns === false) return [];
  const rpc = externalServiceRuns === true ? "favorite_trip_external_recipients_v1" : "favorite_trip_event_recipients_v1";
  const users = new Set<string>();
  for (let offset = 0;; offset += 1000) {
    const { data, error } = await supabase.rpc(rpc, {
      p_network: network, p_trip: trip, p_day: date, p_kind: kind,
    }).order("user_id").range(offset, offset + 999);
    if (error) {
      if (externalServiceRuns === undefined && (error.code === "PGRST202" || error.code === "42883") && error.message?.includes("favorite_trip_event_recipients_v1")) return [];
      throw new Error(`Favorite trip recipients: ${error.message}`);
    }
    for (const row of data ?? []) users.add(row.user_id);
    if ((data?.length ?? 0) < 1000) return [...users];
  }
}

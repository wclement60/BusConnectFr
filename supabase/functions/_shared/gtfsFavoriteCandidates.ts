import type { FavoriteCandidate, StopPattern } from "./favoriteTripAlerts.ts";
import { alertPreferences, isoWeekday } from "./favoriteTripAlerts.ts";
import { GTFSNotificationResolver, GTFSNotificationError, gtfsSeconds, civilDate, addServiceDays, gtfsDepartureInstant } from "./gtfsNotificationContext.ts";

/** Query only user data in SQL, then bind each favorite to an immutable GTFS
 * course and service day. No broad ID normalization or unverified clock guess.
 */
// deno-lint-ignore no-explicit-any
export async function externalFavoriteCandidates(database: any, resolver: GTFSNotificationResolver, now: Date): Promise<{ favorites: FavoriteCandidate[]; patterns: Map<string, StopPattern> }> {
  const { managedNetworkIds } = await resolver.registry();
  const patterns = new Map<string, StopPattern>();
  if (!managedNetworkIds.length) return { favorites: [], patterns };
  const raw: FavoriteCandidate[] = [];
  for (let offset = 0;; offset += 500) {
    const { data, error } = await database.rpc("favorite_trip_external_subscriptions_v1", { p_networks: managedNetworkIds, p_now: now.toISOString(), p_offset: offset, p_limit: 500 });
    if (error) throw new Error("External favorite subscriptions unavailable");
    raw.push(...(data ?? []));
    if ((data?.length ?? 0) < 500) break;
  }
  const dated: FavoriteCandidate[] = [];
  for (let start = 0; start < raw.length; start += 8) {
    const batches = await Promise.all(raw.slice(start, start + 8).map(async favorite => {
      let context;
      try { context = await resolver.trip(favorite.network_id, favorite.trip_id); }
      catch (error) {
        if (error instanceof GTFSNotificationError && error.code === "trip_not_found") return [];
        throw error;
      }
      if (!context || context.trip.route_id !== favorite.route_id) return [];
      const calls = context.stopTimes.filter(row => row.stop_id === favorite.departure_stop_id);
      // Legacy favorites store a clock, not a sequence. Multiple visits require
      // one exact clock match (minute precision is accepted as saved by old apps).
      const saved = favorite.scheduled_departure_time;
      const matches = calls.length === 1 ? calls : calls.filter(row => saved && row.departure_time && (
        saved.length === 5 ? row.departure_time.slice(0, 5) === saved : row.departure_time === saved));
      if (matches.length !== 1 || matches[0].departure_time == null) return [];
      const call = matches[0];
      const seconds = gtfsSeconds(call.departure_time);
      if (seconds === null) return [];
      const prefs = alertPreferences(favorite.alert_preferences);
      if (favorite.direction_id != null && (context.trip.direction_id ?? 0) !== favorite.direction_id) return [];
      patterns.set(JSON.stringify([favorite.network_id, favorite.trip_id]), context.stopTimes.map(row => ({ stopId: row.stop_id, sequence: row.stop_sequence })));
      const today = civilDate(now, context.network.timezone);
      const serviceOffset = Math.floor(seconds / 86400);
      const results: FavoriteCandidate[] = [];
      // Adjacent days cover the 90-minute lookahead, past-hour window and DST.
      for (let offset = serviceOffset - 1; offset <= serviceOffset + 1; offset++) {
        const day = addServiceDays(today, -offset);
        if (!prefs.weekdays.includes(isoWeekday(day))) continue;
        const instant = gtfsDepartureInstant(day, call.departure_time!, context.network.timezone);
        if (+now < instant - 90 * 60000 || +now > instant + 60 * 60000) continue;
        if (!await resolver.runs(favorite.network_id, favorite.trip_id, day)) continue;
        results.push({ ...favorite, service_date: day, departure_sequence: call.stop_sequence,
          route_short_name: context.route.route_short_name ?? context.route.route_long_name ?? favorite.route_id,
          departure_stop_name: call.stop_name ?? favorite.departure_stop_name,
          scheduled_departure_time: call.departure_time, scheduled_departure_at: new Date(instant).toISOString(),
          direction_id: context.trip.direction_id ?? 0 });
      }
      return results;
    }));
    dated.push(...batches.flat());
  }
  const accepted: FavoriteCandidate[] = [];
  const groups = new Map<string, FavoriteCandidate[]>();
  for (const favorite of dated) {
    const key = JSON.stringify([favorite.network_id, favorite.service_date]);
    groups.set(key, [...(groups.get(key) ?? []), favorite]);
  }
  for (const group of groups.values()) {
    const { network_id: network, service_date: day } = group[0];
    // All three are user/admin state, not GTFS. Errors must not silently allow a
    // cancelled boarding or resend an already-delivered event.
    const cancellations = await rows(database, "cancelled_trips", "trip_id", q => q.eq("network_id", network).eq("cancellation_date", day));
    const suppressions = await rows(database, "manual_stop_suppressions", "trip_id,stop_id,stop_sequence", q => q.eq("network_id", network).lte("date_from", day).gte("date_to", day));
    const receipts = await rows(database, "favorite_trip_alert_delivery", "user_id,trip_id,departure_stop_id,kind", q => q.eq("network_id", network).eq("service_date", day).eq("delivered", true));
    const cancelled = new Set(cancellations.map(row => row.trip_id));
    for (const favorite of group) {
      if (cancelled.has(favorite.trip_id) || suppressions.some(row => row.trip_id === favorite.trip_id && row.stop_id === favorite.departure_stop_id
        && (row.stop_sequence == null || row.stop_sequence === favorite.departure_sequence))) continue;
      const delivered = receipts.filter(row => row.user_id === favorite.user_id && row.trip_id === favorite.trip_id && row.departure_stop_id === favorite.departure_stop_id);
      favorite.approaching_delivered = delivered.some(row => row.kind === "bus_approaching");
      favorite.live_started_delivered = delivered.some(row => row.kind === "trip_live_started");
      const prefs = alertPreferences(favorite.alert_preferences);
      if (!favorite.approaching_delivered && (prefs.approaching || prefs.live_started && !favorite.live_started_delivered)) accepted.push(favorite);
    }
  }
  return { favorites: accepted, patterns };
}
// deno-lint-ignore no-explicit-any
async function rows(database: any, table: string, select: string, scope: (query: any) => any): Promise<any[]> {
  const result = [];
  for (let offset = 0;; offset += 1000) {
    const { data, error } = await scope(database.from(table).select(select)).order("trip_id").range(offset, offset + 999);
    if (error) throw new Error("Manual favorite state unavailable");
    result.push(...(data ?? []));
    if ((data?.length ?? 0) < 1000) return result;
  }
}

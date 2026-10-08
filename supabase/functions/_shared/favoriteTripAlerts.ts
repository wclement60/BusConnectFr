/** Pure matching policy shared by the cron and its offline regression tests. */
export type AlertPreferences = {
  weekdays: number[];
  approaching: boolean;
  live_started: boolean;
  delay: boolean;
  cancellation: boolean;
  lead_minutes: number;
  stops_before: number;
};

export function alertPreferences(raw: Partial<AlertPreferences> | null): AlertPreferences {
  return {
    weekdays: raw?.weekdays ?? [1, 2, 3, 4, 5, 6, 7],
    approaching: raw?.approaching ?? true,
    live_started: raw?.live_started ?? false,
    delay: raw?.delay ?? true,
    cancellation: raw?.cancellation ?? true,
    lead_minutes: Math.min(30, Math.max(1, raw?.lead_minutes ?? 5)),
    stops_before: Math.min(5, Math.max(1, raw?.stops_before ?? 3)),
  };
}

export function isoWeekday(serviceDate: string): number {
  return new Date(serviceDate + "T12:00:00Z").getUTCDay() || 7;
}

/** Preserve only documented SIRI framing. Never substring-match a route. */
export function normalizedTripId(raw: string): string {
  const value = raw.trim();
  const parts = value.split(":");
  const siriKinds = ["trip", "datedvehiclejourney", "vehiclejourney", "stoppoint", "stopplace", "line", "route"];
  return parts.length === 4 && siriKinds.includes(parts[1].toLowerCase()) && parts[3].toUpperCase() === "LOC"
    ? parts[2] : value;
}

export function sameTrip(left: string | null | undefined, right: string | null | undefined): boolean {
  if (!left?.trim() || !right?.trim()) return false;
  if (left.trim() === right.trim()) return true;
  const a = normalizedTripId(left), b = normalizedTripId(right);
  // Two framed references from different operators are never interchangeable.
  if (a !== left.trim() && b !== right.trim() && left.split(":")[0] !== right.split(":")[0]) return false;
  return a === b;
}

export function epochSeconds(raw: unknown): number | null {
  if (raw === null || raw === undefined || raw === "") return null;
  const text = String(raw);
  const numeric = Number(text);
  const value = Number.isFinite(numeric)
    ? (numeric >= 1e12 ? numeric / 1000 : numeric)
    : Date.parse(text) / 1000;
  return Number.isFinite(value) && value >= 1e9 ? value : null;
}

export function fresh(timestamp: number | null, now: number): boolean {
  return timestamp !== null && now - timestamp <= 180 && timestamp - now <= 60;
}

export type FavoriteCandidate = {
  id: string;
  user_id: string;
  network_id: string;
  trip_id: string;
  route_id: string;
  route_short_name: string | null;
  departure_stop_id: string;
  departure_stop_name: string | null;
  arrival_stop_id?: string | null;
  arrival_stop_name?: string | null;
  scheduled_departure_time?: string | null;
  scheduled_arrival_time?: string | null;
  direction_id: number | null;
  alert_preferences: Partial<AlertPreferences> | null;
  service_date: string;
  scheduled_departure_at: string;
  departure_sequence: number | null;
  cityway_vjourney_id?: number | null;
  approaching_delivered?: boolean;
  live_started_delivered?: boolean;
};

export type LiveObservation = {
  source: "gtfs" | "siri" | "cityway" | "admin";
  tripId: string;
  routeId?: string | null;
  directionId?: number | null;
  serviceDate?: string | null;
  timestamp: number | null;
  // Coordinates alone prove availability, never a remaining stop count or ETA.
  vehiclePresent: boolean;
  stopId?: string | null;
  stopSequence?: number | null;
  currentStatus?: string | null;
  calls?: { stopId: string; arrivalStopId?: string | null; stopSequence?: number | null; expected: number | null; delay?: number | null; cancelled?: boolean }[];
  cancelled?: boolean;
  // Source-specific ordered course, explicitly bound to the saved boarding
  // passage. Cityway orders are never compared to unrelated GTFS sequences.
  boardingProgress?: { stopId: string; arrivalStopId?: string | null; stopSequence: number | null; remaining: number }[];
};

export type StopPattern = { stopId: string; sequence: number }[];

export function stopsRemaining(observation: LiveObservation, favorite: FavoriteCandidate, pattern: StopPattern): number | null {
  if (observation.boardingProgress) {
    const matches = observation.boardingProgress.filter((p) => p.stopId === favorite.departure_stop_id &&
      (!p.arrivalStopId || p.arrivalStopId === favorite.arrival_stop_id) && (p.stopSequence == null || favorite.departure_sequence == null || p.stopSequence === favorite.departure_sequence));
    return matches.length === 1 ? matches[0].remaining : null;
  }
  const departureIndices = pattern.map((s, index) => ({ ...s, index })).filter((s) =>
    s.stopId === favorite.departure_stop_id &&
    (favorite.departure_sequence == null || s.sequence === favorite.departure_sequence));
  if (departureIndices.length !== 1) return null; // loop: no guess at first occurrence
  const current = pattern.map((s, index) => ({ ...s, index })).filter((s) =>
    observation.stopSequence != null ? s.sequence === observation.stopSequence : s.stopId === observation.stopId);
  if (current.length !== 1) return null;
  const rawStatus = observation.currentStatus;
  const status = rawStatus === "0" ? "INCOMING_AT" : rawStatus === "1" ? "STOPPED_AT" : rawStatus === "2" ? "IN_TRANSIT_TO" : rawStatus;
  if (!["INCOMING_AT", "STOPPED_AT", "IN_TRANSIT_TO"].includes(status ?? "")) return null;
  const distance = departureIndices[0].index - current[0].index;
  if (distance < 0) return null;
  return distance + (status === "STOPPED_AT" ? 0 : 1);
}

export type EvaluatedAlert = { kind: "bus_approaching" | "trip_live_started"; source: string; minutes: number | null; stops: number | null };

export function evaluateFavorite(favorite: FavoriteCandidate, observations: LiveObservation[], pattern: StopPattern, now: number): EvaluatedAlert[] {
  const preferences = alertPreferences(favorite.alert_preferences);
  if (favorite.approaching_delivered) return [];
  if (!preferences.weekdays.includes(isoWeekday(favorite.service_date))) return [];
  let matching = observations.filter((o) => fresh(o.timestamp, now) &&
    (o.source !== "admin" || (o.timestamp !== null && now-o.timestamp <= 25)) && sameTrip(o.tripId, favorite.trip_id) &&
    (!o.routeId || sameTrip(o.routeId, favorite.route_id)) &&
    (o.directionId == null || favorite.direction_id == null || o.directionId === favorite.direction_id) &&
    (!o.serviceDate || o.serviceDate === favorite.service_date));
  // Cancellation is authoritative even when another source still has a vehicle.
  if (matching.some((o) => o.cancelled || o.calls?.some((call) => call.cancelled &&
    sameTrip(call.stopId, favorite.departure_stop_id) &&
    (!call.arrivalStopId || call.arrivalStopId === favorite.arrival_stop_id) && (call.stopSequence == null || favorite.departure_sequence == null || call.stopSequence === favorite.departure_sequence)))) return [];
  // A fresh, exact passage beyond boarding is authoritative even if another
  // source still advertises an older future ETA for that stop.
  if (matching.some((o) => (stopsRemaining(o, favorite, pattern) ?? 0) < 0)) return [];
  // Admin GPS owns position/progress, not the operator's independently stamped
  // explicit call forecasts. Never copy its timestamp onto those forecasts.
  const admin = matching.filter((o) => o.source === "admin" && o.vehiclePresent);
  if (admin.length) matching = [...admin, ...matching.filter((o) => o.source !== "admin").map((o) => ({
    ...o, vehiclePresent: false, stopId: null, stopSequence: null, currentStatus: null, boardingProgress: undefined,
  }))];
  const results: EvaluatedAlert[] = [];
  const live = matching.find((o) => o.vehiclePresent);
  let best: EvaluatedAlert | null = null;
  for (const observation of matching) {
    const calls = observation.calls?.filter((call) => sameTrip(call.stopId, favorite.departure_stop_id) &&
      (!call.arrivalStopId || call.arrivalStopId === favorite.arrival_stop_id) && (call.stopSequence == null || favorite.departure_sequence == null || call.stopSequence === favorite.departure_sequence)) ?? [];
    const call = calls.length === 1 ? calls[0] : null;
    if (call?.cancelled) continue;
    const expected = call?.expected ?? (call?.delay != null
      ? Date.parse(favorite.scheduled_departure_at) / 1000 + call.delay : null);
    const delta = expected == null ? null : expected - now;
    const minutes = delta !== null && delta >= 0 ? Math.ceil(delta / 60) : null;
    const stops = stopsRemaining(observation, favorite, pattern);
    if (stops !== null && stops < 0) continue; // operator confirms boarding already passed
    // A known departure in the past must never become an approaching alert.
    if (delta !== null && delta < 0) continue;
    if ((minutes !== null && minutes <= preferences.lead_minutes) ||
      (stops !== null && stops >= 1 && stops <= preferences.stops_before)) {
      const candidate = { kind: "bus_approaching" as const, source: observation.source, minutes, stops };
      if (!best || (candidate.minutes !== null && (best.minutes === null || candidate.minutes < best.minutes))) best = candidate;
    }
  }
  if (best && preferences.approaching) results.push(best);
  // Avoid a simultaneous pair of pushes when availability first appears close to boarding.
  else if (live && preferences.live_started && !favorite.live_started_delivered) results.push({ kind: "trip_live_started", source: live.source, minutes: null, stops: null });
  return results;
}

export async function favoriteEventKey(favorite: FavoriteCandidate, kind: string): Promise<string> {
  const key = JSON.stringify([kind, favorite.network_id, favorite.trip_id, favorite.departure_stop_id, favorite.service_date]);
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(key));
  return `${kind}:v1:${Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, "0")).join("")}`;
}

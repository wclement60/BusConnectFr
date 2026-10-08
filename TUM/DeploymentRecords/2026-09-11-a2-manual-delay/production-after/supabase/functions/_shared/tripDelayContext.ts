import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

type Database = ReturnType<typeof createClient>;
export type TripDelayContext = {
  routeId: string;
  stopTimesTripId?: string;
  departureTime?: string;
  fromStop?: string;
  toStop?: string;
};

export class TripDelayLookupError extends Error {
  status: number;
  constructor(message: string, status = 503) {
    super(message);
    this.status = status;
  }
}

type CitywayLine = {
  Id: number;
  Number?: string;
  NetworkId?: number;
  Network?: { Id?: number };
  LineDirections?: { Direction?: number; LineId?: number }[];
};
type Schedule = {
  stopHours?: {
    order?: number;
    stop?: { name?: string };
    hours?: {
      dateTime?: string;
      destination?: { vehicleJourneyId?: number | string; id?: number | string };
    }[];
  }[];
};

// Cityway timestamps are local schedule times, without a timezone suffix.
function localScheduleMillis(value: string): number {
  const match = /^(\d{4}-\d{2}-\d{2})T(\d{2}):(\d{2}):(\d{2})/.exec(value);
  return match ? Date.parse(`${match[0]}Z`) : NaN;
}

function contextFromSchedule(
  schedule: Schedule,
  tripId: string,
  serviceDate: string,
  routeId: string,
): TripDelayContext | null {
  const dayStart = Date.parse(`${serviceDate}T00:00:00Z`);
  const calls: { order: number; time: string; millis: number; name: string }[] = [];
  for (const row of schedule.stopHours ?? []) {
    if (!Number.isFinite(row.order)) continue;
    for (const hour of row.hours ?? []) {
      // destination.id identifies a destination, not the vehicle journey.
      const journeyId = hour.destination?.vehicleJourneyId;
      if (String(journeyId) !== tripId || !hour.dateTime) continue;
      const millis = localScheduleMillis(hour.dateTime);
      if (!Number.isFinite(millis)) continue;
      calls.push({
        order: row.order!, time: hour.dateTime.slice(11, 16), millis,
        name: row.stop?.name?.trim() || "?",
      });
    }
  }
  calls.sort((a, b) => a.order - b.order || a.millis - b.millis);
  if (calls.length === 0) return null;
  // A next-day morning course is not proof of membership in this service day.
  // Permit overnight arrivals only when the course starts on the requested day.
  if (!(calls[0].millis >= dayStart && calls[0].millis < dayStart + 24 * 3600_000)
    || calls.some(call => call.millis < dayStart || call.millis >= dayStart + 36 * 3600_000)) return null;
  return {
    routeId, departureTime: calls[0].time,
    fromStop: calls[0].name, toStop: calls[calls.length - 1].name,
  };
}

async function readCityway<T>(url: URL, signal: AbortSignal): Promise<T> {
  const response = await fetch(url, {
    headers: { Accept: "application/json" },
    signal: AbortSignal.any([signal, AbortSignal.timeout(8000)]),
  });
  if (!response.ok) throw new TripDelayLookupError(`Cityway returned ${response.status}`);
  return await response.json() as T;
}

/** Resolve the exact course without assuming a numeric Cityway ID is a GTFS ID. */
export async function resolveTripDelayContext(
  database: Database,
  tripId: string,
  networkId: string,
  serviceDate: string,
): Promise<TripDelayContext> {
  const { data: trips, error: tripError } = await database.from("trips")
    .select("route_id").eq("trip_id", tripId).eq("network_id", networkId).limit(1);
  if (tripError) throw new TripDelayLookupError(`Trip lookup failed: ${tripError.message}`);
  if (trips?.[0]?.route_id) return { routeId: trips[0].route_id, stopTimesTripId: tripId };

  if (!/^\d+$/.test(tripId) || !Number.isSafeInteger(Number(tripId)) || Number(tripId) <= 0) {
    throw new TripDelayLookupError("Route not found", 404);
  }
  const dateMillis = Date.parse(`${serviceDate}T00:00:00Z`);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(serviceDate) || !Number.isFinite(dateMillis)
    || new Date(dateMillis).toISOString().slice(0, 10) !== serviceDate) {
    throw new TripDelayLookupError("Invalid service date", 400);
  }

  const { data: mapping, error: mappingError } = await database.from("cityway_vj_trip_map")
    .select("trip_id,route_id").eq("network_id", networkId)
    .eq("service_date", serviceDate).eq("v_journey_id", Number(tripId)).limit(1);
  if (mappingError) throw new TripDelayLookupError(`Journey map lookup failed: ${mappingError.message}`);
  if (mapping?.[0]?.trip_id) {
    const mapped = mapping[0];
    const { data: mappedTrips, error } = await database.from("trips")
      .select("route_id").eq("network_id", networkId).eq("trip_id", mapped.trip_id).limit(1);
    if (error) throw new TripDelayLookupError(`Mapped trip lookup failed: ${error.message}`);
    const routeId = mappedTrips?.[0]?.route_id;
    if (routeId && (!mapped.route_id || routeId === mapped.route_id)) {
      return { routeId, stopTimesTripId: mapped.trip_id };
    }
  }

  // The map can lag behind a Cityway schedule publication. Current App Store
  // versions store the VJourneyId alone, so resolve it against the live catalogue.
  const { data: agencies, error: agencyError } = await database.from("agency")
    .select("network_code,cityway_base_url").eq("network_id", networkId).limit(1);
  if (agencyError) throw new TripDelayLookupError(`Agency lookup failed: ${agencyError.message}`);
  const agency = agencies?.[0];
  if (!agency?.network_code || !agency.cityway_base_url) {
    throw new TripDelayLookupError("Route not found", 404);
  }
  const base = new URL(agency.cityway_base_url);
  if (base.protocol !== "https:") throw new TripDelayLookupError("Invalid Cityway base URL");
  const { data: routes, error: routesError } = await database.from("routes")
    .select("route_id,route_short_name").eq("network_id", networkId).limit(1001);
  if (routesError) throw new TripDelayLookupError(`Routes lookup failed: ${routesError.message}`);
  if ((routes?.length ?? 0) > 1000) throw new TripDelayLookupError("Too many routes to resolve safely");
  const byNumber = new Map<string, string[]>();
  for (const route of routes ?? []) {
    const number = route.route_short_name?.trim().toUpperCase();
    if (!number) continue;
    byNumber.set(number, [...(byNumber.get(number) ?? []), route.route_id]);
  }

  const controller = new AbortController();
  const budget = setTimeout(() => controller.abort(), 20000);
  try {
    const catalogueURL = new URL("/api/transport/v3/line/GetLines/json", base);
    catalogueURL.searchParams.set("NetworkIds", String(agency.network_code));
    const catalogue = await readCityway<{ Data?: CitywayLine[]; StatusCode?: number }>(catalogueURL, controller.signal);
    if (!Array.isArray(catalogue.Data) || (catalogue.StatusCode && catalogue.StatusCode !== 200)) {
      throw new TripDelayLookupError("Invalid Cityway line catalogue");
    }
    const jobs: { lineId: number; direction: number; routeId: string }[] = [];
    const seen = new Set<string>();
    for (const line of catalogue.Data) {
      if (Number(line.NetworkId ?? line.Network?.Id) !== Number(agency.network_code)) continue;
      const matchingRoutes = byNumber.get(line.Number?.trim().toUpperCase() ?? "");
      // A route name collision must never pick an arbitrary favorite line.
      if (matchingRoutes?.length !== 1 || !Number.isSafeInteger(line.Id)) continue;
      const directions = line.LineDirections?.filter(row => row.LineId == null || row.LineId === line.Id).map(row => row.Direction)
        .filter((value): value is number => Number.isInteger(value) && value! > 0) ?? [];
      for (const direction of directions.length ? directions : [1, 2]) {
        const key = `${line.Id}|${direction}`;
        if (seen.has(key)) continue;
        seen.add(key);
        jobs.push({ lineId: line.Id, direction, routeId: matchingRoutes[0] });
      }
    }
    if (jobs.length > 128) throw new TripDelayLookupError("Too many Cityway schedules to resolve safely");
    let next = 0;
    let found: TripDelayContext | null = null;
    let lookupFailed = false;
    await Promise.all(Array.from({ length: Math.min(4, jobs.length) }, async () => {
      while (!found && !controller.signal.aborted && next < jobs.length) {
        const job = jobs[next++];
        const url = new URL(`/media/api/v1/fr/Schedules/Line/${job.lineId}`, base);
        for (const [key, value] of Object.entries({
          realTime: "true", direction: String(job.direction), vehicleJourneyId: "null",
          nbItems: "200", date: `${serviceDate}_00-00`, userId: "TSI_OISEMOB",
        })) url.searchParams.set(key, value);
        try {
          const schedule = await readCityway<Schedule>(url, controller.signal);
          if (!Array.isArray(schedule.stopHours)) throw new TripDelayLookupError("Invalid Cityway schedule");
          const match = contextFromSchedule(schedule, tripId, serviceDate, job.routeId);
          if (match && !found) {
            found = match;
            controller.abort(); // VJourneyId identifies this exact course; stop the remaining scans.
          }
        } catch {
          lookupFailed = true;
        }
      }
    }));
    if (found) return found;
    if (lookupFailed || controller.signal.aborted) throw new TripDelayLookupError("Cityway journey lookup unavailable");
    throw new TripDelayLookupError("Route not found", 404);
  } finally {
    clearTimeout(budget);
  }
}

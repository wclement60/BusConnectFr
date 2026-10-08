// Sync horaires Cityway → tables de mapping TUM.
// AXO d’abord (schedule_source = 'cityway'). Favoris inchangés (IDs TUM).
//
// POST body optionnel : { "network_id": "AXO" }
// Env : SUPABASE_URL, SB_SERVICE_KEY

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_KEY = Deno.env.get("SB_SERVICE_KEY")!;

const DEFAULT_BASE = "https://api.oisemob.cityway.fr";
const STOP_MATCH_METERS = 100;

type AgencyRow = {
  network_id: string;
  network_code: number | null;
  cityway_base_url: string | null;
  schedule_source: string | null;
};

type RouteRow = {
  route_id: string;
  route_short_name: string | null;
  route_long_name: string | null;
};

type StopRow = {
  stop_id: string;
  stop_name: string | null;
  stop_lat: number | null;
  stop_lon: number | null;
};

type TripRow = {
  trip_id: string;
  route_id: string;
  direction_id: number | null;
  trip_headsign: string | null;
};

type StopTimeRow = {
  trip_id: string;
  stop_sequence: number;
  departure_time: string | null;
  arrival_time: string | null;
};

function corsHeaders(): HeadersInit {
  return {
    "Access-Control-Allow-Origin": "*",
    "Access-Control-Allow-Headers":
      "authorization, x-client-info, apikey, content-type",
  };
}

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: { ...corsHeaders(), "Content-Type": "application/json" },
  });
}

function meters(
  a: { lat: number; lon: number },
  b: { lat: number; lon: number },
): number {
  const dy = (a.lat - b.lat) * 111_000;
  const dx = (a.lon - b.lon) * 111_000 *
    Math.cos((a.lat * Math.PI) / 180);
  return Math.hypot(dx, dy);
}

function clockToMins(raw: string | null | undefined): number | null {
  if (!raw) return null;
  const parts = raw.split(":").map((x) => parseInt(x, 10));
  if (parts.length < 2 || parts.some((n) => Number.isNaN(n))) return null;
  return (parts[0] % 24) * 60 + parts[1] + (parts[0] >= 24 ? 24 * 60 : 0);
}

function theoricToMins(v: number | null | undefined): number | null {
  if (v == null || Number.isNaN(v)) return null;
  return Math.trunc(v);
}

function normalizeName(s: string | null | undefined): string {
  return (s ?? "")
    .normalize("NFD")
    .replace(/\p{M}/gu, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, " ")
    .trim();
}

async function citywayGet<T>(
  base: string,
  path: string,
  params: Record<string, string | number>,
): Promise<T | null> {
  const url = new URL(base.replace(/\/$/, "") + path);
  for (const [k, v] of Object.entries(params)) {
    url.searchParams.set(k, String(v));
  }
  const res = await fetch(url, {
    headers: { Accept: "application/json" },
  });
  if (!res.ok) return null;
  return (await res.json()) as T;
}

type CwLinesResponse = {
  Data?: Array<{
    Id: number;
    Number?: string;
    Name?: string;
    Color?: string;
  }>;
};

type CwHoursResponse = {
  Data?: {
    Stops?: Array<{
      Id: number;
      Name?: string;
      Latitude?: number;
      Longitude?: number;
      LogicalId?: number;
      Order?: number;
    }>;
    VehicleJourneys?: Array<{
      Id: number;
      JourneyDirection?: number;
      JourneyDestination?: string;
    }>;
    Hours?: Array<{
      VehicleJourneyId?: number;
      Order?: number;
      StopId?: number;
      TheoricDepartureTime?: number | null;
      TheoricArrivalTime?: number | null;
    }>;
  };
};

type CwShapesResponse = {
  Data?: Array<{
    LineId: number;
    LineDirection: number;
    Color?: string;
    Shape?: string;
  }>;
};

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders() });
  }

  try {
    const body = req.method === "POST"
      ? await req.json().catch(() => ({}))
      : {};
    const onlyNetwork = typeof body.network_id === "string"
      ? body.network_id
      : "AXO";

    const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_KEY);

    const { data: agencies, error: agencyErr } = await supabase
      .from("agency")
      .select("network_id,network_code,cityway_base_url,schedule_source")
      .eq("network_id", onlyNetwork)
      .eq("schedule_source", "cityway");

    if (agencyErr) throw agencyErr;
    if (!agencies?.length) {
      return json({
        ok: false,
        error: `No cityway schedule_source agency for ${onlyNetwork}`,
      }, 404);
    }

    const agency = agencies[0] as AgencyRow;
    if (!agency.network_code || !agency.cityway_base_url) {
      return json({
        ok: false,
        error: "network_code / cityway_base_url missing",
      }, 400);
    }

    const base = agency.cityway_base_url || DEFAULT_BASE;
    const networkId = agency.network_id;
    const today = new Date().toISOString().slice(0, 10);

    const { data: routes, error: routesErr } = await supabase
      .from("routes")
      .select("route_id,route_short_name,route_long_name")
      .eq("network_id", networkId);
    if (routesErr) throw routesErr;

    const { data: stops, error: stopsErr } = await supabase
      .from("stops")
      .select("stop_id,stop_name,stop_lat,stop_lon")
      .eq("network_id", networkId);
    if (stopsErr) throw stopsErr;

    const gtfsStops = (stops ?? []) as StopRow[];
    const routeByNumber = new Map<string, RouteRow>();
    for (const r of (routes ?? []) as RouteRow[]) {
      const num = (r.route_short_name || r.route_id || "").trim().toUpperCase();
      if (num) routeByNumber.set(num, r);
    }

    const linesRes = await citywayGet<CwLinesResponse>(
      base,
      "/api/transport/v3/line/GetLines/json",
      { NetworkIds: agency.network_code },
    );
    const cwLines = linesRes?.Data ?? [];

    const summary = {
      network_id: networkId,
      service_date: today,
      lines: 0,
      routes_mapped: 0,
      stops_mapped: 0,
      shapes: 0,
      vj_mapped: 0,
      vj_unmatched: 0,
      skipped_lines: [] as string[],
    };

    for (const line of cwLines) {
      const number = (line.Number || "").trim().toUpperCase();
      const tumRoute = routeByNumber.get(number);
      if (!tumRoute) {
        summary.skipped_lines.push(number || String(line.Id));
        continue;
      }
      summary.lines++;

      await supabase.from("cityway_route_map").upsert({
        network_id: networkId,
        route_id: tumRoute.route_id,
        cityway_line_id: line.Id,
        line_number: line.Number ?? number,
        updated_at: new Date().toISOString(),
      }, { onConflict: "network_id,route_id" });
      summary.routes_mapped++;

      // Shapes (2 sens)
      const shapesRes = await citywayGet<CwShapesResponse>(
        base,
        "/api/transport/v3/line/GetLinesShapes/json",
        { LineIds: line.Id },
      );
      for (const sh of shapesRes?.Data ?? []) {
        if (!sh.Shape) continue;
        const directionId = Math.max(0, (sh.LineDirection ?? 1) - 1);
        await supabase.from("cityway_line_shapes").upsert({
          network_id: networkId,
          route_id: tumRoute.route_id,
          direction_id: directionId,
          cityway_line_id: sh.LineId,
          color: sh.Color ?? null,
          shape_wkt: sh.Shape,
          updated_at: new Date().toISOString(),
        }, { onConflict: "network_id,route_id,direction_id" });
        summary.shapes++;
      }

      // Trips + first/last stop times for this route (GTFS, pour mapping VJ)
      const { data: trips, error: tripsErr } = await supabase
        .from("trips")
        .select("trip_id,route_id,direction_id,trip_headsign")
        .eq("network_id", networkId)
        .eq("route_id", tumRoute.route_id);
      if (tripsErr) throw tripsErr;
      const tripRows = (trips ?? []) as TripRow[];
      if (!tripRows.length) continue;

      const tripIds = tripRows.map((t) => t.trip_id);
      // PostgREST : charger les stop_times par paquets (évite URL / payload trop gros).
      const byTrip = new Map<string, StopTimeRow[]>();
      const CHUNK = 40;
      for (let i = 0; i < tripIds.length; i += CHUNK) {
        const slice = tripIds.slice(i, i + CHUNK);
        const { data: stopTimes, error: stErr } = await supabase
          .from("stop_times")
          .select("trip_id,stop_sequence,departure_time,arrival_time")
          .eq("network_id", networkId)
          .in("trip_id", slice);
        if (stErr) throw stErr;
        for (const st of (stopTimes ?? []) as StopTimeRow[]) {
          const list = byTrip.get(st.trip_id) ?? [];
          list.push(st);
          byTrip.set(st.trip_id, list);
        }
      }

      type TripClock = {
        trip: TripRow;
        dep: number;
        arr: number | null;
      };
      const clocks: TripClock[] = [];
      for (const trip of tripRows) {
        const sts = (byTrip.get(trip.trip_id) ?? [])
          .slice()
          .sort((a, b) => a.stop_sequence - b.stop_sequence);
        if (!sts.length) continue;
        const dep = clockToMins(sts[0].departure_time ?? sts[0].arrival_time);
        const arr = clockToMins(
          sts[sts.length - 1].arrival_time ??
            sts[sts.length - 1].departure_time,
        );
        if (dep == null) continue;
        clocks.push({ trip, dep, arr });
      }

      // Mapping arrêts + VJ pour les 2 sens (sets partagés anti-homonymes).
      const usedGtfsStopIds = new Set<string>();
      const usedCitywayStopIds = new Set<number>();
      // Précharger ce qui existe déjà pour ne pas écraser cregamb2↔81888.
      {
        const { data: existing } = await supabase
          .from("cityway_stop_map")
          .select("stop_id,cityway_stop_id")
          .eq("network_id", networkId);
        for (const row of existing ?? []) {
          if (row.stop_id) usedGtfsStopIds.add(row.stop_id as string);
          if (row.cityway_stop_id != null) {
            usedCitywayStopIds.add(Number(row.cityway_stop_id));
          }
        }
      }

      for (const direction of [1, 2]) {
        const hoursRes = await citywayGet<CwHoursResponse>(
          base,
          "/api/transport/v3/timetable/GetLineHours/json",
          { LineId: line.Id, Direction: direction },
        );
        const data = hoursRes?.Data;
        if (!data) continue;

        // Stops mapping — 1 Cityway Id ↔ 1 stop_id TUM.
        // Ne pas réutiliser un stop_id déjà mappé : sinon cregamb2 mange 81888
        // et 81889 (même GPS « Gambetta ») et le 2e passage disparaît.
        for (const cs of data.Stops ?? []) {
          if (cs.Latitude == null || cs.Longitude == null) continue;
          if (usedCitywayStopIds.has(cs.Id)) continue;
          const cName = normalizeName(cs.Name);
          type Cand = { stop: StopRow; score: number };
          const cands: Cand[] = [];
          for (const gs of gtfsStops) {
            if (gs.stop_lat == null || gs.stop_lon == null) continue;
            const d = meters(
              { lat: cs.Latitude, lon: cs.Longitude },
              { lat: gs.stop_lat, lon: gs.stop_lon },
            );
            if (d > STOP_MATCH_METERS) continue;
            const gName = normalizeName(gs.stop_name);
            const nameBonus = cName && gName &&
                (cName.includes(gName.split(" ")[0]) ||
                  gName.includes(cName.split(" ")[0]))
              ? -15
              : 0;
            cands.push({ stop: gs, score: d + nameBonus });
          }
          cands.sort((a, b) => a.score - b.score);
          const chosen = cands.find((c) => !usedGtfsStopIds.has(c.stop.stop_id));
          if (!chosen) continue;
          usedGtfsStopIds.add(chosen.stop.stop_id);
          usedCitywayStopIds.add(cs.Id);
          await supabase.from("cityway_stop_map").upsert({
            network_id: networkId,
            stop_id: chosen.stop.stop_id,
            cityway_stop_id: cs.Id,
            cityway_logical_id: cs.LogicalId ?? null,
            stop_name: cs.Name ?? chosen.stop.stop_name,
            updated_at: new Date().toISOString(),
          }, { onConflict: "network_id,stop_id" });
          summary.stops_mapped++;
        }

        // VJ → trip_id
        const depByVj = new Map<number, number>();
        const arrByVj = new Map<number, number>();
        const orders = new Map<number, number>();
        for (const h of data.Hours ?? []) {
          const vj = h.VehicleJourneyId;
          if (vj == null) continue;
          const order = h.Order ?? 0;
          const prev = orders.get(vj) ?? -1;
          if (order === 1) {
            const dep = theoricToMins(h.TheoricDepartureTime) ??
              theoricToMins(h.TheoricArrivalTime);
            if (dep != null) depByVj.set(vj, dep);
          }
          if (order >= prev) {
            orders.set(vj, order);
            const arr = theoricToMins(h.TheoricArrivalTime) ??
              theoricToMins(h.TheoricDepartureTime);
            if (arr != null) arrByVj.set(vj, arr);
          }
        }

        const preferredDir = direction - 1;
        for (const vj of data.VehicleJourneys ?? []) {
          const dep = depByVj.get(vj.Id);
          if (dep == null) {
            summary.vj_unmatched++;
            continue;
          }
          const arr = arrByVj.get(vj.Id) ?? null;

          let best: { tripId: string; cost: number; dir: number | null } | null =
            null;
          for (const c of clocks) {
            const dDep = Math.min(
              Math.abs(c.dep - dep),
              Math.abs(c.dep + 24 * 60 - dep),
            );
            if (dDep > 8) continue;
            let cost = dDep * 3;
            if (arr != null && c.arr != null) {
              const dArr = Math.abs(c.arr - arr);
              if (dArr > 15) continue;
              cost += dArr;
            } else {
              cost += 8;
            }
            if (c.trip.direction_id === preferredDir) cost -= 1;
            if (!best || cost < best.cost) {
              best = {
                tripId: c.trip.trip_id,
                cost,
                dir: c.trip.direction_id,
              };
            }
          }

          if (!best) {
            summary.vj_unmatched++;
            continue;
          }

          await supabase.from("cityway_vj_trip_map").upsert({
            network_id: networkId,
            service_date: today,
            v_journey_id: vj.Id,
            trip_id: best.tripId,
            route_id: tumRoute.route_id,
            direction_id: best.dir,
            cityway_line_id: line.Id,
            departure_mins: dep,
            updated_at: new Date().toISOString(),
          }, { onConflict: "network_id,service_date,v_journey_id" });
          summary.vj_mapped++;
        }
      }
    }

    return json({ ok: true, summary });
  } catch (e) {
    console.error(e);
    return json({
      ok: false,
      error: e instanceof Error ? e.message : String(e),
    }, 500);
  }
});

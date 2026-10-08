import GtfsRealtimeBindings from "https://esm.sh/gtfs-realtime-bindings@1.1.1";
import { unzipSync } from "https://esm.sh/fflate@0.8.2";
import { epochSeconds, type LiveObservation } from "./favoriteTripAlerts.ts";

// All provider IO is bounded and shared by endpoint/network, never by account.
const HTTP_TIMEOUT_MS = 8_000;
const number = (value: unknown): number | null => value == null || value === "" || !Number.isFinite(Number(value)) ? null : Number(value);
const coordinates = (latitude: unknown, longitude: unknown): boolean => {
  const lat=number(latitude),lon=number(longitude);
  return lat!==null && lon!==null && lat>=-90 && lat<=90 && lon>=-180 && lon<=180;
};
// protobufjs puts absent scalar defaults on the prototype. They are NOT data.
const own = (object: Record<string, unknown> | null | undefined, ...keys: string[]): unknown => {
  for (const key of keys) if (object && Object.hasOwn(object,key)) return object[key];
  return undefined;
};

// deno-lint-ignore no-explicit-any
export function parseGTFS(feed: any): LiveObservation[] {
  const observations: LiveObservation[] = [];
  for (const entity of feed.entity ?? feed.Entity ?? []) {
    const vehicle = entity.vehicle;
    const update = entity.tripUpdate ?? entity.trip_update;
    for (const [item, present] of [[vehicle, true], [update, false]] as const) {
      if (!item) continue;
      const trip = item.trip ?? {};
      const tripId = own(trip,"tripId","trip_id");
      if (!tripId) continue;
      const day = own(trip,"startDate","start_date");
      const date = typeof day === "string" && /^\d{8}$/.test(day) ? `${day.slice(0,4)}-${day.slice(4,6)}-${day.slice(6,8)}` : null;
      const relation = own(trip,"scheduleRelationship","schedule_relationship");
      observations.push({
        source: "gtfs", tripId: String(tripId), routeId: String(own(trip,"routeId","route_id") ?? "") || null,
        directionId: number(own(trip,"directionId","direction_id")), serviceDate: date,
        timestamp: epochSeconds(own(item,"timestamp") ?? (!present ? own(feed.header,"timestamp") : null)),
        vehiclePresent: present && coordinates(own(item.position,"latitude"),own(item.position,"longitude")),
        stopId: String(own(item,"stopId","stop_id") ?? "") || null, stopSequence: number(own(item,"currentStopSequence","current_stop_sequence")),
        currentStatus: own(item,"currentStatus","current_status") != null ? String(own(item,"currentStatus","current_status")) : null,
        cancelled: relation === 3 || relation === 7 || relation === "CANCELED" || relation === "DELETED",
        // Only an actual stop-time update can supply an ETA. A schedule alone cannot.
        calls: (item.stopTimeUpdate ?? item.stop_time_update ?? []).map((call: Record<string, any>) => {
          const event = call.departure ?? call.arrival ?? {};
          const relation = own(call,"scheduleRelationship","schedule_relationship");
          return { stopId: String(own(call,"stopId","stop_id") ?? ""), stopSequence: number(own(call,"stopSequence","stop_sequence")),
            expected: epochSeconds(own(event,"time")), delay: number(own(event,"delay")), cancelled: relation === 1 || relation === "SKIPPED" };
        }),
      });
    }
  }
  return observations;
}

function tag(xml: string, name: string): string | null {
  const value = new RegExp(`<(?:[\\w.-]+:)?${name}\\b[^>]*>([^<]*)<\\/(?:[\\w.-]+:)?${name}>`, "i").exec(xml)?.[1];
  return value?.trim().replace(/&amp;/g, "&").replace(/&lt;/g, "<").replace(/&gt;/g, ">") ?? null;
}

function blocks(xml: string, name: string): string[] {
  const regex = new RegExp(`<(?:[\\w.-]+:)?${name}\\b[^>]*>([\\s\\S]*?)<\\/(?:[\\w.-]+:)?${name}>`, "gi");
  return [...xml.matchAll(regex)].map((match) => match[1]);
}

export function parseSIRI(xml: string): LiveObservation[] {
  const output: LiveObservation[] = [];
  for (const [kind, vehiclePresent] of [["VehicleActivity", true], ["EstimatedVehicleJourney", false], ["MonitoredStopVisit", false]] as const) {
    const frames = kind === "EstimatedVehicleJourney" ? blocks(xml,"EstimatedJourneyVersionFrame") : [];
    const scopes = frames.length ? frames : [xml];
    for (const scope of scopes) for (const block of blocks(scope, kind)) {
      const tripId = tag(block, "DatedVehicleJourneyRef") ?? tag(block, "VehicleJourneyRef");
      if (!tripId) continue;
      const callBlocks = [...blocks(block, "EstimatedCall"), ...blocks(block, "MonitoredCall"), ...blocks(block, "OnwardCall")];
      output.push({
        source: "siri", tripId, routeId: tag(block, "LineRef"),
        // SIRI DirectionRef is often a free-form operator label, not GTFS 0/1.
        timestamp: epochSeconds(tag(block, "RecordedAtTime") ?? (!vehiclePresent
          ? tag(scope.split(/<(?:[\w.-]+:)?EstimatedVehicleJourney\b/)[0],"RecordedAtTime") ?? tag(xml, "ResponseTimestamp") : null)),
        vehiclePresent: vehiclePresent && coordinates(tag(block, "Latitude"),tag(block, "Longitude")),
        cancelled: tag(block.split(/<(?:[\w.-]+:)?(?:EstimatedCalls|RecordedCalls|OnwardCalls|MonitoredCall|EstimatedCall|OnwardCall)\b/)[0], "Cancellation") === "true",
        calls: callBlocks.map((call) => ({
          stopId: tag(call, "StopPointRef") ?? "", expected: epochSeconds(tag(call, "ExpectedDepartureTime") ?? tag(call, "ExpectedArrivalTime")),
          cancelled: tag(call, "Cancellation") === "true" || tag(call, "DepartureStatus") === "cancelled",
        })),
      });
    }
  }
  return output;
}

// deno-lint-ignore no-explicit-any
export function parseAdminVehicles(rows: any[]): LiveObservation[] {
  return rows.filter((row) => row.trip_id && row.is_active === true).map((row) => ({
    source: "admin", tripId: String(row.trip_id), routeId: row.route_id,
    directionId: number(row.direction_id), timestamp: epochSeconds(row.updated_at), serviceDate: row.service_date,
    vehiclePresent: coordinates(row.latitude ?? row.lat,row.longitude ?? row.lon),
    stopId: row.stop_id, stopSequence: number(row.stop_sequence), currentStatus: row.current_status,
  }));
}

type ProviderEndpoint = { url: string; type: "gtfs" | "siri" };
// deno-lint-ignore no-explicit-any
export function providerEndpoints(config: any, proxyBase: string): ProviderEndpoint[] {
  const endpoints: ProviderEndpoint[] = [];
  const add = (url: unknown, params: Record<string, unknown> | null, type: "gtfs" | "siri", proxy: boolean, vehicle: boolean) => {
    if (typeof url !== "string" || !url.trim()) return;
    let target: URL;
    try { target = new URL(url); } catch { return; }
    if (target.protocol !== "https:") return;
    for (const [key, value] of Object.entries(params ?? {})) if (value != null) target.searchParams.set(key, String(value));
    let result = target.toString();
    if (proxy) {
      const path = type === "gtfs" ? (vehicle ? "/gtfs-rt/vehicle-positions" : "/gtfs-rt/trip-updates")
        : (vehicle ? "/siri/vehicle-monitoring" : "/siri/stop-monitoring");
      result = `${proxyBase}${path}?url=${encodeURIComponent(result)}`;
    }
    endpoints.push({ url: result, type });
  };
  if (config.has_gtfs_rt_vp_api) add(config.vp_gtfs_rt_url, config.vp_params, "gtfs", config.vp_requires_api_key === true, true);
  if (config.has_siri_vm_api) add(config.vp_siri_vm_url, config.vp_params, "siri", config.vp_requires_api_key === true, true);
  if (config.has_gtfs_rt_api) add(config.gtfs_rt_url, config.gtfs_rt_params, "gtfs", config.requires_api_key === true, false);
  if (config.has_siri_api) add(config.siri_api_url, config.siri_api_params, "siri", config.requires_api_key === true, false);
  for (const subnet of config.subnetworks ?? []) {
    for (const [entry, vehicle] of [[subnet.vehiclePosition, true], [subnet.realtime, false]] as const) {
      if (!entry?.url) continue;
      const type = String(entry.type ?? "").toLowerCase();
      if (type.includes("gtfs")) add(entry.url, entry.params, "gtfs", entry.requiresApiKey === true, vehicle);
      else if (type.includes("siri")) add(entry.url, entry.params, "siri", entry.requiresApiKey === true, vehicle);
    }
  }
  return [...new Map(endpoints.map((entry) => [entry.url, entry])).values()];
}

export async function fetchProvider(endpoint: ProviderEndpoint): Promise<LiveObservation[]> {
  const response = await fetch(endpoint.url, { signal: AbortSignal.timeout(HTTP_TIMEOUT_MS), headers: { accept: "application/json, application/xml, application/x-protobuf" } });
  if (!response.ok) throw new Error(`Realtime HTTP ${response.status}`);
  let bytes = new Uint8Array(await response.arrayBuffer());
  if (endpoint.type === "siri") {
    if (bytes[0] === 0x50 && bytes[1] === 0x4b) {
      let extractedBytes=0;
      const entries = unzipSync(bytes,{filter:(file) => {
        if (!file.name.toLowerCase().endsWith(".xml") || file.originalSize>20*1024*1024) return false;
        extractedBytes+=file.originalSize;
        return extractedBytes<=30*1024*1024;
      }});
      const xmlFiles = Object.entries(entries).filter(([name]) => name.toLowerCase().endsWith(".xml"));
      return xmlFiles.flatMap(([, data]) => parseSIRI(decodeXML(data)));
    }
    return parseSIRI(decodeXML(bytes));
  }
  const text = new TextDecoder().decode(bytes);
  if (text.trimStart().startsWith("{")) return parseGTFS(JSON.parse(text));
  return parseGTFS(GtfsRealtimeBindings.transit_realtime.FeedMessage.decode(bytes));
}

function decodeXML(bytes: Uint8Array): string {
  const prefix = new TextDecoder().decode(bytes.slice(0,200));
  const latin = /encoding\s*=\s*["'](?:iso-8859-1|windows-1252)["']/i.test(prefix);
  return new TextDecoder(latin ? "iso-8859-1" : "utf-8").decode(bytes);
}

export type CitywayMapping = { tripId: string; routeId: string; serviceDate: string; vJourneyId: number; lineId: number };

/** Cityway sometimes supplies .NET epochs or Paris civil times without offset.
 * Respect explicit offsets literally; ambiguous DST folds are not guessed.
 */
export function citywayEpoch(raw: unknown): number | null {
  if (typeof raw !== "string") return epochSeconds(raw);
  const dotnet = /^\/Date\((\d+)(?:[+-]\d{4})?\)\/$/.exec(raw);
  if (dotnet) return Number(dotnet[1]) / 1000;
  const civil = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.\d+)?$/.exec(raw);
  if (!civil) return epochSeconds(raw);
  const [year,month,day,hour,minute,second] = civil.slice(1).map(Number);
  const nominal = Date.UTC(year,month-1,day,hour,minute,second) / 1000;
  const formatter = new Intl.DateTimeFormat("sv-SE", { timeZone: "Europe/Paris", year:"numeric",month:"2-digit",day:"2-digit",hour:"2-digit",minute:"2-digit",second:"2-digit",hourCycle:"h23" });
  const candidates = [nominal-3600,nominal-7200].filter((epoch) =>
    formatter.format(new Date(epoch*1000)).replace(" ","T") === raw.slice(0,19));
  return candidates.length === 1 ? candidates[0] : null;
}
// deno-lint-ignore no-explicit-any
export function parseCityway(payload: any, mapping: CitywayMapping, stops: Map<string, string>, channelLineId?: number): LiveObservation | null {
  if (number(payload.VJourneyId) !== mapping.vJourneyId) return null;
  const line = channelLineId ?? number(payload.LineId);
  if (line != null && line !== mapping.lineId) return null;
  return {
    source: "cityway", tripId: mapping.tripId, routeId: mapping.routeId, serviceDate: mapping.serviceDate,
    timestamp: citywayEpoch(payload.RecordedAtTime), directionId: payload.Direction == null ? null : Number(payload.Direction) - 1,
    vehiclePresent: coordinates(payload.Latitude,payload.Longitude),
    calls: (payload.StopTimeList ?? []).filter((call: Record<string, unknown>) => call.IsMonitored !== false).map((call: Record<string, unknown>) => ({
      stopId: stops.get(String(call.StopPointId)) ?? "", expected: citywayEpoch(call.ExpectedTime), cancelled: call.IsCancelled === true,
    })),
  };
}

/** One short-lived SignalR subscription for ALL eligible lines on one host.
 * It reuses the operator's existing initial snapshot; no Supabase GPS history.
 */
export async function fetchCitywaySnapshot(base: string, mappings: CitywayMapping[], stops: Map<string, string>): Promise<LiveObservation[]> {
  const host = new URL(base);
  if (host.protocol !== "https:" || !host.hostname.endsWith(".cityway.fr")) return [];
  const cleanBase = base.replace(/\/+$/, "");
  const response = await fetch(`${cleanBase}/sdh/vehicles/negotiate?negotiateVersion=1`, { method: "POST", signal: AbortSignal.timeout(HTTP_TIMEOUT_MS) });
  if (!response.ok) throw new Error(`Cityway negotiation HTTP ${response.status}`);
  const handshake = await response.json();
  const token = handshake.connectionToken ?? handshake.connectionId;
  if (!token) return [];
  const url = new URL(`${cleanBase}/sdh/vehicles`);
  url.protocol = "wss:"; url.searchParams.set("id", token);
  return await new Promise((resolve) => {
    const socket = new WebSocket(url);
    const vehicles = new Map<string, LiveObservation>();
    let buffer = "";
    let joined = false;
    let finished = false;
    const done = () => {
      if (finished) return;
      finished = true; clearTimeout(timeout);
      try { socket.close(); } catch { /* socket may still be connecting */ }
      resolve([...vehicles.values()]);
    };
    const timeout = setTimeout(done, 5_000);
    socket.onopen = () => socket.send(JSON.stringify({ protocol: "json", version: 1 }) + "\u001e");
    socket.onerror = done; socket.onclose = done;
    socket.onmessage = (event) => {
      if (typeof event.data !== "string") return;
      buffer += event.data;
      const messages = buffer.split("\u001e"); buffer = messages.pop() ?? "";
      for (const message of messages) {
        if (!message.trim()) continue;
        try {
          const frame = JSON.parse(message);
          if (!joined && frame.type == null && !frame.error) {
            joined = true;
            let id = 0;
            for (const lineId of new Set(mappings.map((m) => m.lineId))) for (const direction of [1,2]) {
              socket.send(JSON.stringify({ type: 1, invocationId: String(++id), target: "Join", arguments: [`#lineId:${lineId}:${direction}`] }) + "\u001e");
            }
          }
          if (frame.type === 6) { socket.send('{"type":6}\u001e'); continue; }
          if (!["dataReceived", "obsoleteReceived"].includes(frame.target)) continue;
          const payload = typeof frame.arguments?.[1] === "string" ? JSON.parse(frame.arguments[1]) : frame.arguments?.[1];
          if (!payload) continue;
          const channel = /^#lineId:(\d+):[12]$/.exec(String(frame.arguments?.[0] ?? ""));
          const channelLineId = channel ? Number(channel[1]) : undefined;
          for (const mapping of mappings.filter((m) => m.vJourneyId === number(payload.VJourneyId))) {
            const key = `${mapping.tripId}|${payload.VehicleRef ?? mapping.vJourneyId}`;
            if (frame.target === "obsoleteReceived") vehicles.delete(key);
            else {
              const observation = parseCityway(payload, mapping, stops, channelLineId);
              if (observation) vehicles.set(key, observation);
            }
          }
        } catch { /* partial/malformed provider frames never imply availability */ }
      }
    };
  });
}

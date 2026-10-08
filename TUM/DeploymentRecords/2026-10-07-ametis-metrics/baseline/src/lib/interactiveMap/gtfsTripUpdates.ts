import "server-only";

import GtfsRealtimeBindings from "gtfs-realtime-bindings";
import type { MapFeedEndpoint, MapNetworkConfig } from "./catalog";
import type { MapVehicleSelection } from "./timeline";
import type { MapVehicleStop, MapVehicleStopsResponse } from "./types";
import { mapGtfsClock, mapGtfsSeconds, mapServiceDate, mapStopSequence } from "./gtfsJourneyTime";
import { getGtfsContext } from "@/lib/gtfs/public";
import { readPublicMapTrip } from "./publicData";

type Row = Record<string, unknown>;
type StopUpdate = { id: string; sequence: number | null; relationship: number; time: number | null; delay: number | null };
export type MapTripUpdate = {
  tripId: string; routeId: string; vehicleId: string; serviceDate: string | null; tripStartTime: string | null;
  recordedAt: string; relationship: number; delay: number | null; stops: StopUpdate[];
};
export type MapTripUpdateFeed = { recordedAt: string; trips: Map<string, MapTripUpdate[]> };
const MAX_BYTES = 24 * 1024 * 1024;
const MAX_AGE = 120_000;
const CACHE_MS = 10_000;
const MAX_FEEDS = 16;
const row = (value: unknown): Row => value && typeof value === "object" && !Array.isArray(value) ? value as Row : {};
const text = (value: unknown): string => typeof value === "string" || typeof value === "number" ? String(value).trim() : "";
const array = (value: unknown): unknown[] => Array.isArray(value) ? value : [];
function number(value: unknown): number | null {
  if (value == null || value === "" || typeof value === "boolean") return null;
  const numeric = Number(value);
  return Number.isSafeInteger(numeric) ? numeric : null;
}
function instant(value: unknown): string | null {
  const seconds = number(value);
  if (seconds === null || seconds <= 0 || seconds > 253402300799) return null;
  return new Date(seconds * 1000).toISOString();
}
function recent(value: string, now = Date.now()): boolean {
  const age = now - Date.parse(value);
  return Number.isFinite(age) && age >= -60_000 && age <= MAX_AGE;
}
function relation(value: unknown, stop = false): number {
  if (value == null) return 0;
  const numeric = number(value);
  if (numeric !== null) return numeric;
  const labels: Record<string, number> = stop ? { SCHEDULED: 0, SKIPPED: 1, NO_DATA: 2, UNSCHEDULED: 3 }
    : { SCHEDULED: 0, ADDED: 1, UNSCHEDULED: 2, CANCELED: 3, DUPLICATED: 6, DELETED: 7, NEW: 8, REPLACEMENT: 9 };
  return labels[text(value)] ?? -1;
}

/** The protobuf's optional defaults stay absent; zero delay is real data. */
export function parseMapTripUpdates(bytes: Uint8Array): MapTripUpdateFeed {
  if (bytes.byteLength > MAX_BYTES) throw new Error("Flux trop volumineux");
  const source = new TextDecoder().decode(bytes);
  const feed = source.trimStart().startsWith("{") ? row(JSON.parse(source))
    : row(GtfsRealtimeBindings.transit_realtime.FeedMessage.toObject(
      GtfsRealtimeBindings.transit_realtime.FeedMessage.decode(bytes), { longs: String, defaults: false }));
  const header = row(feed.header);
  const recordedAt = instant(header.timestamp);
  // A differential feed needs retained entity state; never treat it as a full snapshot.
  if (!recordedAt || !Array.isArray(feed.entity) || [1, "1", "DIFFERENTIAL"].includes(header.incrementality as string | number)) throw new Error("Flux TripUpdates incomplet");
  if (feed.entity.length > 30_000) throw new Error("Flux trop volumineux");
  const trips = new Map<string, MapTripUpdate[]>();
  for (const raw of feed.entity) {
    const entity = row(raw);
    if (entity.isDeleted === true || entity.is_deleted === true) continue;
    const update = row(entity.tripUpdate ?? entity.trip_update), trip = row(update.trip), vehicle = row(update.vehicle);
    const tripId = text(trip.tripId ?? trip.trip_id), rawDate = trip.startDate ?? trip.start_date, rawStart = trip.startTime ?? trip.start_time;
    const serviceDate = mapServiceDate(rawDate, true), tripStartTime = mapGtfsClock(rawStart);
    const timestamp = update.timestamp == null ? recordedAt : instant(update.timestamp);
    if (!timestamp) continue;
    const relationship = relation(trip.scheduleRelationship ?? trip.schedule_relationship);
    if (!tripId || tripId.length > 200 || rawDate != null && !serviceDate || rawStart != null && !tripStartTime || ![0, 3, 7].includes(relationship)) continue;
    const rawStops = array(update.stopTimeUpdate ?? update.stop_time_update);
    if (rawStops.length > 1000) continue;
    const stops: StopUpdate[] = rawStops.map(rawStop => {
      const stop = row(rawStop), departure = row(stop.departure), arrival = row(stop.arrival);
      const event = departure.time != null || departure.delay != null ? departure : arrival;
      const epoch = instant(event.time);
      return { id: text(stop.stopId ?? stop.stop_id), sequence: mapStopSequence(stop.stopSequence ?? stop.stop_sequence),
        relationship: relation(stop.scheduleRelationship ?? stop.schedule_relationship, true),
        time: epoch ? Date.parse(epoch) : null, delay: number(event.delay) };
    });
    const value: MapTripUpdate = { tripId, routeId: text(trip.routeId ?? trip.route_id), vehicleId: text(vehicle.id), serviceDate, tripStartTime,
      recordedAt: timestamp, relationship, delay: number(update.delay), stops };
    trips.set(tripId, [...(trips.get(tripId) ?? []), value]);
  }
  return { recordedAt, trips };
}

/** Exact identity only; two unresolved instances of a trip are deliberately ambiguous. */
export function selectMapTripUpdate(feed: MapTripUpdateFeed, selection: MapVehicleSelection, nativeVehicleId = selection.vehicleId, now = Date.now()): MapTripUpdate | null {
  if (!selection.journeyId || !recent(feed.recordedAt, now)) return null;
  const candidates = (feed.trips.get(selection.journeyId) ?? []).filter(update => {
    if (!recent(update.recordedAt, now)) return false;
    if (update.vehicleId && update.vehicleId !== nativeVehicleId) return false;
    if (selection.routeId && update.routeId && selection.routeId !== update.routeId) return false;
    if (selection.serviceDate && update.serviceDate && selection.serviceDate !== update.serviceDate) return false;
    if (selection.tripStartTime && update.tripStartTime && selection.tripStartTime !== update.tripStartTime) return false;
    return true;
  });
  return candidates.length === 1 ? candidates[0] : null;
}

/** Join only exact unique visits. A prediction alone never proves passage. */
export function applyMapTripUpdate(base: MapVehicleStop[], update: MapTripUpdate, originalVisits: Pick<MapVehicleStop, "id" | "sequence">[] = base): MapVehicleStop[] {
  if ([3, 7].includes(update.relationship)) return base.map(stop => ({ ...stop, cancelled: true, expectedAt: null, timeKind: stop.scheduledAt ? "scheduled" : "unknown" }));
  const matched = new Map<number, StopUpdate>();
  let previous = -1;
  for (const stop of update.stops) {
    const original = originalVisits.filter(candidate =>
      (stop.sequence !== null ? candidate.sequence === stop.sequence && (!stop.id || candidate.id === stop.id) : Boolean(stop.id) && candidate.id === stop.id));
    if (original.length > 1) return [];
    if (!original.length) continue;
    const indexes = base.flatMap((candidate, index) =>
      (stop.sequence !== null ? candidate.sequence === stop.sequence && (!stop.id || candidate.id === stop.id) : Boolean(stop.id) && candidate.id === stop.id) ? [index] : []);
    // Removed calls are absent from the manual-filtered base. Ambiguous loops are not guessed.
    if (indexes.length === 0) continue;
    if (indexes.length !== 1 || indexes[0] <= previous || matched.has(indexes[0]) || ![0, 1, 2].includes(stop.relationship)) return [];
    previous = indexes[0]; matched.set(indexes[0], stop);
  }
  let delay = update.delay;
  if (delay !== null && Math.abs(delay) > 21600) delay = null;
  return base.flatMap((stop, index) => {
    const prediction = matched.get(index), scheduled = stop.scheduledAt ? Date.parse(stop.scheduledAt) : NaN;
    let expected: number | null = null;
    if (prediction?.relationship === 2) delay = null;
    else if (prediction?.relationship !== 1) {
      if (prediction?.time != null) {
        // Dated baseline rejects forecasts from another service day, even when the feed omits start_date.
        if (!Number.isFinite(scheduled) || Math.abs(prediction.time - scheduled) > 21_600_000) { delay = null; return []; }
        expected = prediction.time; delay = (expected - scheduled) / 1000;
      } else if (prediction?.delay != null) delay = Math.abs(prediction.delay) <= 21600 ? prediction.delay : null;
      if (expected === null && delay !== null && Number.isFinite(scheduled)) expected = scheduled + delay * 1000;
    }
    if (!prediction && expected === null) return [];
    const cancelled = prediction?.relationship === 1;
    if (stop.cancelled || stop.manualDelayMinutes) return [{ ...stop, cancelled: stop.cancelled || cancelled }];
    return [{ ...stop, cancelled: stop.cancelled || cancelled, expectedAt: !cancelled && expected !== null ? new Date(expected).toISOString() : null,
      timeKind: !cancelled && expected !== null ? "realtime" as const : stop.scheduledAt ? "scheduled" as const : "unknown" as const }];
  });
}

const feeds = new Map<string, { until: number; promise: Promise<MapTripUpdateFeed> }>();
async function fetchBytes(url: string): Promise<Uint8Array> {
  const response = await fetch(url, { cache: "no-store", signal: AbortSignal.timeout(6000), headers: { Accept: "application/x-protobuf, application/octet-stream, application/json" } });
  if (!response.ok || Number(response.headers.get("content-length")) > MAX_BYTES || !response.body) throw new Error("Flux indisponible");
  const reader = response.body.getReader();
  const chunks: Uint8Array[] = []; let length = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read(); if (done) break;
      length += value.length; if (length > MAX_BYTES) throw new Error("Flux trop volumineux");
      chunks.push(value);
    }
  } finally { await reader.cancel().catch(() => undefined); }
  const bytes = new Uint8Array(length); let offset = 0;
  for (const chunk of chunks) { bytes.set(chunk, offset); offset += chunk.length; }
  return bytes;
}
/** One download per configured feed and process, shared by every selected vehicle. */
export function fetchMapTripUpdateFeed(endpoint: MapFeedEndpoint): Promise<MapTripUpdateFeed> {
  const key = JSON.stringify([endpoint.url, endpoint.params, endpoint.forceProxy]);
  const hit = feeds.get(key); if (hit && hit.until > Date.now()) return hit.promise;
  if (feeds.size >= MAX_FEEDS && !feeds.has(key)) {
    const expired = [...feeds].find(([, entry]) => entry.until <= Date.now());
    if (!expired) return Promise.reject(new Error("Actualisation occupée"));
    feeds.delete(expired[0]);
  }
  const promise = (async () => {
    const direct = new URL(endpoint.url);
    if (!["http:", "https:"].includes(direct.protocol)) throw new Error("Flux invalide");
    for (const [name, value] of Object.entries(endpoint.params)) direct.searchParams.set(name, value);
    const urls = [direct.toString()];
    if (endpoint.forceProxy) {
      const proxy = new URL(`${(process.env.VEHICLE_RT_PROXY_URL || "https://api-peeb.onrender.com/api").replace(/\/+$/, "")}/gtfs-rt/trip-updates`);
      proxy.searchParams.set("url", direct.toString()); urls.unshift(proxy.toString());
    }
    for (const url of urls) {
      try { return parseMapTripUpdates(await fetchBytes(url)); } catch { /* Try only the configured operator's alternative. */ }
    }
    throw new Error("Flux TripUpdates indisponible");
  })();
  const entry = { until: Date.now() + 15_000, promise };
  feeds.set(key, entry);
  void promise.then(() => { entry.until = Date.now() + CACHE_MS; }, () => { entry.until = Date.now() + 3000; });
  return promise;
}

export async function getGtfsMapTimeline(config: MapNetworkConfig, selection: MapVehicleSelection): Promise<MapVehicleStopsResponse> {
  const result: MapVehicleStopsResponse = { networkId: config.network.id, vehicleId: selection.vehicleId, journeyId: selection.journeyId, source: selection.source,
    serviceDate: selection.serviceDate ?? null, tripStartTime: selection.tripStartTime ?? null, sourceVersion: selection.sourceVersion,
    remainingOnly: false, status: "unavailable", updatedAt: new Date().toISOString(), recordedAt: null, stops: [],
    message: "Les prévisions de cette course sont momentanément indisponibles." };
  const group = /^subnetwork:\d+:/.exec(selection.vehicleId)?.[0];
  const nativeVehicleId = group ? selection.vehicleId.slice(group.length) : selection.vehicleId;
  const endpoints = (config.scheduleEndpoints ?? []).filter(endpoint => (endpoint.group ?? "root") === (group ? group.slice(0, -1) : "root"));
  if (!endpoints.length || !selection.journeyId) return result;
  try {
    const fetched = await Promise.allSettled(endpoints.map(fetchMapTripUpdateFeed));
    const matches = fetched.flatMap(entry => {
      if (entry.status !== "fulfilled") return [];
      const update = selectMapTripUpdate(entry.value, selection, nativeVehicleId);
      return update ? [update] : [];
    });
    if (matches.length !== 1) return result;
    const update = matches[0];
    const context = await getGtfsContext(config.network.id, selection.sourceVersion);
    if (!context) return result;
    result.sourceVersion = context.version;
    // The provider timestamp + exact published service window resolves STAR's missing start_date.
    // Never borrow a missing date or frequency start from an otherwise ambiguous TripUpdate.
    const detail = await readPublicMapTrip(context, { ...selection, recordedAt: selection.recordedAt ?? update.recordedAt }, AbortSignal.timeout(8000), false);
    if (!detail.resolvedServiceDate || update.serviceDate && update.serviceDate !== detail.resolvedServiceDate ||
      update.tripStartTime && mapGtfsSeconds(update.tripStartTime) !== mapGtfsSeconds(detail.resolvedTripStartTime) || update.routeId && update.routeId !== detail.routeId) return result;
    if (detail.cancelled) return { ...result, status: "empty", recordedAt: update.recordedAt, message: "Cette course a été annulée." };
    const stops = applyMapTripUpdate(detail.stops, update, detail.originalStopVisits);
    if (!stops.length) return result;
    const ready = { ...result, status: "ready" as const, recordedAt: update.recordedAt, stops };
    delete ready.message;
    return ready;
  } catch { return result; }
}

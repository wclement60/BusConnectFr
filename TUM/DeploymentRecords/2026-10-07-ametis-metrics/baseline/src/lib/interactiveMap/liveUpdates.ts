import { isFreshVehicle } from "./presentation";
import type { MapVehicle, MapVehicleJourneyResponse, MapVehiclesResponse, MapVehicleStopsResponse } from "./types";
import { journeyMatchesSelection } from "./journeyPresentation";

/** A partial collection or a failed refresh cannot erase a still-recent position. */
export function mergeLiveSnapshot(previous: MapVehiclesResponse | undefined, next: MapVehiclesResponse, now: number): MapVehiclesResponse {
  const retain = previous?.networkId === next.networkId && (next.status === "unavailable" || (next.partial && previous.source === next.source));
  const removed = new Set(next.removedVehicleIds ?? []);
  const vehicles = new Map((retain ? previous.vehicles : []).filter((vehicle) => !removed.has(vehicle.id) && isFreshVehicle(vehicle, now)).map((vehicle) => [vehicle.id, vehicle]));
  for (const vehicle of next.vehicles) {
    if (vehicle.networkId !== next.networkId || removed.has(vehicle.id) || !isFreshVehicle(vehicle, now)) continue;
    const current = vehicles.get(vehicle.id);
    if (!current || Date.parse(vehicle.recordedAt!) >= Date.parse(current.recordedAt!)) vehicles.set(vehicle.id, vehicle);
  }
  return { ...next, source: next.status === "unavailable" && vehicles.size && previous ? previous.source : next.source, vehicles: [...vehicles.values()] };
}

/** Keep an unavailable refresh's last estimate only for the identical published instance. */
export function retainVehicleStopSnapshot(previous: MapVehicleStopsResponse | null, next: MapVehicleStopsResponse): MapVehicleStopsResponse {
  if (next.status !== "unavailable" || !previous?.stops.length || previous.networkId !== next.networkId
    || previous.vehicleId !== next.vehicleId || previous.journeyId !== next.journeyId || previous.source !== next.source
    || next.source === "gtfs-rt" && ((previous.serviceDate ?? null) !== (next.serviceDate ?? null)
      || (previous.tripStartTime ?? null) !== (next.tripStartTime ?? null) || previous.sourceVersion !== next.sourceVersion)) return next;
  return { ...next, stops: previous.stops, recordedAt: previous.recordedAt };
}

/** Consume snapshots immediately, including split UTF-8 and empty heartbeat lines. */
async function readUpdates<T extends { partial?: boolean; continuous?: boolean }>(response: Response, signal: AbortSignal, validate: (value: unknown) => T, onUpdate: (snapshot: T) => void): Promise<T> {
  if (!response.ok) throw new Error("Réseau indisponible");
  let latest: T | undefined;
  const accept = (value: unknown): void => {
    signal.throwIfAborted();
    const snapshot = validate(value);
    if ((snapshot.partial !== undefined && typeof snapshot.partial !== "boolean")
      || (snapshot.continuous !== undefined && typeof snapshot.continuous !== "boolean")) throw new Error("Trame invalide");
    latest = snapshot;
    onUpdate(snapshot);
  };
  signal.throwIfAborted();
  if (!response.headers.get("Content-Type")?.includes("application/x-ndjson")) {
    accept(await response.json());
    return latest!;
  }
  const reader = response.body?.getReader();
  if (!reader) throw new Error("Flux vide");
  const decoder = new TextDecoder();
  let buffer = "", bytes = 0;
  const onAbort = () => { void reader.cancel(signal.reason).catch(() => undefined); };
  signal.addEventListener("abort", onAbort, { once: true });
  const acceptFrame = (frame: string) => {
    if (frame.length > 4 * 1024 * 1024) throw new Error("Trame trop volumineuse");
    if (frame.trim()) accept(JSON.parse(frame));
  };
  try {
    for (;;) {
      signal.throwIfAborted();
      const { value, done } = await reader.read();
      signal.throwIfAborted();
      bytes += value?.byteLength ?? 0;
      if (bytes > 128 * 1024 * 1024) throw new Error("Flux trop volumineux");
      buffer += decoder.decode(value, { stream: !done });
      const frames = buffer.split("\n");
      buffer = frames.pop() ?? "";
      if (buffer.length > 4 * 1024 * 1024) throw new Error("Trame trop volumineuse");
      for (const frame of frames) acceptFrame(frame);
      if (done) break;
    }
    acceptFrame(buffer);
    if (!latest || latest.partial === true) throw new Error("Collecte interrompue");
    return latest;
  } finally {
    signal.removeEventListener("abort", onAbort);
    await reader.cancel().catch(() => undefined);
    reader.releaseLock();
  }
}

export function readVehicleUpdates(response: Response, networkId: string, signal: AbortSignal, onUpdate: (snapshot: MapVehiclesResponse) => void): Promise<MapVehiclesResponse> {
  return readUpdates(response, signal, (value) => {
    const snapshot = value as MapVehiclesResponse;
    if (!snapshot || snapshot.networkId !== networkId || !Array.isArray(snapshot.vehicles)
      || !["live", "empty", "unavailable"].includes(snapshot.status)
      || !["cityway-server-r", "gtfs-rt", "siri", "none"].includes(snapshot.source)) throw new Error("Positions invalides");
    return snapshot;
  }, onUpdate);
}

export function readVehicleStopUpdates(response: Response, identity: { networkId: string; vehicleId: string; journeyId: string | null; source: string; serviceDate?: string | null; tripStartTime?: string | null; sourceVersion?: string }, signal: AbortSignal, onUpdate: (snapshot: MapVehicleStopsResponse) => void): Promise<MapVehicleStopsResponse> {
  return readUpdates(response, signal, (value) => {
    const snapshot = value as MapVehicleStopsResponse;
    if (!snapshot || snapshot.networkId !== identity.networkId || snapshot.vehicleId !== identity.vehicleId
      || (snapshot.journeyId ?? null) !== identity.journeyId || snapshot.source !== identity.source
      || identity.source === "gtfs-rt" && ((snapshot.serviceDate ?? null) !== (identity.serviceDate ?? null)
        || (snapshot.tripStartTime ?? null) !== (identity.tripStartTime ?? null)
        || identity.sourceVersion !== undefined && snapshot.sourceVersion !== identity.sourceVersion)) throw new Error("Course différente");
    if (!Array.isArray(snapshot.stops) || !["ready", "empty", "unavailable"].includes(snapshot.status)) throw new Error("Horaires invalides");
    return snapshot;
  }, onUpdate);
}

/** Deliver the exact course geometry as soon as it arrives, before optional metadata. */
export function readVehicleJourneyUpdates(response: Response, vehicle: MapVehicle, signal: AbortSignal, onUpdate: (snapshot: MapVehicleJourneyResponse) => void): Promise<MapVehicleJourneyResponse> {
  return readUpdates(response, signal, (value) => {
    const snapshot = value as MapVehicleJourneyResponse;
    if (!journeyMatchesSelection(snapshot, vehicle) || !Array.isArray(snapshot.stops) || !Array.isArray(snapshot.paths)
      || !["ready", "empty", "unavailable"].includes(snapshot.status) || typeof snapshot.fullJourney !== "boolean"
      || snapshot.detailsPending !== undefined && typeof snapshot.detailsPending !== "boolean"
      || snapshot.geometryPending !== undefined && typeof snapshot.geometryPending !== "boolean") throw new Error("Parcours incompatible");
    return snapshot;
  }, onUpdate);
}

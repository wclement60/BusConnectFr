import { transit_realtime as GTFS } from "gtfs-realtime-bindings";

/** Public producer forecasts used by Bus Tracker; neither raw PRIM observations nor GPS. */
export type IDFMGTFSRequest = { routeId: string };
export type IDFMGTFSCall = {
  id: string; journeyRef: string; lineRef: string; stopRef: string;
  stopName: ""; destination: ""; serviceDay: string; order?: number; directionRef?: number;
  expectedArrival?: string; expectedDeparture?: string; aimedArrival?: string; aimedDeparture?: string;
  isPriorAnchor?: true;
  monitored: true; isCancelled: false;
};
/** Previously published event times, for complete course rows only; never fresh forecasts or observations. */
export type IDFMGTFSHistoryCall = Omit<IDFMGTFSCall, "monitored" | "isPriorAnchor"> & {
  monitored: false; isPriorAnchor?: never;
};
/** An explicit skipped visit is a status, not an arrival/departure estimate. */
export type IDFMGTFSSkippedStop = Pick<IDFMGTFSCall, "id" | "journeyRef" | "lineRef" | "stopRef" | "serviceDay"> & {
  order: number; isSkipped: true; monitored: true;
};
export type IDFMGTFSEnvelope = {
  source: "idfm-gtfs"; fetchedAt: string; expiresAt: string; feedTimestamp: string;
  calls: IDFMGTFSCall[]; history: IDFMGTFSHistoryCall[]; skippedStops: IDFMGTFSSkippedStop[];
};
export type IDFMGTFSResult = {
  status: number; body: IDFMGTFSEnvelope | { error: "invalid_request" | "unavailable" | "rate_limited" };
  retryAfterSeconds?: number;
};

// Published by Jouca/IDFM_GTFS-RT for free online use. Fixed public URL: no credentials or user data are sent.
const UPSTREAM = "http://gtfsidfm.clarifygdps.com/gtfs-rt-trips-idfm";
const ROUTE = /^IDFM:C[0-9]{1,12}$/;
const TRIP = /^IDFM:[^\s\u0000-\u001f\u007f]{1,507}$/;
const FEED_MAX_BYTES = 32 * 1024 * 1024, RESPONSE_MAX_BYTES = 4 * 1024 * 1024;
const INDEX_MAX_BYTES = 128 * 1024 * 1024, INDEX_MAX_CALLS = 250_000, MAX_ENTITIES = 100_000, MAX_ROUTES = 4096;
const COLLECTION_TTL = 60_000, SOURCE_TTL = 120_000, TIMEOUT_MS = 8_000;
const REFRESH_AFTER = 45_000;
const HISTORY_WINDOW = 21_600_000;
const parisOffset = new Intl.DateTimeFormat("en-US", { timeZone: "Europe/Paris", timeZoneName: "longOffset" });
const own = (value: object, key: string) => Object.prototype.hasOwnProperty.call(value, key);
const bytes = (value: unknown) => new TextEncoder().encode(JSON.stringify(value)).byteLength;
const unavailable = (retryAfterSeconds = 10): IDFMGTFSResult => ({ status: 503, body: { error: "unavailable" }, retryAfterSeconds });
const invalid = (): IDFMGTFSResult => ({ status: 400, body: { error: "invalid_request" } });

export function parseIDFMGTFSRequest(url: URL): IDFMGTFSRequest | null {
  const keys = [...url.searchParams.keys()], routeId = url.searchParams.get("routeId");
  return keys.length === 1 && keys[0] === "routeId" && routeId && ROUTE.test(routeId) ? { routeId } : null;
}

function numeric(value: unknown): number | undefined {
  const number = typeof value === "number" ? value : value && typeof value === "object" && "toNumber" in value
    && typeof value.toNumber === "function" ? value.toNumber() : undefined;
  return typeof number === "number" && Number.isSafeInteger(number) ? number : undefined;
}
function timestamp(value: unknown): number | undefined {
  const number = numeric(value);
  return number !== undefined && number >= 946684800 && number <= 4102444800 ? number * 1000 : undefined;
}
function serviceDay(raw: unknown): string | undefined {
  if (typeof raw !== "string" || !/^20\d{6}$/.test(raw)) return;
  const date = `${raw.slice(0, 4)}-${raw.slice(4, 6)}-${raw.slice(6, 8)}`;
  const parsed = Date.parse(`${date}T00:00:00Z`);
  return Number.isFinite(parsed) && new Date(parsed).toISOString().slice(0, 10) === date ? date : undefined;
}
function stopRef(raw: unknown): string | undefined {
  if (typeof raw !== "string") return;
  const quay = raw.match(/^IDFM:([0-9]{1,12})$/);
  if (quay) return `STIF:StopPoint:Q:${quay[1]}:`;
  const area = raw.match(/^IDFM:monomodalStopPlace:([0-9]{1,12})$/);
  if (area) return `STIF:StopArea:SP:${area[1]}:`;
}
function event(value: GTFS.TripUpdate.IStopTimeEvent | null | undefined, now: number, pastWindow = 120_000): { expected?: string; aimed?: string } {
  // Protobuf supplies default zero values on the prototype. Presence must be checked explicitly.
  if (!value || !own(value, "time")) return {};
  const time = timestamp(value.time);
  if (time === undefined || time < now - pastWindow || time > now + 7_200_000) return {};
  const result: { expected: string; aimed?: string } = { expected: new Date(time).toISOString() };
  const delay = own(value, "delay") ? numeric(value.delay) : undefined;
  if (delay !== undefined && Math.abs(delay) <= 7200) result.aimed = new Date(time - delay * 1000).toISOString();
  return result;
}

type FeedIndex = { fetchedAt: number; expiresAt: number; refreshAt: number; feedTimestamp: number;
  routes: Map<string, IDFMGTFSCall[]>; historyRoutes: Map<string, IDFMGTFSHistoryCall[]>;
  skippedRoutes: Map<string, IDFMGTFSSkippedStop[]> };

/** Index all modes once. The producer may reconstruct forecasts; we never propagate a delay or synthesize a call. */
export function indexIDFMGTFSFeed(feed: GTFS.IFeedMessage, collectedAt: number): FeedIndex {
  const header = feed.header;
  const publishedAt = header && own(header, "timestamp") ? timestamp(header.timestamp) : undefined;
  if (!header || header.gtfsRealtimeVersion !== "2.0" || (header.incrementality ?? 0) !== 0
    || publishedAt === undefined || publishedAt > collectedAt + 1000 || publishedAt <= collectedAt - SOURCE_TTL
    || !Array.isArray(feed.entity) || feed.entity.length > MAX_ENTITIES) throw new Error("Invalid feed");
  const indexed = new Map<string, Map<string, IDFMGTFSCall | IDFMGTFSHistoryCall | IDFMGTFSSkippedStop>>(), conflicts = new Map<string, Set<string>>();
  const serviceStarts = new Map<string, number>();
  function startOfService(day: string): number {
    const cached = serviceStarts.get(day); if (cached !== undefined) return cached;
    const utc = Date.parse(`${day}T00:00:00Z`);
    // Paris changes offset after midnight, so its UTC-midnight offset also identifies that day's local midnight.
    const zone = parisOffset.formatToParts(new Date(utc)).find(part => part.type === "timeZoneName")?.value;
    const offset = zone?.match(/^GMT([+-])(\d{2}):(\d{2})$/);
    const start = offset ? utc - (offset[1] === "-" ? -1 : 1) * (Number(offset[2]) * 60 + Number(offset[3])) * 60_000 : NaN;
    serviceStarts.set(day, start); return start;
  }
  let count = 0, size = 0;
  for (const entity of feed.entity) {
    if (entity.isDeleted) continue;
    const update = entity.tripUpdate, trip = update?.trip;
    // In particular, this producer also emits synthetic cancelled/static trips. Do not expose those as cancellations.
    if (!update || !trip || (trip.scheduleRelationship ?? 0) !== 0 || typeof trip.tripId !== "string" || !TRIP.test(trip.tripId)
      || typeof trip.routeId !== "string" || !ROUTE.test(trip.routeId)) continue;
    const day = serviceDay(trip.startDate);
    if (!day || !Array.isArray(update.stopTimeUpdate) || update.stopTimeUpdate.length > 1000) continue;
    const journeyRef = `gtfs:${trip.tripId}`, lineRef = `STIF:Line::${trip.routeId.slice(5)}:`;
    const direction = own(trip, "directionId") && (trip.directionId === 0 || trip.directionId === 1) ? trip.directionId : undefined;
    const candidates: IDFMGTFSCall[] = [];
    const skippedStops: IDFMGTFSSkippedStop[] = [];
    for (const stop of update.stopTimeUpdate) {
      const relationship = stop.scheduleRelationship ?? 0;
      if (relationship !== 0 && relationship !== 1) continue;
      const ref = stopRef(stop.stopId);
      if (!ref) continue;
      const sequence = own(stop, "stopSequence") ? numeric(stop.stopSequence) : undefined;
      const order = sequence !== undefined && sequence >= 0 ? sequence : undefined;
      const id = [journeyRef, day, ref, order ?? ""].join("|");
      if (relationship === 1) {
        // The bridge maps explicit SIRI CANCELLED/MISSED and published traffic
        // stop closures to SKIPPED. Unlike its trip cancellations, these are
        // not created simply because the trip lacks forecasts. Never fabricate
        // an event time, and require both official stop and visit sequence.
        if (order !== undefined && order < 1_000_000) {
          skippedStops.push({ id, journeyRef, lineRef, stopRef: ref, serviceDay: day, order, isSkipped: true, monitored: true });
        }
        continue;
      }
      const arrival = event(stop.arrival, collectedAt, HISTORY_WINDOW), departure = event(stop.departure, collectedAt, HISTORY_WINDOW);
      if (!arrival.expected && !departure.expected) continue;
      const call: IDFMGTFSCall = {
        id, journeyRef, lineRef, stopRef: ref, stopName: "", destination: "", serviceDay: day,
        order, directionRef: direction, expectedArrival: arrival.expected, expectedDeparture: departure.expected,
        aimedArrival: arrival.aimed, aimedDeparture: departure.aimed, monitored: true, isCancelled: false,
      };
      candidates.push(call);
    }
    const expected = (call: IDFMGTFSCall) => Date.parse((call.expectedDeparture ?? call.expectedArrival)!);
    // Preserve the existing realtime event window exactly. Older explicit events
    // are considered separately for non-live history, never for a new RT anchor.
    const liveCandidates = candidates.map(candidate => {
      const call = { ...candidate };
      if (call.expectedArrival && Date.parse(call.expectedArrival) < collectedAt - 7_200_000) {
        call.expectedArrival = undefined; call.aimedArrival = undefined;
      }
      if (call.expectedDeparture && Date.parse(call.expectedDeparture) < collectedAt - 7_200_000) {
        call.expectedDeparture = undefined; call.aimedDeparture = undefined;
      }
      return call;
    }).filter(call => call.expectedArrival || call.expectedDeparture);
    const active = liveCandidates.some(call => expected(call) >= collectedAt);
    let prior: IDFMGTFSCall | undefined;
    if (active) {
      for (const call of liveCandidates) {
        const time = expected(call);
        if (time <= collectedAt && (!prior || time > expected(prior)
          || (time === expected(prior) && (call.order ?? -1) > (prior.order ?? -1)))) prior = call;
      }
    }
    const accepted: (IDFMGTFSCall | IDFMGTFSHistoryCall)[] = [];
    for (const candidate of liveCandidates) {
      const call = { ...candidate };
      if (prior?.id === call.id) {
        // Keep one explicitly published previous call for interpolation to an upcoming call.
        // Its event can be older than two minutes; source/collection expiry is unchanged.
        call.isPriorAnchor = true;
      } else {
        if (call.expectedArrival && Date.parse(call.expectedArrival) < collectedAt - 120_000) {
          call.expectedArrival = undefined; call.aimedArrival = undefined;
        }
        if (call.expectedDeparture && Date.parse(call.expectedDeparture) < collectedAt - 120_000) {
          call.expectedDeparture = undefined; call.aimedDeparture = undefined;
        }
        if (!call.expectedArrival && !call.expectedDeparture) continue;
      }
      accepted.push(call);
    }
    if (active) {
      const liveIDs = new Set(accepted.map(call => call.id)), start = startOfService(day);
      for (const candidate of candidates) {
        if (liveIDs.has(candidate.id) || candidate.order === undefined || candidate.order >= 1_000_000) continue;
        const times = [candidate.expectedArrival, candidate.expectedDeparture].filter((value): value is string => value !== undefined)
          .map(Date.parse);
        if (!Number.isFinite(start) || !times.length || times.some(time => time > collectedAt || time < start || time >= start + 172_800_000)
          || expected(candidate) >= collectedAt - 120_000) continue;
        accepted.push({ ...candidate, monitored: false, isPriorAnchor: undefined });
      }
    }
    for (const call of [...accepted, ...skippedStops]) {
      const id = call.id;
      let route = indexed.get(trip.routeId);
      if (!route) {
        if (indexed.size >= MAX_ROUTES) throw new Error("Index bound exceeded");
        route = new Map(); indexed.set(trip.routeId, route); conflicts.set(trip.routeId, new Set());
      }
      if (conflicts.get(trip.routeId)!.has(id)) continue;
      const previous = route.get(id);
      if (previous) {
        if (JSON.stringify(previous) !== JSON.stringify(call)) { route.delete(id); conflicts.get(trip.routeId)!.add(id); }
        continue;
      }
      count++; size += bytes(call);
      if (count > INDEX_MAX_CALLS || size > INDEX_MAX_BYTES) throw new Error("Index bound exceeded");
      route.set(id, call);
    }
  }
  const expiresAt = Math.min(collectedAt + COLLECTION_TTL, publishedAt + SOURCE_TTL);
  return { fetchedAt: collectedAt, feedTimestamp: publishedAt, expiresAt,
    // A nearly expired publication must not cause a hot refresh loop while its producer catches up.
    refreshAt: Math.min(collectedAt + REFRESH_AFTER, Math.max(collectedAt + 5000, expiresAt - 15_000)),
    routes: new Map([...indexed].map(([route, calls]) => [route,
      [...calls.values()].filter((call): call is IDFMGTFSCall => call.monitored && !("isSkipped" in call))])),
    historyRoutes: new Map([...indexed].map(([route, calls]) => [route,
      [...calls.values()].filter((call): call is IDFMGTFSHistoryCall => !call.monitored)])),
    skippedRoutes: new Map([...indexed].map(([route, calls]) => [route,
      [...calls.values()].filter((call): call is IDFMGTFSSkippedStop => "isSkipped" in call)])) };
}

async function readFeed(response: Response, signal: AbortSignal): Promise<Uint8Array> {
  if (!response.body || Number(response.headers.get("content-length")) > FEED_MAX_BYTES) {
    await response.body?.cancel(); throw new Error("Invalid response size");
  }
  const reader = response.body.getReader(), chunks: Uint8Array[] = []; let count = 0;
  const cancel = () => { void reader.cancel().catch(() => {}); };
  signal.addEventListener("abort", cancel, { once: true });
  try {
    signal.throwIfAborted();
    while (true) {
      const chunk = await reader.read(); signal.throwIfAborted();
      if (chunk.done) break;
      count += chunk.value.byteLength;
      if (count > FEED_MAX_BYTES) throw new Error("Response size bound exceeded");
      chunks.push(chunk.value);
    }
    const result = new Uint8Array(count); let offset = 0;
    for (const chunk of chunks) { result.set(chunk, offset); offset += chunk.byteLength; }
    return result;
  } finally { signal.removeEventListener("abort", cancel); await reader.cancel().catch(() => {}); }
}

type Pending = { controller: AbortController; promise: Promise<FeedIndex>; consumers: number };
class UpstreamFailure extends Error { constructor(readonly result: IDFMGTFSResult) { super("Forecasts unavailable"); } }

/** One fetch/decode/index shared across every line on each instance. CDN additionally shares successful line responses. */
export function createIDFMGTFSLoader(deps: { fetch: typeof fetch; now: () => number; timeoutSignal?: (ms: number) => AbortSignal }) {
  let cached: FeedIndex | undefined, pending: Pending | undefined;
  let blockedUntil = 0, blockedStatus = 503;
  const fresh = () => cached && cached.fetchedAt <= deps.now() + 1000 && cached.expiresAt > deps.now()
    && deps.now() - cached.feedTimestamp < SOURCE_TTL && deps.now() - cached.fetchedAt < COLLECTION_TTL ? cached : undefined;
  const blockedResult = (): IDFMGTFSResult => ({ status: blockedStatus,
    body: { error: blockedStatus === 429 ? "rate_limited" : "unavailable" },
    retryAfterSeconds: Math.max(1, Math.ceil((blockedUntil - deps.now()) / 1000)) });
  function subscribe(work: Pending, signal?: AbortSignal): Promise<FeedIndex> {
    return new Promise((resolve, reject) => {
      work.consumers++; let done = false;
      const finish = (value?: FeedIndex, error?: unknown) => {
        if (done) return; done = true; signal?.removeEventListener("abort", cancel);
        work.consumers--; if (work.consumers === 0) work.controller.abort();
        if (error) reject(error); else resolve(value!);
      };
      const cancel = () => finish(undefined, new UpstreamFailure(unavailable()));
      signal?.addEventListener("abort", cancel, { once: true }); if (signal?.aborted) cancel();
      void work.promise.then(value => finish(value), error => finish(undefined, error));
    });
  }
  async function shared(signal?: AbortSignal): Promise<FeedIndex> {
    const hit = fresh(); if (hit && deps.now() < hit.refreshAt) return hit;
    if (pending && !pending.controller.signal.aborted) return subscribe(pending, signal);
    if (blockedUntil > deps.now()) { if (hit) return hit; throw new UpstreamFailure(blockedResult()); }
    const controller = new AbortController();
    const work: Pending = { controller, consumers: 0, promise: Promise.resolve(null!) }; pending = work;
    work.promise = (async () => {
      const requestSignal = AbortSignal.any([controller.signal, (deps.timeoutSignal ?? AbortSignal.timeout)(TIMEOUT_MS)]);
      try {
        const response = await deps.fetch(UPSTREAM, { method: "GET", headers: { Accept: "application/octet-stream" },
          redirect: "error", cache: "no-store", signal: requestSignal });
        requestSignal.throwIfAborted();
        if (!response.ok) {
          await response.body?.cancel(); blockedStatus = response.status === 429 ? 429 : 503;
          const raw = response.headers.get("retry-after")?.trim();
          const delay = raw && /^\d+$/.test(raw) ? Number(raw) : blockedStatus === 429 ? 60 : 10;
          blockedUntil = deps.now() + Math.max(1, Math.min(300, delay)) * 1000;
          throw new UpstreamFailure(blockedResult());
        }
        const payload = await readFeed(response, requestSignal);
        requestSignal.throwIfAborted();
        const decoded = GTFS.FeedMessage.decode(payload), collectedAt = deps.now();
        const index = indexIDFMGTFSFeed(decoded, collectedAt);
        requestSignal.throwIfAborted();
        if (index.expiresAt <= deps.now()) throw new Error("Feed expired during processing");
        cached = index; return index;
      } catch (error) {
        const hit = fresh(); if (hit && !controller.signal.aborted) return hit;
        if (!(error instanceof UpstreamFailure) && !controller.signal.aborted) {
          blockedStatus = 503; blockedUntil = deps.now() + 10_000;
        }
        throw error instanceof UpstreamFailure ? error : new UpstreamFailure(blockedResult());
      } finally { if (pending === work) pending = undefined; }
    })();
    return subscribe(work, signal);
  }
  return async (input: IDFMGTFSRequest, signal?: AbortSignal): Promise<IDFMGTFSResult> => {
    if (!input || typeof input.routeId !== "string" || !ROUTE.test(input.routeId) || Object.keys(input).length !== 1) return invalid();
    if (signal?.aborted) return unavailable();
    try {
      const index = await shared(signal);
      if (signal?.aborted || index.expiresAt <= deps.now()) return unavailable();
      const body: IDFMGTFSEnvelope = { source: "idfm-gtfs", fetchedAt: new Date(index.fetchedAt).toISOString(),
        expiresAt: new Date(index.expiresAt).toISOString(), feedTimestamp: new Date(index.feedTimestamp).toISOString(),
        calls: index.routes.get(input.routeId) ?? [], history: index.historyRoutes.get(input.routeId) ?? [],
        skippedStops: index.skippedRoutes.get(input.routeId) ?? [] };
      return bytes(body) <= RESPONSE_MAX_BYTES ? { status: 200, body } : unavailable();
    } catch (error) { return error instanceof UpstreamFailure ? error.result : unavailable(); }
  };
}

export const loadIDFMGTFS = createIDFMGTFSLoader({ fetch: (...args) => fetch(...args), now: () => Date.now() });

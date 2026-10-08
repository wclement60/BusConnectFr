/** Transit is an optional IDFM-only source. No client credentials, database or GPS inference. */
export type TransitStop = { ref: string; latitude: number; longitude: number };
export type TransitRealtimeRequest = { routeId: string; stops: TransitStop[] };
export type TransitCall = {
  id: string; journeyRef: string; lineRef: string; stopRef: string; stopName: string;
  destination: string; aimedArrival?: string; aimedDeparture?: string;
  expectedArrival?: string; expectedDeparture?: string; isCancelled: boolean; monitored: true;
};
export type TransitRealtimeEnvelope = {
  source: "transit"; fetchedAt: string; expiresAt: string; calls: TransitCall[];
};
export type TransitRealtimeResult = {
  status: number; body: TransitRealtimeEnvelope | { error: "invalid_request" | "unavailable" | "rate_limited" };
  retryAfterSeconds?: number;
};
type ObjectValue = Record<string, unknown>;
const object = (v: unknown): v is ObjectValue => v !== null && typeof v === "object" && !Array.isArray(v);
const objects = (v: unknown): ObjectValue[] => Array.isArray(v) ? v.filter(object) : [];
const text = (v: unknown, max = 512): string | undefined => typeof v === "string" && v.length > 0 && v.length <= max && !/[\u0000-\u001f]/.test(v) ? v : undefined;
const ROUTE = /^IDFM:C[0-9]{1,12}$/;
const STOP = /^STIF:(?:StopPoint:Q|StopArea:SP):[0-9]{1,12}:$/;
const GLOBAL_ID = /^[A-Za-z0-9_.-]+:[A-Za-z0-9_.:-]{1,150}$/;
const TTL = 60_000, MAPPING_TTL = 12 * 60 * 60_000;
const REFRESH_AFTER = 45_000;
const MAX_BYTES = 3 * 1024 * 1024, MAX_CACHE_BYTES = 12 * 1024 * 1024;
const MAX_PENDING = 6, MAX_CALLS_PER_MINUTE = 5, MAX_ROUTES = 128;
const unavailable = (retryAfterSeconds = 10): TransitRealtimeResult => ({ status: 503, body: { error: "unavailable" }, retryAfterSeconds });
const invalid = (): TransitRealtimeResult => ({ status: 400, body: { error: "invalid_request" } });

export function parseTransitRealtimeRequest(value: unknown): TransitRealtimeRequest | null {
  if (!object(value) || Object.keys(value).sort().join() !== "routeId,stops" || !text(value.routeId) || !ROUTE.test(value.routeId as string)
    || !Array.isArray(value.stops) || value.stops.length < 1 || value.stops.length > 100) return null;
  const seen = new Set<string>(), stops: TransitStop[] = [];
  for (const stop of value.stops) {
    if (!object(stop) || Object.keys(stop).sort().join() !== "latitude,longitude,ref" || typeof stop.ref !== "string" || !STOP.test(stop.ref)
      || typeof stop.latitude !== "number" || !Number.isFinite(stop.latitude) || stop.latitude < 47 || stop.latitude > 51
      || typeof stop.longitude !== "number" || !Number.isFinite(stop.longitude) || stop.longitude < -1 || stop.longitude > 6
      || seen.has(stop.ref)) return null;
    seen.add(stop.ref); stops.push({ ref: stop.ref, latitude: stop.latitude, longitude: stop.longitude });
  }
  return { routeId: value.routeId as string, stops };
}

/** Raw IDFM namespaces are evidence. A numeric parent_station is NOT an SP alias. */
export function officialTransitStopRefs(stop: unknown): string[] {
  if (!object(stop)) return [];
  const refs = new Set<string>();
  const raw = text(stop.raw_stop_id);
  const area = raw?.match(/^IDFM:monomodalStopPlace:([0-9]{1,12})$/);
  const quay = raw?.match(/^IDFM:([0-9]{1,12})$/);
  if (area) refs.add(`STIF:StopArea:SP:${area[1]}:`);
  else if (quay && stop.location_type === 0) refs.add(`STIF:StopPoint:Q:${quay[1]}:`);
  if (object(stop.parent_station)) {
    const parent = text(stop.parent_station.raw_stop_id)?.match(/^IDFM:monomodalStopPlace:([0-9]{1,12})$/);
    if (parent) refs.add(`STIF:StopArea:SP:${parent[1]}:`);
  }
  return [...refs];
}

function epoch(value: unknown): string | undefined {
  return typeof value === "number" && Number.isFinite(value) && value >= 946684800 && value <= 4102444800
    ? new Date(value * 1000).toISOString() : undefined;
}
function routesIn(payload: ObjectValue): ObjectValue[] {
  return objects(payload.nearby_routes ?? payload.route_departures);
}

/** Only explicitly real-time calls are emitted; schedule-only trip_details is never used. */
export function normalizeTransitCalls(payload: ObjectValue, input: TransitRealtimeRequest): TransitCall[] {
  const wanted = new Set(input.stops.map(stop => stop.ref)), calls = new Map<string, TransitCall>(), conflicts = new Set<string>();
  const officialLine = input.routeId.slice(5), lineRef = `STIF:Line::${officialLine}:`;
  for (const route of routesIn(payload)) {
    if (route.real_time_route_id !== officialLine) continue;
    for (const merged of objects(route.merged_itineraries)) {
      const stop = merged.closest_stop;
      if (!object(stop)) continue;
      const refs = officialTransitStopRefs(stop).filter(ref => wanted.has(ref));
      if (!refs.length) continue;
      const itineraries = objects(merged.itineraries);
      for (const item of objects(merged.schedule_items)) {
        if (item.is_real_time !== true) continue;
        const journey = text(item.rt_trip_id) ?? text(item.trip_search_key);
        const expectedArrival = epoch(item.arrival_time), expectedDeparture = epoch(item.departure_time);
        if (!journey || (!expectedArrival && !expectedDeparture)) continue;
        const aimedArrival = epoch(item.scheduled_arrival_time), aimedDeparture = epoch(item.scheduled_departure_time);
        const matching = itineraries.filter(it => it.internal_itinerary_id === item.internal_itinerary_id);
        const destinations = new Set((matching.length ? matching : itineraries).map(it => text(it.headsign) ?? text(it.direction_headsign)).filter(Boolean));
        const destination = destinations.size === 1 ? [...destinations][0]! : "";
        const journeyRef = `transit:${journey}`;
        for (const stopRef of refs) {
          // Scheduled time distinguishes two visits of the same course to a loop stop.
          const id = [journeyRef, stopRef, aimedArrival ?? "", aimedDeparture ?? ""].join("|");
          const call: TransitCall = { id, journeyRef, lineRef, stopRef, stopName: text(stop.stop_name) ?? "", destination,
            aimedArrival, aimedDeparture, expectedArrival, expectedDeparture, isCancelled: item.is_cancelled === true, monitored: true };
          const previous = calls.get(id);
          if (previous && JSON.stringify(previous) !== JSON.stringify(call)) { calls.delete(id); conflicts.add(id); }
          else if (!conflicts.has(id)) calls.set(id, call);
        }
      }
    }
  }
  return [...calls.values()];
}

type UpstreamValue = { payload: ObjectValue; fetchedAt: number; expiresAt: number; bytes: number };
type Mapping = { expiresAt: number; refs: Map<string, Set<string>> };
type Pending<T> = { controller: AbortController; promise: Promise<T>; consumers: number };
class UpstreamFailure extends Error { constructor(readonly result: TransitRealtimeResult) { super("Transit unavailable"); } }

async function readPayload(response: Response, signal: AbortSignal): Promise<ObjectValue> {
  if (!response.body || Number(response.headers.get("content-length")) > MAX_BYTES) { await response.body?.cancel(); throw new Error("Invalid response"); }
  const reader = response.body.getReader(), chunks: Uint8Array[] = []; let bytes = 0;
  const cancel = () => { void reader.cancel().catch(() => {}); };
  signal.addEventListener("abort", cancel, { once: true });
  try {
    signal.throwIfAborted();
    while (true) {
      const part = await reader.read(); signal.throwIfAborted();
      if (part.done) break;
      bytes += part.value.byteLength;
      if (bytes > MAX_BYTES) throw new Error("Oversized response");
      chunks.push(part.value);
    }
    const buffer = new Uint8Array(bytes); let offset = 0;
    for (const chunk of chunks) { buffer.set(chunk, offset); offset += chunk.byteLength; }
    const payload: unknown = JSON.parse(new TextDecoder().decode(buffer));
    if (!object(payload) || (!Array.isArray(payload.nearby_routes) && !Array.isArray(payload.route_departures))) throw new Error("Invalid response");
    return payload;
  } finally { signal.removeEventListener("abort", cancel); await reader.cancel().catch(() => {}); }
}

function retryAfter(headers: Headers, now: number, fallback: number): number {
  const raw = headers.get("retry-after")?.trim();
  const delay = raw && /^\d+(\.\d+)?$/.test(raw) ? Number(raw) : raw ? (Date.parse(raw) - now) / 1000 : fallback;
  return Math.min(32 * 86_400, Math.max(1, Math.ceil(Number.isFinite(delay) ? delay : fallback)));
}

/** All budgets are per instance. Account-wide quotas still require provider limits/shared storage. */
export function createTransitRealtimeLoader(deps: { getKey: () => string | undefined; fetch: typeof fetch; now: () => number; timeoutSignal?: (ms: number) => AbortSignal }) {
  const cache = new Map<string, UpstreamValue>(), mappings = new Map<string, Mapping>();
  const discoveryAttempts = new Map<string, number>();
  const results = new Map<string, { result: TransitRealtimeResult; fetchedAt: number; expiresAt: number; bytes: number }>();
  const pending = new Map<string, Pending<UpstreamValue>>();
  const requests = new Map<string, Pending<TransitRealtimeResult>>();
  let previousKey = "", generation = 0, cacheBytes = 0, resultBytes = 0, calls: number[] = [];
  let cooldown: { until: number; status: number } | undefined;
  function block(status: number, seconds: number) {
    const until = deps.now() + seconds * 1000;
    if (!cooldown || until > cooldown.until) cooldown = { status, until };
  }
  function blocked(): TransitRealtimeResult | undefined {
    if (!cooldown || cooldown.until <= deps.now()) return;
    return { status: cooldown.status, body: { error: cooldown.status === 429 ? "rate_limited" : "unavailable" }, retryAfterSeconds: Math.max(1, Math.ceil((cooldown.until - deps.now()) / 1000)) };
  }
  function quota(headers: Headers) {
    // Transit exposes both per-minute and per-month quotas; never turn their exhaustion into retries.
    for (const period of ["minute", "month"]) {
      const remaining = headers.get(`x-ratelimit-remaining-${period}`) ?? headers.get(`x-rate-limit-remaining-${period}`)
        ?? (period === "minute" ? headers.get("ratelimit-remaining") : null);
      if (remaining === null || !/^0+$/.test(remaining.trim())) continue;
      const reset = headers.get(`x-ratelimit-reset-${period}`) ?? headers.get(`x-rate-limit-reset-${period}`)
        ?? (period === "minute" ? headers.get("ratelimit-reset") : null);
      const raw = reset && /^\d+(\.\d+)?$/.test(reset.trim()) ? Number(reset) : NaN;
      const fallback = period === "month" ? 32 * 86_400 : 60;
      const delta = Number.isFinite(raw) ? raw > 1_000_000_000 ? raw - deps.now() / 1000 : raw : fallback;
      block(429, Math.min(32 * 86_400, Math.max(1, Math.ceil(delta))));
    }
  }
  function deleteCache(key: string) { const value = cache.get(key); if (value) { cacheBytes -= value.bytes; cache.delete(key); } }
  function prune() {
    const now = deps.now();
    for (const [key, value] of cache) if (value.expiresAt <= now || value.fetchedAt > now) deleteCache(key);
    for (const [key, value] of results) if (value.expiresAt <= now || value.fetchedAt > now) { results.delete(key); resultBytes -= value.bytes; }
    for (const [key, value] of mappings) if (value.expiresAt <= now || value.expiresAt > now + MAPPING_TTL) mappings.delete(key);
    for (const [key, expiry] of discoveryAttempts) if (expiry <= now || expiry > now + MAPPING_TTL) discoveryAttempts.delete(key);
  }
  function remember(payload: ObjectValue) {
    for (const route of routesIn(payload)) {
      if (typeof route.real_time_route_id !== "string" || !ROUTE.test(`IDFM:${route.real_time_route_id}`)) continue;
      const routeId = `IDFM:${route.real_time_route_id}`;
      let mapping = mappings.get(routeId);
      if (!mapping) {
        while (mappings.size >= MAX_ROUTES) mappings.delete(mappings.keys().next().value!);
        mapping = { expiresAt: deps.now() + MAPPING_TTL, refs: new Map() }; mappings.set(routeId, mapping);
      }
      for (const merged of objects(route.merged_itineraries)) {
        const stops = [merged.closest_stop, ...objects(merged.itineraries).flatMap(it => objects(it.stops))];
        for (const stop of stops) {
          if (!object(stop) || typeof stop.global_stop_id !== "string" || !GLOBAL_ID.test(stop.global_stop_id)) continue;
          for (const ref of officialTransitStopRefs(stop)) {
            if (mapping.refs.size >= 1500 && !mapping.refs.has(ref)) continue;
            const ids = mapping.refs.get(ref) ?? new Set<string>();
            if (ids.size < 4) ids.add(stop.global_stop_id);
            mapping.refs.set(ref, ids);
          }
        }
      }
    }
  }
  function subscribe<T>(work: Pending<T>, signal?: AbortSignal): Promise<T> {
    return new Promise((resolve, reject) => {
      work.consumers++; let done = false;
      const finish = (value?: T, error?: unknown) => {
        if (done) return; done = true; signal?.removeEventListener("abort", cancel);
        work.consumers--; if (!work.consumers) work.controller.abort();
        if (error) reject(error); else resolve(value!);
      };
      const cancel = () => finish(undefined, new UpstreamFailure(unavailable()));
      signal?.addEventListener("abort", cancel, { once: true });
      if (signal?.aborted) cancel();
      void work.promise.then(value => finish(value), error => finish(undefined, error));
    });
  }
  async function upstream(path: "nearby_routes" | "stop_departures", params: Record<string, string>, secret: string, signal?: AbortSignal): Promise<UpstreamValue> {
    const url = new URL(`https://external.transitapp.com/v4/public/${path}`);
    for (const [key, value] of Object.entries(params)) url.searchParams.set(key, value);
    const key = url.toString(); prune();
    const hit = cache.get(key);
    const freshFallback = (): UpstreamValue | undefined => hit
      && hit.fetchedAt <= deps.now() && hit.expiresAt > deps.now()
      && deps.getKey()?.trim() === secret ? hit : undefined;
    if (hit && deps.now() - hit.fetchedAt < REFRESH_AFTER) return hit;
    const work = pending.get(key); if (work && !work.controller.signal.aborted) return subscribe(work, signal);
    const stop = blocked(); if (stop) { const fresh = freshFallback(); if (fresh) return fresh; throw new UpstreamFailure(stop); }
    const now = deps.now(); calls = calls.filter(at => at <= now && at > now - 60_000);
    if (pending.size >= MAX_PENDING || calls.length >= MAX_CALLS_PER_MINUTE) {
      const fresh = freshFallback(); if (fresh) return fresh;
      throw new UpstreamFailure({ status: 429, body: { error: "rate_limited" }, retryAfterSeconds: calls.length ? Math.max(1, Math.ceil((calls[0] + 60_000 - now) / 1000)) : 1 });
    }
    calls.push(now);
    const controller = new AbortController(), version = generation;
    const next: Pending<UpstreamValue> = { controller, promise: Promise.resolve(null!), consumers: 0 };
    pending.set(key, next);
    next.promise = (async () => {
      const requestSignal = AbortSignal.any([controller.signal, (deps.timeoutSignal ?? AbortSignal.timeout)(8_000)]);
      try {
        const response = await deps.fetch(url, { method: "GET", headers: { apiKey: secret, Accept: "application/json", "Accept-Language": "fr" }, redirect: "error", cache: "no-store", signal: requestSignal });
        requestSignal.throwIfAborted();
        if (version !== generation || deps.getKey()?.trim() !== secret) throw new Error("Credentials changed");
        quota(response.headers);
        if (!response.ok) {
          await response.body?.cancel();
          const status = response.status === 429 ? 429 : 503;
          block(status, retryAfter(response.headers, deps.now(), status === 429 ? 60 : [401, 403].includes(response.status) ? 300 : 10));
          throw new UpstreamFailure(blocked() ?? unavailable());
        }
        const payload = await readPayload(response, requestSignal);
        requestSignal.throwIfAborted();
        if (version !== generation || deps.getKey()?.trim() !== secret) throw new Error("Credentials changed");
        // Transit may itself return a cached HTTP representation. Keep its age.
        const age = Number(response.headers.get("age") ?? "0");
        if (!Number.isFinite(age) || age < 0 || age >= TTL / 1000) throw new Error("Expired response");
        const fetchedAt = deps.now() - age * 1000, expiresAt = fetchedAt + TTL;
        const bytes = new TextEncoder().encode(JSON.stringify(payload)).byteLength;
        const value = { payload, fetchedAt, expiresAt, bytes };
        while (cache.size >= 64 || cacheBytes + bytes > MAX_CACHE_BYTES) { const first = cache.keys().next().value; if (!first) break; deleteCache(first); }
        deleteCache(key);
        cache.set(key, value); cacheBytes += bytes; remember(payload); return value;
      } catch (error) {
        if (!controller.signal.aborted && version === generation) {
          if (!(error instanceof UpstreamFailure)) block(503, 10);
          const fresh = freshFallback(); if (fresh) return fresh;
        }
        if (error instanceof UpstreamFailure) throw error;
        throw new UpstreamFailure(blocked() ?? unavailable());
      } finally { if (pending.get(key) === next) pending.delete(key); }
    })();
    return subscribe(next, signal);
  }

  async function load(raw: TransitRealtimeRequest, signal?: AbortSignal): Promise<TransitRealtimeResult> {
    const input = parseTransitRealtimeRequest(raw); if (!input) return invalid();
    if (signal?.aborted) return unavailable();
    // Two discoveries plus the batch must finish before the app's 20-second deadline.
    signal = AbortSignal.any([...(signal ? [signal] : []), AbortSignal.timeout(18_000)]);
    const secret = deps.getKey()?.trim() ?? "";
    if (secret !== previousKey) {
      previousKey = secret; generation++;
      for (const work of pending.values()) work.controller.abort();
      pending.clear(); cache.clear(); mappings.clear(); results.clear(); discoveryAttempts.clear(); cacheBytes = 0; resultBytes = 0; calls = []; cooldown = undefined;
    }
    if (!secret) return unavailable(60);
    const version = generation, values: UpstreamValue[] = [];
    const resultKey = input.routeId + ":" + input.stops.map(stop => stop.ref).sort().join(",");
    const freshResultFallback = (): TransitRealtimeResult | undefined => {
      const cached = results.get(resultKey);
      return cached && cached.fetchedAt <= deps.now() && cached.expiresAt > deps.now()
        && !signal?.aborted && version === generation && deps.getKey()?.trim() === secret ? cached.result : undefined;
    };
    try {
      prune();
      const cachedResult = results.get(resultKey);
      if (cachedResult && deps.now() - cachedResult.fetchedAt < REFRESH_AFTER) return cachedResult.result;
      // A shape-aware discovery supplies stops of all branches. One retry at a different
      // requested stop handles a terminus missing from nearby results without scanning IDFM.
      const missing = input.stops.filter(stop => !mappings.get(input.routeId)?.refs.has(stop.ref) && !discoveryAttempts.has(input.routeId + ":" + stop.ref));
      if (missing.length) {
        const candidates = [missing[0], missing[Math.floor(missing.length / 2)]].filter((s, i, all) => all.findIndex(other => other.ref === s.ref) === i);
        for (const [index, stop] of candidates.entries()) {
          const value = await upstream("nearby_routes", { lat: stop.latitude.toFixed(6), lon: stop.longitude.toFixed(6), max_distance: index === 0 ? "400" : "750", should_update_realtime: "true", include_stops_and_shapes: "true", max_num_departures: "10" }, secret, signal);
          values.push(value);
          while (discoveryAttempts.size >= 1024) discoveryAttempts.delete(discoveryAttempts.keys().next().value!);
          discoveryAttempts.set(input.routeId + ":" + stop.ref, deps.now() + MAPPING_TTL);
          if (input.stops.every(stop => mappings.get(input.routeId)?.refs.has(stop.ref))) break;
        }
      }
      const mapping = mappings.get(input.routeId), covered = new Set<string>();
      for (const value of values) for (const route of routesIn(value.payload)) if (`IDFM:${route.real_time_route_id}` === input.routeId)
        for (const merged of objects(route.merged_itineraries)) for (const ref of officialTransitStopRefs(merged.closest_stop)) covered.add(ref);
      const ids = [...new Set(input.stops.filter(stop => !covered.has(stop.ref)).flatMap(stop => [...(mapping?.refs.get(stop.ref) ?? [])]))].sort();
      // Several feed IDs may explicitly identify one official quay. Keep their evidence,
      // batching by the API's 100-ID limit instead of selecting an arbitrary alias.
      // At most 100 requested refs × 4 mapped aliases = four concurrent batches.
      const batches: string[][] = [];
      for (let offset = 0; offset < ids.length; offset += 100) batches.push(ids.slice(offset, offset + 100));
      if (batches.length) values.push(...await Promise.all(batches.map(batch => upstream("stop_departures", { global_stop_ids: batch.join(","), should_update_realtime: "true", max_num_departures: "10" }, secret, signal))));
      if (!input.stops.some(stop => mapping?.refs.has(stop.ref))) return unavailable(60);
      if (signal?.aborted || version !== generation || deps.getKey()?.trim() !== secret) return unavailable();
      const fresh = values.filter(value => value.expiresAt > deps.now());
      if (fresh.length !== values.length) return unavailable();
      const fetchedAt = Math.min(...fresh.map(value => value.fetchedAt), deps.now()), expiresAt = fetchedAt + TTL;
      const combined: ObjectValue = { route_departures: fresh.flatMap(value => routesIn(value.payload)) };
      const normalized = normalizeTransitCalls(combined, input);
      const result: TransitRealtimeResult = { status: 200, body: { source: "transit", fetchedAt: new Date(fetchedAt).toISOString(), expiresAt: new Date(expiresAt).toISOString(), calls: normalized } };
      const bytes = new TextEncoder().encode(JSON.stringify(result)).byteLength;
      if (bytes > MAX_BYTES) return unavailable();
      while (results.size >= 64 || resultBytes + bytes > MAX_CACHE_BYTES) {
        const first = results.keys().next().value; if (!first) break;
        resultBytes -= results.get(first)!.bytes; results.delete(first);
      }
      const previous = results.get(resultKey); if (previous) resultBytes -= previous.bytes;
      results.set(resultKey, { result, fetchedAt, expiresAt, bytes }); resultBytes += bytes;
      return result;
    } catch (error) { return freshResultFallback() ?? (error instanceof UpstreamFailure ? error.result : unavailable()); }
  }
  return async (raw: TransitRealtimeRequest, signal?: AbortSignal): Promise<TransitRealtimeResult> => {
    const input = parseTransitRealtimeRequest(raw); if (!input) return invalid();
    if (signal?.aborted) return unavailable();
    const key = input.routeId + ":" + input.stops.map(stop => stop.ref).sort().join(",");
    const existing = requests.get(key);
    if (existing && !existing.controller.signal.aborted && deps.getKey()?.trim() === previousKey) {
      try { return await subscribe(existing, signal); } catch { return unavailable(); }
    }
    if (requests.size >= MAX_PENDING) return { status: 429, body: { error: "rate_limited" }, retryAfterSeconds: 1 };
    const controller = new AbortController();
    const work: Pending<TransitRealtimeResult> = { controller, promise: Promise.resolve(unavailable()), consumers: 0 };
    requests.set(key, work);
    work.promise = load(input, controller.signal).finally(() => { if (requests.get(key) === work) requests.delete(key); });
    try { return await subscribe(work, signal); } catch { return unavailable(); }
  };
}

export const loadTransitRealtime = createTransitRealtimeLoader({ getKey: () => process.env.TRANSIT_API_KEY, fetch: (...args) => fetch(...args), now: () => Date.now() });

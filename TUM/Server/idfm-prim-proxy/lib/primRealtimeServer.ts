export type PrimRealtimeRequest =
  | { mode: "stop"; stopRef: string }
  | { mode: "line"; lineRef: string };
export type PrimRealtimeEnvelope = { fetchedAt: string; expiresAt: string; siri: Record<string, unknown> };
export type PrimRealtimeResult = {
  status: number;
  body: PrimRealtimeEnvelope | { error: "invalid_request" | "unavailable" | "rate_limited" };
  retryAfterSeconds?: number;
};

const STOP_REF = /^STIF:(?:StopPoint:Q|StopArea:SP):[0-9]{1,12}:$/;
const LINE_REF = /^STIF:Line::C[0-9]{1,12}:$/;
const TTL = { stop: 30_000, line: 60_000 };
// Renew before expiry so one slow upstream response does not leave a freshness gap.
const REFRESH_AFTER = { stop: 20_000, line: 45_000 };
// Leave room for the envelope below Vercel's 4.5 MB response limit.
const MAX_RESPONSE_BYTES = { stop: 2 * 1024 * 1024, line: 4 * 1024 * 1024 };
const MAX_CACHE_BYTES = 16 * 1024 * 1024, MAX_CACHE_ENTRIES = 64;
const MAX_PENDING = 8, MAX_CALLS_PER_MINUTE = 60, TIMEOUT_MS = 8_000;
const UPSTREAM = {
  stop: "https://prim.iledefrance-mobilites.fr/marketplace/stop-monitoring",
  line: "https://prim.iledefrance-mobilites.fr/marketplace/requete-ligne",
};

const record = (value: unknown): value is Record<string, unknown> =>
  value !== null && typeof value === "object" && !Array.isArray(value);
const unavailable = (retryAfterSeconds = 5): PrimRealtimeResult =>
  ({ status: 503, body: { error: "unavailable" }, retryAfterSeconds });
const invalid = (): PrimRealtimeResult => ({ status: 400, body: { error: "invalid_request" } });

export function parsePrimRealtimeRequest(url: URL): PrimRealtimeRequest | null {
  const params = url.searchParams;
  const keys = [...params.keys()];
  if (keys.length < 2 || keys.length > 3 || new Set(keys).size !== keys.length) return null;
  const mode = params.get("mode");
  if (mode === "stop") {
    const stopRef = params.get("stopRef");
    const lineRef = params.get("lineRef");
    if (keys.some(key => !["mode", "stopRef", "lineRef"].includes(key))
      || (lineRef !== null && !LINE_REF.test(lineRef))) return null;
    // The app filters the returned visits by line. Different line filters share
    // the same stop response and never consume an additional PRIM request.
    return stopRef && STOP_REF.test(stopRef) ? { mode, stopRef } : null;
  }
  if (mode === "line") {
    const lineRef = params.get("lineRef");
    return keys.length === 2 && lineRef && LINE_REF.test(lineRef) ? { mode, lineRef } : null;
  }
  return null;
}

function validInput(input: PrimRealtimeRequest): boolean {
  return input?.mode === "stop" ? STOP_REF.test(input.stopRef)
    : input?.mode === "line" && LINE_REF.test(input.lineRef);
}

function upstreamURL(input: PrimRealtimeRequest): URL {
  const url = new URL(UPSTREAM[input.mode]);
  url.searchParams.set(input.mode === "stop" ? "MonitoringRef" : "LineRef",
    input.mode === "stop" ? input.stopRef : input.lineRef);
  return url;
}

function retryAfter(response: Response, now: number, fallback: number): number {
  const raw = response.headers.get("retry-after")?.trim();
  const seconds = raw && /^\d+(?:\.\d+)?$/.test(raw) ? Number(raw)
    : raw ? (Date.parse(raw) - now) / 1000 : fallback;
  return Math.min(86_400, Math.max(1, Math.ceil(Number.isFinite(seconds) ? seconds : fallback)));
}

async function readSiri(response: Response, mode: PrimRealtimeRequest["mode"], signal: AbortSignal) {
  const maximum = MAX_RESPONSE_BYTES[mode];
  if (!response.body || Number(response.headers.get("content-length")) > maximum) {
    await response.body?.cancel();
    throw new Error("Invalid upstream response");
  }
  const reader = response.body.getReader(), chunks: Uint8Array[] = [];
  let bytes = 0;
  const cancel = () => { void reader.cancel().catch(() => {}); };
  signal.addEventListener("abort", cancel, { once: true });
  try {
    signal.throwIfAborted();
    while (true) {
      const part = await reader.read();
      signal.throwIfAborted();
      if (part.done) break;
      bytes += part.value.byteLength;
      if (bytes > maximum) throw new Error("Invalid upstream response");
      chunks.push(part.value);
    }
    const body = new Uint8Array(bytes);
    let offset = 0;
    for (const chunk of chunks) { body.set(chunk, offset); offset += chunk.byteLength; }
    const siri: unknown = JSON.parse(new TextDecoder().decode(body));
    if (!record(siri) || !record(siri.Siri) || !record(siri.Siri.ServiceDelivery)) throw new Error("Invalid SIRI");
    const service = siri.Siri.ServiceDelivery;
    const deliveries = service[mode === "stop" ? "StopMonitoringDelivery" : "EstimatedTimetableDelivery"];
    if (service.Status === false || service.Status === "false" || service.ErrorCondition || !Array.isArray(deliveries)
      || deliveries.some(delivery => !record(delivery) || delivery.Status === false || delivery.Status === "false" || delivery.ErrorCondition)) {
      throw new Error("Invalid SIRI delivery");
    }
    const serializedBytes = new TextEncoder().encode(JSON.stringify(siri)).byteLength;
    if (serializedBytes > maximum) throw new Error("Invalid upstream response");
    return { siri, bytes: Math.max(bytes, serializedBytes) };
  } finally {
    signal.removeEventListener("abort", cancel);
    await reader.cancel().catch(() => {});
  }
}

type Cached = { result: PrimRealtimeResult; fetchedAt: number; expiresAt: number; bytes: number };
type Pending = { controller: AbortController; promise: Promise<PrimRealtimeResult>; consumers: number };

/** Per-instance protections only: deployment-level limits must bound aggregate PRIM usage. */
export function createPrimRealtimeLoader(deps: {
  getKey: () => string | undefined;
  fetch: typeof fetch;
  now: () => number;
  timeoutSignal?: (milliseconds: number) => AbortSignal;
}) {
  const cache = new Map<string, Cached>(), pending = new Map<string, Pending>();
  let cacheBytes = 0, previousKey = "", generation = 0;
  let calls: number[] = [];
  let cooldown: { until: number; status: number } | undefined;

  function block(status: number, seconds: number) {
    const until = deps.now() + seconds * 1000;
    if (!cooldown || until > cooldown.until) cooldown = { until, status };
  }
  function blockedResult(): PrimRealtimeResult | undefined {
    if (!cooldown || cooldown.until <= deps.now()) return undefined;
    return {
      status: cooldown.status, body: { error: cooldown.status === 429 ? "rate_limited" : "unavailable" },
      retryAfterSeconds: Math.max(1, Math.ceil((cooldown.until - deps.now()) / 1000)),
    };
  }
  function recordQuota(response: Response) {
    const remaining = response.headers.get("x-ratelimit-remaining-day") ?? response.headers.get("ratelimit-remaining");
    if (remaining === null || !/^\d+$/.test(remaining.trim()) || Number(remaining) !== 0) return;
    // PRIM reports a delta in seconds to the daily reset, not an epoch timestamp.
    const raw = response.headers.get("ratelimit-reset")?.trim();
    const delta = raw && /^\d+$/.test(raw) ? Number(raw) : 86_400;
    block(429, Math.min(86_400, Math.max(1, delta)));
  }

  function removeCached(id: string) {
    const value = cache.get(id);
    if (value) { cacheBytes -= value.bytes; cache.delete(id); }
  }
  function subscribe(work: Pending, signal?: AbortSignal): Promise<PrimRealtimeResult> {
    return new Promise(resolve => {
      work.consumers++;
      let done = false;
      const finish = (result: PrimRealtimeResult) => {
        if (done) return;
        done = true;
        signal?.removeEventListener("abort", cancel);
        work.consumers--;
        if (work.consumers === 0) work.controller.abort();
        resolve(result);
      };
      const cancel = () => finish(unavailable());
      signal?.addEventListener("abort", cancel, { once: true });
      if (signal?.aborted) cancel();
      void work.promise.then(finish, () => finish(unavailable()));
    });
  }

  return async (input: PrimRealtimeRequest, signal?: AbortSignal): Promise<PrimRealtimeResult> => {
    if (!validInput(input)) return invalid();
    if (signal?.aborted) return unavailable();
    const secret = deps.getKey()?.trim() || "";
    if (secret !== previousKey) {
      previousKey = secret; generation++;
      for (const work of pending.values()) work.controller.abort();
      pending.clear(); cache.clear(); cacheBytes = 0; calls = []; cooldown = undefined;
    }
    if (!secret) return unavailable(60);
    const now = deps.now();
    const id = input.mode + ":" + (input.mode === "stop" ? input.stopRef : input.lineRef);
    for (const [key, value] of cache) if (value.expiresAt <= now || value.fetchedAt > now) removeCached(key);
    const cached = cache.get(id);
    const freshFallback = (): PrimRealtimeResult | undefined => cached
      && cached.fetchedAt <= deps.now() && cached.expiresAt > deps.now()
      && deps.getKey()?.trim() === secret ? cached.result : undefined;
    if (cached && now - cached.fetchedAt < REFRESH_AFTER[input.mode]) return cached.result;
    const existing = pending.get(id);
    if (existing && !existing.controller.signal.aborted) return subscribe(existing, signal);
    const blocked = blockedResult();
    if (blocked) return freshFallback() ?? blocked;
    calls = calls.filter(at => at <= now && at > now - 60_000);
    if (pending.size >= MAX_PENDING || calls.length >= MAX_CALLS_PER_MINUTE) {
      return freshFallback() ?? { status: 429, body: { error: "rate_limited" }, retryAfterSeconds: pending.size >= MAX_PENDING ? 1 : 60 };
    }
    calls.push(now);
    const controller = new AbortController(), version = generation;
    const work: Pending = { controller, promise: Promise.resolve(unavailable()), consumers: 0 };
    pending.set(id, work);
    work.promise = (async () => {
      const requestSignal = AbortSignal.any([
        controller.signal, (deps.timeoutSignal ?? AbortSignal.timeout)(TIMEOUT_MS),
      ]);
      try {
        const response = await deps.fetch(upstreamURL(input), {
          method: "GET", headers: { Accept: "application/json", apiKey: secret },
          redirect: "error", cache: "no-store", signal: requestSignal,
        });
        if (requestSignal.aborted || version !== generation || deps.getKey()?.trim() !== secret) return unavailable();
        recordQuota(response);
        if (!response.ok) {
          await response.body?.cancel();
          const status = response.status === 429 ? 429 : 503;
          const delay = retryAfter(response, deps.now(), response.status === 429 ? 60 : response.status === 401 || response.status === 403 ? 300 : 5);
          block(status, delay);
          return freshFallback() ?? blockedResult() ?? unavailable();
        }
        const { siri, bytes } = await readSiri(response, input.mode, requestSignal);
        if (requestSignal.aborted || version !== generation || deps.getKey()?.trim() !== secret) return unavailable();
        const age = Number(response.headers.get("age") ?? "0");
        if (!Number.isFinite(age) || age < 0 || age * 1000 >= TTL[input.mode]) throw new Error("Expired response");
        const fetchedAt = deps.now() - age * 1000, expiresAt = fetchedAt + TTL[input.mode];
        const result: PrimRealtimeResult = { status: 200, body: {
          fetchedAt: new Date(fetchedAt).toISOString(), expiresAt: new Date(expiresAt).toISOString(), siri,
        } };
        while (cache.size >= MAX_CACHE_ENTRIES || cacheBytes + bytes > MAX_CACHE_BYTES) {
          const oldest = cache.keys().next().value;
          if (oldest === undefined) break;
          removeCached(oldest);
        }
        removeCached(id);
        cache.set(id, { result, fetchedAt, expiresAt, bytes }); cacheBytes += bytes;
        return result;
      } catch {
        if (!controller.signal.aborted && version === generation && deps.getKey()?.trim() === secret) {
          block(503, 5);
        }
        return !controller.signal.aborted && version === generation
          ? freshFallback() ?? blockedResult() ?? unavailable() : unavailable();
      } finally {
        if (pending.get(id) === work) pending.delete(id);
      }
    })();
    return subscribe(work, signal);
  };
}

export const loadPrimRealtime = createPrimRealtimeLoader({
  getKey: () => process.env.PRIM_API_KEY,
  fetch: (...args) => fetch(...args),
  now: () => Date.now(),
});

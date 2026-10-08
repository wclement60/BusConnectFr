import { transit_realtime as GTFS } from "gtfs-realtime-bindings";

export type IDFMAlert = {
  id: string; title: string; description: string; url?: string; cause?: number; effect?: number;
  activePeriods: { start?: string; end?: string }[];
  informedEntities: { routeId?: string; stopId?: string; agencyId?: string; routeType?: number; tripId?: string; directionId?: number }[];
};
export type IDFMAlertsEnvelope = {
  source: "idfm-gtfs-alerts"; fetchedAt: string; expiresAt: string; feedTimestamp: string; alerts: IDFMAlert[];
};
type Result = { status: number; body: IDFMAlertsEnvelope | { error: "unavailable" }; retryAfterSeconds?: number };
const UPSTREAM = "http://gtfsidfm.clarifygdps.com/gtfs-rt-alerts-idfm";
const SOURCE_TTL = 600_000, CACHE_TTL = 120_000, MAX_BYTES = 8 * 1024 * 1024;
const own = (value: object, key: string) => Object.prototype.hasOwnProperty.call(value, key);
function number(value: unknown): number | undefined {
  const n = typeof value === "number" ? value : value && typeof value === "object" && "toNumber" in value
    && typeof value.toNumber === "function" ? value.toNumber() : undefined;
  return typeof n === "number" && Number.isSafeInteger(n) ? n : undefined;
}
function time(value: unknown): number | undefined {
  const n = number(value); return n !== undefined && n >= 946684800 && n <= 4102444800 ? n * 1000 : undefined;
}
function text(value: GTFS.ITranslatedString | null | undefined): string {
  const all = value?.translation ?? [];
  const selected = all.find(t => t.language === "fr" || t.language?.startsWith("fr-")) ?? all.find(t => !t.language) ?? all[0];
  return typeof selected?.text === "string" ? selected.text.slice(0, 16000).trim() : "";
}
function identifier(value: unknown): value is string {
  return typeof value === "string" && /^IDFM:[^\s\u0000-\u001f\u007f]{1,507}$/.test(value);
}

/** Keep complete selectors and every application period. A line alert is never a skipped visit. */
export function normalizeIDFMAlerts(feed: GTFS.IFeedMessage, now: number): IDFMAlertsEnvelope {
  const stamp = feed.header && own(feed.header, "timestamp") ? time(feed.header.timestamp) : undefined;
  if (feed.header?.gtfsRealtimeVersion !== "2.0" || (feed.header.incrementality ?? 0) !== 0 || stamp === undefined
    || stamp > now + 1000 || stamp <= now - SOURCE_TTL || !Array.isArray(feed.entity) || feed.entity.length > 10000) throw new Error("Invalid alerts feed");
  const alerts: IDFMAlert[] = [], ids = new Set<string>();
  for (const entity of feed.entity) {
    const alert = entity.alert;
    if (entity.isDeleted || !alert || !entity.id || entity.id.length > 512 || ids.has(entity.id)) continue;
    ids.add(entity.id);
    if ((alert.activePeriod?.length ?? 0) > 1000 || (alert.informedEntity?.length ?? 0) > 10000) throw new Error("Alert exceeds bounds");
    const activePeriods: IDFMAlert["activePeriods"] = [];
    for (const period of alert.activePeriod ?? []) {
      const start = own(period, "start") ? time(period.start) : undefined, end = own(period, "end") ? time(period.end) : undefined;
      if ((own(period, "start") && start === undefined) || (own(period, "end") && end === undefined)
        || (start !== undefined && end !== undefined && start >= end) || (end !== undefined && end <= now)) continue;
      activePeriods.push({ start: start === undefined ? undefined : new Date(start).toISOString(), end: end === undefined ? undefined : new Date(end).toISOString() });
    }
    if (alert.activePeriod?.length && !activePeriods.length) continue;
    const informedEntities: IDFMAlert["informedEntities"] = [];
    for (const selector of alert.informedEntity ?? []) {
      const out: IDFMAlert["informedEntities"][number] = {};
      if (own(selector, "routeId")) { if (!/^IDFM:C[0-9]{1,12}$/.test(selector.routeId ?? "")) continue; out.routeId = selector.routeId!; }
      if (own(selector, "stopId")) { if (!identifier(selector.stopId)) continue; out.stopId = selector.stopId; }
      if (own(selector, "agencyId")) { if (!identifier(selector.agencyId)) continue; out.agencyId = selector.agencyId; }
      if (own(selector, "routeType")) { const v = number(selector.routeType); if (v === undefined || v < 0) continue; out.routeType = v; }
      if (own(selector, "directionId")) { if (selector.directionId !== 0 && selector.directionId !== 1) continue; out.directionId = selector.directionId; }
      if (selector.trip) { if (!identifier(selector.trip.tripId)) continue; out.tripId = selector.trip.tripId;
        if (selector.trip.routeId && selector.trip.routeId !== out.routeId) { if (out.routeId || !/^IDFM:C[0-9]{1,12}$/.test(selector.trip.routeId)) continue; out.routeId = selector.trip.routeId; }
      }
      if (Object.keys(out).length) informedEntities.push(out);
    }
    const title = text(alert.headerText), description = text(alert.descriptionText), rawURL = text(alert.url);
    if (!informedEntities.length || (!title && !description)) continue;
    let url: string | undefined;
    try { const parsed = new URL(rawURL); if ((parsed.protocol === "https:" || parsed.protocol === "http:") && !parsed.username && !parsed.password) url = parsed.href; } catch {}
    alerts.push({ id: entity.id, title: title || "Information trafic", description, url,
      cause: own(alert, "cause") ? number(alert.cause) : undefined, effect: own(alert, "effect") ? number(alert.effect) : undefined, activePeriods, informedEntities });
  }
  const body: IDFMAlertsEnvelope = { source: "idfm-gtfs-alerts", fetchedAt: new Date(now).toISOString(),
    expiresAt: new Date(Math.min(now + CACHE_TTL, stamp + SOURCE_TTL)).toISOString(), feedTimestamp: new Date(stamp).toISOString(), alerts };
  if (new TextEncoder().encode(JSON.stringify(body)).byteLength > 4 * 1024 * 1024) throw new Error("Alerts response exceeds bounds");
  return body;
}

/** Shared full-network snapshot; fixed upstream, bounded download, cooldown and no stale-on-error response. */
export function createIDFMAlertsLoader(deps: { fetch: typeof fetch; now: () => number }) {
  let cached: IDFMAlertsEnvelope | undefined, pending: Promise<Result> | undefined, blockedUntil = 0;
  const unavailable = (): Result => ({ status: 503, body: { error: "unavailable" }, retryAfterSeconds: Math.max(1, Math.ceil((blockedUntil - deps.now()) / 1000)) });
  return async (): Promise<Result> => {
    if (cached && Date.parse(cached.expiresAt) > deps.now() && Date.parse(cached.fetchedAt) <= deps.now() + 1000) return { status: 200, body: cached };
    if (pending) return pending;
    if (blockedUntil > deps.now()) return unavailable();
    pending = (async () => {
      try {
        const signal = AbortSignal.timeout(8000);
        const response = await deps.fetch(UPSTREAM, { method: "GET", headers: { Accept: "application/octet-stream" }, redirect: "error", cache: "no-store", signal });
        if (!response.ok || !response.body || Number(response.headers.get("content-length")) > MAX_BYTES) {
          await response.body?.cancel();
          const retry = response.headers.get("retry-after");
          blockedUntil = deps.now() + (retry && /^\d+$/.test(retry) ? Math.min(300, Math.max(10, Number(retry))) : 30) * 1000;
          return unavailable();
        }
        const reader = response.body.getReader(), chunks: Uint8Array[] = []; let size = 0;
        const cancel = () => { void reader.cancel().catch(() => {}); }; signal.addEventListener("abort", cancel, { once: true });
        try {
          while (true) { signal.throwIfAborted(); const chunk = await reader.read(); signal.throwIfAborted(); if (chunk.done) break;
            size += chunk.value.byteLength; if (size > MAX_BYTES) throw new Error("Feed exceeds bound"); chunks.push(chunk.value); }
        } finally { signal.removeEventListener("abort", cancel); await reader.cancel().catch(() => {}); }
        const data = new Uint8Array(size); let offset = 0; for (const chunk of chunks) { data.set(chunk, offset); offset += chunk.byteLength; }
        const body = normalizeIDFMAlerts(GTFS.FeedMessage.decode(data), deps.now());
        if (Date.parse(body.expiresAt) <= deps.now()) throw new Error("Expired during decode");
        cached = body; return { status: 200, body };
      } catch { blockedUntil = Math.max(blockedUntil, deps.now() + 30000); return unavailable(); }
      finally { pending = undefined; }
    })();
    return pending;
  };
}
export const loadIDFMAlerts = createIDFMAlertsLoader({ fetch: (...args) => fetch(...args), now: () => Date.now() });

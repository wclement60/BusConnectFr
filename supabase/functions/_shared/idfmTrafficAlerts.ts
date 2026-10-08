/** IDFM traffic feed used by iOS. Public reads only; no subscriptions or sends. */
export const IDFM_TRAFFIC_ALERTS_URL = "https://bus-connect-idfm-api.vercel.app/api/idfm/alerts";
export type IDFMTrafficRoute = { routeId: string; shortName: string; routeType?: number; agencyId?: string };
export type IDFMTrafficItem = {
  externalId: string; title: string; message: string; typeLabel: string;
  routeIds: string[]; lineNumbers: string[]; start: string; end: string;
};
export type IDFMTrafficSeedAlert = { external_id: string; title: string; line_numbers: string[] };
export type IDFMTrafficSnapshot = { expiresAt: string; disruptions: IDFMTrafficItem[]; seedAlerts: IDFMTrafficSeedAlert[] };
export class IDFMTrafficError extends Error {
  constructor() { super("IDFM traffic alerts unavailable"); this.name = "IDFMTrafficError"; }
}
const MAX_BYTES = 4 * 1024 * 1024, FEED_TTL = 600_000, CACHE_TTL = 120_000;
const ROUTE = /^IDFM:C[0-9]{1,12}$/;
const IDENTITY = /^IDFM:[^\s\u0000-\u001f\u007f]{1,507}$/;
const own = (value: object, key: string): boolean => Object.prototype.hasOwnProperty.call(value, key);
function object(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}
function timestamp(value: unknown): number {
  if (typeof value !== "string" || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{3})?Z$/.test(value)) throw new IDFMTrafficError();
  const parsed = Date.parse(value);
  if (!Number.isFinite(parsed) || new Date(parsed).toISOString() !== (value.includes(".") ? value : value.replace("Z", ".000Z"))) throw new IDFMTrafficError();
  return parsed;
}
function plainText(raw: string): string {
  let value = raw;
  for (let pass = 0; pass < 2; pass++) {
    value = value.replace(/&#(x[0-9a-f]+|[0-9]+);/gi, (_, code: string) => {
      const n = code[0].toLowerCase() === "x" ? parseInt(code.slice(1), 16) : Number(code);
      return Number.isSafeInteger(n) && n >= 32 && n <= 0x10ffff && !(n >= 0x7f && n <= 0x9f)
        && !(n >= 0xd800 && n <= 0xdfff) ? String.fromCodePoint(n) : "";
    }).replace(/<br\s*\/?>/gi, " ").replace(/<\/p>/gi, " ").replace(/<[^>]+>/g, "")
      .replace(/&nbsp;/gi, " ").replace(/&amp;/gi, "&").replace(/&lt;/gi, "<")
      .replace(/&gt;/gi, ">").replace(/&quot;/gi, '"').replace(/&apos;/gi, "'");
  }
  return value.replace(/[\u0000-\u001f\u007f-\u009f]/g, " ").replace(/\s+/g, " ").trim();
}
/** This narrows producer-supplied IDs only; a title never creates an identity. */
export function idfmSingleBusNumber(title: string): string | undefined {
  const match = title.match(/^\s*Bus\s+([A-Z]{0,3}[0-9]{1,5}[A-Z]?|[A-Z]{1,3})\s*(:|[-–—])\s*(.*)$/i);
  if (!match) return undefined;
  if (match[2] !== ":" && !/^(?:Travaux|Arr[êe]t|D[ée]viation|Perturbation|Information|Interruption|Modification)\b/i.test(match[3])) return undefined;
  if (/\bBus\s+[A-Z0-9]+\s*:/i.test(match[3])) return undefined;
  return match[1].toUpperCase();
}

export function normalizeIDFMTrafficAlerts(body: unknown, routes: IDFMTrafficRoute[], now = Date.now()): IDFMTrafficSnapshot {
  if (!Number.isFinite(now) || !object(body) || body.source !== "idfm-gtfs-alerts" || !Array.isArray(body.alerts)
      || body.alerts.length > 10_000 || !Array.isArray(routes) || routes.length > 100_000) throw new IDFMTrafficError();
  const fetched = timestamp(body.fetchedAt), expiry = timestamp(body.expiresAt), feed = timestamp(body.feedTimestamp);
  if (fetched > now + 1000 || feed > now + 1000 || now - feed >= FEED_TTL || expiry <= now
      || expiry <= fetched || expiry - fetched > CACHE_TTL || expiry > feed + FEED_TTL) throw new IDFMTrafficError();
  const known = new Map<string, IDFMTrafficRoute>(), ambiguous = new Set<string>();
  for (const route of routes) {
    if (!object(route) || typeof route.routeId !== "string" || !ROUTE.test(route.routeId)
        || typeof route.shortName !== "string" || !route.shortName.trim() || route.shortName.trim().length > 200) continue;
    if (known.has(route.routeId)) ambiguous.add(route.routeId);
    else known.set(route.routeId, route);
  }
  for (const id of ambiguous) known.delete(id);
  const seen = new Set<string>(), disruptions: IDFMTrafficItem[] = [], seedAlerts: IDFMTrafficSeedAlert[] = [];
  for (const raw of body.alerts) {
    if (!object(raw) || typeof raw.id !== "string" || !raw.id || raw.id.length > 512 || /[\u0000-\u001f\u007f]/.test(raw.id) || seen.has(raw.id)
        || typeof raw.title !== "string" || raw.title.length > 16_000
        || typeof raw.description !== "string" || raw.description.length > 16_000
        || !Array.isArray(raw.activePeriods) || raw.activePeriods.length > 1000
        || !Array.isArray(raw.informedEntities) || raw.informedEntities.length > 10_000 || !raw.informedEntities.length) throw new IDFMTrafficError();
    seen.add(raw.id);
    const periods = raw.activePeriods.map(period => {
      if (!object(period) || Object.keys(period).some(key => key !== "start" && key !== "end")) throw new IDFMTrafficError();
      const start = own(period, "start") ? timestamp(period.start) : undefined;
      const end = own(period, "end") ? timestamp(period.end) : undefined;
      if (start !== undefined && end !== undefined && start >= end) throw new IDFMTrafficError();
      return { start, end, raw: period };
    });
    // Active OR forthcoming publications are eligible, never expired ones. Keep
    // interval gaps: multiple periods must not be flattened into a continuous range.
    if (periods.length && periods.every(period => period.end !== undefined && period.end <= now)) continue;
    const title = plainText(raw.title), message = plainText(raw.description), bus = idfmSingleBusNumber(title);
    if (!title && !message) continue;
    const ids = new Set<string>();
    for (const selector of raw.informedEntities) {
      if (!object(selector) || Object.keys(selector).some(key => !["routeId", "stopId", "agencyId", "routeType", "tripId", "directionId"].includes(key))
          || typeof selector.routeId !== "string" || !ROUTE.test(selector.routeId)) continue;
      const route = known.get(selector.routeId); if (!route) continue;
      if (["stopId", "tripId", "agencyId"].some(key => own(selector, key) && (typeof selector[key] !== "string" || !IDENTITY.test(selector[key] as string)))) continue;
      if (own(selector, "agencyId") && selector.agencyId !== route.agencyId) continue;
      if (own(selector, "routeType") && (!Number.isSafeInteger(selector.routeType) || (selector.routeType as number) < 0 || selector.routeType !== route.routeType)) continue;
      if (own(selector, "directionId") && selector.directionId !== 0 && selector.directionId !== 1) continue;
      if (bus) {
        const mode = route.routeType;
        if (!(mode === 3 || mode === 11 || (typeof mode === "number" && mode >= 700 && mode <= 799))
            || route.shortName.trim().toUpperCase() !== bus) continue;
      }
      ids.add(route.routeId);
    }
    const routeIds = [...ids].sort();
    const lineNumbers = [...new Set(routeIds.map(id => known.get(id)!.shortName.trim()))];
    // Seed valid publications even when their route scope is not yet usable.
    // A later catalogue change must not turn an old alert into a new push.
    seedAlerts.push({ external_id: raw.id, title: title || "Information trafic", line_numbers: lineNumbers });
    if (!routeIds.length) continue;
    const single = periods.length === 1 ? periods[0].raw : undefined;
    disruptions.push({ externalId: raw.id, title: title || "Information trafic", message,
      typeLabel: raw.cause === 10 ? "Travaux" : "Information trafic", routeIds,
      lineNumbers,
      start: typeof single?.start === "string" ? single.start : "", end: typeof single?.end === "string" ? single.end : "" });
  }
  return { expiresAt: body.expiresAt as string, disruptions, seedAlerts };
}

export async function loadIDFMTrafficAlerts(routes: IDFMTrafficRoute[], options: {
  fetcher?: typeof fetch; now?: () => number;
} = {}): Promise<IDFMTrafficSnapshot> {
  const fetcher = options.fetcher ?? fetch, now = options.now ?? Date.now;
  const signal = AbortSignal.timeout(10_000);
  try {
    const response = await fetcher(IDFM_TRAFFIC_ALERTS_URL, { method: "GET", headers: { Accept: "application/json" }, redirect: "error", signal });
    if (!response.ok || !response.body || Number(response.headers.get("content-length")) > MAX_BYTES) {
      await response.body?.cancel(); throw new IDFMTrafficError();
    }
    const reader = response.body.getReader(), decoder = new TextDecoder("utf-8", { fatal: true });
    const cancel = () => { void reader.cancel().catch(() => {}); };
    signal.addEventListener("abort", cancel, { once: true });
    let size = 0, text = "";
    try {
      while (true) {
        signal.throwIfAborted(); const part = await reader.read(); signal.throwIfAborted();
        if (part.done) break;
        size += part.value.byteLength; if (size > MAX_BYTES) throw new IDFMTrafficError();
        text += decoder.decode(part.value, { stream: true });
      }
      text += decoder.decode();
    } finally { signal.removeEventListener("abort", cancel); await reader.cancel().catch(() => {}); reader.releaseLock(); }
    return normalizeIDFMTrafficAlerts(JSON.parse(text), routes, now());
  } catch { throw new IDFMTrafficError(); }
}

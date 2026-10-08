/** GTFS reads for notification workers. Instantiate once per authorized request.
 * A registry failure or a previously managed network is NEVER a SQL fallback.
 * Public reads need no token; user/account/manual-event data stays in Supabase.
 */
export class GTFSNotificationError extends Error {
  status: number;
  code: string;
  constructor(code: string, message: string, status = 503) {
    super(message); this.name = "GTFSNotificationError"; this.code = code; this.status = status;
  }
}
export type GTFSNetwork = {
  networkId: string; name: string; version: string; timezone: string;
};
export type GTFSTripContext = {
  network: GTFSNetwork; version: string;
  trip: { trip_id: string; route_id: string; direction_id?: number | null; trip_headsign?: string | null };
  route: { route_id: string; route_short_name?: string | null; route_long_name?: string | null };
  stopTimes: GTFSNotificationStopTime[];
};
export type GTFSNotificationStopTime = {
  trip_id: string; stop_id: string; stop_sequence: number;
  departure_time: string | null; arrival_time?: string | null; stop_name?: string | null;
};
type Registry = { managedNetworkIds: string[]; networks: GTFSNetwork[] };
const VERSION = /^[0-9a-f]{64}$/;
const fail = (code = "gtfs_unavailable", message = "GTFS service unavailable") => new GTFSNotificationError(code, message);
function object(value: unknown): value is Record<string, unknown> { return value !== null && typeof value === "object" && !Array.isArray(value); }
export function validServiceDate(value: string): boolean {
  const date = new Date(`${value}T12:00:00Z`);
  return /^\d{4}-\d{2}-\d{2}$/.test(value) && Number.isFinite(+date) && date.toISOString().slice(0, 10) === value;
}
export function gtfsSeconds(raw: string | null | undefined): number | null {
  if (typeof raw !== "string" || !/^\d{1,3}:[0-5]\d:[0-5]\d$/.test(raw)) return null;
  const [h, m, s] = raw.split(":").map(Number);
  return h * 3600 + m * 60 + s;
}
export function civilDate(now: Date, timeZone: string): string {
  return new Intl.DateTimeFormat("en-CA", { timeZone, year: "numeric", month: "2-digit", day: "2-digit" }).format(now);
}
export function addServiceDays(day: string, offset: number): string {
  if (!validServiceDate(day)) throw fail("invalid_service_date", "Invalid GTFS service date");
  return new Date(Date.parse(`${day}T12:00:00Z`) + offset * 86400000).toISOString().slice(0, 10);
}
/** GTFS origin is local noon minus twelve ELAPSED hours, including on DST days. */
export function gtfsDepartureInstant(day: string, raw: string, timeZone: string): number {
  const seconds = gtfsSeconds(raw);
  if (!validServiceDate(day) || seconds === null) throw fail("invalid_schedule", "Invalid GTFS departure");
  const noonUTC = Date.parse(`${day}T12:00:00Z`);
  const formatter = new Intl.DateTimeFormat("en-CA", { timeZone, year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit", hourCycle: "h23" });
  let noon = noonUTC;
  for (let pass = 0; pass < 3; pass++) {
    const parts = Object.fromEntries(formatter.formatToParts(new Date(noon)).map(p => [p.type, p.value]));
    const displayed = Date.UTC(+parts.year, +parts.month - 1, +parts.day, +parts.hour, +parts.minute, +parts.second);
    const delta = noonUTC - displayed;
    noon += delta;
    if (!delta) return noon - 12 * 3600000 + seconds * 1000;
  }
  throw fail("invalid_timezone", "GTFS timezone could not be resolved");
}
export class GTFSNotificationResolver {
  private base: URL;
  private registryPromise?: Promise<Registry>;
  private snapshots = new Map<string, Promise<GTFSNetwork>>();
  private trips = new Map<string, Promise<GTFSTripContext>>();
  private services = new Map<string, Promise<boolean>>();
  private routes = new Map<string, Promise<GTFSTripContext["route"]>>();
  private fetcher: typeof fetch;
  private deadline: number;
  constructor(baseURL = "https://gtfs.busconnect.fr", fetcher: typeof fetch = fetch, deadline = Date.now() + 90_000) {
    this.base = new URL(baseURL);
    if (this.base.protocol !== "https:" || this.base.username || this.base.password || this.base.search || this.base.hash) throw fail("invalid_gtfs_url", "GTFS service must use HTTPS");
    this.fetcher = fetcher; this.deadline = deadline;
  }
  private async read(path: string, params: Record<string, string> = {}): Promise<Record<string, unknown>> {
    const remaining = this.deadline - Date.now();
    if (remaining <= 0) throw fail("gtfs_timeout", "GTFS lookup deadline exceeded");
    const url = new URL(path, this.base);
    for (const [key, value] of Object.entries(params)) url.searchParams.set(key, value);
    try {
      const response = await this.fetcher(url, { headers: { Accept: "application/json" }, redirect: "error", signal: AbortSignal.timeout(Math.min(12000, remaining)) });
      const reader = response.body?.getReader();
      if (!reader) throw fail();
      const chunks: Uint8Array[] = []; let size = 0;
      try {
        while (true) {
          const part = await reader.read(); if (part.done) break;
          size += part.value.byteLength;
          if (size > 4 * 1024 * 1024) throw fail("gtfs_response_too_large", "GTFS response is too large");
          chunks.push(part.value);
        }
      } finally { await reader.cancel().catch(() => {}); }
      const bytes = new Uint8Array(size); let at = 0;
      for (const chunk of chunks) { bytes.set(chunk, at); at += chunk.length; }
      const body: unknown = JSON.parse(new TextDecoder().decode(bytes));
      if (!response.ok) {
        const code = object(body) && object(body.error) ? body.error.code : undefined;
        if (response.status === 404 && code === "trip_not_found") throw new GTFSNotificationError("trip_not_found", "GTFS trip not found", 404);
        throw fail();
      }
      if (!object(body)) throw fail("invalid_gtfs_response", "Invalid GTFS response");
      return body;
    } catch (error) {
      if (error instanceof GTFSNotificationError) throw error;
      throw fail(); // Do not expose provider bodies, URLs or credentials in errors.
    }
  }
  async registry(): Promise<Registry> {
    this.registryPromise ??= (async () => {
      // These workers resolve published static trips, including IDFM. The
      // unqualified registry intentionally hides IDFM from older app versions.
      const body = await this.read("/v1/networks", { idfm_static: "1" });
      if (body.schemaVersion !== 1 || !Array.isArray(body.managedNetworkIds) || !Array.isArray(body.networks)
        || body.managedNetworkIds.some(id => typeof id !== "string" || !id)) throw fail("invalid_registry", "Invalid GTFS registry");
      const ids = new Set<string>();
      const networks = body.networks.map(row => {
        if (!object(row) || typeof row.networkId !== "string" || !/^[A-Za-z0-9][A-Za-z0-9_-]{0,79}$/.test(row.networkId) || ids.has(row.networkId)
          || typeof row.version !== "string" || !VERSION.test(row.version) || typeof row.timezone !== "string"
          || !(body.managedNetworkIds as string[]).includes(row.networkId)) throw fail("invalid_registry", "Invalid GTFS registry");
        new Intl.DateTimeFormat("en", { timeZone: row.timezone });
        ids.add(row.networkId);
        return { networkId: row.networkId, name: typeof row.name === "string" ? row.name : row.networkId, version: row.version, timezone: row.timezone };
      });
      return { managedNetworkIds: body.managedNetworkIds as string[], networks };
    })();
    return this.registryPromise;
  }
  async network(networkId: string): Promise<GTFSNetwork | null> {
    const registry = await this.registry();
    if (!registry.managedNetworkIds.includes(networkId)) return null;
    const entry = registry.networks.find(n => n.networkId === networkId);
    if (!entry) throw fail("network_disabled", "Managed GTFS network is unavailable");
    if (!this.snapshots.has(networkId)) this.snapshots.set(networkId, (async () => {
      // Pin the registry's immutable version: a concurrent publication cannot mix reads.
      const body = await this.read(`/v1/networks/${encodeURIComponent(networkId)}/manifest`, { version: entry.version });
      this.check(body, entry);
      if (body.timezone !== entry.timezone || body.schemaVersion !== 1) throw fail("invalid_manifest", "Invalid GTFS manifest");
      return entry;
    })());
    return this.snapshots.get(networkId)!;
  }
  private check(body: Record<string, unknown>, network: GTFSNetwork): void {
    if (body.networkId !== network.networkId || body.version !== network.version) throw fail("snapshot_mismatch", "GTFS snapshot mismatch");
  }
  async trip(networkId: string, tripId: string): Promise<GTFSTripContext | null> {
    const network = await this.network(networkId); if (!network) return null;
    const key = JSON.stringify([networkId, tripId]);
    if (!this.trips.has(key)) this.trips.set(key, (async () => {
      const body = await this.read(`/v1/networks/${encodeURIComponent(networkId)}/trip`, { trip_id: tripId, version: network.version });
      this.check(body, network);
      if (!object(body.trip) || body.trip.trip_id !== tripId || typeof body.trip.route_id !== "string" || !Array.isArray(body.stopTimes)) throw fail("invalid_trip", "Invalid GTFS trip");
      for (const row of body.stopTimes) {
        if (!object(row) || row.trip_id !== tripId || typeof row.stop_id !== "string" || !Number.isSafeInteger(row.stop_sequence)
          || (row.stop_sequence as number) < 0 || !(row.departure_time === null || typeof row.departure_time === "string")) throw fail("invalid_stop_times", "Invalid GTFS stop times");
      }
      const routeId = body.trip.route_id;
      const routeKey = JSON.stringify([networkId, routeId]);
      if (!this.routes.has(routeKey)) this.routes.set(routeKey, (async () => {
        const routeBody = await this.read(`/v1/networks/${encodeURIComponent(networkId)}/route`, { route_id: routeId, version: network.version });
        this.check(routeBody, network);
        if (!object(routeBody.route) || routeBody.route.route_id !== routeId) throw fail("invalid_route", "Invalid GTFS route");
        return routeBody.route as GTFSTripContext["route"];
      })());
      return { network, version: network.version, trip: body.trip as GTFSTripContext["trip"], route: await this.routes.get(routeKey)!, stopTimes: (body.stopTimes as GTFSNotificationStopTime[]).slice().sort((a, b) => a.stop_sequence - b.stop_sequence) };
    })());
    return this.trips.get(key)!;
  }
  async runs(networkId: string, tripId: string, day: string): Promise<boolean> {
    if (!validServiceDate(day)) throw new GTFSNotificationError("invalid_service_date", "Invalid service date", 400);
    const network = await this.network(networkId);
    if (!network) throw fail("not_managed", "GTFS service check requested for legacy network");
    const key = JSON.stringify([networkId, tripId, day]);
    if (!this.services.has(key)) this.services.set(key, (async () => {
      const body = await this.read(`/v1/networks/${encodeURIComponent(networkId)}/trip-service`, { trip_id: tripId, service_date: day, version: network.version });
      this.check(body, network);
      if (body.tripId !== tripId || body.serviceDate !== day || typeof body.runs !== "boolean") throw fail("invalid_service", "Invalid GTFS service response");
      return body.runs;
    })());
    return this.services.get(key)!;
  }
}
export function createGTFSNotificationResolver(): GTFSNotificationResolver {
  return new GTFSNotificationResolver(Deno.env.get("GTFS_SERVICE_URL") ?? "https://gtfs.busconnect.fr");
}

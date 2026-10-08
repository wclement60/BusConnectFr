import { GTFSNotificationError, type GTFSNotificationResolver } from "./gtfsNotificationContext.ts";

export type DisruptionRoute = { routeId: string; shortName: string; routeType?: number; agencyId?: string };
/** null means explicitly unmanaged. Failures never select old SQL or mark a
 * disruption seen against an incomplete route catalogue. */
export async function publishedDisruptionRoutes(
  resolver: GTFSNotificationResolver, networkId: string,
  baseURL = Deno.env.get("GTFS_SERVICE_URL") ?? "https://gtfs.busconnect.fr",
  fetcher: typeof fetch = fetch,
): Promise<DisruptionRoute[] | null> {
  const network = await resolver.network(networkId);
  if (!network) return null;
  const failure = () => new GTFSNotificationError("disruption_routes_unavailable", "Published disruption routes unavailable");
  const base = new URL(baseURL);
  if (base.protocol !== "https:" || base.username || base.password || base.search || base.hash) throw failure();
  const deadline = Date.now() + 60_000;
  const routes: DisruptionRoute[] = [], seen = new Set<string>();
  for (let offset = 0; offset < 100_000; offset += 1000) {
    const remaining = deadline - Date.now();
    if (remaining <= 0) throw failure();
    const url = new URL(`/v1/networks/${encodeURIComponent(networkId)}/routes`, base);
    url.search = new URLSearchParams({ version: network.version, limit: "1000", offset: String(offset) }).toString();
    let body: unknown;
    try {
      const response = await fetcher(url, { headers: { Accept: "application/json" }, redirect: "error", signal: AbortSignal.timeout(Math.min(12_000, remaining)) });
      if (!response.ok || !response.body) { await response.body?.cancel(); throw failure(); }
      const reader = response.body.getReader(), decoder = new TextDecoder("utf-8", { fatal: true });
      let size = 0, text = "";
      try {
        while (true) {
          const part = await reader.read(); if (part.done) break;
          size += part.value.length;
          if (size > 4 * 1024 * 1024) throw failure();
          text += decoder.decode(part.value, { stream: true });
        }
        text += decoder.decode(); body = JSON.parse(text);
      } finally { await reader.cancel().catch(() => {}); reader.releaseLock(); }
    } catch { throw failure(); }
    if (!body || typeof body !== "object" || Array.isArray(body)) throw failure();
    const page = body as Record<string, unknown>;
    if (page.networkId !== networkId || page.version !== network.version || !Array.isArray(page.items)
      || page.items.length > 1000 || typeof page.hasMore !== "boolean" || (page.hasMore && page.items.length !== 1000)) throw failure();
    for (const raw of page.items) {
      if (!raw || typeof raw !== "object" || Array.isArray(raw)) throw failure();
      const row = raw as Record<string, unknown>;
      if (typeof row.route_id !== "string" || !row.route_id || seen.has(row.route_id)
        || !(row.route_short_name == null || typeof row.route_short_name === "string")) throw failure();
      seen.add(row.route_id);
      const shortName = typeof row.route_short_name === "string" ? row.route_short_name.trim() : "";
      if (row.route_type != null && (!Number.isSafeInteger(row.route_type) || Number(row.route_type) < 0)) throw failure();
      if (row.agency_id != null && typeof row.agency_id !== "string") throw failure();
      if (shortName) routes.push({ routeId: row.route_id, shortName,
        ...(typeof row.route_type === "number" ? { routeType: row.route_type } : {}),
        ...(typeof row.agency_id === "string" ? { agencyId: row.agency_id } : {}),
      });
    }
    if (!page.hasMore) return routes;
  }
  throw failure();
}

import { loadPrimRealtime, parsePrimRealtimeRequest } from "../../lib/primRealtimeServer.js";

async function handleRequest(request: Request) {
  const headers: Record<string, string> = {
    "Cache-Control": "private, no-store",
    "X-Robots-Tag": "noindex, nofollow, noarchive, nosnippet",
  };
  if (request.method !== "GET") {
    return Response.json({ error: "method_not_allowed" }, { status: 405, headers: { ...headers, Allow: "GET" } });
  }
  const input = parsePrimRealtimeRequest(new URL(request.url));
  if (!input) return Response.json({ error: "invalid_request" }, { status: 400, headers });
  const result = await loadPrimRealtime(input, request.signal);
  if (result.retryAfterSeconds !== undefined) headers["Retry-After"] = String(result.retryAfterSeconds);
  if (result.status === 200 && "expiresAt" in result.body) {
    // Share only public transport data, and never let an edge cache extend source freshness.
    const now = Date.now(), fetchedAt = Date.parse(result.body.fetchedAt), expiresAt = Date.parse(result.body.expiresAt);
    const seconds = Math.floor(Math.min(expiresAt - now - 15_000,
      fetchedAt + (input.mode === "line" ? 45_000 : 20_000) - now) / 1000);
    if (Number.isFinite(seconds) && seconds > 0) {
      headers["Cache-Control"] = `public, max-age=0, s-maxage=${seconds}, must-revalidate`;
    }
  }
  return Response.json(result.body, { status: result.status, headers });
}

export default { fetch: handleRequest };

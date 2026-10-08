import { loadIDFMGTFS, parseIDFMGTFSRequest } from "../../lib/idfmGTFSRealtimeServer.js";

async function handleRequest(request: Request) {
  const headers: Record<string, string> = { "Cache-Control": "private, no-store",
    "X-Robots-Tag": "noindex, nofollow, noarchive, nosnippet" };
  if (request.method !== "GET") return Response.json({ error: "method_not_allowed" }, { status: 405, headers: { ...headers, Allow: "GET" } });
  const input = parseIDFMGTFSRequest(new URL(request.url));
  if (!input) return Response.json({ error: "invalid_request" }, { status: 400, headers });
  const result = await loadIDFMGTFS(input, request.signal);
  if (result.retryAfterSeconds !== undefined) headers["Retry-After"] = String(result.retryAfterSeconds);
  if (result.status === 200 && "expiresAt" in result.body) {
    const now = Date.now();
    const seconds = Math.floor(Math.min(45_000, Date.parse(result.body.fetchedAt) + 45_000 - now,
      Date.parse(result.body.expiresAt) - now - 15_000,
      Date.parse(result.body.feedTimestamp) + 120_000 - now - 15_000) / 1000);
    if (Number.isFinite(seconds) && seconds > 0) headers["Cache-Control"] = `public, max-age=0, s-maxage=${seconds}, must-revalidate`;
  }
  return Response.json(result.body, { status: result.status, headers });
}

export default { fetch: handleRequest };

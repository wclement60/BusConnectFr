import { loadIDFMAlerts } from "../../lib/idfmGTFSAlertsServer.js";
async function handleRequest(request: Request) {
  const headers: Record<string, string> = { "Cache-Control": "private, no-store", "X-Robots-Tag": "noindex, nofollow" };
  if (request.method !== "GET") return Response.json({ error: "method_not_allowed" }, { status: 405, headers: { ...headers, Allow: "GET" } });
  if ([...new URL(request.url).searchParams].length) return Response.json({ error: "invalid_request" }, { status: 400, headers });
  const result = await loadIDFMAlerts();
  if (result.retryAfterSeconds) headers["Retry-After"] = String(result.retryAfterSeconds);
  if (result.status === 200 && "expiresAt" in result.body) {
    const ttl = Math.min(120, Math.floor((Date.parse(result.body.expiresAt) - Date.now()) / 1000));
    if (ttl > 0) headers["Cache-Control"] = `public, max-age=0, s-maxage=${ttl}, must-revalidate`;
  }
  return Response.json(result.body, { status: result.status, headers });
}
export default { fetch: handleRequest };

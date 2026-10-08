import { loadTransitRealtime, parseTransitRealtimeRequest } from "../../lib/transitRealtimeServer.js";

export async function handleTransitRequest(request: Request): Promise<Response> {
  const headers: Record<string, string> = { "Cache-Control": "private, no-store", "X-Robots-Tag": "noindex, nofollow, noarchive, nosnippet" };
  if (request.method !== "POST") return Response.json({ error: "method_not_allowed" }, { status: 405, headers: { ...headers, Allow: "POST" } });
  if (!request.headers.get("content-type")?.toLowerCase().startsWith("application/json") || Number(request.headers.get("content-length")) > 32_768)
    return Response.json({ error: "invalid_request" }, { status: 400, headers });
  let input;
  try {
    if (!request.body) throw new Error("Missing body");
    const reader = request.body.getReader(), chunks: Uint8Array[] = []; let bytes = 0;
    try {
      while (true) {
        request.signal.throwIfAborted(); const part = await reader.read();
        if (part.done) break;
        bytes += part.value.byteLength; if (bytes > 32_768) throw new Error("Oversized request");
        chunks.push(part.value);
      }
    } finally { await reader.cancel().catch(() => {}); }
    const buffer = new Uint8Array(bytes); let offset = 0;
    for (const chunk of chunks) { buffer.set(chunk, offset); offset += chunk.byteLength; }
    input = parseTransitRealtimeRequest(JSON.parse(new TextDecoder().decode(buffer)));
  } catch { input = null; }
  if (!input) return Response.json({ error: "invalid_request" }, { status: 400, headers });
  const result = await loadTransitRealtime(input, request.signal);
  if (result.retryAfterSeconds !== undefined) headers["Retry-After"] = String(result.retryAfterSeconds);
  return Response.json(result.body, { status: result.status, headers });
}

export default { fetch: handleTransitRequest };

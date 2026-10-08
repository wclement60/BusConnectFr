/** Reject public/diagnostic invocations before any database or provider IO. */
export function authorizeFavoriteAlertRequest(request: Request, expected: string | undefined): Response | null {
  if (request.method !== "POST") return new Response("Method Not Allowed", { status: 405 });
  if (!expected || expected.length < 32) return new Response("Cron secret not configured", { status: 503 });
  const supplied = request.headers.get("x-trip-alert-secret") ?? "";
  let difference = supplied.length ^ expected.length;
  for (let i = 0; i < expected.length; i++) difference |= expected.charCodeAt(i) ^ (supplied.charCodeAt(i) || 0);
  return difference === 0 ? null : new Response("Unauthorized", { status: 401 });
}

import { waitUntil } from '@vercel/functions';
import { handleAdminRequest } from '../src/cloud-admin.mjs';
import { cloudRequestURL, webRequest, sendJSON } from '../src/vercel-http.mjs';

export default async function handler(req, res) {
  let url;
  try { url = cloudRequestURL(req.url, 'admin'); }
  catch { return sendJSON(res, 404, { error: { code: 'not_found', message: 'Unknown endpoint' } }); }
  try {
    const request = await webRequest(req, url);
    const response = await handleAdminRequest(request, { waitUntil });
    res.writeHead(response.status, Object.fromEntries(response.headers));
    res.end(Buffer.from(await response.arrayBuffer()));
  } catch {
    return sendJSON(res, 503, { error: { code: 'admin_unavailable', message: 'GTFS administration is unavailable' } });
  }
}

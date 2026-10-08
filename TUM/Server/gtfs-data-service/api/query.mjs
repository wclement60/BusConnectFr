import { cloudRuntime } from '../src/cloud-networks.mjs';
import { cloudRequestURL, sendJSON } from '../src/vercel-http.mjs';



export default async function handler(req, res) {
  if (req.method !== 'GET') {
    res.setHeader('Allow', 'GET');
    return sendJSON(res, 405, { error: { code: 'method_not_allowed', message: 'Only GET is supported' } });
  }
  if ((req.url?.length ?? 0) > 8192) return sendJSON(res, 414, { error: { code: 'url_too_long', message: 'Request URL too long' } });
  let url;
  try { url = cloudRequestURL(req.url, 'query'); }
  catch { return sendJSON(res, 404, { error: { code: 'not_found', message: 'Unknown endpoint' } }); }
  if (url === '/health') return sendJSON(res, 200, { status: 'ok', service: 'busconnect-gtfs' });
  try {
    const body = await (await cloudRuntime()).query(url);
    // User data and admin overrides are never part of this immutable GTFS API.
    const cache = 'no-store'; // Activation changes must never be bypassed by an edge cache.
    return sendJSON(res, 200, body, cache);
  } catch (error) {
    const status = Number.isInteger(error.status) && error.status >= 400 && error.status <= 599 ? error.status : 503;
    return sendJSON(res, status, { error: { code: error.code ?? 'data_unavailable',
      message: error.status ? error.message : 'Imported data is unavailable' } });
  }
}

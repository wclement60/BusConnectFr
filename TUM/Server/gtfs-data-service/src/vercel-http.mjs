// Vercel also supplies the wildcard source parameter alongside destination query
// parameters. Remove only the exact routing value, never arbitrary user input.
function stripSourcePath(url, expected) {
  if (!url.searchParams.has('path')) return;
  const values = url.searchParams.getAll('path');
  if (values.join('/') !== expected) throw new Error('Invalid source route');
  url.searchParams.delete('path');
}

// The same handlers accept Vercel's original URLs and its internal rewrites.
export function cloudRequestURL(raw, kind) {
  const url = new URL(raw ?? '/', 'https://gtfs.invalid');
  const path = url.pathname;
  if (kind === 'query') {
    if (path.startsWith('/v1/') || path === '/health') {
      // Vercel can preserve the original pathname while adding rewrite params.
      if (url.searchParams.has('__gtfs_path')) {
        const expected = path === '/health' ? 'health' : path.slice('/v1/'.length);
        if (url.searchParams.getAll('__gtfs_path').length !== 1 || url.searchParams.get('__gtfs_path') !== expected) throw new Error('Invalid route');
        url.searchParams.delete('__gtfs_path');
      }
      stripSourcePath(url, path === '/health' ? 'health' : path.slice('/v1/'.length));
      return path + url.search;
    }
    if (!/^\/api\/query(?:\.mjs)?$/.test(path)) throw new Error('Unknown route');
    if (url.searchParams.getAll('__gtfs_path').length !== 1) throw new Error('Invalid route');
    const resource = url.searchParams.get('__gtfs_path');
    url.searchParams.delete('__gtfs_path');
    if (resource !== 'health' && resource !== 'networks' && !/^networks\/[A-Za-z0-9][A-Za-z0-9_-]{0,79}\//.test(resource)) throw new Error('Unknown route');
    stripSourcePath(url, resource);
    const result = resource === 'health' ? '/health' : `/v1/${resource}`;
    return result + (url.searchParams.size ? `?${url.searchParams}` : '');
  }
  if (/^\/admin\/(status|import|schedule|cron|networks|network(?:\/reassign)?)$/.test(path)) {
    if (url.searchParams.has('action')) {
      if (url.searchParams.getAll('action').length !== 1 || url.searchParams.get('action') !== path.slice('/admin/'.length)) throw new Error('Invalid route');
      url.searchParams.delete('action');
    }
    return path + url.search;
  }
  if (!/^\/api\/admin(?:\.mjs)?$/.test(path) || url.searchParams.getAll('action').length !== 1) throw new Error('Unknown route');
  const action = url.searchParams.get('action');
  if (!['status', 'import', 'schedule', 'cron', 'networks', 'network', 'network/reassign'].includes(action)) throw new Error('Unknown route');
  url.searchParams.delete('action');
  return `/admin/${action}` + (url.searchParams.size ? `?${url.searchParams}` : '');
}

export async function webRequest(req, url, maximumBytes = 4096) {
  const headers = new Headers();
  for (const [key, value] of Object.entries(req.headers ?? {})) {
    if (Array.isArray(value)) value.forEach(item => headers.append(key, item));
    else if (value !== undefined) headers.set(key, value);
  }
  const method = req.method ?? 'GET';
  let body;
  if (!['GET', 'HEAD'].includes(method)) {
    if (Number(headers.get('content-length')) > maximumBytes) throw new Error('Body too large');
    if (req.body !== undefined) {
      body = Buffer.isBuffer(req.body) ? req.body : Buffer.from(typeof req.body === 'string' ? req.body : JSON.stringify(req.body));
      if (body.length > maximumBytes) throw new Error('Body too large');
    } else {
      const chunks = [];
      let bytes = 0;
      for await (const chunk of req) {
        bytes += chunk.length;
        if (bytes > maximumBytes) throw new Error('Body too large');
        chunks.push(chunk);
      }
      body = Buffer.concat(chunks);
    }
  }
  return new Request(`https://gtfs.invalid${url}`, { method, headers, ...(body ? { body } : {}) });
}

export function sendJSON(res, status, body, cache = 'no-store') {
  const json = JSON.stringify(body);
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': cache, 'X-Content-Type-Options': 'nosniff', 'Content-Length': Buffer.byteLength(json) });
  res.end(json);
}

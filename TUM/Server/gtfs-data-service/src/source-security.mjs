import { lookup } from 'node:dns/promises';
import { BlockList, isIP } from 'node:net';
import { request } from 'node:https';
import { Readable } from 'node:stream';

const denied = new BlockList();
for (const [address, prefix] of [['0.0.0.0', 8], ['10.0.0.0', 8], ['100.64.0.0', 10],
  ['127.0.0.0', 8], ['169.254.0.0', 16], ['172.16.0.0', 12], ['192.0.0.0', 24],
  ['192.0.2.0', 24], ['192.168.0.0', 16], ['198.18.0.0', 15], ['198.51.100.0', 24],
  ['203.0.113.0', 24], ['224.0.0.0', 4], ['240.0.0.0', 4]]) denied.addSubnet(address, prefix, 'ipv4');
for (const [address, prefix] of [['2001::', 23], ['2001:db8::', 32], ['2002::', 16], ['3fff::', 20]]) {
  denied.addSubnet(address, prefix, 'ipv6');
}
export function isPublicAddress(address) {
  const family = isIP(address);
  if (family === 4) return !denied.check(address, 'ipv4');
  // Only globally routable IPv6 unicast. This also rejects IPv4-mapped,
  // link-local, unique-local, multicast, loopback and NAT64 addresses.
  return family === 6 && /^[23][0-9a-f]{3}:/i.test(address) && !denied.check(address, 'ipv6');
}
export function validateSourceURL(value) {
  if (typeof value !== 'string' || value.length > 2048) throw new Error('Invalid GTFS source URL');
  const url = new URL(value);
  if (url.protocol !== 'https:' || url.username || url.password || url.hash || (url.port && url.port !== '443')) {
    throw new Error('GTFS sources require HTTPS on port 443 without credentials or fragments');
  }
  const hostname = url.hostname.replace(/^\[|\]$/g, '').toLowerCase();
  if (!hostname || hostname.endsWith('.') || ['localhost', 'localhost.localdomain'].includes(hostname)
      || /\.(?:localhost|local|internal|home|lan)$/.test(hostname)
      || (isIP(hostname) && !isPublicAddress(hostname))) throw new Error('GTFS source address is not public');
  return url;
}
export async function resolvePublicSource(value, resolve = lookup) {
  const url = validateSourceURL(value);
  const hostname = url.hostname.replace(/^\[|\]$/g, '');
  const addresses = isIP(hostname) ? [{ address: hostname, family: isIP(hostname) }]
    : await resolve(hostname, { all: true, verbatim: true });
  if (!addresses.length || addresses.some(item => !isPublicAddress(item.address))) throw new Error('GTFS source DNS is not public');
  return { url, addresses };
}

/** DNS is validated and pinned for each HTTPS hop, preventing DNS rebinding. */
export async function fetchPublicSource(value, { signal, resolve = lookup } = {}) {
  const { url, addresses } = await resolvePublicSource(String(value), resolve);
  signal?.throwIfAborted();
  return new Promise((resolveResponse, reject) => {
    const req = request(url, {
      signal, method: 'GET', agent: false,
      headers: { Accept: 'application/zip,application/octet-stream', 'User-Agent': 'BusConnect-GTFS/1.0' },
      lookup(_hostname, options, callback) {
        const filtered = options.family ? addresses.filter(item => item.family === options.family) : addresses;
        if (!filtered.length) return callback(new Error('No permitted GTFS source address'));
        if (options.all) callback(null, filtered);
        else callback(null, filtered[0].address, filtered[0].family);
      },
    }, response => {
      const headers = new Headers();
      for (const [key, value] of Object.entries(response.headers)) {
        if (Array.isArray(value)) value.forEach(item => headers.append(key, item));
        else if (value !== undefined) headers.set(key, value);
      }
      resolveResponse({ status: response.statusCode, ok: response.statusCode >= 200 && response.statusCode < 300,
        headers, body: Readable.toWeb(response) });
    });
    req.once('error', reject); req.end();
  });
}

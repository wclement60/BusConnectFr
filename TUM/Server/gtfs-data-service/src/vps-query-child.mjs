import { lstatSync, realpathSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { queryApi } from './api.mjs';
import { parseCloudReadRequest } from './cloud-read.mjs';
import { NETWORK_PATTERN } from './cloud-store.mjs';

const MAX_RESPONSE_BYTES = 4 * 1024 ** 2;
const KNOWN_CODES = new Set(['invalid_request', 'not_found', 'network_not_found', 'route_not_found', 'trip_not_found',
  'version_unavailable', 'trip_too_large', 'search_too_large', 'url_too_long', 'response_too_large']);

/** All supplied paths are internal cache paths, never paths parsed from HTTP input. */
export function runVpsQuery(cacheRoot, options, requestUrl) {
  const root = realpathSync(cacheRoot);
  const directory = path.resolve(options?.dataDir ?? '.');
  if (!NETWORK_PATTERN.test(options?.networkId ?? '') || path.dirname(directory) !== root
      || !/^gtfs-read-\d+-[a-f0-9-]{36}$/.test(path.basename(directory)) || realpathSync(directory) !== directory) {
    throw new Error('Invalid query cache');
  }
  const request = parseCloudReadRequest(requestUrl, options.networkId);
  if (request.health || !request.version) throw new Error('Immutable query version required');
  const versions = path.join(directory, 'versions');
  const versionsInfo = lstatSync(versions);
  if (!versionsInfo.isDirectory() || versionsInfo.isSymbolicLink()) throw new Error('Invalid query cache');
  for (const extension of ['json', 'sqlite']) {
    const info = lstatSync(path.join(versions, `${request.version}.${extension}`));
    if (!info.isFile() || info.isSymbolicLink()) throw new Error('Invalid query cache');
  }
  return queryApi({ dataDir: directory, networkId: options.networkId }, request.url.href);
}

function main() {
  const cacheRoot = process.argv[2];
  let busy = false;
  const send = value => new Promise((resolve, reject) => process.send(value, error => error ? reject(error) : resolve()));
  process.on('disconnect', () => process.exit(0));
  process.on('message', message => {
    if (busy || message?.type !== 'query' || !Number.isSafeInteger(message.id)) { process.exit(1); return; }
    busy = true;
    void (async () => {
      try {
        const result = runVpsQuery(cacheRoot, message.options, message.requestUrl);
        if (Buffer.byteLength(JSON.stringify(result)) > MAX_RESPONSE_BYTES) {
          throw Object.assign(new Error('Response too large'), { status: 413, code: 'response_too_large' });
        }
        await send({ type: 'result', id: message.id, result });
      } catch (error) {
        // Never serialize exception text, stack, SQL, paths or SDK diagnostics.
        const known = Number.isInteger(error?.status) && error.status >= 400 && error.status < 500 && KNOWN_CODES.has(error.code);
        await send({ type: 'error', id: message.id, error: known ? { status: error.status, code: error.code }
          : { status: 503, code: 'query_worker_unavailable' } }).catch(() => process.exit(1));
      } finally { busy = false; }
    })();
  });
}
if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url) && process.send) main();

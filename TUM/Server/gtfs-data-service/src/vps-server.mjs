import { createServer } from 'node:http';
import { createHash } from 'node:crypto';
import { constants } from 'node:fs';
import { lstat, mkdir, open, readFile, realpath, rm } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { createCloudRuntime } from './cloud-networks.mjs';
import { CloudAdminError, createCloudAdminHandler } from './cloud-admin.mjs';
import { CloudReadError } from './cloud-read.mjs';
import { RegistryError } from './network-registry.mjs';
import { createLocalStore } from './local-store.mjs';
import { createVpsWorker } from './vps-worker.mjs';
import { createVpsImportPolicy } from './vps-import-limits.mjs';
import { createVpsQueryExecutor } from './vps-query-executor.mjs';
import { cloneSnapshotIdentity } from './snapshot-identity-clone.mjs';
import { ensureDiskSpace, pruneLocalSnapshots } from './vps-maintenance.mjs';
import { createPublicMonitoring } from './public-monitoring.mjs';
import { createPublicBranding } from './public-branding.mjs';
import { createPublicGeography } from './public-geography.mjs';
import { cloudRequestURL, sendJSON, webRequest } from './vercel-http.mjs';

const MAX_SNAPSHOT_BYTES = 1024 ** 3;
const MAX_CACHE_BYTES = 4 * 1024 ** 3;
const HOUR = 3_600_000;
const PAGE_CSP = "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'";
const IMAGE_CSP = "default-src 'none'; sandbox";
const STATUS_ASSETS = new Map([
  ['/', { file: 'index.html', contentType: 'text/html; charset=utf-8', maxAge: 60 }],
  ['/status/status.css', { file: 'status.css', contentType: 'text/css; charset=utf-8', maxAge: 300 }],
  ['/status/status.js', { file: 'status.js', contentType: 'text/javascript; charset=utf-8', maxAge: 300 }],
  ['/status/busconnect.svg', { file: 'busconnect.svg', contentType: 'image/svg+xml', maxAge: 300 }],
]);
const assetCache = new Map();
function statusAsset(asset) {
  if (!assetCache.has(asset.file)) assetCache.set(asset.file, (async () => {
    const bytes = await readFile(new URL(`../public/status/${asset.file}`, import.meta.url));
    if (bytes.length > 512 * 1024) throw new Error('Public asset exceeds limit');
    return { bytes, contentType: asset.contentType, etag: `"${createHash('sha256').update(bytes).digest('hex')}"` };
  })().catch(error => { assetCache.delete(asset.file); throw error; }));
  return assetCache.get(asset.file);
}

function sendPublic(req, res, { bytes, contentType, etag }, { status = 200,
  cacheControl = 'public, max-age=30', csp = PAGE_CSP, age } = {}) {
  if (res.writableEnded || res.destroyed) return;
  res.setHeader('Content-Type', contentType);
  res.setHeader('Cache-Control', cacheControl);
  res.setHeader('Content-Security-Policy', csp);
  res.setHeader('X-Content-Type-Options', 'nosniff');
  res.setHeader('Referrer-Policy', 'no-referrer');
  res.setHeader('Cross-Origin-Resource-Policy', 'same-origin');
  if (age !== undefined) res.setHeader('Age', String(age));
  if (etag) res.setHeader('ETag', etag);
  if (status === 200 && etag && req.headers['if-none-match'] === etag) {
    res.writeHead(304); return res.end();
  }
  res.setHeader('Content-Length', bytes.length);
  res.writeHead(status);
  res.end(req.method === 'HEAD' ? undefined : bytes);
}
const reservedRoots = new Set();
const validToken = value => typeof value === 'string' && value.length >= 32
  && value.length <= 1024 && !/[^\x21-\x7e]/.test(value);

async function privateDirectory(directory) {
  await mkdir(directory, { recursive: true, mode: 0o700 });
  const info = await lstat(directory);
  if (!info.isDirectory() || info.isSymbolicLink()) throw new Error('Invalid VPS data directory');
}

async function lockRuntime(root) {
  // POSIX closing any descriptor for a file can release this process's fcntl
  // locks on it. Refuse a same-process duplicate BEFORE opening that file;
  // SQLite's own duplicate-connection check alone cannot preserve the OS lock.
  // The caller has already resolved root to its canonical real path.
  if (reservedRoots.has(root)) throw new Error('The GTFS data root is already in use or unavailable');
  reservedRoots.add(root);
  let lock;
  try {
    const file = path.join(root, 'runtime-lock.sqlite');
    const handle = await open(file, constants.O_RDWR | constants.O_CREAT | (constants.O_NOFOLLOW ?? 0), 0o600);
    try {
      if (!(await handle.stat()).isFile()) throw new Error('Invalid VPS runtime lock');
    } finally { await handle.close(); }
    lock = new DatabaseSync(file);
    // A separate rollback-journal DB gives us a crash-released OS lock without
    // keeping any transaction open against the live metadata database.
    lock.exec('PRAGMA busy_timeout=0; PRAGMA journal_mode=DELETE; BEGIN EXCLUSIVE;');
    let released = false;
    return { close() {
      if (released) return;
      lock.close();
      released = true;
      reservedRoots.delete(root);
    } };
  } catch (error) {
    // Release the reservation only after the SQLite connection is closed. If
    // close itself fails, keeping it reserved is safer than weakening a lock.
    lock?.close();
    reservedRoots.delete(root);
    throw new Error('The GTFS data root is already in use or unavailable', { cause: error });
  }
}

/**
 * HTTP and scheduler lifecycle for the VPS. The factory does not listen or
 * start its timer: callers can bind a loopback port before starting imports.
 * Data, read cache and child staging all live on the persistent data volume.
 */
export async function createVpsServer({ dataRoot, adminToken, cronToken,
  worker, runtime: providedRuntime, publicMonitoring: providedMonitoring, branding: providedBranding,
  publicGeography: providedGeography,
  schedulerIntervalMs = 60_000,
  requestTimeoutMs = 30_000, reassignmentTimeoutMs = 150_000, shutdownTimeoutMs = 10_000,
  maxSnapshotBytes = MAX_SNAPSHOT_BYTES, maxSnapshotCacheBytes = MAX_CACHE_BYTES,
  idfmImportProfile = '',
  minimumFreeBytes = maxSnapshotCacheBytes + 3 * maxSnapshotBytes + 1024 ** 3,
  maintenance, maintenanceIntervalMs = 3_600_000, now = Date.now,
  logger = line => console.info(line) } = {}) {
  if (!validToken(adminToken) || (cronToken !== undefined && !validToken(cronToken))) {
    throw new TypeError('Valid GTFS administrator credentials are required');
  }
  for (const value of [schedulerIntervalMs, requestTimeoutMs, reassignmentTimeoutMs, shutdownTimeoutMs, maintenanceIntervalMs]) {
    if (!Number.isSafeInteger(value) || value < 1 || value > 2_147_483_647) throw new TypeError('Invalid VPS server timing');
  }
  if (!Number.isSafeInteger(maxSnapshotBytes) || maxSnapshotBytes < 1 || maxSnapshotBytes > MAX_SNAPSHOT_BYTES
      || !Number.isSafeInteger(maxSnapshotCacheBytes) || maxSnapshotCacheBytes < maxSnapshotBytes
      || maxSnapshotCacheBytes > MAX_CACHE_BYTES
      || !Number.isSafeInteger(minimumFreeBytes) || minimumFreeBytes < 1) throw new TypeError('Invalid VPS snapshot limits');
  const importPolicy = createVpsImportPolicy({ idfmImportProfile, maxSnapshotBytes });
  const runtimeSnapshotLimit = importPolicy.maxSnapshotBytes;
  if (runtimeSnapshotLimit > maxSnapshotCacheBytes) throw new TypeError('Read cache must fit the largest enabled snapshot');
  if (typeof now !== 'function' || (maintenance !== undefined && typeof maintenance !== 'function')) {
    throw new TypeError('Invalid VPS maintenance configuration');
  }
  if (!providedRuntime && (typeof dataRoot !== 'string' || !path.isAbsolute(dataRoot))) {
    throw new TypeError('Absolute GTFS data root required');
  }
  const log = (event, outcome) => {
    try { logger(JSON.stringify({ event, outcome })); } catch { /* Logging is optional. */ }
  };
  const stores = new Set();
  let runtime = providedRuntime;
  let monitoring = providedMonitoring, branding = providedBranding;
  const geography = providedGeography ?? createPublicGeography();
  let importWorker = worker, queryExecutor = null;
  const reassignmentAbort = new AbortController();
  let runtimeLock = null, lastMaintenanceAt = -Infinity;
  async function maintain() {
    if (!maintenance || now() - lastMaintenanceAt < maintenanceIntervalMs) return;
    try {
      const result = await maintenance();
      // An active import defers cleanup until the next scheduler tick.
      if (!['import_active', 'busy'].includes(result?.skipped)) lastMaintenanceAt = now();
    } catch { lastMaintenanceAt = now(); log('gtfs_maintenance', 'failed'); }
  }
  try {
    if (!runtime) {
      await mkdir(dataRoot, { recursive: true, mode: 0o700 });
      dataRoot = await realpath(dataRoot);
      runtimeLock = await lockRuntime(dataRoot);
      const storeRoot = path.join(dataRoot, 'store');
      const cacheRoot = path.join(dataRoot, 'cache');
      const stagingRoot = path.join(dataRoot, 'staging');
      await privateDirectory(storeRoot);
      await privateDirectory(cacheRoot);
      await privateDirectory(stagingRoot);
      // Read caches are disposable. Only the exclusively locked process may
      // remove leftovers from a previous crash; committed snapshots are kept.
      await rm(cacheRoot, { recursive: true, force: true });
      await privateDirectory(cacheRoot);
      const openStore = async options => {
        const store = await createLocalStore({ root: storeRoot, maxSnapshotBytes: runtimeSnapshotLimit, ...options,
          allowSnapshotHardlinks: options.networkId === 'IDFM' && idfmImportProfile === 'large-v1',
          snapshotCacheRoot: cacheRoot });
        stores.add(store);
        return store;
      };
      const rootStore = await openStore({ prefix: 'gtfs/' });
      const networks = new Map();
      const storeForNetwork = networkId => {
        if (!networks.has(networkId)) {
          const creating = openStore({ networkId, maxSnapshotBytes: importPolicy.forNetwork(networkId).maxSnapshotBytes })
            .catch(error => { networks.delete(networkId); throw error; });
          networks.set(networkId, creating);
        }
        return networks.get(networkId);
      };
      importWorker ??= createVpsWorker({ stagingRoot, maxSnapshotBytes, limitsForNetwork: importPolicy.forNetwork });
      queryExecutor = createVpsQueryExecutor({ cacheRoot });
      const checkedWorker = async options => {
        const disk = importPolicy.diskSpaceForNetwork(options.config.networkId, { minimumFreeBytes, maxSnapshotCacheBytes });
        await ensureDiskSpace({ root: storeRoot, ...disk,
          ...(disk.maximumCacheCreditBytes ? { cachedSnapshotState: () => runtime.cachedSnapshotState() } : {}) });
        return importWorker(options);
      };
      runtime = await createCloudRuntime({ rootStore, storeForNetwork, worker: checkedWorker,
        environment: 'production', logger, sharedResponseCache: null, cacheRoot, executeQuery: queryExecutor,
        maxSnapshotBytes: runtimeSnapshotLimit, maxSnapshotCacheBytes,
        importLimitsForNetwork: importPolicy.forNetwork,
        snapshotSizeCeiling: runtimeSnapshotLimit, snapshotCacheCeiling: MAX_CACHE_BYTES,
        reassignSnapshot: async options => {
          if (reassignmentAbort.signal.aborted) throw new Error('Server is shutting down');
          await ensureDiskSpace({ root: storeRoot,
            minimumFreeBytes: minimumFreeBytes + 3 * Math.max(0, runtimeSnapshotLimit - maxSnapshotBytes) });
          return cloneSnapshotIdentity({ ...options, stagingRoot, signal: reassignmentAbort.signal });
        } });
      branding ??= createPublicBranding({ directory: path.join(dataRoot, 'branding'), now });
      monitoring ??= createPublicMonitoring({ rootStore, readRegistry: () => runtime.registry.document(),
        getLogoUrl: networkId => branding.logoFor(networkId), now, maxSnapshotBytes: runtimeSnapshotLimit });
      maintenance ??= () => pruneLocalSnapshots({ root: storeRoot, stagingRoot, now: now(),
        retentionMsForNetwork: importPolicy.retentionMsForNetwork });
    }
    if (!runtime?.manager || typeof runtime.query !== 'function' || typeof runtime.close !== 'function') {
      throw new TypeError('A GTFS runtime is required');
    }
    await maintain();
  } catch (error) {
    branding?.close?.();
    await importWorker?.close?.();
    await queryExecutor?.close();
    await runtime?.close?.();
    await Promise.allSettled([...stores].map(store => store.close()));
    runtimeLock?.close();
    throw error;
  }

  let stopping = false, timer = null, scheduled = null, closing = null;
  let lastBrandingAt = -Infinity, refreshingBranding = null;
  const background = new Set();
  const handlers = new Set(), requests = new Set();
  function track(promise) {
    const watched = Promise.resolve(promise).catch(() => log('gtfs_background_job', 'failed'));
    background.add(watched);
    void watched.finally(() => background.delete(watched));
    return watched;
  }
  function refreshBranding() {
    if (stopping || !branding || !runtime.registry || refreshingBranding || now() - lastBrandingAt < HOUR) return;
    lastBrandingAt = now();
    refreshingBranding = track((async () => {
      const configs = await runtime.registry.all();
      if (!stopping) await branding.refresh(configs.map(config => config.networkId));
    })()).finally(() => { refreshingBranding = null; });
  }
  const admin = createCloudAdminHandler({ manager: runtime.manager, adminToken, cronToken,
    waitUntil: promise => { track(promise); } });
  const errorResponse = (res, status, code, message) => {
    if (!res.writableEnded && !res.destroyed) sendJSON(res, status, { error: { code, message } });
  };
  const closeAfterResponse = res => { if (!res.headersSent) res.setHeader('Connection', 'close'); };

  async function handle(req, res) {
    if (stopping) {
      closeAfterResponse(res);
      return errorResponse(res, 503, 'service_unavailable', 'Service GTFS temporairement indisponible.');
    }
    if (typeof req.url !== 'string' || req.url.length > 8192) {
      closeAfterResponse(res);
      return errorResponse(res, 414, 'url_too_long', 'Request URL too long');
    }
    if (!req.url.startsWith('/') || req.url.startsWith('//')) {
      closeAfterResponse(res);
      return errorResponse(res, 400, 'invalid_request', 'Invalid request URL');
    }
    let route, kind;
    try {
      const url = new URL(req.url, 'http://gtfs.invalid');
      if (geography.handles(url.pathname)) {
        if (req.url !== url.pathname) throw new Error('Unexpected geography path or parameters');
        kind = 'geography'; route = url.pathname;
      } else if (url.pathname === '/status.json' || STATUS_ASSETS.has(url.pathname) || url.pathname.startsWith('/status/logos/')) {
        if (url.search) throw new Error('Unexpected public parameters');
        kind = 'public'; route = url.pathname;
      } else {
        kind = url.pathname.startsWith('/admin/') || /^\/api\/admin(?:\.mjs)?$/.test(url.pathname) ? 'admin' : 'query';
        route = cloudRequestURL(req.url, kind);
      }
    } catch {
      closeAfterResponse(res);
      return errorResponse(res, 404, 'not_found', 'Unknown endpoint');
    }
    if (kind === 'geography') return geography.serve(req, res);
    if (kind === 'admin') {
      let request;
      try { request = await webRequest(req, route, 4096); }
      catch (error) {
        closeAfterResponse(res);
        return errorResponse(res, error.message === 'Body too large' ? 413 : 400,
          error.message === 'Body too large' ? 'body_too_large' : 'invalid_request', 'Invalid request body');
      }
      if (stopping || res.writableEnded || res.destroyed) return;
      const response = await admin(request);
      if (res.writableEnded || res.destroyed) return;
      res.writeHead(response.status, Object.fromEntries(response.headers));
      return res.end(Buffer.from(await response.arrayBuffer()));
    }
    if (kind === 'public') {
      if (!['GET', 'HEAD'].includes(req.method)) {
        closeAfterResponse(res); res.setHeader('Allow', 'GET, HEAD');
        return errorResponse(res, 405, 'method_not_allowed', 'Only GET and HEAD are supported');
      }
      if (req.headers['transfer-encoding'] || Number(req.headers['content-length'] ?? 0) > 0) {
        closeAfterResponse(res);
        return errorResponse(res, 400, 'invalid_request', 'Public requests cannot contain a body');
      }
      if (route === '/status.json') {
        const result = monitoring ? await monitoring.read() : { statusCode: 503, body: {
          schemaVersion: 1, generatedAt: new Date(now()).toISOString(), status: 'unavailable', refreshAfterSeconds: 30, networks: [],
        } };
        const bytes = Buffer.from(JSON.stringify(result.body));
        return sendPublic(req, res, { bytes, contentType: 'application/json; charset=utf-8',
          etag: `"${createHash('sha256').update(bytes).digest('hex')}"` }, { status: result.statusCode,
          cacheControl: result.statusCode === 200 ? 'public, max-age=30' : 'no-store',
          age: Math.max(0, Math.floor((now() - Date.parse(result.body.generatedAt)) / 1000)) });
      }
      const asset = STATUS_ASSETS.get(route);
      if (asset) return sendPublic(req, res, await statusAsset(asset), {
        cacheControl: `public, max-age=${asset.maxAge}`, csp: asset.contentType.startsWith('image/') ? IMAGE_CSP : PAGE_CSP });
      const logo = await branding?.readLogo(route);
      if (logo) return sendPublic(req, res, logo, { cacheControl: 'public, max-age=31536000, immutable', csp: IMAGE_CSP });
      return errorResponse(res, 404, 'not_found', 'Unknown endpoint');
    }
    // Timetable snapshots are public. Browser reads go straight to the VPS;
    // administration keeps its existing authentication and no CORS exposure.
    if (route.startsWith('/v1/')) {
      res.setHeader('Access-Control-Allow-Origin', '*');
      if (req.method === 'OPTIONS') {
        const method = req.headers['access-control-request-method'];
        const headers = String(req.headers['access-control-request-headers'] ?? '').toLowerCase().split(',').map(value => value.trim()).filter(Boolean);
        if ((method && method !== 'GET') || headers.some(value => value !== 'accept')) {
          return errorResponse(res, 405, 'method_not_allowed', 'Only public GET reads are supported');
        }
        res.setHeader('Access-Control-Allow-Methods', 'GET');
        res.setHeader('Access-Control-Allow-Headers', 'Accept');
        res.setHeader('Access-Control-Max-Age', '86400');
        res.writeHead(204); return res.end();
      }
    }
    if (req.method !== 'GET') {
      closeAfterResponse(res);
      res.setHeader('Allow', 'GET');
      return errorResponse(res, 405, 'method_not_allowed', 'Only GET is supported');
    }
    if (req.headers['transfer-encoding'] || Number(req.headers['content-length'] ?? 0) > 0) {
      closeAfterResponse(res);
      return errorResponse(res, 400, 'invalid_request', 'GET requests cannot contain a body');
    }
    if (route === '/health') return sendJSON(res, 200, { status: 'ok', service: 'busconnect-gtfs' });
    if (!route.startsWith('/v1/')) return errorResponse(res, 404, 'not_found', 'Unknown endpoint');
    try {
      const body = await runtime.query(route);
      if (!res.writableEnded && !res.destroyed) sendJSON(res, 200, body);
    } catch (error) {
      const known = error instanceof CloudReadError || error instanceof CloudAdminError || error instanceof RegistryError;
      errorResponse(res, known ? error.status : 503, known ? error.code : 'data_unavailable',
        known ? error.message : 'Imported data is unavailable');
    }
  }

  const server = createServer({ maxHeaderSize: 16 * 1024,
    requestTimeout: requestTimeoutMs, headersTimeout: Math.min(requestTimeoutMs, 10_000),
    keepAliveTimeout: 5_000, connectionsCheckingInterval: 1_000 }, (req, res) => {
    let responseTimeout = requestTimeoutMs;
    try {
      const route = cloudRequestURL(req.url, 'admin');
      if (req.method === 'POST' && new URL(route, 'http://gtfs.invalid').pathname === '/admin/network/reassign') responseTimeout = reassignmentTimeoutMs;
    } catch { /* Normal read routes keep the shorter deadline. */ }
    // Geography downloads own an absolute streaming deadline. Never try to
    // append a JSON timeout response after gzip bytes have already been sent.
    const deadline = geography.handles(req.url) ? null : setTimeout(() => {
      closeAfterResponse(res);
      errorResponse(res, 503, 'request_timeout', 'Service GTFS temporairement indisponible.');
    }, responseTimeout);
    deadline?.unref?.();
    const clear = () => clearTimeout(deadline);
    res.once('close', clear); res.once('finish', clear);
    requests.add(req);
    // A response/socket may close while admission still awaits a lease. Keep
    // that handler alive independently so shutdown cannot close its store or
    // release the process lock before it has registered/drained its job.
    const handling = handle(req, res).catch(() => {
      log('gtfs_http_request', 'failed');
      closeAfterResponse(res);
      errorResponse(res, 503, 'service_unavailable', 'Service GTFS temporairement indisponible.');
    }).finally(() => {
      handlers.delete(handling);
      requests.delete(req);
    });
    handlers.add(handling);
  });

  function runScheduledImport() {
    if (stopping) return Promise.resolve(null);
    if (scheduled) return scheduled;
    scheduled = (async () => {
      await maintain();
      if (stopping) return null;
      refreshBranding();
      const work = await runtime.manager.cron();
      if (!work) return null;
      await track(Promise.resolve().then(() => work.run()));
      return work.job;
    })().finally(() => { scheduled = null; });
    return scheduled;
  }
  function startScheduler() {
    if (stopping) throw new Error('The VPS server is stopping');
    if (timer) return;
    const tick = () => { void runScheduledImport().catch(() => log('gtfs_scheduler', 'failed')); };
    timer = setInterval(tick, schedulerIntervalMs);
    timer.unref?.();
    tick();
  }
  function stopScheduler() { clearInterval(timer); timer = null; }
  function close() {
    if (closing) return closing;
    stopping = true;
    reassignmentAbort.abort(new Error('Server is shutting down'));
    stopScheduler();
    branding?.close?.();
    closing = (async () => {
      const drain = new Promise(resolve => {
        if (!server.listening) return resolve();
        server.close(() => resolve());
        server.closeIdleConnections();
      });
      const deadline = setTimeout(() => {
        server.closeAllConnections();
        // This also releases a for-await body reader after its response has
        // already ended or when there is no longer a socket to force-close.
        for (const request of requests) request.destroy();
      }, shutdownTimeoutMs);
      deadline.unref?.();
      try {
        // Stop the child first, then let its job record failure and release both
        // leases while metadata is still open. No detached jobs survive exit.
        await importWorker?.close?.();
        await queryExecutor?.close();
        await drain;
        while (handlers.size) await Promise.allSettled([...handlers]);
        await scheduled?.catch(() => {});
        await Promise.allSettled([...background]);
      } finally {
        clearTimeout(deadline);
        try { await runtime.close(); }
        finally {
          await Promise.allSettled([...stores].map(store => store.close()));
          runtimeLock?.close();
        }
      }
    })();
    return closing;
  }
  return { server, runtime, startScheduler, stopScheduler, runScheduledImport, close };
}

async function main() {
  const port = Number(process.env.GTFS_PORT ?? '8787');
  if (!Number.isSafeInteger(port) || port < 1 || port > 65535) throw new TypeError('Invalid GTFS port');
  const application = await createVpsServer({ dataRoot: process.env.GTFS_DATA_ROOT,
    idfmImportProfile: process.env.GTFS_IDFM_IMPORT_PROFILE ?? '',
    adminToken: process.env.GTFS_ADMIN_TOKEN, cronToken: process.env.GTFS_CRON_TOKEN ?? process.env.CRON_SECRET });
  try {
    await new Promise((resolve, reject) => {
      application.server.once('error', reject);
      application.server.listen(port, '127.0.0.1', () => {
        application.server.off('error', reject);
        resolve();
      });
    });
    application.startScheduler();
  } catch (error) { await application.close(); throw error; }
  console.info(JSON.stringify({ event: 'gtfs_vps', outcome: 'listening', host: '127.0.0.1', port }));
  const stop = () => {
    void application.close().then(() => { process.exitCode = 0; }, () => { process.exitCode = 1; });
  };
  process.once('SIGTERM', stop); process.once('SIGINT', stop);
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  await main().catch(() => {
    console.error(JSON.stringify({ event: 'gtfs_vps', outcome: 'startup_failed' }));
    process.exitCode = 1;
  });
}

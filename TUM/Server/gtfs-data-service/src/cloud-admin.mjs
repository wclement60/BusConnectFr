import { createHash, randomUUID, timingSafeEqual } from 'node:crypto';
import { createReadStream } from 'node:fs';
import { mkdtemp, rm, stat } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { downloadGtfs } from './download.mjs';
import { importGtfs, snapshotVersion } from './importer.mjs';
import { configFingerprint, STAR_SOURCE, RegistryError } from './network-registry.mjs';
import { createCloudStore, CloudConflictError, STATE_KEY, MAX_SNAPSHOT_BYTES, validateCloudManifest } from './cloud-store.mjs';

export const ALLOWED_INTERVALS = [60, 360, 720, 1440];
export const LEASE_MS = 900_000; // Longer than the Vercel Function's 800-second lifetime.
export function checkedImportLeaseMs(value) {
  if (!Number.isSafeInteger(value) || value < LEASE_MS || value > 3_600_000) throw new TypeError('Invalid import lease');
  return value;
}
const HISTORY_LIMIT = 20;
const SOURCE = STAR_SOURCE;
const ACTIVE = new Set(['queued', 'running']);
const PROGRESS_STAGES = ['download', 'import', 'validate', 'upload', 'publish'];
const IMPORT_STAGES = new Set(['claim', ...PROGRESS_STAGES, 'published']);
const PROGRESS_TABLES = new Set(['agency', 'routes', 'stops', 'trips', 'stop_times', 'calendar', 'calendar_dates', 'shapes', 'transfers']);
const PROGRESS_INTERVAL_MS = 10_000;
const SAFE_ERROR_CODES = new Set(['lease_lost', 'already_started', 'state_changed', 'preview_read_only',
  'snapshot_too_large', 'ENOSPC', 'EACCES', 'ENOENT', 'ECONNRESET', 'ETIMEDOUT', 'ERR_SQLITE_ERROR', 'SQLITE_FULL']);
const SAFE_ERROR_NAMES = new Set(['AbortError', 'TimeoutError']);
const iso = (value) => new Date(value).toISOString();

function diagnosticCode(error) {
  if (SAFE_ERROR_CODES.has(error?.code)) return error.code;
  if (SAFE_ERROR_NAMES.has(error?.name)) return error.name;
  return 'unexpected_error';
}

export class CloudAdminError extends Error {
  constructor(status, code, message) { super(message); this.status = status; this.code = code; }
}

function emptyState(networkId) {
  return { schemaVersion: 1, networkId, current: null, lease: null, jobs: [],
    schedule: { enabled: false, intervalMinutes: 360, nextRunAt: null } };
}
function checkedState(value, networkId, maxSnapshotBytes = MAX_SNAPSHOT_BYTES) {
  if (!value || value.schemaVersion !== 1 || value.networkId !== networkId || !Array.isArray(value.jobs)
      || value.jobs.length > HISTORY_LIMIT || typeof value.schedule?.enabled !== 'boolean'
      || !ALLOWED_INTERVALS.includes(value.schedule.intervalMinutes)
      || (value.schedule.enabled && !Number.isFinite(Date.parse(value.schedule.nextRunAt)))) throw new Error('Invalid admin state');
  if (value.current) validateCloudManifest(value.current, networkId, maxSnapshotBytes);
  return value;
}
function expireLease(state, now) {
  if (state.lease && Date.parse(state.lease.expiresAt) <= now) {
    const job = state.jobs.find((item) => item.id === state.lease.jobId);
    if (job && ACTIVE.has(job.status)) Object.assign(job, { status: 'failed', error: 'interrupted', completedAt: iso(now) });
    state.lease = null;
  }
  return state;
}
function publicJob(job) {
  if (!job) return null;
  return { ...Object.fromEntries(['id', 'status', 'trigger', 'createdAt', 'startedAt', 'completedAt',
    'previousVersion', 'version', 'unchanged', 'error'].map((key) => [key, job[key] ?? null])), progress: safeProgress(job.progress) };
}
function safeProgress(value) {
  if (!value || !PROGRESS_STAGES.includes(value.stage) || typeof value.updatedAt !== 'string'
      || !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$/.test(value.updatedAt)
      || !Number.isFinite(Date.parse(value.updatedAt)) || iso(Date.parse(value.updatedAt)) !== value.updatedAt) return null;
  const number = (n) => Number.isSafeInteger(n) && n >= 0 ? n : null;
  const measured = ['download', 'import'].includes(value.stage);
  const completedBytes = measured ? number(value.completedBytes) : null;
  let totalBytes = measured ? number(value.totalBytes) : null;
  if (totalBytes === 0 || (completedBytes !== null && totalBytes !== null && completedBytes > totalBytes)) totalBytes = null;
  return { stage: value.stage, updatedAt: value.updatedAt, completedBytes, totalBytes,
    table: value.stage === 'import' && PROGRESS_TABLES.has(value.table) ? value.table : null,
    processedRows: value.stage === 'import' ? number(value.processedRows) : null };
}
function summary(manifest) {
  if (!manifest) return null;
  return Object.fromEntries(['version', 'generatedAt', 'serviceStart', 'serviceEnd', 'counts'].map((key) => [key, manifest[key] ?? null]));
}

/** Compile in an isolated directory: never keep the serving SQLite beside it. */
export async function compileCloudSnapshot({ store, current, config = { networkId: 'STAR', sourceUrl: SOURCE, agencyIds: [] }, assertLease, onStage = () => {}, onProgress, download = downloadGtfs, importer = importGtfs,
  maxSnapshotBytes = MAX_SNAPSHOT_BYTES, maxSourceBytes = 64 * 1024 ** 2,
  maxUncompressedBytes = 12 * 1024 ** 3, downloadTimeoutMs = 180_000,
  tempRoot = tmpdir(), sqliteTempStore = 'MEMORY' }) {
  if (!Number.isSafeInteger(maxSnapshotBytes) || maxSnapshotBytes < 4096) throw new Error('Invalid snapshot size limit');
  if (!Number.isSafeInteger(maxSourceBytes) || maxSourceBytes < 1 || maxSourceBytes > 256 * 1024 ** 2
      || !Number.isSafeInteger(downloadTimeoutMs) || downloadTimeoutMs < 1 || downloadTimeoutMs > 300_000
      || !Number.isSafeInteger(maxUncompressedBytes) || maxUncompressedBytes < 1 || maxUncompressedBytes > 12 * 1024 ** 3) {
    throw new TypeError('Invalid source import limits');
  }
  const directory = await mkdtemp(path.join(tempRoot, 'gtfs-cloud-import-'));
  try {
    const zipPath = path.join(directory, 'source.zip');
    await onStage('download');
    const downloaded = await download(config.sourceUrl, zipPath, { maxBytes: maxSourceBytes, timeoutMs: downloadTimeoutMs, publicOnly: true, onProgress });
    await assertLease();
    const version = snapshotVersion({ networkId: config.networkId, sourceSha256: downloaded.sha256, agencyIds: config.agencyIds, importPolicy: config.importPolicy });
    if (current?.version === version) return current;
    const existing = await store.readVersion(version);
    if (existing) return existing;
    const dataDir = path.join(directory, 'data');
    await onStage('import');
    const imported = await importer({ zipPath, dataDir, networkId: config.networkId, sourceUrl: config.sourceUrl, agencyIds: config.agencyIds, importPolicy: config.importPolicy,
      maxDatabaseBytes: maxSnapshotBytes, maxUncompressedBytes, sqliteTempStore, onProgress, onStage });
    const file = path.join(dataDir, 'versions', `${imported.version}.sqlite`);
    const { size } = await stat(file);
    if (size <= 0) throw new Error('Snapshot is empty');
    if (size > maxSnapshotBytes) throw Object.assign(new Error('Snapshot exceeds configured limit'), { code: 'snapshot_too_large' });
    const hash = createHash('sha256');
    for await (const chunk of createReadStream(file)) hash.update(chunk);
    const { unchanged: _unchanged, ...manifest } = imported;
    manifest.snapshot = { bytes: size, sha256: hash.digest('hex') };
    await assertLease();
    await onStage('upload');
    await store.putSnapshot(manifest.version, file, manifest.snapshot.sha256);
    await assertLease();
    return await store.putVersion(manifest);
  } finally { await rm(directory, { recursive: true, force: true }); }
}

/** The lease, current pointer and terminal job are published with ONE CAS. */
export function createCloudAdmin({ store, config = { networkId: 'STAR', sourceUrl: SOURCE, agencyIds: [] }, worker = compileCloudSnapshot, now = Date.now,
  environment = process.env.VERCEL_ENV, logger = (line) => console.info(line), maxSnapshotBytes = MAX_SNAPSHOT_BYTES, leaseMs = LEASE_MS } = {}) {
  if (!store) throw new Error('Cloud store required');
  checkedImportLeaseMs(leaseMs);
  const networkId = config.networkId;
  function writable() {
    if (environment && environment !== 'production') throw new CloudAdminError(403, 'preview_read_only', 'Les imports sont réservés au déploiement de production.');
  }
  async function readState() {
    const document = await store.readJSON(STATE_KEY);
    return { value: document ? checkedState(document.value, networkId, maxSnapshotBytes) : emptyState(networkId), etag: document?.etag ?? null };
  }
  async function mutate(change) {
    writable();
    for (let attempt = 0; attempt < 8; attempt++) {
      const document = await readState();
      const state = expireLease(structuredClone(document.value), now());
      const result = change(state);
      try { await store.writeJSON(STATE_KEY, state, { ifMatch: document.etag }); return result; }
      catch (error) { if (!(error instanceof CloudConflictError)) throw error; }
    }
    throw new CloudAdminError(409, 'state_changed', 'La configuration a changé. Réessayez.');
  }
  function ownLease(state, jobId, token) {
    if (!state.lease || state.lease.jobId !== jobId || state.lease.token !== token
        || Date.parse(state.lease.expiresAt) <= now()) throw new CloudAdminError(409, 'lease_lost', 'Cet import a expiré.');
    return state.jobs.find((job) => job.id === jobId);
  }
  async function getStatus() {
    const { value } = await readState();
    const state = expireLease(structuredClone(value), now());
    return { networkId, config: { source: networkId === 'STAR' ? 'official-star' : 'configured', allowedIntervals: ALLOWED_INTERVALS },
      schedule: state.schedule, activeJob: publicJob(state.jobs.find((job) => ACTIVE.has(job.status))),
      lastJob: publicJob(state.jobs[0]), history: state.jobs.map(publicJob), manifest: summary(state.current) };
  }
  async function updateSchedule(input) {
    if (!input || Object.keys(input).sort().join(',') !== 'enabled,intervalMinutes'
        || typeof input.enabled !== 'boolean' || !ALLOWED_INTERVALS.includes(input.intervalMinutes)) {
      throw new CloudAdminError(400, 'invalid_schedule', 'Fréquence ou activation invalide.');
    }
    return mutate((state) => {
      const same = state.schedule.enabled === input.enabled && state.schedule.intervalMinutes === input.intervalMinutes;
      state.schedule = { enabled: input.enabled, intervalMinutes: input.intervalMinutes,
        nextRunAt: input.enabled ? (same ? state.schedule.nextRunAt : iso(now() + input.intervalMinutes * 60_000)) : null };
      return structuredClone(state.schedule);
    });
  }
  async function runImport(jobId, token) {
    let stage = 'claim';
    let progressClosed = false, progressStage = -1, progressAttemptAt = -Infinity;
    let progressWrites = Promise.resolve();
    function trace(outcome, error) {
      // Never serialize an exception, request, SDK result or source URL.
      const record = { event: 'gtfs_import', stage, outcome };
      if (error) record.code = diagnosticCode(error);
      try { logger(JSON.stringify(record)); } catch { /* Diagnostics must not affect publication. */ }
    }
    function onProgress(value) {
      if (progressClosed || !value || !PROGRESS_STAGES.includes(value.stage)) return progressWrites;
      const index = PROGRESS_STAGES.indexOf(value.stage), time = now();
      // A delayed callback from a completed stage cannot move the job backwards.
      if (index < progressStage || (index === progressStage && time - progressAttemptAt < PROGRESS_INTERVAL_MS)) return progressWrites;
      const progress = safeProgress({ ...value, updatedAt: iso(time) });
      if (!progress) return progressWrites;
      progressStage = index; progressAttemptAt = time;
      // Reserve the interval before awaiting I/O: concurrent callbacks are
      // coalesced. Writes are serialized and bounded to one per ten seconds
      // plus the five monotonic stage transitions, including on store errors.
      progressWrites = progressWrites.then(async () => {
        if (progressClosed) return;
        try {
          await mutate((state) => {
            const job = ownLease(state, jobId, token);
            if (job?.status !== 'running') throw new CloudAdminError(409, 'lease_lost', 'Cet import a expiré.');
            job.progress = progress;
          });
        } catch (error) {
          if (error instanceof CloudAdminError && error.code === 'lease_lost') progressClosed = true;
          trace('progress_unavailable', error);
        }
      });
      return progressWrites;
    }
    async function closeProgress() {
      progressClosed = true;
      await progressWrites;
    }
    function onStage(value) {
      if (!IMPORT_STAGES.has(value)) return Promise.resolve();
      stage = value; trace('started');
      return onProgress({ stage: value });
    }
    try {
      await onStage('claim');
      const current = await mutate((state) => {
        const job = ownLease(state, jobId, token);
        if (job.status !== 'queued') throw new CloudAdminError(409, 'already_started', 'Cet import a déjà démarré.');
        job.status = 'running'; job.startedAt = iso(now());
        return state.current;
      });
      const manifest = await worker({ store, current, config, onStage, onProgress, assertLease: async () => {
        ownLease((await readState()).value, jobId, token);
      } });
      validateCloudManifest(manifest, networkId, maxSnapshotBytes);
      await onStage('publish');
      await closeProgress();
      await mutate((state) => {
        const job = ownLease(state, jobId, token);
        state.current = manifest;
        state.importConfigFingerprint = configFingerprint(config);
        Object.assign(job, { status: 'succeeded', completedAt: iso(now()), version: manifest.version,
          unchanged: job.previousVersion === manifest.version, error: null });
        state.lease = null;
      });
      stage = 'published'; trace('succeeded');
    } catch (error) {
      await closeProgress();
      trace('failed', error);
      if (error instanceof CloudAdminError && ['already_started', 'lease_lost'].includes(error.code)) return;
      // Only the current owner may mark a failure. A superseded worker cannot
      // overwrite the new owner's status or publish an older snapshot.
      try {
        await mutate((state) => {
          const job = ownLease(state, jobId, token);
          Object.assign(job, { status: 'failed', completedAt: iso(now()),
            error: error?.code === 'snapshot_too_large' ? 'snapshot_too_large' : 'import_failed' });
          state.lease = null;
        });
      } catch (recordError) {
        trace('failure_record_unavailable', recordError);
        // The expired owner's record is recovered by the next state mutation.
      }
    }
  }
  async function startImport(trigger = 'manual') {
    if (!['manual', 'schedule'].includes(trigger)) throw new Error('Invalid trigger');
    const token = randomUUID();
    const job = await mutate((state) => {
      if (trigger === 'schedule' && (!state.schedule.enabled || Date.parse(state.schedule.nextRunAt) > now())) return null;
      if (state.lease) {
        if (trigger === 'schedule') return null;
        throw new CloudAdminError(409, 'import_running', 'Un import est déjà en cours.');
      }
      const job = { id: randomUUID(), status: 'queued', trigger, createdAt: iso(now()), startedAt: null, completedAt: null,
        previousVersion: state.current?.version ?? null, version: null, unchanged: null, error: null, progress: null };
      state.jobs = [job, ...state.jobs].slice(0, HISTORY_LIMIT);
      state.lease = { jobId: job.id, token, expiresAt: iso(now() + leaseMs) };
      if (state.schedule.enabled) state.schedule.nextRunAt = iso(now() + state.schedule.intervalMinutes * 60_000);
      return publicJob(job);
    });
    return job ? { job, run: () => runImport(job.id, token) } : null;
  }
  return { getStatus, updateSchedule, startImport, runImport, cron: () => startImport('schedule') };
}

function authenticated(request, secret) {
  if (typeof secret !== 'string' || secret.length < 32 || secret.length > 1024 || /[^\x21-\x7e]/.test(secret)) return false;
  const expected = createHash('sha256').update(`Bearer ${secret}`).digest();
  const supplied = createHash('sha256').update(request.headers.get('authorization') ?? '').digest();
  return timingSafeEqual(expected, supplied);
}
async function bodyJSON(request) {
  if (request.headers.get('content-type')?.split(';')[0].trim().toLowerCase() !== 'application/json') {
    throw new CloudAdminError(415, 'invalid_content_type', 'Un corps JSON est requis.');
  }
  const declared = Number(request.headers.get('content-length') ?? 0);
  if (declared > 4096) throw new CloudAdminError(413, 'body_too_large', 'Corps trop volumineux.');
  const chunks = []; let length = 0;
  if (request.body) for await (const chunk of request.body) {
    length += chunk.byteLength;
    if (length > 4096) throw new CloudAdminError(413, 'body_too_large', 'Corps trop volumineux.');
    chunks.push(Buffer.from(chunk));
  }
  try {
    const result = JSON.parse(Buffer.concat(chunks).toString('utf8'));
    if (!result || Array.isArray(result) || typeof result !== 'object') throw new Error();
    return result;
  } catch { throw new CloudAdminError(400, 'invalid_json', 'Objet JSON invalide.'); }
}

/** Web Request/Response entry used by the Vercel Function and isolated tests. */
export function createCloudAdminHandler({ admin, manager, adminToken = process.env.GTFS_ADMIN_TOKEN,
  cronToken = process.env.CRON_SECRET, waitUntil = () => { throw new Error('waitUntil required'); } }) {
  return async function handle(request) {
    const headers = { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' };
    let status = 200, payload;
    try {
      const url = new URL(request.url);
      const cron = url.pathname === '/admin/cron';
      if (!adminToken || !['/admin/status', '/admin/import', '/admin/schedule', '/admin/cron', '/admin/networks', '/admin/network', '/admin/network/reassign'].includes(url.pathname)) {
        throw new CloudAdminError(404, 'not_found', 'Point d’accès inconnu.');
      }
      if (!authenticated(request, cron ? cronToken : adminToken)) throw new CloudAdminError(401, 'unauthorized', 'Accès refusé.');
      const method = url.pathname === '/admin/networks' ? (request.method === 'POST' ? 'POST' : 'GET')
        : ['/admin/import', '/admin/network/reassign'].includes(url.pathname) ? 'POST' : ['/admin/schedule', '/admin/network'].includes(url.pathname) ? 'PUT' : 'GET';
      if (request.method !== method) {
        headers.Allow = method; throw new CloudAdminError(405, 'method_not_allowed', 'Méthode non autorisée.');
      }
      if ([...url.searchParams.keys()].some(key => key !== 'network_id') || url.searchParams.getAll('network_id').length > 1
          || ((cron || url.pathname === '/admin/networks') && url.search)) throw new CloudAdminError(400, 'invalid_request', 'Paramètres non autorisés.');
      const networkId = url.searchParams.get('network_id') ?? 'STAR';
      if (!manager && networkId !== 'STAR') throw new CloudAdminError(404, 'network_not_found', 'Réseau inconnu.');
      if (url.pathname === '/admin/networks') {
        if (!manager) throw new CloudAdminError(404, 'not_found', 'Point d’accès inconnu.');
        payload = method === 'GET' ? await manager.listNetworks() : { network: await manager.saveNetwork(await bodyJSON(request)) };
        if (method === 'POST') status = 201;
      } else if (url.pathname === '/admin/network/reassign') {
        if (!manager || !url.searchParams.has('network_id')) throw new CloudAdminError(400, 'invalid_request', 'Réseau source requis.');
        payload = await manager.reassignNetwork(await bodyJSON(request), networkId);
      } else if (url.pathname === '/admin/network') {
        if (!manager || !url.searchParams.has('network_id')) throw new CloudAdminError(400, 'invalid_request', 'Réseau requis.');
        payload = { network: await manager.saveNetwork(await bodyJSON(request), networkId) };
      } else if (url.pathname === '/admin/status') payload = await (manager ? manager.getStatus(networkId) : admin.getStatus());
      else if (url.pathname === '/admin/schedule') payload = { schedule: await (manager ? manager.updateSchedule(await bodyJSON(request), networkId) : admin.updateSchedule(await bodyJSON(request))) };
      else {
        if (!cron && Object.keys(await bodyJSON(request)).length) throw new CloudAdminError(400, 'invalid_request', 'Aucun paramètre d’import n’est accepté.');
        const work = await (manager ? (cron ? manager.cron() : manager.startImport(networkId)) : (cron ? admin.cron() : admin.startImport()));
        if (work) { waitUntil(work.run()); status = 202; payload = { job: work.job }; }
        else payload = { skipped: true };
      }
    } catch (error) {
      status = (error instanceof CloudAdminError || error instanceof RegistryError) ? error.status : 503;
      payload = { error: { code: (error instanceof CloudAdminError || error instanceof RegistryError) ? error.code : 'service_unavailable',
        message: (error instanceof CloudAdminError || error instanceof RegistryError) ? error.message : 'Service GTFS temporairement indisponible.' } };
    }
    return new Response(JSON.stringify(payload), { status, headers });
  };
}

export async function handleAdminRequest(request, { waitUntil } = {}) {
  const { cloudRuntime } = await import('./cloud-networks.mjs');
  const { manager } = await cloudRuntime();
  return createCloudAdminHandler({ manager, waitUntil })(request);
}

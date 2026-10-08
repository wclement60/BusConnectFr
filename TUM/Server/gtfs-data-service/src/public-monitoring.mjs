import { NETWORK_PATTERN, STATE_KEY, validateCloudManifest } from './cloud-store.mjs';
import { checkedRegistry, currentMatchesConfig } from './network-registry.mjs';

const INTERVALS = new Set([60, 360, 720, 1440]);
const STAGES = new Set(['download', 'import', 'validate', 'upload', 'publish']);
const LOGO = /^\/status\/logos\/[a-f0-9]{64}\.(png|jpg|webp|gif|svg)$/;
const ACTIVE = new Set(['queued', 'running']);

function iso(value) {
  if (typeof value !== 'string' || !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$/.test(value)) return null;
  const time = Date.parse(value);
  return Number.isFinite(time) && new Date(time).toISOString() === value ? value : null;
}
function serviceDate(value) {
  if (typeof value !== 'string' || !/^\d{8}$/.test(value)) return null;
  const date = `${value.slice(0, 4)}-${value.slice(4, 6)}-${value.slice(6, 8)}`;
  return iso(`${date}T00:00:00.000Z`) ? date : null;
}
function validTimezone(value) {
  if (typeof value !== 'string' || value.length > 100) return null;
  try { new Intl.DateTimeFormat('en', { timeZone: value }); return value; } catch { return null; }
}
function coverageFor(start, end, timezone, time) {
  if (!start || !end || !timezone || start > end) return 'unknown';
  const parts = Object.fromEntries(new Intl.DateTimeFormat('en', { timeZone: timezone,
    year: 'numeric', month: '2-digit', day: '2-digit' }).formatToParts(time).map(part => [part.type, part.value]));
  const today = `${parts.year}-${parts.month}-${parts.day}`;
  return today < start ? 'upcoming' : today > end ? 'expired' : 'current';
}
function checkedState(state, networkId) {
  if (!state || state.schemaVersion !== 1 || state.networkId !== networkId || !Array.isArray(state.jobs)
      || state.jobs.length > 20 || state.jobs.some(job => !job || typeof job !== 'object')
      || typeof state.schedule?.enabled !== 'boolean' || !INTERVALS.has(state.schedule.intervalMinutes)
      || (state.schedule.enabled && !iso(state.schedule.nextRunAt))) throw new Error('Invalid monitoring state');
  return state;
}
function realJobs(state) {
  const correctedAt = iso(state.reassignedFrom?.at);
  return state.jobs.filter(job => !(correctedAt && job.status === 'succeeded' && job.previousVersion === null
    && job.createdAt === correctedAt && job.startedAt === correctedAt && job.completedAt === correctedAt));
}
function jobTime(job) { return iso(job.startedAt) ?? iso(job.createdAt); }
function progressFor(job, state, time) {
  if (!job) return null;
  if (job.status === 'failed') return { status: 'failed', stage: null, percent: null };
  if (!ACTIVE.has(job.status)) return null;
  if (state.lease?.jobId !== job.id || !iso(state.lease.expiresAt) || Date.parse(state.lease.expiresAt) <= time) {
    return { status: 'failed', stage: null, percent: null };
  }
  const progress = job.progress;
  const stage = STAGES.has(progress?.stage) && iso(progress.updatedAt) ? progress.stage : null;
  let percent = null;
  if (['download', 'import'].includes(stage) && Number.isSafeInteger(progress.completedBytes)
      && progress.completedBytes >= 0 && Number.isSafeInteger(progress.totalBytes) && progress.totalBytes > 0
      && progress.completedBytes <= progress.totalBytes) percent = Math.floor(progress.completedBytes / progress.totalBytes * 100);
  return { status: job.status, stage, percent };
}
function emptyNetwork(config, logoUrl) {
  return { networkId: config.networkId, name: config.name.trim().slice(0, 160), logoUrl,
    enabled: config.enabled, availability: 'pending', coverage: 'unknown', serviceStart: null, serviceEnd: null,
    timezone: null, lastCheckedAt: null, lastPublishedAt: null, lastAttemptAt: null, lastCheckStatus: null,
    nextRunAt: null, intervalMinutes: null, automaticUpdates: false, import: null, counts: null };
}
function overall(networks) {
  const enabled = networks.filter(network => network.enabled);
  const available = enabled.filter(network => network.availability === 'available');
  if (enabled.length && !available.length) return 'unavailable';
  if (networks.some(network => network.import?.status === 'failed' || network.availability === 'unavailable')
      || enabled.some(network => network.availability !== 'available' || network.coverage !== 'current')) return 'degraded';
  if (networks.some(network => ACTIVE.has(network.import?.status))) return 'updating';
  return 'operational';
}

/** Public projection of local metadata only. Neither SQLite snapshots nor remote services are consulted. */
export function createPublicMonitoring({ rootStore, readRegistry, getLogoUrl = () => null,
  now = Date.now, ttlMs = 30_000, maxSnapshotBytes = 1024 ** 3 } = {}) {
  if (!rootStore || typeof rootStore.readJSON !== 'function' || typeof readRegistry !== 'function'
      || typeof getLogoUrl !== 'function' || typeof now !== 'function'
      || !Number.isSafeInteger(ttlMs) || ttlMs < 1 || ttlMs > 300_000
      || !Number.isSafeInteger(maxSnapshotBytes) || maxSnapshotBytes < 1) throw new TypeError('Invalid public monitoring configuration');
  let cached = null, expiresAt = 0, pending = null;
  async function refresh() {
    const time = now();
    const body = { schemaVersion: 1, generatedAt: new Date(time).toISOString(), status: 'unavailable',
      refreshAfterSeconds: Math.ceil(ttlMs / 1000), networks: [] };
    try {
      const registry = checkedRegistry((await readRegistry()).value);
      const states = new Map();
      const readState = networkId => {
        if (!states.has(networkId)) states.set(networkId, rootStore.readJSON(`${networkId}/${STATE_KEY}`)
          .then(document => document ? checkedState(document.value, networkId) : null));
        return states.get(networkId);
      };
      for (let offset = 0; offset < registry.networks.length; offset += 8) {
        const rows = await Promise.all(registry.networks.slice(offset, offset + 8).map(async config => {
          let logo = null;
          try { const candidate = getLogoUrl(config.networkId); if (typeof candidate === 'string' && LOGO.test(candidate)) logo = candidate; } catch { /* Optional local branding. */ }
          const row = emptyNetwork(config, logo);
          try {
            const state = await readState(config.networkId);
            if (!state) return row;
            row.automaticUpdates = state.schedule.enabled;
            row.intervalMinutes = state.schedule.intervalMinutes;
            row.nextRunAt = state.schedule.enabled ? iso(state.schedule.nextRunAt) : null;
            const jobs = realJobs(state).map(job => ({ job, state }));
            const previousId = state.reassignedFrom?.networkId;
            // A correction clones publication metadata but is not a GTFS check.
            // The archived source retains actual import history; read it only
            // when the registry explicitly proves this compatibility alias.
            if (NETWORK_PATTERN.test(previousId ?? '') && previousId !== config.networkId
                && (registry.aliases ?? []).some(alias => alias.networkId === previousId && alias.canonicalNetworkId === config.networkId)) {
              try {
                const previous = await readState(previousId);
                if (previous) jobs.push(...realJobs(previous).map(job => ({ job, state: previous })));
              } catch { /* Missing archived history must not hide a usable current snapshot. */ }
            }
            const validJobs = jobs.filter(({ job }) => ['succeeded', 'failed', 'running', 'queued'].includes(job.status) && jobTime(job))
              .sort((a, b) => Date.parse(jobTime(b.job)) - Date.parse(jobTime(a.job)));
            const latest = validJobs[0];
            row.lastAttemptAt = latest ? jobTime(latest.job) : null;
            row.lastCheckedAt = validJobs.filter(({ job }) => job.status === 'succeeded' && iso(job.completedAt))
              .map(({ job }) => job.completedAt).sort().at(-1) ?? null;
            row.lastCheckStatus = validJobs.find(({ job }) => ['succeeded', 'failed'].includes(job.status) && iso(job.completedAt))?.job.status ?? null;
            row.import = latest ? progressFor(latest.job, latest.state, time) : null;
            if (latest && ACTIVE.has(latest.job.status) && row.import?.status === 'failed') row.lastCheckStatus = 'failed';
            if (!state.current) return row;
            const manifest = validateCloudManifest(state.current, config.networkId, maxSnapshotBytes);
            if (!currentMatchesConfig(state, config)) throw new Error('Unpublished configuration');
            row.availability = config.enabled ? 'available' : 'disabled';
            row.serviceStart = serviceDate(manifest.serviceStart);
            row.serviceEnd = serviceDate(manifest.serviceEnd);
            row.timezone = validTimezone(manifest.timezone);
            row.coverage = coverageFor(row.serviceStart, row.serviceEnd, row.timezone, time);
            row.lastPublishedAt = iso(manifest.generatedAt);
            const counts = Object.fromEntries(['routes', 'stops', 'trips', 'stop_times'].map(key => [key, manifest.counts?.[key]]));
            if (Object.values(counts).every(value => Number.isSafeInteger(value) && value >= 0)) row.counts = counts;
          } catch { row.availability = 'unavailable'; }
          return row;
        }));
        body.networks.push(...rows);
      }
      body.status = overall(body.networks);
      return { statusCode: 200, body };
    } catch { return { statusCode: 503, body: { ...body, networks: [] } }; }
  }
  return { async read() {
    if (cached && now() < expiresAt) return structuredClone(cached);
    if (!pending) pending = refresh().then(result => {
      cached = result; expiresAt = now() + ttlMs; return result;
    }).finally(() => { pending = null; });
    return structuredClone(await pending);
  } };
}

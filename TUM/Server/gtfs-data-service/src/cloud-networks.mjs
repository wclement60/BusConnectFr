import { createHash, randomUUID } from 'node:crypto';
import { getCache } from '@vercel/functions';
import { createCloudStore, CloudConflictError, NETWORK_PATTERN, MAX_SNAPSHOT_BYTES, STATE_KEY, validateCloudManifest } from './cloud-store.mjs';
import { createCloudAdmin, compileCloudSnapshot, CloudAdminError, LEASE_MS, ALLOWED_INTERVALS, checkedImportLeaseMs } from './cloud-admin.mjs';
import { createCloudReader, checkedManifest, parseCloudReadRequest, CloudReadError } from './cloud-read.mjs';
import { createNetworkRegistry, configFingerprint, currentMatchesConfig, REGISTRY_KEY, checkedRegistry } from './network-registry.mjs';
import { snapshotVersion } from './importer.mjs';
import { createImmutableResponseCache, immutableQueryKey, RESPONSE_CACHE_NAMESPACE } from './immutable-cache.mjs';

const GLOBAL_LEASE_KEY = 'admin/import-lease.json';

function manifestStopBounds(manifest) {
  const bounds = manifest.stopBounds;
  if (!bounds || typeof bounds !== 'object' || Array.isArray(bounds)
      || !Number.isSafeInteger(bounds.count) || bounds.count < 0
      || !Number.isSafeInteger(manifest.counts?.stops) || bounds.count > manifest.counts.stops) return null;
  const coordinates = ['minLat', 'maxLat', 'minLon', 'maxLon', 'centerLat', 'centerLon'];
  if (bounds.count === 0) {
    if (!coordinates.every(key => bounds[key] === null)) return null;
  } else {
    if (!coordinates.every(key => Number.isFinite(bounds[key]))
        || bounds.minLat < -90 || bounds.maxLat > 90 || bounds.minLon < -180 || bounds.maxLon > 180
        || bounds.minLat > bounds.maxLat || bounds.minLon > bounds.maxLon
        || bounds.centerLat < -90 || bounds.centerLat > 90 || bounds.centerLon < -180 || bounds.centerLon > 180
        // AVG can drift a few floating-point ULPs beyond identical extrema.
        || bounds.centerLat < bounds.minLat - 1e-7 || bounds.centerLat > bounds.maxLat + 1e-7
        || bounds.centerLon < bounds.minLon - 1e-7 || bounds.centerLon > bounds.maxLon + 1e-7) return null;
  }
  return Object.fromEntries(['count', ...coordinates].map(key => [key, bounds[key]]));
}

export function createNetworkManager({ registry, rootStore, storeForNetwork, worker = compileCloudSnapshot,
  now = Date.now, environment = process.env.VERCEL_ENV, logger, maxSnapshotBytes = MAX_SNAPSHOT_BYTES,
  importLimitsForNetwork = null, reassignSnapshot = null } = {}) {
  if (importLimitsForNetwork !== null && typeof importLimitsForNetwork !== 'function') throw new TypeError('Invalid network import limits');
  const leaseFor = networkId => checkedImportLeaseMs(importLimitsForNetwork?.(networkId)?.leaseMs ?? LEASE_MS);
  const snapshotLimitFor = networkId => importLimitsForNetwork?.(networkId)?.maxSnapshotBytes ?? maxSnapshotBytes;
  async function globalLease(change) {
    if (environment && environment !== 'production') throw new CloudAdminError(403, 'preview_read_only', 'Les imports sont réservés à la production.');
    for (let attempt = 0; attempt < 8; attempt++) {
      const document = await rootStore.readJSON(GLOBAL_LEASE_KEY);
      const current = document?.value?.expiresAt > now() ? document.value : null;
      const next = change(current);
      if (next === undefined) return null;
      try { await rootStore.writeJSON(GLOBAL_LEASE_KEY, next ?? { expiresAt: 0 }, { ifMatch: document?.etag ?? null }); return next; }
      catch (error) { if (!(error instanceof CloudConflictError)) throw error; }
    }
    throw new CloudAdminError(409, 'state_changed', 'Un autre import a modifié l’état.');
  }
  async function controller(networkId, global = null, knownConfig = null) {
    const config = knownConfig ?? await registry.get(networkId);
    const store = await storeForNetwork(networkId);
    return createCloudAdmin({ store, config, now, environment, logger,
      maxSnapshotBytes: snapshotLimitFor(networkId), leaseMs: leaseFor(networkId),
      worker: async options => {
        const check = async () => {
          await options.assertLease();
          if (configFingerprint(await registry.get(networkId)) !== configFingerprint(config)) {
            throw new CloudAdminError(409, 'configuration_changed', 'La source a changé pendant l’import.');
          }
          if (global) {
            const lease = (await rootStore.readJSON(GLOBAL_LEASE_KEY))?.value;
            if (lease?.token !== global.token || lease.expiresAt <= now()) throw new CloudAdminError(409, 'lease_lost', 'Cet import a expiré.');
          }
        };
        await check();
        const result = await worker({ ...options, assertLease: check });
        await check();
        return result;
      } });
  }
  async function getStatus(networkId = 'STAR', knownConfig = null) { return (await controller(networkId, null, knownConfig)).getStatus(); }
  async function listNetworks() {
    const configs = await registry.all();
    const networks = await Promise.all(configs.map(async config => {
      const [status, state] = await Promise.all([getStatus(config.networkId, config), registry.stateFor(config.networkId)]);
      return { ...config, ready: currentMatchesConfig(state, config), ...status };
    }));
    return { schemaVersion: 1, networks };
  }
  async function startImport(networkId = 'STAR', trigger = 'manual') {
    await registry.get(networkId);
    const token = randomUUID();
    const lease = await globalLease(current => {
      if (current) {
        if (trigger === 'schedule') return undefined;
        throw new CloudAdminError(409, 'import_running', 'Un import réseau est déjà en cours.');
      }
      return { networkId, token, expiresAt: now() + leaseFor(networkId) };
    });
    if (!lease) return null;
    async function release() {
      await globalLease(current => current?.token === token ? null : undefined);
    }
    try {
      const admin = await controller(networkId, lease);
      const work = await admin.startImport(trigger);
      if (!work) { await release(); return null; }
      let started = false;
      return { ...work, run: async () => {
        if (started) return;
        started = true;
        try { await work.run(); } finally { await release(); }
      } };
    } catch (error) { await release(); throw error; }
  }
  async function cron() {
    const statuses = await Promise.all((await registry.all()).map(config => getStatus(config.networkId, config)));
    const due = statuses.filter(status => status.schedule.enabled && Date.parse(status.schedule.nextRunAt) <= now())
      .sort((a, b) => Date.parse(a.schedule.nextRunAt) - Date.parse(b.schedule.nextRunAt));
    // One due feed per invocation bounds /tmp and total Function lifetime.
    // The minutely cron drains the remainder without simultaneous imports.
    return due.length ? startImport(due[0].networkId, 'schedule') : null;
  }
  async function reassignNetwork(input, sourceNetworkId) {
    if (!input || Object.keys(input).sort().join(',') !== 'name,networkId' || !NETWORK_PATTERN.test(sourceNetworkId ?? '')
        || !NETWORK_PATTERN.test(input.networkId ?? '') || sourceNetworkId === input.networkId
        || typeof input.name !== 'string' || !input.name.trim() || input.name.length > 160) {
      throw new CloudAdminError(400, 'invalid_network', 'Réseaux de réaffectation invalides.');
    }
    if (environment && environment !== 'production') throw new CloudAdminError(403, 'preview_read_only', 'Réaffectation réservée à la production.');
    if (typeof rootStore.writeJSONBatch !== 'function' || typeof reassignSnapshot !== 'function') {
      throw new CloudAdminError(501, 'reassignment_unavailable', 'Réaffectation indisponible sur ce serveur.');
    }
    const targetNetworkId = input.networkId;
    const reassignmentLimit = Math.min(snapshotLimitFor(sourceNetworkId), snapshotLimitFor(targetNetworkId));
    async function alreadyReassigned(document) {
      const alias = (document.value.aliases ?? []).find(row => row.networkId === sourceNetworkId);
      if (!alias) return null;
      if (alias.canonicalNetworkId !== targetNetworkId) throw new CloudAdminError(409, 'network_reassigned', 'Cet identifiant a déjà été rattaché à un autre réseau.');
      const config = document.value.networks.find(row => row.networkId === targetNetworkId);
      const state = await registry.stateFor(targetNetworkId);
      if (!state || state.networkId !== targetNetworkId) throw new Error('Reassigned state is unavailable');
      if (state.current) validateCloudManifest(state.current, targetNetworkId, maxSnapshotBytes);
      return { sourceNetworkId, networkId: targetNetworkId, version: state.current?.version ?? null, enabled: config.enabled, alreadyReassigned: true };
    }
    const previousResult = await alreadyReassigned(await registry.document());
    if (previousResult) return previousResult;
    const token = randomUUID();
    await globalLease(current => {
      if (current) throw new CloudAdminError(409, 'import_running', 'Un import ou une réaffectation est déjà en cours.');
      return { networkId: sourceNetworkId, token, expiresAt: now() + LEASE_MS };
    });
    try {
      const before = await registry.document();
      const repeatedResult = await alreadyReassigned(before);
      if (repeatedResult) return repeatedResult;
      const config = before.value.networks.find(row => row.networkId === sourceNetworkId);
      if (!config) throw new CloudAdminError(404, 'network_not_found', 'Réseau source inconnu.');
      if (before.value.networks.some(row => row.networkId === targetNetworkId)
          || (before.value.aliases ?? []).some(row => row.networkId === targetNetworkId || row.canonicalNetworkId === sourceNetworkId)) {
        throw new CloudAdminError(409, 'reassignment_conflict', 'La cible est déjà utilisée ou le réseau possède déjà des alias.');
      }
      const sourceStore = await storeForNetwork(sourceNetworkId), targetStore = await storeForNetwork(targetNetworkId);
      const source = await sourceStore.readJSON(STATE_KEY), target = await targetStore.readJSON(STATE_KEY);
      if (target) throw new CloudAdminError(409, 'reassignment_conflict', 'La cible possède déjà un historique GTFS.');
      const state = source?.value ?? { schemaVersion: 1, networkId: sourceNetworkId, current: null, lease: null, jobs: [],
        schedule: { enabled: false, intervalMinutes: 360, nextRunAt: null } };
      if ((state.current && !currentMatchesConfig(state, config)) || (!state.current && config.enabled)) throw new CloudAdminError(409, 'import_required', 'La source a changé : importez-la avant de réaffecter ses horaires.');
      if (state.current) validateCloudManifest(state.current, sourceNetworkId, maxSnapshotBytes);
      if (state.current?.importPolicy) {
        throw new CloudAdminError(409, 'network_policy_reassignment', 'Ce réseau utilise une politique GTFS spécifique : son identifiant ne peut pas être réaffecté.');
      }
      if (state.current?.snapshot.bytes > reassignmentLimit) {
        throw new CloudAdminError(413, 'snapshot_too_large', 'Cet instantané dépasse la limite du réseau cible.');
      }
      if (state.networkId !== sourceNetworkId || !Array.isArray(state.jobs) || state.jobs.length > 20
          || typeof state.schedule?.enabled !== 'boolean' || !ALLOWED_INTERVALS.includes(state.schedule.intervalMinutes)
          || (state.schedule.enabled && !Number.isFinite(Date.parse(state.schedule.nextRunAt)))) throw new Error('Invalid source state');
      if (state.lease && (!Number.isFinite(Date.parse(state.lease.expiresAt)) || Date.parse(state.lease.expiresAt) > now())) {
        throw new CloudAdminError(409, 'import_running', 'Un import source est encore actif.');
      }
      const assertLease = async () => {
        const lease = (await rootStore.readJSON(GLOBAL_LEASE_KEY))?.value;
        if (lease?.token !== token || lease.expiresAt <= now()) throw new CloudAdminError(409, 'lease_lost', 'La réaffectation a expiré.');
        if ((await registry.document()).etag !== before.etag || ((await sourceStore.readJSON(STATE_KEY))?.etag ?? null) !== (source?.etag ?? null)) {
          throw new CloudAdminError(409, 'state_changed', 'La configuration a changé pendant la réaffectation.');
        }
      };
      await assertLease();
      const manifest = state.current ? await reassignSnapshot({ sourceStore, targetStore, current: state.current, targetNetworkId, assertLease, maxSnapshotBytes: reassignmentLimit }) : null;
      if (manifest) {
        validateCloudManifest(manifest, targetNetworkId, maxSnapshotBytes);
        if (manifest.version !== snapshotVersion({ networkId: targetNetworkId, sourceSha256: state.current.sourceSha256, agencyIds: config.agencyIds })
            || manifest.sourceSha256 !== state.current.sourceSha256) throw new Error('Reassigned snapshot identity mismatch');
      }
      await assertLease();
      const lease = await rootStore.readJSON(GLOBAL_LEASE_KEY);
      const timestamp = new Date(now()).toISOString();
      const nextConfig = { ...config, networkId: targetNetworkId, name: input.name.trim(), updatedAt: timestamp };
      const nextRegistry = checkedRegistry({ ...before.value,
        networks: [...before.value.networks.filter(row => row.networkId !== sourceNetworkId), nextConfig],
        aliases: [...(before.value.aliases ?? []), { networkId: sourceNetworkId, canonicalNetworkId: targetNetworkId, reassignedAt: timestamp, everEnabled: config.everEnabled }],
      });
      const job = { id: token, status: 'succeeded', trigger: 'manual', createdAt: timestamp, startedAt: timestamp,
        completedAt: timestamp, previousVersion: null, version: manifest?.version ?? null, unchanged: false, error: null, progress: null };
      const targetState = { schemaVersion: 1, networkId: targetNetworkId, current: manifest,
        ...(manifest ? { importConfigFingerprint: configFingerprint(nextConfig) } : {}), lease: null, jobs: manifest ? [job] : [], schedule: structuredClone(state.schedule),
        reassignedFrom: { networkId: sourceNetworkId, version: state.current?.version ?? null, at: timestamp } };
      const sourceState = { ...state, lease: null, schedule: { ...state.schedule, enabled: false, nextRunAt: null },
        reassignedTo: { networkId: targetNetworkId, at: timestamp } };
      await rootStore.writeJSONBatch([
        { key: REGISTRY_KEY, value: nextRegistry, ifMatch: before.etag },
        { key: `${sourceNetworkId}/${STATE_KEY}`, value: sourceState, ifMatch: source?.etag ?? null },
        { key: `${targetNetworkId}/${STATE_KEY}`, value: targetState, ifMatch: null },
        { key: GLOBAL_LEASE_KEY, value: { expiresAt: 0 }, ifMatch: lease?.etag ?? null },
      ], { check: () => {
        if (lease?.value.token !== token || lease.value.expiresAt <= now()) throw new CloudAdminError(409, 'lease_lost', 'La réaffectation a expiré.');
      } });
      return { sourceNetworkId, networkId: targetNetworkId, version: manifest?.version ?? null, enabled: nextConfig.enabled, alreadyReassigned: false };
    } catch (error) {
      if (error instanceof CloudConflictError) throw new CloudAdminError(409, 'state_changed', 'La configuration a changé pendant la réaffectation.');
      throw error;
    } finally { await globalLease(current => current?.token === token ? null : undefined); }
  }
  return { getStatus, listNetworks, startImport, cron, reassignNetwork,
    updateSchedule: async (input, networkId = 'STAR') => (await controller(networkId)).updateSchedule(input),
    saveNetwork: (input, networkId = null) => registry.save(input, networkId) };
}

/** Immutable responses are shared regionally; disk snapshots use a bounded LRU. */
export async function createCloudRuntime(options = {}) {
  const rootStore = options.rootStore ?? await createCloudStore({ prefix: 'gtfs/' });
  const stores = new Map();
  const storeForNetwork = options.storeForNetwork ?? (networkId => {
    if (!stores.has(networkId)) stores.set(networkId, createCloudStore({ networkId }));
    return stores.get(networkId);
  });
  const registry = options.registry ?? createNetworkRegistry({ store: rootStore, storeForNetwork, ...options });
  const manager = createNetworkManager({ ...options, rootStore, storeForNetwork, registry });
  // Leave space under /tmp's 500 MB limit for JSON and runtime files. Imports
  // execute in a separate Function and never share this pool's reservation.
  const diskBudget = options.maxSnapshotCacheBytes ?? 400 * 1024 * 1024;
  const cacheCeiling = options.snapshotCacheCeiling ?? 400 * 1024 * 1024;
  const snapshotSizeCeiling = options.snapshotSizeCeiling ?? MAX_SNAPSHOT_BYTES;
  const maxSnapshotBytes = options.maxSnapshotBytes ?? MAX_SNAPSHOT_BYTES;
  const maxReaders = options.maxSnapshotReaders ?? 32;
  if (!Number.isSafeInteger(cacheCeiling) || cacheCeiling < 1
      || !Number.isSafeInteger(snapshotSizeCeiling) || snapshotSizeCeiling < 1
      || !Number.isSafeInteger(maxSnapshotBytes) || maxSnapshotBytes < 1 || maxSnapshotBytes > snapshotSizeCeiling
      || !Number.isSafeInteger(diskBudget) || diskBudget < 1 || diskBudget > cacheCeiling
      || !Number.isSafeInteger(maxReaders) || maxReaders < 1 || maxReaders > 100) throw new TypeError('Invalid snapshot cache limits');
  let shared = options.sharedResponseCache ?? null;
  if (options.sharedResponseCache === undefined && process.env.VERCEL) {
    try { shared = getCache({ namespace: RESPONSE_CACHE_NAMESPACE }); }
    catch { /* Runtime Cache is optional; local cache + verified SQLite remain usable. */ }
  }
  const responses = createImmutableResponseCache({ shared, ...options.responseCacheOptions });
  // Catalogue versions may lag a publication by at most 15 seconds; a fresh
  // registry read invalidates this summary immediately on any config change.
  // This cache is NEVER used to authorize query/admin operations.
  const catalogues = createImmutableResponseCache({ shared, maxBytes: 1024 * 1024, maxEntries: 8,
    ttlSeconds: 15, ...(options.now ? { now: options.now } : {}) });
  const readers = new Map(), oldManifests = new Map();
  const preparations = new Set(), preparationAbort = new AbortController();
  let serial = Promise.resolve(), queued = 0, reservedBytes = 0, closed = false, evictions = 0, readerRevision = 0;
  function cachedSnapshotState() {
    const states = [...readers.values()].map(entry => entry.reader.cachedSnapshotState());
    return { bytes: states.reduce((total, state) => total + state.bytes, 0),
      revision: `${readerRevision}:${states.map(state => state.revision).join(',')}` };
  }
  function enqueue(work) {
    const waited = queued > 0;
    queued++;
    const task = serial.then(() => work(waited), () => work(waited));
    serial = task.catch(() => {}).finally(() => { queued--; });
    return task;
  }
  async function removeReader(key) {
    const entry = readers.get(key);
    if (!entry) return;
    await entry.reader.close();
    readers.delete(key); reservedBytes -= entry.bytes; readerRevision++;
  }
  async function selectedManifest(id, request, current) {
    const remember = manifest => {
      const key = `${id}:${manifest.version}`, previous = oldManifests.get(key);
      if (previous && (previous.snapshot.sha256 !== manifest.snapshot.sha256 || previous.snapshot.bytes !== manifest.snapshot.bytes)) {
        throw new CloudReadError(503, 'invalid_manifest', 'Immutable version metadata changed');
      }
      oldManifests.delete(key);
      if (oldManifests.size >= 128) oldManifests.delete(oldManifests.keys().next().value);
      oldManifests.set(key, manifest);
      return manifest;
    };
    if (request.version === null || request.version === current.version) {
      return remember(checkedManifest(current, id, request.version, maxSnapshotBytes));
    }
    const key = `${id}:${request.version}`;
    if (oldManifests.has(key)) {
      const manifest = oldManifests.get(key);
      oldManifests.delete(key); oldManifests.set(key, manifest);
      return manifest;
    }
    const raw = await (await storeForNetwork(id)).readVersion(request.version);
    if (!raw) throw new CloudReadError(404, 'version_unavailable', 'No imported data for this version');
    const manifest = checkedManifest(raw, id, request.version, maxSnapshotBytes);
    return remember(manifest);
  }
  async function querySnapshot(raw, id, manifest) {
    const key = `${id}:${manifest.version}`;
    let entry = readers.get(key);
    if (entry && entry.sha256 !== manifest.snapshot.sha256) {
      throw new CloudReadError(503, 'invalid_manifest', 'Immutable version metadata changed');
    }
    if (!entry) {
      const bytes = manifest.snapshot.bytes;
      if (bytes > diskBudget) throw new CloudReadError(503, 'snapshot_limit', 'Snapshot exceeds the read cache limit');
      // Serial materialization means two downloads can never simultaneously
      // bypass this reservation and exceed the disk budget.
      while (readers.size >= maxReaders || reservedBytes + bytes > diskBudget) {
        await removeReader(readers.keys().next().value); evictions++;
      }
      entry = { bytes, sha256: manifest.snapshot.sha256, reader: createCloudReader({
        store: await storeForNetwork(id), networkId: id, ...(options.cacheRoot ? { cacheRoot: options.cacheRoot } : {}),
        maxSnapshotBytes, snapshotSizeCeiling, ...(options.executeQuery ? { executeQuery: options.executeQuery } : {}),
      }) };
      readers.set(key, entry); reservedBytes += bytes; readerRevision++;
    } else { readers.delete(key); readers.set(key, entry); }
    try { return await entry.reader.query(raw, { selectedManifest: manifest }); }
    catch (error) {
      // No unusable/partial file keeps a reservation or poisons later reads.
      if (error.status >= 500 && !['query_timeout', 'query_worker_unavailable', 'query_executor_closed', 'query_busy'].includes(error.code)) {
        await removeReader(key);
      }
      throw error;
    }
  }
  return { registry, manager, cachedSnapshotState,
    async query(raw) {
      if (closed) throw new CloudReadError(503, 'reader_closed', 'The data reader is closed');
      const url = new URL(raw, 'https://gtfs.invalid');
      if (url.pathname === '/v1/networks') {
        if ([...url.searchParams.keys()].some(key => key !== 'idfm_static')
            || url.searchParams.getAll('idfm_static').length > 1
            || (url.searchParams.has('idfm_static') && url.searchParams.get('idfm_static') !== '1')) {
          throw new CloudAdminError(400, 'invalid_request', 'Paramètres non autorisés.');
        }
        // Existing apps still select Cityway for IDFM. Only clients that have
        // migrated every static screen may opt into the published GTFS feed.
        const idfmStatic = url.searchParams.get('idfm_static') === '1';
        const settings = (await registry.document()).value;
        const configs = idfmStatic ? settings.networks : settings.networks.filter(row => row.networkId !== 'IDFM');
        const aliases = idfmStatic ? settings.aliases : (settings.aliases ?? []).filter(row => row.networkId !== 'IDFM' && row.canonicalNetworkId !== 'IDFM');
        const key = createHash('sha256').update(JSON.stringify(['catalogue-v3', idfmStatic, settings])).digest('hex');
        return catalogues.getOrLoad(key, result => result?.schemaVersion === 1
          && Array.isArray(result.networks) && Array.isArray(result.networkStatuses)
          && Array.isArray(result.managedNetworkIds), () => registry.catalogue(configs, aliases));
      }
      let id;
      try { id = decodeURIComponent(url.pathname.split('/')[3]); } catch { /* rejected below */ }
      if (!NETWORK_PATTERN.test(id ?? '')) throw new CloudAdminError(404, 'not_found', 'Réseau inconnu.');
      const request = parseCloudReadRequest(raw, id);
      // Exactly one fresh registry + one fresh state read on normal queries,
      // including local/shared cache hits. Mutable state is never TTL-cached.
      const access = await registry.readableSnapshot(id, request.version);
      const storageId = access.storageNetworkId;
      const manifest = await selectedManifest(storageId, request, access.manifest);
      const storageURL = new URL(request.url);
      const segments = storageURL.pathname.split('/');
      segments[3] = encodeURIComponent(storageId);
      storageURL.pathname = segments.join('/');
      const publicOnly = ({ sourceUrl: _sourceUrl, ...result }) => ({ ...result, networkId: id });
      if (request.manifestOnly) return structuredClone(publicOnly(manifest));
      // New imports publish this optional aggregate. Older or invalid metadata
      // safely falls back to the verified SQLite path. Only the normal
      // version-only request uses the shortcut: other query parameters retain
      // the API's existing pagination/duplicate-parameter validation.
      if (request.resource === 'stop-bounds' && [...request.url.searchParams.keys()].every(key => key === 'version')) {
        const bounds = manifestStopBounds(manifest);
        if (bounds) return { networkId: id, version: manifest.version, generatedAt: manifest.generatedAt, ...bounds };
      }
      return responses.getOrLoad(immutableQueryKey(raw, manifest), result =>
        result?.networkId === id && result.version === manifest.version
          && result.generatedAt === manifest.generatedAt,
      async () => {
        // Local immutable stores can verify their digest before taking the
        // global SQL/cache-reservation queue. Other networks stay responsive
        // during the first large snapshot verification after a restart.
        const store = await storeForNetwork(storageId);
        if (closed) throw new CloudReadError(503, 'reader_closed', 'The data reader is closed');
        const prepared = typeof store.prepareVerifiedSnapshot === 'function';
        if (prepared) {
          let preparing;
          try {
            preparing = store.prepareVerifiedSnapshot(manifest.version, manifest,
              { signal: AbortSignal.any([preparationAbort.signal, AbortSignal.timeout(60_000)]) });
            preparations.add(preparing);
            await preparing;
          } catch { throw new CloudReadError(503, 'data_unavailable', 'Imported data is unavailable'); }
          finally { preparations.delete(preparing); }
        }
        return enqueue(async waited => {
          if (closed) throw new CloudReadError(503, 'reader_closed', 'The data reader is closed');
          if (waited || prepared) {
            // A cold download can delay another query: re-check activation once
            // it reaches disk instead of trusting the pre-queue authorization.
            const latest = await registry.readableSnapshot(id, manifest.version);
            const retainedAliasVersion = latest.alias && latest.storageNetworkId === storageId && latest.manifest.version === manifest.version;
            if (!retainedAliasVersion && configFingerprint(latest.config) !== configFingerprint(access.config)) {
              throw new CloudReadError(503, 'network_unavailable', 'Network configuration changed');
            }
          }
          return publicOnly(await querySnapshot(storageURL.href, storageId, manifest));
        });
      });
    },
    cacheStats: () => ({ ...responses.stats(), snapshots: readers.size, snapshotBytes: reservedBytes,
      cachedPhysicalBytes: cachedSnapshotState().bytes,
      snapshotEvictions: evictions, catalogue: catalogues.stats() }),
    async close() {
      closed = true;
      preparationAbort.abort();
      await Promise.allSettled([...preparations]);
      await enqueue(async () => {
        for (const key of [...readers.keys()]) await removeReader(key);
        oldManifests.clear(); responses.clear(); catalogues.clear();
      });
    },
  };
}

let runtime;
export function cloudRuntime() { return runtime ??= createCloudRuntime(); }

import { createHash } from 'node:crypto';
import { CloudConflictError, NETWORK_PATTERN, STATE_KEY, MAX_SNAPSHOT_BYTES } from './cloud-store.mjs';
import { normalizedAgencyIds } from './importer.mjs';
import { resolvePublicSource, validateSourceURL } from './source-security.mjs';

export const REGISTRY_KEY = 'admin/networks.json';
export const STAR_SOURCE = 'https://eu.ftp.opendatasoft.com/star/gtfs/GTFS_STAR_BUS_METRO_EN_COURS.zip';
export const MAX_NETWORKS = 100;
export class RegistryError extends Error {
  constructor(status, code, message) { super(message); this.status = status; this.code = code; }
}
export function configFingerprint(config) {
  return createHash('sha256').update(JSON.stringify({ networkId: config.networkId,
    sourceUrl: config.sourceUrl, agencyIds: normalizedAgencyIds(config.agencyIds) })).digest('hex');
}
function bootstrap() {
  // Preserve the already published STAR integration and all of its Blob paths.
  return { schemaVersion: 1, networks: [{ networkId: 'STAR', name: 'STAR', sourceUrl: STAR_SOURCE,
    agencyIds: [], enabled: true, everEnabled: true, updatedAt: null }] };
}
export function checkedRegistry(value) {
  if (!value || value.schemaVersion !== 1 || !Array.isArray(value.networks) || value.networks.length > MAX_NETWORKS
      || new Set(value.networks.map(row => row.networkId)).size !== value.networks.length) throw new Error('Invalid network registry');
  for (const item of value.networks) {
    if (!NETWORK_PATTERN.test(item.networkId ?? '') || typeof item.name !== 'string' || !item.name.trim()
        || typeof item.enabled !== 'boolean' || typeof item.everEnabled !== 'boolean') throw new Error('Invalid network configuration');
    validateSourceURL(item.sourceUrl); normalizedAgencyIds(item.agencyIds);
    if (item.enabled && !item.everEnabled) throw new Error('Invalid activation history');
  }
  const aliases = value.aliases ?? [];
  if (!Array.isArray(aliases) || aliases.length > MAX_NETWORKS || new Set(aliases.map(row => row.networkId)).size !== aliases.length) throw new Error('Invalid network aliases');
  for (const alias of aliases) {
    if (!NETWORK_PATTERN.test(alias.networkId ?? '') || !NETWORK_PATTERN.test(alias.canonicalNetworkId ?? '')
        || alias.networkId === alias.canonicalNetworkId || value.networks.some(row => row.networkId === alias.networkId)
        || !value.networks.some(row => row.networkId === alias.canonicalNetworkId)
        || (alias.everEnabled !== undefined && typeof alias.everEnabled !== 'boolean')
        || !Number.isFinite(Date.parse(alias.reassignedAt))) throw new Error('Invalid network alias');
  }
  return value;
}
export function currentMatchesConfig(state, config) {
  if (!state?.current || state.current.networkId !== config.networkId) return false;
  if (state.importConfigFingerprint) return state.importConfigFingerprint === configFingerprint(config);
  // Read-only migration of the existing STAR state, before the first new import.
  return state.current.sourceUrl === config.sourceUrl
    && JSON.stringify(normalizedAgencyIds(state.current.agencyIds)) === JSON.stringify(config.agencyIds);
}
function manifestSummary(manifest) {
  return Object.fromEntries(['version', 'generatedAt', 'serviceStart', 'serviceEnd', 'timezone', 'counts']
    .map(key => [key, manifest[key] ?? null]));
}

export function createNetworkRegistry({ store, storeForNetwork, resolveSource = resolvePublicSource,
  now = Date.now, environment = process.env.VERCEL_ENV, maxSnapshotBytes = MAX_SNAPSHOT_BYTES }) {
  async function document() {
    const result = await store.readJSON(REGISTRY_KEY);
    return { value: result ? checkedRegistry(result.value) : bootstrap(), etag: result?.etag ?? null };
  }
  async function all() { return structuredClone((await document()).value.networks); }
  async function get(networkId) {
    if (!NETWORK_PATTERN.test(networkId ?? '')) throw new RegistryError(400, 'invalid_network', 'Identifiant réseau invalide.');
    const network = (await all()).find(item => item.networkId === networkId);
    if (!network) throw new RegistryError(404, 'network_not_found', 'Réseau inconnu.');
    return network;
  }
  async function stateFor(networkId) {
    return (await (await storeForNetwork(networkId)).readJSON(STATE_KEY))?.value ?? null;
  }
  async function mutate(change) {
    if (environment && environment !== 'production') throw new RegistryError(403, 'preview_read_only', 'Configuration réservée à la production.');
    for (let attempt = 0; attempt < 8; attempt++) {
      const before = await document();
      const next = structuredClone(before.value);
      const result = await change(next);
      try { await store.writeJSON(REGISTRY_KEY, next, { ifMatch: before.etag }); return result; }
      catch (error) { if (!(error instanceof CloudConflictError)) throw error; }
    }
    throw new RegistryError(409, 'state_changed', 'La configuration a changé. Réessayez.');
  }
  async function save(input, networkId = null) {
    const creating = networkId === null;
    const allowed = creating ? ['networkId', 'name', 'sourceUrl', 'agencyIds'] : ['name', 'sourceUrl', 'agencyIds', 'enabled'];
    if (!input || Object.keys(input).some(key => !allowed.includes(key))
        || typeof input.name !== 'string' || !input.name.trim() || input.name.length > 160
        || (!creating && typeof input.enabled !== 'boolean')) throw new RegistryError(400, 'invalid_network', 'Configuration réseau invalide.');
    networkId ??= input.networkId;
    if (!NETWORK_PATTERN.test(networkId ?? '')) throw new RegistryError(400, 'invalid_network', 'Identifiant réseau invalide.');
    let sourceUrl, agencyIds;
    try {
      agencyIds = normalizedAgencyIds(input.agencyIds ?? []);
      sourceUrl = (await resolveSource(input.sourceUrl)).url.href;
    } catch { throw new RegistryError(400, 'invalid_source', 'URL GTFS ou agences invalides ; une source HTTPS publique est requise.'); }
    return mutate(async registry => {
      if ((registry.aliases ?? []).some(alias => alias.networkId === networkId)) throw new RegistryError(409, 'network_reassigned', 'Cet identifiant a été rattaché à un autre réseau.');
      const previous = registry.networks.find(item => item.networkId === networkId);
      if (creating && previous) throw new RegistryError(409, 'network_exists', 'Ce réseau existe déjà.');
      if (!creating && !previous) throw new RegistryError(404, 'network_not_found', 'Réseau inconnu.');
      if (creating && registry.networks.length >= MAX_NETWORKS) throw new RegistryError(409, 'network_limit', 'Limite de réseaux atteinte.');
      const next = { networkId, name: input.name.trim(), sourceUrl, agencyIds, enabled: !creating && input.enabled,
        everEnabled: previous?.everEnabled ?? false, updatedAt: new Date(now()).toISOString() };
      const sourceChanged = previous && configFingerprint(previous) !== configFingerprint(next);
      if (sourceChanged) next.enabled = false;
      if (next.enabled) {
        if (!currentMatchesConfig(await stateFor(networkId), next)) throw new RegistryError(409, 'import_required', 'Importez et vérifiez ce réseau avant de l’activer.');
        next.everEnabled = true;
      }
      registry.networks = [...registry.networks.filter(item => item.networkId !== networkId), next];
      return structuredClone(next);
    });
  }
  async function catalogue(knownConfigs = null, knownAliases = null) {
    const settings = knownConfigs ? { networks: knownConfigs, aliases: knownAliases ?? [] } : (await document()).value;
    const configs = settings.networks;
    const networks = [], networkStatuses = [];
    // Bound metadata I/O to eight concurrent reads and preserve registry
    // order. Large registries no longer accumulate one network RTT per row.
    const visible = configs.filter(config => config.everEnabled);
    for (let offset = 0; offset < visible.length; offset += 8) {
      const rows = await Promise.all(visible.slice(offset, offset + 8).map(async config => ({
        config, state: await stateFor(config.networkId),
      })));
      for (const { config, state } of rows) {
        const ready = currentMatchesConfig(state, config);
        networkStatuses.push({ networkId: config.networkId, enabled: config.enabled, ready });
        if (config.enabled && ready) networks.push({ networkId: config.networkId, name: config.name,
          ...manifestSummary(state.current) });
      }
    }
    for (const alias of (settings.aliases ?? []).filter(row => row.everEnabled !== false)) {
      const target = networkStatuses.find(row => row.networkId === alias.canonicalNetworkId);
      networkStatuses.push({ networkId: alias.networkId, enabled: target?.enabled ?? false, ready: target?.ready ?? false });
    }
    return { schemaVersion: 1, networks, managedNetworkIds: [...configs.filter(row => row.everEnabled).map(row => row.networkId), ...(settings.aliases ?? []).filter(row => row.everEnabled !== false).map(row => row.networkId)],
      networkStatuses, limits: { maxSnapshotBytes, maxSourceBytes: 64 * 1024 ** 2 } };
  }
  async function readableSnapshot(networkId, requestedVersion = null) {
    if (!NETWORK_PATTERN.test(networkId ?? '')) throw new RegistryError(400, 'invalid_network', 'Identifiant réseau invalide.');
    const settings = (await document()).value;
    const alias = (settings.aliases ?? []).find(row => row.networkId === networkId);
    const config = settings.networks.find(row => row.networkId === (alias?.canonicalNetworkId ?? networkId));
    if (!config) throw new RegistryError(404, 'network_not_found', 'Réseau inconnu.');
    const state = config.enabled ? await stateFor(config.networkId) : null;
    if (!config.enabled || !currentMatchesConfig(state, config)) {
      throw new RegistryError(503, 'network_unavailable', 'Les données de ce réseau sont temporairement indisponibles.');
    }
    if (alias && requestedVersion && requestedVersion !== state.current.version) {
      const legacy = await (await storeForNetwork(networkId)).readVersion(requestedVersion);
      if (legacy) return { config, manifest: structuredClone(legacy), storageNetworkId: networkId, alias };
    }
    return { config, manifest: structuredClone(state.current), storageNetworkId: config.networkId, alias };
  }
  async function requireReadable(networkId) { return (await readableSnapshot(networkId)).config; }
  return { all, get, save, catalogue, requireReadable, readableSnapshot, stateFor, document };
}

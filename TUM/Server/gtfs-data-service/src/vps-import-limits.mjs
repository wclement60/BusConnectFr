const MiB = 1024 ** 2, GiB = 1024 ** 3;

export const DEFAULT_VPS_IMPORT_LIMITS = Object.freeze({
  maxSourceBytes: 64 * MiB, maxUncompressedBytes: 12 * GiB,
  downloadTimeoutMs: 180_000, maxSnapshotBytes: GiB,
  timeoutMs: 12 * 60_000, leaseMs: 15 * 60_000,
});

// Operator opt-in, never accepted from a source URL or an admin request body.
// The importer streams CSV and keeps the existing 512 MiB heap limit.
export const IDFM_VPS_IMPORT_LIMITS = Object.freeze({
  maxSourceBytes: 256 * MiB, maxUncompressedBytes: 3 * GiB,
  downloadTimeoutMs: 5 * 60_000, maxSnapshotBytes: 3 * GiB,
  timeoutMs: 45 * 60_000, leaseMs: 60 * 60_000,
});

export function checkedVpsImportLimits(value) {
  const bounds = {
    maxSourceBytes: [1, 256 * MiB], maxUncompressedBytes: [1, 12 * GiB],
    downloadTimeoutMs: [1, 5 * 60_000], maxSnapshotBytes: [4096, 3 * GiB],
    timeoutMs: [1, 45 * 60_000], leaseMs: [15 * 60_000, 60 * 60_000],
  };
  for (const [key, [minimum, maximum]] of Object.entries(bounds)) {
    if (!Number.isSafeInteger(value?.[key]) || value[key] < minimum || value[key] > maximum) {
      throw new TypeError('Invalid VPS import limits');
    }
  }
  if (value.timeoutMs >= value.leaseMs) throw new TypeError('Import timeout must precede lease expiry');
  return Object.freeze(Object.fromEntries(Object.keys(bounds).map(key => [key, value[key]])));
}

export function createVpsImportPolicy({ idfmImportProfile = '', maxSnapshotBytes = GiB } = {}) {
  if (!['', 'large-v1'].includes(idfmImportProfile)) throw new TypeError('Unknown IDFM import profile');
  const standard = checkedVpsImportLimits({ ...DEFAULT_VPS_IMPORT_LIMITS, maxSnapshotBytes });
  const large = idfmImportProfile === 'large-v1';
  const forNetwork = networkId => networkId === 'IDFM' && large ? IDFM_VPS_IMPORT_LIMITS : standard;
  return {
    maxSnapshotBytes: large ? Math.max(standard.maxSnapshotBytes, IDFM_VPS_IMPORT_LIMITS.maxSnapshotBytes) : standard.maxSnapshotBytes,
    forNetwork,
    retentionMsForNetwork: networkId => (networkId === 'IDFM' && large ? 2 : 7) * 86_400_000,
    diskSpaceForNetwork(networkId, { minimumFreeBytes, maxSnapshotCacheBytes }) {
      if (!Number.isSafeInteger(minimumFreeBytes) || minimumFreeBytes < 1
          || !Number.isSafeInteger(maxSnapshotCacheBytes) || maxSnapshotCacheBytes < 1) throw new TypeError('Invalid import disk reserve');
      const limits = forNetwork(networkId);
      let required = minimumFreeBytes + 3 * Math.max(0, limits.maxSnapshotBytes - standard.maxSnapshotBytes);
      const maximumCacheCreditBytes = networkId === 'IDFM' && large ? maxSnapshotCacheBytes : 0;
      if (maximumCacheCreditBytes) required = Math.max(required, 3 * limits.maxSnapshotBytes + GiB + maxSnapshotCacheBytes);
      if (!Number.isSafeInteger(required)) throw new TypeError('Invalid import disk reserve');
      return { minimumFreeBytes: required, maximumCacheCreditBytes };
    },
  };
}

import { createReadStream } from 'node:fs';
import { checkedImportPolicy } from './idfm-flex-policy.mjs';

export const CLOUD_PREFIX = 'gtfs/STAR/';
export const NETWORK_PATTERN = /^[A-Za-z0-9][A-Za-z0-9_-]{0,79}$/;
export const STATE_KEY = 'admin/state.json';
export const VERSION_PATTERN = /^[a-f0-9]{64}$/;
export const MAX_SNAPSHOT_BYTES = 300 * 1024 ** 2;
const MAX_JSON_BYTES = 128 * 1024;

export class CloudConflictError extends Error {
  constructor() { super('Cloud state changed'); this.name = 'CloudConflictError'; }
}

function isConflict(error, sdk) {
  if (sdk.BlobPreconditionFailedError && error instanceof sdk.BlobPreconditionFailedError) return true;
  return ['BlobPreconditionFailedError', 'BlobAlreadyExistsError'].includes(error?.name)
    || ['precondition_failed', 'blob_already_exists'].includes(error?.code);
}

function versionKey(version, extension) {
  if (!VERSION_PATTERN.test(version ?? '')) throw new Error('Invalid snapshot version');
  return `versions/${version}.${extension}`;
}

export function validateCloudManifest(value, networkId = value?.networkId, maxSnapshotBytes = MAX_SNAPSHOT_BYTES) {
  checkedImportPolicy(value?.importPolicy, networkId);
  if (!Number.isSafeInteger(maxSnapshotBytes) || maxSnapshotBytes < 1) throw new Error('Invalid snapshot size limit');
  if (!value || value.schemaVersion !== 1 || !NETWORK_PATTERN.test(value.networkId ?? '') || value.networkId !== networkId
      || !VERSION_PATTERN.test(value.version ?? '') || !VERSION_PATTERN.test(value.sourceSha256 ?? '')
      || !VERSION_PATTERN.test(value.snapshot?.sha256 ?? '')
      || !Number.isSafeInteger(value.snapshot?.bytes) || value.snapshot.bytes <= 0
      || value.snapshot.bytes > maxSnapshotBytes) throw new Error('Invalid cloud snapshot manifest');
  return value;
}

/** Private Blob access. Mutable reads explicitly bypass its propagation cache. */
export async function createCloudStore({ sdk, token, networkId = 'STAR', prefix = `gtfs/${networkId}/` } = {}) {
  sdk ??= await import('@vercel/blob');
  if (!NETWORK_PATTERN.test(networkId)) throw new Error('Invalid network identity');
  if (!/^[A-Za-z0-9/_-]+\/$/.test(prefix)) throw new Error('Invalid Blob prefix');
  const auth = token ? { token } : {};
  const pathname = (key) => {
    if (!/^[A-Za-z0-9/_.-]+$/.test(key) || key.includes('..') || key.startsWith('/')) throw new Error('Invalid Blob key');
    return prefix + key;
  };
  async function readJSON(key, { immutable = false } = {}) {
    // Compressed HTTP representations can have a weak/transformed ETag that
    // Blob's conditional put cannot match. Read the original representation so
    // the content and its exact write validator come from the same response.
    // A separate head() could pair a newer validator with an older body.
    // Only create-only version metadata may use Blob's propagation cache.
    // Registry, publication state, ETags and admin leases always bypass it.
    const useCache = immutable && /^versions\/[a-f0-9]{64}\.json$/.test(key);
    const result = await sdk.get(pathname(key), { access: 'private', useCache,
      headers: { 'Accept-Encoding': 'identity' }, ...auth });
    if (result === null) return null;
    if (result.statusCode !== 200 || !result.stream || !result.blob?.etag) throw new Error('Invalid Blob response');
    const chunks = [];
    let length = 0;
    try {
      for await (const chunk of result.stream) {
        length += chunk.byteLength;
        if (length > MAX_JSON_BYTES) throw new Error('Cloud metadata exceeds limit');
        chunks.push(Buffer.from(chunk));
      }
    } catch (error) { throw new Error('Cannot read cloud metadata', { cause: error }); }
    return { value: JSON.parse(Buffer.concat(chunks).toString('utf8')), etag: result.blob.etag };
  }
  async function writeJSON(key, value, { ifMatch = null } = {}) {
    const json = JSON.stringify(value);
    if (Buffer.byteLength(json) > MAX_JSON_BYTES) throw new Error('Cloud metadata exceeds limit');
    try {
      const result = await sdk.put(pathname(key), json, {
        access: 'private', contentType: 'application/json', addRandomSuffix: false,
        allowOverwrite: ifMatch !== null, ...(ifMatch !== null ? { ifMatch } : {}),
        cacheControlMaxAge: 60, ...auth,
      });
      if (!result.etag) throw new Error('Blob write returned no ETag');
      return { value, etag: result.etag };
    } catch (error) {
      if (isConflict(error, sdk)) throw new CloudConflictError();
      // Blob's create-only collision can be a generic BlobError. Confirm the
      // competing creation instead of parsing an SDK error message.
      if (ifMatch === null && await readJSON(key).catch(() => null)) throw new CloudConflictError();
      throw error;
    }
  }
  return {
    readJSON, writeJSON,
    async readCurrent() {
      const state = await readJSON(STATE_KEY);
      return state?.value.current ? validateCloudManifest(state.value.current, networkId) : null;
    },
    async readVersion(version) {
      const result = await readJSON(versionKey(version, 'json'), { immutable: true });
      if (!result) return null;
      const manifest = validateCloudManifest(result.value, networkId);
      if (manifest.version !== version) throw new Error('Snapshot identity mismatch');
      return manifest;
    },
    async getSnapshot(version, knownManifest = null) {
      const manifest = knownManifest === null ? await this.readVersion(version)
        : validateCloudManifest(knownManifest, networkId);
      if (!manifest) return null;
      if (manifest.version !== version) throw new Error('Snapshot identity mismatch');
      return sdk.get(pathname(`versions/${version}/${manifest.snapshot.sha256}.sqlite`), { access: 'private', useCache: true, ...auth });
    },
    async putSnapshot(version, filePath, sha256) {
      versionKey(version, 'json');
      if (!VERSION_PATTERN.test(sha256 ?? '')) throw new Error('Invalid snapshot digest');
      const key = `versions/${version}/${sha256}.sqlite`;
      const stream = createReadStream(filePath);
      try {
        return await sdk.put(pathname(key), stream, {
          access: 'private', contentType: 'application/vnd.sqlite3', multipart: true,
          addRandomSuffix: false, allowOverwrite: false, ...auth,
        });
      } catch (error) {
        // An identical digest at this immutable path is a safe retry. Do not
        // overwrite an earlier snapshot or expose an incomplete multipart file.
        const existing = await sdk.get(pathname(key), { access: 'private', useCache: false, ...auth }).catch(() => null);
        if (existing?.statusCode === 200) { await existing.stream?.cancel(); return existing.blob; }
        throw error;
      }
      finally { stream.destroy(); }
    },
    async putVersion(manifest) {
      validateCloudManifest(manifest, networkId);
      try { await writeJSON(versionKey(manifest.version, 'json'), manifest); return manifest; }
      catch (error) {
        if (!(error instanceof CloudConflictError)) throw error;
        const winner = await this.readVersion(manifest.version);
        if (!winner) throw error;
        return winner;
      }
    },
  };
}

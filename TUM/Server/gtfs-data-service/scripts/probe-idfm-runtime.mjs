import { mkdir, readFile, writeFile, rm, statfs } from 'node:fs/promises';
import path from 'node:path';
import { constants, createReadStream } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { STATE_KEY } from '../src/cloud-store.mjs';
import { parseArgs } from 'node:util';
import { createLocalStore } from '../src/local-store.mjs';
import { createCloudRuntime } from '../src/cloud-networks.mjs';
import { createVpsQueryExecutor } from '../src/vps-query-executor.mjs';

const { values } = parseArgs({ options: { isolated: { type: 'string' }, output: { type: 'string' }, hardlinks: { type: 'boolean', default: false }, 'star-store': { type: 'string' } } });
if (!values.isolated || !path.isAbsolute(values.isolated) || !values.output) throw new Error('Absolute isolated directory and output required');
const imported = JSON.parse(await readFile(path.join(values.isolated, 'report.json'), 'utf8'));
if (imported.networkId !== 'IDFM' || imported.published !== false) throw new Error('Only an unpublished isolated import can be probed');
const cacheRoot = path.join(values.isolated, `runtime-probe-${Date.now()}`);
await mkdir(cacheRoot, { mode: 0o700 });
const store = await createLocalStore({ root: path.join(values.isolated, 'store'), networkId: 'IDFM', maxSnapshotBytes: 3 * 1024 ** 3, allowSnapshotHardlinks: values.hardlinks, snapshotCacheRoot: cacheRoot });
const manifest = await store.readVersion(imported.version);
const executor = createVpsQueryExecutor({ cacheRoot });
let starStore = null, starManifest = null;
if (values['star-store']) {
  if (!path.isAbsolute(values['star-store'])) throw new Error('Absolute read-only STAR store required');
  // Read only the publication metadata. Never initialize a production store or
  // create a link in its tree; the ordinary reader copies into isolated cache.
  const metadata = new DatabaseSync(path.join(values['star-store'], 'metadata.sqlite'), { readOnly: true });
  try { starManifest = JSON.parse(metadata.prepare('SELECT json FROM documents WHERE key = ?').get(`gtfs/STAR/${STATE_KEY}`).json).current; }
  finally { metadata.close(); }
  if (starManifest?.networkId !== 'STAR' || !/^[a-f0-9]{64}$/.test(starManifest.version)
      || !/^[a-f0-9]{64}$/.test(starManifest.snapshot?.sha256)) throw new Error('Invalid STAR publication');
  starStore = { readCurrent: async () => starManifest, readVersion: async version => version === starManifest.version ? starManifest : null,
    getSnapshot: async version => {
      if (version !== starManifest.version) throw new Error('Unexpected STAR version');
      const file = path.join(values['star-store'], 'snapshots/gtfs/STAR/versions', version, `${starManifest.snapshot.sha256}.sqlite`);
      return { blob: { size: starManifest.snapshot.bytes }, stream: createReadStream(file, { flags: constants.O_RDONLY | constants.O_NOFOLLOW }) };
    } };
}
const registry = { readableSnapshot: async (id, version) => {
  const selected = id === 'IDFM' ? manifest : id === 'STAR' ? starManifest : null;
  if (!selected || (version && version !== selected.version)) throw new Error('Unexpected isolated read');
  return { storageNetworkId: id, manifest: selected, config: { networkId: id, sourceUrl: selected.sourceUrl, agencyIds: [], enabled: true } };
} };
const openRuntime = () => createCloudRuntime({ rootStore: store, registry, storeForNetwork: async id => {
  if (id === 'STAR' && starStore) return starStore;
  if (id !== 'IDFM') throw new Error('Unexpected isolated store'); return store;
}, sharedResponseCache: null, cacheRoot, executeQuery: executor,
  maxSnapshotBytes: 3 * 1024 ** 3, snapshotSizeCeiling: 3 * 1024 ** 3,
  maxSnapshotCacheBytes: 4 * 1024 ** 3, snapshotCacheCeiling: 4 * 1024 ** 3 });
let runtime = await openRuntime();
const report = { checkedAt: new Date().toISOString(), networkId: 'IDFM', version: manifest.version,
  snapshotBytes: manifest.snapshot.bytes, method: `Real createCloudRuntime/createCloudReader ${values.hardlinks ? 'verified local hardlink' : 'copy+hash'} with isolated store and production query worker limits; in-memory read-only registry, no activation`,
  materializationTimeoutMs: 60000, queryTimeoutMs: 5000, productionHTTPDeadlineMs: 30000,
  readings: [], existingService: [], peakParentRss: process.memoryUsage().rss };
const memory = setInterval(() => { report.peakParentRss = Math.max(report.peakParentRss, process.memoryUsage().rss); }, 100);
async function publicRead(phase) {
  for (const [resource, url] of [['health', 'https://gtfs.busconnect.fr/health'], ['STAR_routes', 'https://gtfs.busconnect.fr/v1/networks/STAR/routes?limit=1']]) {
    const start = performance.now();
    try { const res = await fetch(url, { signal: AbortSignal.timeout(10000) }); await res.arrayBuffer();
      report.existingService.push({ phase, resource, status: res.status, milliseconds: Math.round(performance.now() - start) });
    } catch { report.existingService.push({ phase, resource, status: 'request_failed', milliseconds: Math.round(performance.now() - start) }); }
  }
}
async function query(kind, resource, networkId = 'IDFM') {
  const start = performance.now();
  try { const result = await runtime.query(`/v1/networks/${networkId}/${resource}&version=${networkId === 'STAR' ? starManifest.version : manifest.version}`);
    report.readings.push({ kind, networkId, milliseconds: Math.round(performance.now() - start), status: 200, items: result.items?.length ?? null });
  } catch (error) { report.readings.push({ kind, networkId, milliseconds: Math.round(performance.now() - start), status: error.status ?? 500, code: error.code ?? 'probe_failed' }); }
}
try {
  const disk = await statfs(values.isolated); report.freeBytesBefore = disk.bavail * disk.bsize;
  await publicRead('before_cold');
  let during;
  const timer = setTimeout(() => { during = publicRead('during_cold'); }, 3000);
  let coldPending = true;
  const cold = query(values.hardlinks ? 'cold_hash_link_sql' : 'cold_copy_hash_sql', 'routes?limit=1')
    .finally(() => { coldPending = false; });
  if (starStore) {
    await new Promise(resolve => setTimeout(resolve, 250));
    report.sameRuntimeSTAR = { cache: 'cold', IDFMPendingBefore: coldPending };
    await query('STAR_cold_during_IDFM_verification', 'routes?limit=1', 'STAR');
    report.sameRuntimeSTAR.IDFMPendingAfter = coldPending;
  }
  await cold;
  clearTimeout(timer); await during;
  await query('warm_identical_response_cache', 'routes?limit=1');
  await query('warm_snapshot_different_sql', 'agencies?limit=1');
  await publicRead('after_cold');
  report.cache = runtime.cacheStats(); report.worker = executor.stats();
  if (values.hardlinks) {
    await runtime.close(); runtime = await openRuntime();
    await query('rematerialize_after_reader_eviction', 'routes?limit=1');
    await runtime.close(); runtime = await openRuntime();
    await query('second_rematerialization', 'agencies?limit=1');
    report.cacheAfterRematerialization = runtime.cacheStats();
  }
  const after = await statfs(values.isolated); report.freeBytesWithCache = after.bavail * after.bsize;
} finally {
  clearInterval(memory); await runtime.close(); await executor.close(); await store.close();
  await rm(cacheRoot, { recursive: true, force: true });
  const final = await statfs(values.isolated); report.freeBytesAfterCleanup = final.bavail * final.bsize;
  await writeFile(values.output, JSON.stringify(report, null, 2) + '\n', { mode: 0o600 });
}
console.log(JSON.stringify(report));

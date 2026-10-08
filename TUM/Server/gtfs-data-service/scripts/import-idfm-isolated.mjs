import { mkdir, readFile, realpath, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { parseArgs } from 'node:util';
import { createVpsWorker } from '../src/vps-worker.mjs';
import { createLocalStore } from '../src/local-store.mjs';
import { normalizedAgencyIds } from '../src/importer.mjs';
import { validateSourceURL } from '../src/source-security.mjs';
import { ensureDiskSpace } from '../src/vps-maintenance.mjs';
import { IDFM_VPS_IMPORT_LIMITS } from '../src/vps-import-limits.mjs';
import { safeImportErrorCode } from '../src/import-diagnostics.mjs';

/** A fresh private store with immutable versions only: no registry or current pointer. */
export async function importIdfmIsolated({ directory, config, signal,
  workerFactory = createVpsWorker, checkDisk = ensureDiskSpace,
  productionRoot = process.env.GTFS_DATA_ROOT ?? '/var/lib/busconnect-gtfs',
  onProgress = () => {}, onStage = () => {} } = {}) {
  if (typeof directory !== 'string' || !path.isAbsolute(directory) || config?.networkId !== 'IDFM') {
    throw new TypeError('A new absolute directory and an IDFM configuration are required');
  }
  config = { networkId: 'IDFM', sourceUrl: validateSourceURL(config.sourceUrl).href,
    agencyIds: normalizedAgencyIds(config.agencyIds ?? []) };
  signal?.throwIfAborted();
  const parent = await realpath(path.dirname(directory));
  directory = path.join(parent, path.basename(directory));
  const production = await realpath(productionRoot).catch(error => {
    if (error.code === 'ENOENT') return path.resolve(productionRoot);
    throw error;
  });
  if (directory === production || directory.startsWith(production + path.sep)
      || production.startsWith(directory + path.sep)) throw new Error('The isolated directory must be outside the production data root');
  const limits = IDFM_VPS_IMPORT_LIMITS;
  await checkDisk({ root: parent, minimumFreeBytes: 3 * limits.maxSnapshotBytes + 1024 ** 3 });
  // Refuse even an existing empty directory. Never reuse a serving store.
  await mkdir(directory, { mode: 0o700 });
  let store, worker;
  const startedAt = performance.now();
  const abort = () => { void worker?.close(); };
  try {
    signal?.throwIfAborted();
    store = await createLocalStore({ root: path.join(directory, 'store'), networkId: 'IDFM', maxSnapshotBytes: limits.maxSnapshotBytes });
    worker = workerFactory({ stagingRoot: path.join(directory, 'staging'), ...limits });
    signal?.addEventListener('abort', abort, { once: true });
    signal?.throwIfAborted();
    const manifest = await worker({ store, config, current: null,
      assertLease: async () => { signal?.throwIfAborted(); }, onProgress, onStage });
    signal?.throwIfAborted();
    const report = { schemaVersion: 1, mode: 'isolated', published: false,
      elapsedSeconds: Math.round((performance.now() - startedAt) / 100) / 10,
      networkId: manifest.networkId, version: manifest.version, generatedAt: manifest.generatedAt,
      counts: manifest.counts, timezone: manifest.timezone,
      ...(manifest.importPolicy ? { importPolicy: manifest.importPolicy, excludedServices: manifest.excludedServices } : {}),
      serviceStart: manifest.serviceStart, serviceEnd: manifest.serviceEnd, snapshot: manifest.snapshot };
    await writeFile(path.join(directory, 'report.json'), JSON.stringify(report, null, 2) + '\n', { flag: 'wx', mode: 0o600 });
    return report;
  } finally {
    signal?.removeEventListener('abort', abort);
    await worker?.close();
    await store?.close();
  }
}

async function main() {
  const { values } = parseArgs({ options: { config: { type: 'string' }, output: { type: 'string' }, help: { type: 'boolean' } } });
  if (values.help) {
    console.log('node scripts/import-idfm-isolated.mjs --config /absolute/idfm.json --output /absolute/NEW-isolated-directory');
    return;
  }
  if (!values.config || !values.output) throw new Error('Config and new output directory required');
  const stop = new AbortController();
  const abort = () => stop.abort();
  process.once('SIGTERM', abort); process.once('SIGINT', abort);
  try {
    const report = await importIdfmIsolated({ directory: values.output,
      config: JSON.parse(await readFile(values.config, 'utf8')), signal: stop.signal,
      onProgress: value => console.log(JSON.stringify({ event: 'isolated_import_progress', ...value })),
      onStage: stage => console.log(JSON.stringify({ event: 'isolated_import_stage', stage })) });
    console.log(JSON.stringify(report));
  } finally { process.off('SIGTERM', abort); process.off('SIGINT', abort); }
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  await main().catch(error => {
    const codes = new Set(['snapshot_too_large', 'ENOSPC', 'EACCES', 'ENOENT', 'EEXIST',
      'ETIMEDOUT', 'ECONNRESET', 'ERR_SQLITE_ERROR', 'SQLITE_FULL', 'import_failed',
      'worker_interrupted', 'worker_start_failed', 'invalid_worker_result']);
    const code = error?.name === 'AbortError' ? 'aborted' : codes.has(error?.code) ? error.code : safeImportErrorCode(error);
    console.error(JSON.stringify({ event: 'isolated_import', outcome: 'failed', code }));
    process.exitCode = 1;
  });
}

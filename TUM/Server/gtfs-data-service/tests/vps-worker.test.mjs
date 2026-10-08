import test from 'node:test';
import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { fork } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdtemp, mkdir, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { createVpsWorker } from '../src/vps-worker.mjs';
import { prepareVpsSnapshot } from '../src/vps-import-child.mjs';
import { snapshotVersion } from '../src/importer.mjs';
import { createVpsImportPolicy, IDFM_VPS_IMPORT_LIMITS } from '../src/vps-import-limits.mjs';
import { IMPORT_VALIDATION_CODES, safeImportErrorCode } from '../src/import-diagnostics.mjs';

const config = { networkId: 'TBM', sourceUrl: 'https://feeds.example/gtfs.zip', agencyIds: ['1'] };
const bytes = Buffer.from('prepared test snapshot');
function manifest() {
  const sourceSha256 = 'a'.repeat(64);
  return { schemaVersion: 1, networkId: config.networkId, sourceSha256,
    version: snapshotVersion({ ...config, sourceSha256 }), generatedAt: '2026-10-06T01:00:00.000Z',
    snapshot: { bytes: bytes.length, sha256: createHash('sha256').update(bytes).digest('hex') } };
}
async function fixture(t, workerOptions = {}) {
  const root = await mkdtemp(path.join(tmpdir(), 'vps-worker-test-'));
  const worker = createVpsWorker({ stagingRoot: path.join(root, 'staging'), ...workerOptions });
  t.after(async () => { await worker.close(); await rm(root, { recursive: true, force: true }); });
  const published = [], stages = [];
  return { root, worker, published, stages, options: { config, current: null, assertLease: async () => {},
    onStage: async stage => stages.push(stage),
    store: { readVersion: async () => null,
      putSnapshot: async (version, file, digest) => {
        published.push({ version, digest, bytes: await readFile(file) });
      },
      putVersion: async value => { published.push(value); return value; },
    },
  } };
}
function fakeChild(onStart, { ignoreTerm = false } = {}) {
  const child = new EventEmitter();
  child.connected = true;
  child.signals = [];
  child.send = (message, callback) => {
    callback?.();
    if (message.type === 'start') void onStart(child, message.options);
  };
  child.kill = signal => {
    child.signals.push(signal);
    if (signal !== 'SIGTERM' || !ignoreTerm) {
      child.connected = false;
      queueMicrotask(() => child.emit('close', null, signal));
    }
    return true;
  };
  child.finish = result => {
    child.emit('message', { type: 'result', result });
    child.connected = false;
    child.emit('close', 0, null);
  };
  return child;
}

test('child compilation stages a hard link, uses FILE temp storage and cannot publish state', async t => {
  const directory = await mkdtemp(path.join(tmpdir(), 'vps-child-test-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  const requests = [];
  const result = await prepareVpsSnapshot({ directory, current: null, config, maxSnapshotBytes: 1024 ** 3 }, {
    request: async (...args) => { requests.push(args); return null; },
    compiler: async options => {
      assert.equal(options.maxSnapshotBytes, 1024 ** 3);
      assert.equal(options.sqliteTempStore, 'FILE');
      assert.equal(options.tempRoot, directory);
      assert.equal(options.config, config);
      await options.assertLease();
      await options.onStage('import');
      await options.store.readVersion(manifest().version);
      const compiled = path.join(directory, 'compiler');
      await mkdir(compiled);
      const file = path.join(compiled, 'source.sqlite');
      await writeFile(file, bytes);
      await options.store.putSnapshot(manifest().version, file, manifest().snapshot.sha256);
      await rm(compiled, { recursive: true });
      return options.store.putVersion(manifest());
    },
  });
  assert.deepEqual(result, { manifest: manifest(), prepared: true });
  assert.deepEqual(await readFile(path.join(directory, 'prepared.sqlite')), bytes);
  assert.deepEqual(requests.map(item => item[0]), ['assertLease', 'stage', 'readVersion']);
});

test('the worker selects scoped limits before IPC and retains its bounded heap for IDFM', async t => {
  const starts = [], heaps = [];
  const policy = createVpsImportPolicy({ idfmImportProfile: 'large-v1' });
  const f = await fixture(t, { limitsForNetwork: policy.forNetwork, forkProcess: (_module, _args, options) => {
    heaps.push(options.execArgv);
    return fakeChild(async (child, start) => {
      starts.push(start);
      await writeFile(path.join(start.directory, 'prepared.sqlite'), bytes);
      child.finish({ manifest: { ...manifest(), networkId: start.config.networkId,
        version: snapshotVersion({ ...start.config, sourceSha256: manifest().sourceSha256 }) }, prepared: true });
    });
  } });
  await f.worker({ ...f.options, config: { ...config, networkId: 'IDFM' } });
  await f.worker(f.options);
  assert.equal(starts[0].maxSourceBytes, 256 * 1024 ** 2);
  assert.equal(starts[0].maxSnapshotBytes, 3 * 1024 ** 3);
  assert.equal(starts[0].maxUncompressedBytes, 3 * 1024 ** 3);
  assert.equal(starts[0].config.importPolicy, 'idfm-flex-windows-v1');
  assert.equal(starts[1].config.importPolicy, undefined);
  assert.equal(starts[1].maxSourceBytes, 64 * 1024 ** 2);
  assert.equal(starts[1].maxSnapshotBytes, 1024 ** 3);
  assert.ok(heaps.every(value => value[0] === '--max-old-space-size=512'));
  let compilerOptions;
  await prepareVpsSnapshot({ directory: f.root, config, ...IDFM_VPS_IMPORT_LIMITS }, {
    request: async () => null, compiler: async options => { compilerOptions = options; return manifest(); },
  });
  assert.equal(compilerOptions.maxSourceBytes, starts[0].maxSourceBytes);
  assert.equal(compilerOptions.maxUncompressedBytes, starts[0].maxUncompressedBytes);
  assert.equal(compilerOptions.downloadTimeoutMs, 300_000);
});

test('parent waits for child exit, validates the artifact and then publishes through its own store', async t => {
  let child, childOptions, exited = false;
  const f = await fixture(t, { forkProcess: (_module, _args, options) => {
    childOptions = options;
    child = fakeChild(async (instance, start) => {
      await writeFile(path.join(start.directory, 'prepared.sqlite'), bytes);
      instance.emit('message', { type: 'result', result: { manifest: manifest(), prepared: true } });
      assert.equal(f.published.length, 0);
      exited = true;
      instance.emit('close', 0, null);
    });
    return child;
  } });
  const result = await f.worker(f.options);
  assert.equal(exited, true);
  assert.deepEqual(result, manifest());
  assert.deepEqual(f.published[0].bytes, bytes);
  assert.deepEqual(f.published[1], manifest());
  assert.deepEqual(f.stages, ['upload']);
  assert.deepEqual(childOptions.execArgv, ['--max-old-space-size=512']);
  assert.deepEqual(Object.keys(childOptions.env).sort(), ['LANG', 'PATH', 'TMPDIR', 'TZ']);
  assert.deepEqual(await readdir(path.join(f.root, 'staging')), []);
});

test('a timeout kills an unresponsive child and never publishes or leaves staging behind', async t => {
  let child;
  const f = await fixture(t, { timeoutMs: 40, killGraceMs: 10, forkProcess: () => {
    child = fakeChild(() => {}, { ignoreTerm: true }); return child;
  } });
  // A fake process does not keep the event loop alive like an actual child.
  const keepAlive = setInterval(() => {}, 20);
  try { await assert.rejects(f.worker(f.options), { code: 'ETIMEDOUT' }); }
  finally { clearInterval(keepAlive); }
  assert.deepEqual(child.signals, ['SIGTERM', 'SIGKILL']);
  assert.deepEqual(f.published, []);
  assert.deepEqual(await readdir(path.join(f.root, 'staging')), []);
});

test('periodic lease loss cancels the child even while synchronous import emits no IPC', async t => {
  let child, checks = 0;
  const lost = Object.assign(new Error('expired'), { code: 'lease_lost' });
  const f = await fixture(t, { leaseCheckIntervalMs: 10, forkProcess: () => {
    child = fakeChild(() => {}); return child;
  } });
  f.options.assertLease = async () => { if (++checks > 1) throw lost; };
  const keepAlive = setInterval(() => {}, 20);
  try { await assert.rejects(f.worker(f.options), error => error === lost); }
  finally { clearInterval(keepAlive); }
  assert.deepEqual(child.signals, ['SIGTERM']);
  assert.deepEqual(f.published, []);
});

test('shutdown stops work, enforces one importer and rejects new imports', async t => {
  let started;
  const start = new Promise(resolve => { started = resolve; });
  const f = await fixture(t, { forkProcess: () => fakeChild(() => started()) });
  const running = f.worker(f.options);
  const rejected = assert.rejects(running, { name: 'AbortError' });
  await start;
  await assert.rejects(f.worker(f.options), { code: 'import_running' });
  await f.worker.close();
  await rejected;
  await assert.rejects(f.worker(f.options), { name: 'AbortError' });
  assert.deepEqual(f.published, []);
  assert.deepEqual(await readdir(path.join(f.root, 'staging')), []);
});

test('lease loss after snapshot copy prevents metadata publication', async t => {
  let lost = false;
  const f = await fixture(t, { forkProcess: () => fakeChild(async (child, start) => {
    await writeFile(path.join(start.directory, 'prepared.sqlite'), bytes);
    child.finish({ manifest: manifest(), prepared: true });
  }) });
  f.options.assertLease = async () => { if (lost) throw Object.assign(new Error('expired'), { code: 'lease_lost' }); };
  f.options.store.putSnapshot = async () => { lost = true; f.published.push('snapshot'); };
  await assert.rejects(f.worker(f.options), { code: 'lease_lost' });
  assert.deepEqual(f.published, ['snapshot']);
});

test('unchanged versions are verified against the parent store without republishing', async t => {
  const f = await fixture(t, { forkProcess: () => fakeChild(child => child.finish({ manifest: manifest(), prepared: false })) });
  f.options.current = manifest();
  assert.deepEqual(await f.worker(f.options), manifest());
  assert.deepEqual(f.published, []);
  f.options.current = null;
  await assert.rejects(f.worker(f.options), { code: 'invalid_worker_result' });
});

test('wrong network/version or artifact size cannot be published', async t => {
  for (const bad of [value => ({ ...value, networkId: 'STAR' }),
    value => ({ ...value, version: 'b'.repeat(64) }),
    value => ({ ...value, snapshot: { ...value.snapshot, bytes: value.snapshot.bytes + 1 } })]) {
    const f = await fixture(t, { forkProcess: () => fakeChild(async (child, start) => {
      await writeFile(path.join(start.directory, 'prepared.sqlite'), bytes);
      child.finish({ manifest: bad(manifest()), prepared: true });
    }) });
    await assert.rejects(f.worker(f.options));
    assert.deepEqual(f.published, []);
  }
});

test('failed or prematurely terminated child cannot leak diagnostics or publish a staged artifact', async t => {
  for (const finish of [child => child.emit('message', { type: 'failed', code: 'https://secret.example/token' }),
    child => child.emit('close', 1, null)]) {
    const f = await fixture(t, { forkProcess: () => fakeChild(async (child, start) => {
      await writeFile(path.join(start.directory, 'prepared.sqlite'), bytes);
      finish(child);
    }) });
    await assert.rejects(f.worker(f.options), error => {
      assert.equal(`${error.code} ${error.message}`.includes('secret'), false);
      return ['import_failed', 'worker_interrupted'].includes(error.code);
    });
    assert.deepEqual(f.published, []);
    assert.deepEqual(await readdir(path.join(f.root, 'staging')), []);
  }
});

test('fixed validation diagnostics survive child/parent sanitizing but arbitrary codes never escape', async t => {
  for (const code of IMPORT_VALIDATION_CODES) assert.equal(safeImportErrorCode({ code, message: 'private raw data' }), code);
  for (const code of ['gtfs_reference_SECRET', 'gtfs_duplicate_https://private.example', null]) {
    assert.equal(safeImportErrorCode({ code }), 'import_failed');
  }
  const f = await fixture(t, { forkProcess: () => fakeChild(child => {
    child.emit('message', { type: 'failed', code: 'gtfs_reference_trips_service_id', message: 'must never escape' });
  }) });
  await assert.rejects(f.worker(f.options), error => {
    assert.equal(error.code, 'gtfs_reference_trips_service_id');
    assert.equal(error.message, 'GTFS preparation failed');
    return true;
  });
  assert.deepEqual(f.published, []);
});

test('lease checks and immutable-version lookups use acknowledged parent IPC', async t => {
  const requested = [];
  const f = await fixture(t, { forkProcess: () => {
    const child = fakeChild(instance => instance.emit('message', { type: 'request', id: 1, method: 'assertLease' }));
    const original = child.send;
    child.send = (message, callback) => {
      original(message, callback);
      if (message.type !== 'response') return;
      requested.push(message.id);
      if (message.id === 1) {
        child.emit('message', { type: 'request', id: 2, method: 'readVersion', value: manifest().version });
      } else child.finish({ manifest: message.value, prepared: false });
    };
    return child;
  } });
  let checks = 0, reads = 0;
  f.options.assertLease = async () => { checks++; };
  f.options.store.readVersion = async version => { assert.equal(version, manifest().version); reads++; return manifest(); };
  assert.deepEqual(await f.worker(f.options), manifest());
  assert.deepEqual(requested, [1, 2]);
  assert.ok(checks >= 4);
  assert.equal(reads, 2);
  assert.deepEqual(f.published, []);
});

test('an actual child keeps the public-source SSRF checks and cleans up a failed import', async t => {
  const f = await fixture(t);
  f.options.config = { ...config, sourceUrl: 'http://127.0.0.1/private-source.zip' };
  await assert.rejects(f.worker(f.options), { code: 'import_failed' });
  assert.deepEqual(f.published, []);
  assert.deepEqual(await readdir(path.join(f.root, 'staging')), []);
});

test('busy synchronous child work does not stop the parent event loop', async t => {
  const f = await fixture(t, { forkProcess: (_module, args, options) => fork(path.join(f.root, 'busy-child.mjs'), args, options) });
  await writeFile(path.join(f.root, 'busy-child.mjs'), `
    process.on('message', message => {
      if (message.type !== 'start') return;
      const until = Date.now() + 200;
      while (Date.now() < until) {}
      process.send({ type: 'result', result: { manifest: message.options.current, prepared: false } }, () => process.exit(0));
    });
  `);
  f.options.current = manifest();
  let ticks = 0;
  const timer = setInterval(() => { ticks++; }, 10);
  try { await f.worker(f.options); } finally { clearInterval(timer); }
  assert.ok(ticks >= 5, `Expected parent timer progress, got ${ticks}`);
  assert.deepEqual(f.published, []);
});

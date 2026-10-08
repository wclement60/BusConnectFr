import { link } from 'node:fs/promises';
import path from 'node:path';
import { pathToFileURL } from 'node:url';
import { compileCloudSnapshot } from './cloud-admin.mjs';
import { safeImportErrorCode } from './import-diagnostics.mjs';

/** Compile without access to persistent state. The parent owns publication. */
export async function prepareVpsSnapshot({ directory, current, config, maxSnapshotBytes, maxSourceBytes, maxUncompressedBytes, downloadTimeoutMs }, {
  request, onProgress = () => {}, compiler = compileCloudSnapshot,
}) {
  let prepared = false;
  const manifest = await compiler({ current, config, maxSnapshotBytes, maxSourceBytes, maxUncompressedBytes, downloadTimeoutMs,
    tempRoot: directory, sqliteTempStore: 'FILE',
    assertLease: () => request('assertLease'),
    onStage: stage => stage === 'upload' ? undefined : request('stage', stage),
    onProgress,
    store: {
      readVersion: version => request('readVersion', version),
      async putSnapshot(_version, file) {
        // The compiler removes its own directory in finally. A hard link keeps
        // the completed SQLite in the parent's staging directory without a
        // second full-size copy. Both paths live on the same filesystem.
        await link(file, path.join(directory, 'prepared.sqlite'));
        prepared = true;
      },
      putVersion: async value => value,
    },
  });
  return { manifest, prepared };
}

function startChild() {
  let started = false, sequence = 0, progressAt = -Infinity, progressStage = null;
  const pending = new Map();
  const send = message => new Promise((resolve, reject) => {
    if (!process.connected) return reject(new Error('Import parent disconnected'));
    process.send(message, error => error ? reject(error) : resolve());
  });
  const request = (method, value) => new Promise((resolve, reject) => {
    const id = ++sequence;
    pending.set(id, { resolve, reject });
    send({ type: 'request', id, method, value }).catch(error => { pending.delete(id); reject(error); });
  });
  async function onProgress(value) {
    const now = Date.now();
    if (value.stage === progressStage && now - progressAt < 1_000) return;
    progressAt = now; progressStage = value.stage;
    // Awaiting the send callback bounds the IPC transport queue. The parent
    // coalesces progress separately from lease and stage acknowledgements.
    await send({ type: 'progress', value });
  }
  // A crashed/restarted HTTP process must not leave a detached importer using
  // memory and disk or retaining a stale copy of the network configuration.
  process.on('disconnect', () => process.exit(1));
  process.on('message', message => {
    if (message?.type === 'response') {
      const promise = pending.get(message.id);
      if (promise) { pending.delete(message.id); promise.resolve(message.value); }
      return;
    }
    if (message?.type !== 'start' || started) return;
    started = true;
    void (async () => {
      try {
        const result = await prepareVpsSnapshot(message.options, { request, onProgress });
        await send({ type: 'result', result });
        process.exit(0);
      } catch (error) {
        // Never send exception text, stack, source URL or a serialized SDK
        // response over IPC. The parent allowlists diagnostic error codes.
        await send({ type: 'failed', code: safeImportErrorCode(error) }).catch(() => {});
        process.exit(1);
      }
    })();
  });
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href && process.send) startChild();

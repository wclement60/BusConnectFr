import { createHash } from 'node:crypto';
import { constants } from 'node:fs';
import { link, lstat, open, realpath, unlink } from 'node:fs/promises';
import path from 'node:path';

const noFollow = constants.O_NOFOLLOW ?? 0;
const readerDirectory = /^gtfs-read-\d+-[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/;
const contentFields = ['dev', 'ino', 'size', 'mtimeNs'];
const sameInode = (a, b) => a && b && a.dev === b.dev && a.ino === b.ino;
const sameContent = (a, b) => a && b && contentFields.every(key => a[key] === b[key]);
const sameProof = (a, b) => sameContent(a, b) && a.ctimeNs === b.ctimeNs;
const integrity = () => new Error('Local snapshot integrity failure');

// Only private, immutable local snapshots can use this adapter. The digest
// proof belongs to a particular inode, never just to a version or pathname.
export async function createSnapshotMaterializer({ cacheRoot, sourceRoot, linkFile = link } = {}) {
  if (typeof cacheRoot !== 'string' || !path.isAbsolute(cacheRoot)) throw new Error('Absolute snapshot cache root required');
  if (typeof sourceRoot !== 'string' || !path.isAbsolute(sourceRoot)) throw new Error('Absolute snapshot source root required');
  const rootInfo = await lstat(cacheRoot);
  if (!rootInfo.isDirectory() || rootInfo.isSymbolicLink() || await realpath(cacheRoot) !== cacheRoot) {
    throw new Error('Invalid snapshot cache root');
  }
  const proofs = new Map();
  const shutdown = new AbortController();
  const effectiveSignal = signal => signal ? AbortSignal.any([signal, shutdown.signal]) : shutdown.signal;
  let hashChecks = 0;
  const queues = new Map(), preparations = new Map();
  let hashQueue = Promise.resolve();
  const enqueue = (source, work) => {
    const previous = queues.get(source) ?? Promise.resolve();
    const pending = previous.then(work, work);
    const tail = pending.catch(() => {}).finally(() => {
      if (queues.get(source) === tail) queues.delete(source);
    });
    queues.set(source, tail);
    return pending;
  };
  function remember(source, sha256, bytes, info) {
    proofs.delete(source);
    proofs.set(source, { sha256, bytes, info });
    while (proofs.size > 8) proofs.delete(proofs.keys().next().value);
  }
  async function targetDirectory(target, version) {
    const parts = path.relative(cacheRoot, target).split(path.sep);
    if (parts.length !== 3 || !readerDirectory.test(parts[0]) || parts[1] !== 'versions'
        || parts[2] !== `${version}.sqlite` || path.resolve(target) !== target) {
      throw new Error('Invalid snapshot cache target');
    }
    let directory = cacheRoot;
    for (const part of ['', ...parts.slice(0, -1)]) {
      directory = path.join(directory, part);
      const info = await lstat(directory);
      if (!info.isDirectory() || info.isSymbolicLink()) throw new Error('Invalid snapshot cache directory');
    }
    return directory;
  }
  async function checkedOpen(file, bytes) {
    const handle = await open(file, constants.O_RDONLY | noFollow);
    try {
      const info = await handle.stat({ bigint: true });
      if (!info.isFile() || info.size !== BigInt(bytes)) throw integrity();
      return { handle, info };
    } catch (error) { await handle.close(); throw error; }
  }
  async function checkSourceParents(source) {
    const relative = path.relative(sourceRoot, source);
    if (path.isAbsolute(relative) || relative.split(path.sep).some(part => !part || part === '..' || part === '.')) {
      throw new Error('Invalid local snapshot source');
    }
    let current = sourceRoot;
    for (const part of ['', ...relative.split(path.sep).slice(0, -1)]) {
      current = path.join(current, part);
      const info = await lstat(current);
      if (!info.isDirectory() || info.isSymbolicLink()) throw new Error('Invalid local snapshot directory');
    }
  }
  async function verified(source, handle, info, sha256, bytes, signal) {
    signal?.throwIfAborted();
    const previous = proofs.get(source);
    if (previous?.sha256 === sha256 && previous.bytes === bytes && sameProof(previous.info, info)) return info;
    const performHash = async () => {
      signal?.throwIfAborted();
      proofs.delete(source);
      hashChecks++;
      const hash = createHash('sha256');
      let received = 0;
      for await (const chunk of handle.createReadStream({ autoClose: false, start: 0, signal })) {
        signal?.throwIfAborted();
        received += chunk.length;
        if (received > bytes) throw integrity();
        hash.update(chunk);
      }
      const after = await handle.stat({ bigint: true });
      if (received !== bytes || hash.digest('hex') !== sha256 || !sameProof(info, after)) throw integrity();
      remember(source, sha256, bytes, after);
      return after;
    };
    // One bounded stream at a time, outside the runtime's SQL queue. A cold
    // version must not lock validation/link operations on another warm inode.
    const pending = hashQueue.then(performHash, performHash);
    hashQueue = pending.catch(() => {});
    return pending;
  }
  function prepare(source, manifest, { signal } = {}) {
    signal = effectiveSignal(signal);
    if (signal.aborted) return Promise.reject(signal.reason);
    const key = `${source}:${manifest.snapshot.sha256}:${manifest.snapshot.bytes}`;
    if (preparations.has(key)) return preparations.get(key);
    if (preparations.size >= 8) return Promise.reject(new Error('Local snapshot preparation limit'));
    const pending = enqueue(source, async () => {
      signal?.throwIfAborted();
      await checkSourceParents(source);
      const { bytes, sha256 } = manifest.snapshot;
      const { handle, info } = await checkedOpen(source, bytes);
      try { await verified(source, handle, info, sha256, bytes, signal); }
      finally { await handle.close(); }
    }).finally(() => preparations.delete(key));
    preparations.set(key, pending);
    return pending;
  }
  async function materialize(source, manifest, target, { signal } = {}) {
    signal = effectiveSignal(signal);
    return enqueue(source, async () => {
      signal?.throwIfAborted();
      const directory = await targetDirectory(target, manifest.version);
      await checkSourceParents(source);
      const { bytes, sha256 } = manifest.snapshot;
      const { handle, info } = await checkedOpen(source, bytes);
      let linked = false;
      let linkedInfo;
      try {
        // Cross-device stores retain the existing verified streaming copy. Do
        // not spend a full digest pass before discovering that limitation.
        if ((await lstat(directory, { bigint: true })).dev !== info.dev) return null;
        const before = await verified(source, handle, info, sha256, bytes, signal);
        signal?.throwIfAborted();
        try { await linkFile(source, target); linked = true; }
        catch (error) {
          if (['EXDEV', 'ENOTSUP', 'EOPNOTSUPP'].includes(error.code)) return null;
          throw error;
        }
        const final = await checkedOpen(target, bytes);
        try {
          const after = await handle.stat({ bigint: true });
          if (!sameContent(before, after) || after.nlink !== before.nlink + 1n
              || !sameProof(after, final.info)) throw integrity();
          linkedInfo = after;
          remember(source, sha256, bytes, after);
        } finally { await final.handle.close(); }
        signal?.throwIfAborted();
      } catch (error) {
        proofs.delete(source);
        if (linked) await unlink(target).catch(() => {});
        throw error;
      } finally { await handle.close(); }
      let released = false;
      return {
        linked: true,
        // Warm reuse still checks the underlying inode. An external change to
        // ctime (even with size/mtime restored) requires a fresh digest pass.
        validate: ({ signal: validationSignal } = {}) => enqueue(source, async () => {
          validationSignal = effectiveSignal(validationSignal);
          validationSignal.throwIfAborted();
          if (released) throw integrity();
          await targetDirectory(target, manifest.version);
          await checkSourceParents(source);
          const sourceFile = await checkedOpen(source, bytes);
          let targetFile;
          try {
            targetFile = await checkedOpen(target, bytes);
            if (!sameProof(sourceFile.info, targetFile.info) || !sameInode(linkedInfo, targetFile.info)) throw integrity();
            await verified(source, sourceFile.handle, sourceFile.info, sha256, bytes, validationSignal);
            const after = await sourceFile.handle.stat({ bigint: true });
            if (!sameProof(sourceFile.info, after)) throw integrity();
          } finally { await targetFile?.handle.close(); await sourceFile.handle.close(); }
        }),
        // Unlink before the reader removes its directory. Refresh ctime only
        // for this known link-count change; unknown changes discard the proof.
        release: () => enqueue(source, async () => {
          if (released) return;
          released = true;
          let file;
          try {
            await targetDirectory(target, manifest.version);
            const handle = await open(target, constants.O_RDONLY | noFollow);
            file = { handle };
            file.info = await handle.stat({ bigint: true });
            if (!sameInode(linkedInfo, file.info)) throw integrity();
            const proof = proofs.get(source);
            const trusted = proof?.sha256 === sha256 && proof.bytes === bytes && sameProof(proof.info, file.info);
            await unlink(target);
            const after = await file.handle.stat({ bigint: true });
            if (trusted && sameContent(file.info, after) && after.nlink === file.info.nlink - 1n) {
              remember(source, sha256, bytes, after);
            } else proofs.delete(source);
          } catch (error) {
            proofs.delete(source);
            if (error.code !== 'ENOENT') throw error;
          } finally { await file?.handle.close(); }
        }),
      };
    });
  }
  return { prepare, materialize, remember, async close() {
    shutdown.abort();
    await Promise.allSettled([...queues.values()]);
    proofs.clear();
  },
    stats: () => ({ hashChecks, proofs: proofs.size }) };
}

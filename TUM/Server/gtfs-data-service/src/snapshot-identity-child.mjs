import { createHash } from 'node:crypto';
import { constants } from 'node:fs';
import { open } from 'node:fs/promises';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { pathToFileURL } from 'node:url';
import { isDeepStrictEqual } from 'node:util';
import { NETWORK_PATTERN, validateCloudManifest } from './cloud-store.mjs';
import { snapshotVersion } from './importer.mjs';

const invalid = () => Object.assign(new Error('Invalid snapshot identity'), { code: 'snapshot_integrity' });

/** Mutate only a private copy. This process never opens a persistent store. */
export async function prepareSnapshotIdentity({ directory, current, targetNetworkId, maxSnapshotBytes }) {
  validateCloudManifest(current, current?.networkId, maxSnapshotBytes);
  if (current.importPolicy) throw invalid();
  if (!path.isAbsolute(directory) || !NETWORK_PATTERN.test(targetNetworkId ?? '')
      || current.networkId === targetNetworkId) throw invalid();
  const file = path.join(directory, 'snapshot.sqlite');
  const handle = await open(file, constants.O_RDWR | (constants.O_NOFOLLOW ?? 0));
  let db;
  try {
    const info = await handle.stat();
    if (!info.isFile() || info.size !== current.snapshot.bytes || info.size > maxSnapshotBytes) throw invalid();
    const hash = createHash('sha256');
    for await (const chunk of handle.createReadStream({ autoClose: false })) hash.update(chunk);
    if (hash.digest('hex') !== current.snapshot.sha256) throw invalid();
    db = new DatabaseSync(file);
    db.exec('PRAGMA trusted_schema=OFF; PRAGMA temp_store=FILE; PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL;');
    const { snapshot: _snapshot, ...expected } = current;
    const inside = JSON.parse(db.prepare("SELECT value FROM metadata WHERE key='manifest'").get()?.value ?? 'null');
    if (!isDeepStrictEqual(inside, expected)
        || db.prepare("SELECT 1 FROM sqlite_schema WHERE type='trigger' AND tbl_name='metadata' LIMIT 1").get()) throw invalid();
    const version = snapshotVersion({ networkId: targetNetworkId, sourceSha256: current.sourceSha256, agencyIds: current.agencyIds });
    const manifest = { ...expected, networkId: targetNetworkId, version };
    const pageSize = db.prepare('PRAGMA page_size').get().page_size;
    if (Math.floor(maxSnapshotBytes / pageSize) < 1) throw invalid();
    db.exec(`PRAGMA max_page_count=${Math.floor(maxSnapshotBytes / pageSize)}`);
    db.exec('BEGIN IMMEDIATE');
    try {
      const updated = db.prepare("UPDATE metadata SET value=? WHERE key='manifest'").run(JSON.stringify(manifest));
      if (updated.changes !== 1) throw invalid();
      db.exec('COMMIT');
    } catch (error) { db.exec('ROLLBACK'); throw error; }
    const checks = db.prepare('PRAGMA quick_check').all();
    if (checks.length !== 1 || checks[0].quick_check !== 'ok') throw invalid();
    db.close(); db = null;
    await handle.sync();
    const bytes = (await handle.stat()).size;
    if (bytes > maxSnapshotBytes) throw Object.assign(new Error('Snapshot exceeds limit'), { code: 'snapshot_too_large' });
    const digest = createHash('sha256');
    for await (const chunk of handle.createReadStream({ start: 0, autoClose: false })) digest.update(chunk);
    return { ...manifest, snapshot: { bytes, sha256: digest.digest('hex') } };
  } finally { db?.close(); await handle.close(); }
}

function startChild() {
  let started = false;
  process.on('disconnect', () => process.exit(1));
  const send = message => new Promise((resolve, reject) => {
    if (!process.connected) return reject(new Error('Parent disconnected'));
    process.send(message, error => error ? reject(error) : resolve());
  });
  process.on('message', message => {
    if (started || message?.type !== 'start') return;
    started = true;
    void (async () => {
      try {
        const manifest = await prepareSnapshotIdentity(message.options);
        await send({ type: 'result', manifest });
        process.exit(0);
      } catch (error) {
        await send({ type: 'failed', code: typeof error?.code === 'string' ? error.code : null }).catch(() => {});
        process.exit(1);
      }
    })();
  });
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href && process.send) startChild();

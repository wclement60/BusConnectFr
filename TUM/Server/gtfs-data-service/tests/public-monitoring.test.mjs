import test from 'node:test';
import assert from 'node:assert/strict';
import { createPublicMonitoring } from '../src/public-monitoring.mjs';
import { configFingerprint } from '../src/network-registry.mjs';

const NOW = Date.parse('2026-10-06T15:00:00.000Z');
const SOURCE = 'https://example.org/private-feed.zip?token=never-public';
const config = (networkId = 'STAR', extra = {}) => ({ networkId, name: networkId, enabled: true,
  everEnabled: true, sourceUrl: SOURCE, agencyIds: [], ...extra });
const manifest = (networkId = 'STAR', extra = {}) => ({ schemaVersion: 1, networkId,
  version: 'a'.repeat(64), sourceSha256: 'b'.repeat(64), sourceUrl: SOURCE, agencyIds: [],
  snapshot: { bytes: 2048, sha256: 'c'.repeat(64) }, generatedAt: '2026-10-01T10:00:00.000Z',
  timezone: 'Europe/Paris', serviceStart: '20261001', serviceEnd: '20261031',
  counts: { routes: 4, stops: 50, trips: 300, stop_times: 5000, calendar: 5 }, ...extra });
const job = (status = 'succeeded', extra = {}) => ({ id: 'private-job-id', status, trigger: 'manual',
  createdAt: '2026-10-06T13:00:00.000Z', startedAt: '2026-10-06T13:00:01.000Z',
  completedAt: '2026-10-06T13:00:20.000Z', version: 'a'.repeat(64), ...extra });
const state = (cfg = config(), extra = {}) => ({ schemaVersion: 1, networkId: cfg.networkId,
  current: manifest(cfg.networkId), importConfigFingerprint: configFingerprint(cfg), lease: null,
  jobs: [job()], schedule: { enabled: true, intervalMinutes: 360, nextRunAt: '2026-10-06T19:00:00.000Z' }, ...extra });
function fixture({ configs = [config()], states, aliases = [], getLogoUrl, registryGate } = {}) {
  states ??= Object.fromEntries(configs.map(cfg => [cfg.networkId, state(cfg)]));
  let time = NOW, registryReads = 0, metadataReads = 0, fail = false;
  const rootStore = { async readJSON(key) {
    metadataReads++;
    assert.match(key, /^[A-Za-z0-9_-]+\/admin\/state\.json$/);
    const value = states[key.split('/')[0]];
    if (value instanceof Error) throw value;
    return value ? { value: structuredClone(value), etag: 'private-etag' } : null;
  }, getSnapshot() { throw new Error('Snapshot reads forbidden'); }, writeJSON() { throw new Error('Writes forbidden'); } };
  const monitor = createPublicMonitoring({ rootStore, getLogoUrl, now: () => time, readRegistry: async () => {
    registryReads++;
    await registryGate;
    if (fail) throw new Error('private-db-password');
    return { value: { schemaVersion: 1, networks: configs, aliases }, etag: 'private-registry-etag' };
  } });
  return { monitor, states, stats: () => ({ registryReads, metadataReads }),
    setTime(value) { time = value; }, setFail(value) { fail = value; } };
}

test('monitoring projects configured networks and safe local logos using metadata only', async () => {
  const configs = [config(), config('tbm', { enabled: false }), config('future', { enabled: false, everEnabled: false })];
  const states = { STAR: state(config()), tbm: state(configs[1]), future: null };
  const logo = `/status/logos/${'d'.repeat(64)}.svg`;
  const { monitor } = fixture({ configs, states, aliases: [{ networkId: 'TBM', canonicalNetworkId: 'tbm', reassignedAt: '2026-10-06T14:00:00.000Z' }],
    getLogoUrl: id => id === 'STAR' ? logo : 'https://private.example/logo.svg' });
  const result = await monitor.read();
  assert.equal(result.statusCode, 200);
  assert.equal(result.body.status, 'operational');
  assert.deepEqual(result.body.networks.map(row => row.networkId), ['STAR', 'tbm', 'future']);
  const [star, tbm, future] = result.body.networks;
  assert.equal(star.logoUrl, logo);
  assert.equal(tbm.logoUrl, null);
  assert.equal(star.availability, 'available');
  assert.equal(tbm.availability, 'disabled');
  assert.equal(future.availability, 'pending');
  assert.equal(future.counts, null);
  assert.deepEqual(star.counts, { routes: 4, stops: 50, trips: 300, stop_times: 5000 });
  assert.equal(star.serviceStart, '2026-10-01');
  assert.equal(star.serviceEnd, '2026-10-31');
  assert.equal(star.coverage, 'current');
  assert.equal(star.lastCheckedAt, '2026-10-06T13:00:20.000Z');
  assert.equal(star.lastPublishedAt, '2026-10-01T10:00:00.000Z');
  assert.equal(star.lastCheckStatus, 'succeeded');
  assert.equal(star.import, null);
  const serialized = JSON.stringify(result);
  for (const forbidden of ['private', 'sourceUrl', 'snapshot', 'version', 'job-id', 'agencyIds', 'importConfigFingerprint', 'calendar']) {
    assert.ok(!serialized.includes(forbidden), forbidden);
  }
});

test('unchanged-source success updates checking time without changing publication date', async () => {
  const f = fixture();
  f.states.STAR.jobs.unshift(job('succeeded', { unchanged: true, createdAt: '2026-10-06T14:00:00.000Z',
    startedAt: '2026-10-06T14:00:01.000Z', completedAt: '2026-10-06T14:00:02.000Z' }));
  const row = (await f.monitor.read()).body.networks[0];
  assert.equal(row.lastCheckedAt, '2026-10-06T14:00:02.000Z');
  assert.equal(row.lastAttemptAt, '2026-10-06T14:00:01.000Z');
  assert.equal(row.lastPublishedAt, '2026-10-01T10:00:00.000Z');
});

test('failed latest check preserves current availability while exposing only safe failure state', async () => {
  const f = fixture();
  f.states.STAR.jobs.unshift(job('failed', { createdAt: '2026-10-06T14:00:00.000Z',
    startedAt: '2026-10-06T14:00:01.000Z', completedAt: '2026-10-06T14:00:10.000Z',
    error: 'https://private-source?password=secret', progress: { stage: 'upload', private: 'secret' } }));
  const result = await f.monitor.read();
  const row = result.body.networks[0];
  assert.equal(result.body.status, 'degraded');
  assert.equal(row.availability, 'available');
  assert.equal(row.lastCheckStatus, 'failed');
  assert.equal(row.lastCheckedAt, '2026-10-06T13:00:20.000Z');
  assert.equal(row.lastAttemptAt, '2026-10-06T14:00:01.000Z');
  assert.deepEqual(row.import, { status: 'failed', stage: null, percent: null });
  assert.ok(!JSON.stringify(result).includes('secret'));
});

test('progress is a bounded per-stage measurement and an expired lease cannot appear running', async () => {
  for (const [stage, completedBytes, totalBytes, percent] of [
    ['download', 40, 100, 40], ['import', 50, 100, 50], ['import', 101, 100, null],
    ['download', 1, 0, null], ['validate', 100, 100, null], ['private-source', 1, 2, null],
  ]) {
    const f = fixture();
    f.states.STAR.jobs.unshift(job('running', { id: 'live', createdAt: '2026-10-06T14:59:00.000Z',
      startedAt: '2026-10-06T14:59:00.000Z', completedAt: null,
      progress: { stage, completedBytes, totalBytes, updatedAt: '2026-10-06T14:59:20.000Z', table: 'private-table' } }));
    f.states.STAR.lease = { jobId: 'live', expiresAt: '2026-10-06T15:14:00.000Z' };
    const first = await f.monitor.read();
    assert.equal(first.body.status, 'updating');
    assert.deepEqual(first.body.networks[0].import, { status: 'running', stage: stage === 'private-source' ? null : stage, percent });
    f.setTime(NOW + 15 * 60_000);
    const expired = (await f.monitor.read()).body.networks[0];
    assert.deepEqual(expired.import, { status: 'failed', stage: null, percent: null });
    assert.equal(expired.lastCheckStatus, 'failed');
  }
});

test('coverage uses network timezone, validates calendar dates and includes both service bounds', async () => {
  const f = fixture();
  Object.assign(f.states.STAR.current, { serviceStart: '20261007', serviceEnd: '20261007' });
  assert.equal((await f.monitor.read()).body.networks[0].coverage, 'upcoming');
  f.setTime(Date.parse('2026-10-06T22:00:00.000Z'));
  assert.equal((await f.monitor.read()).body.networks[0].coverage, 'current');
  f.setTime(Date.parse('2026-10-07T22:00:00.000Z'));
  assert.equal((await f.monitor.read()).body.networks[0].coverage, 'expired');
  f.states.STAR.current.serviceStart = '20260230';
  f.setTime(NOW + 48 * 3600_000);
  const invalid = (await f.monitor.read()).body.networks[0];
  assert.equal(invalid.coverage, 'unknown');
  assert.equal(invalid.serviceStart, null);
  f.states.STAR.current.timezone = 'private/non-timezone';
  f.setTime(NOW + 49 * 3600_000);
  assert.equal((await f.monitor.read()).body.networks[0].timezone, null);
});

test('identity correction ignores the synthetic job and uses actual archived checks', async () => {
  const correctedAt = '2026-10-06T14:14:00.000Z';
  const target = config('tbm');
  const states = {
    tbm: state(target, { reassignedFrom: { networkId: 'TBM', version: 'a'.repeat(64), at: correctedAt },
      jobs: [job('succeeded', { previousVersion: null, createdAt: correctedAt, startedAt: correctedAt, completedAt: correctedAt })] }),
    TBM: state(config('TBM')),
  };
  const f = fixture({ configs: [target], states,
    aliases: [{ networkId: 'TBM', canonicalNetworkId: 'tbm', reassignedAt: correctedAt }] });
  const row = (await f.monitor.read()).body.networks[0];
  assert.equal(row.lastCheckedAt, '2026-10-06T13:00:20.000Z');
  assert.equal(row.lastAttemptAt, '2026-10-06T13:00:01.000Z');
  assert.equal(row.lastPublishedAt, '2026-10-01T10:00:00.000Z');
  assert.deepEqual(f.stats(), { registryReads: 1, metadataReads: 2 });
  states.tbm.jobs.unshift(job('succeeded', { createdAt: '2026-10-06T14:50:00.000Z',
    startedAt: '2026-10-06T14:50:01.000Z', completedAt: '2026-10-06T14:50:10.000Z' }));
  f.setTime(NOW + 30_000);
  assert.equal((await f.monitor.read()).body.networks[0].lastCheckedAt, '2026-10-06T14:50:10.000Z');
});

test('30-second cache coalesces concurrent visitors and cannot be poisoned by callers', async () => {
  let release;
  const registryGate = new Promise(resolve => { release = resolve; });
  const f = fixture({ registryGate });
  const reading = Array.from({ length: 100 }, () => f.monitor.read());
  assert.deepEqual(f.stats(), { registryReads: 1, metadataReads: 0 });
  release();
  const responses = await Promise.all(reading);
  assert.deepEqual(f.stats(), { registryReads: 1, metadataReads: 1 });
  responses[0].body.networks[0].name = 'poison';
  assert.equal(responses[1].body.networks[0].name, 'STAR');
  f.setTime(NOW + 29_999);
  assert.equal((await f.monitor.read()).body.networks[0].name, 'STAR');
  assert.equal(f.stats().registryReads, 1);
  f.setTime(NOW + 30_000);
  await f.monitor.read();
  assert.equal(f.stats().registryReads, 2);
});

test('global metadata failures are sanitized and cached; individual bad networks do not hide healthy ones', async () => {
  const f = fixture({ configs: [config(), config('bad')] });
  f.states.bad = new Error('private-database-path');
  let result = await f.monitor.read();
  assert.equal(result.statusCode, 200);
  assert.equal(result.body.status, 'degraded');
  assert.equal(result.body.networks[0].availability, 'available');
  assert.equal(result.body.networks[1].availability, 'unavailable');
  f.setTime(NOW + 30_000); f.setFail(true);
  result = await f.monitor.read();
  assert.equal(result.statusCode, 503);
  assert.equal(result.body.status, 'unavailable');
  assert.deepEqual(result.body.networks, []);
  assert.ok(!JSON.stringify(result).includes('private'));
  await f.monitor.read();
  assert.equal(f.stats().registryReads, 2);
  f.setTime(NOW + 60_000); f.setFail(false);
  assert.equal((await f.monitor.read()).statusCode, 200);
});

test('mismatched or invalid publication is never advertised as available', async () => {
  for (const mutation of [s => { s.importConfigFingerprint = 'mismatched'; }, s => { s.current.snapshot.bytes = -1; },
    s => { s.current.networkId = 'OTHER'; }]) {
    const f = fixture(); mutation(f.states.STAR);
    const result = await f.monitor.read();
    assert.equal(result.body.status, 'unavailable');
    assert.equal(result.body.networks[0].availability, 'unavailable');
    assert.equal(result.body.networks[0].counts, null);
  }
});

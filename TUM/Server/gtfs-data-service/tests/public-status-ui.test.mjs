import test from 'node:test';
import assert from 'node:assert/strict';
import {
  createStatusRefresher, formatCount, formatDateTime, formatServiceDate,
  importProgress, matchesNetwork, networkState, safeLogoUrl, updateCadence, validateStatus,
} from '../public/status/status.js';

test('public counts and dates distinguish missing values and preserve service dates across timezones', () => {
  assert.equal(formatCount(null), '—');
  assert.equal(formatCount(-1), '—');
  assert.equal(formatCount(0), '0');
  assert.equal(formatCount(2976382).replace(/\s/g, ''), '2976382');
  assert.equal(formatDateTime('invalid'), 'Non renseignée');
  assert.equal(formatDateTime(null), 'Non renseignée');
  assert.equal(formatServiceDate('2026-02-30'), null);
  assert.equal(formatServiceDate('2026-10-06'), '06 oct. 2026');
  assert.match(formatDateTime('2026-10-06T15:40:00Z', { timeZone: 'Europe/Paris' }), /17:40/);
});

test('logos accept only same-origin hashed image assets supported by the server', () => {
  const safe = `/status/logos/${'a'.repeat(64)}.png`;
  assert.equal(safeLogoUrl(safe), safe);
  for (const extension of ['png', 'jpg', 'webp', 'gif', 'svg']) {
    const local = `/status/logos/${'b'.repeat(64)}.${extension}`;
    assert.equal(safeLogoUrl(local), local);
  }
  for (const value of ['https://evil.test/logo.png', '//evil.test/image.png', 'data:image/svg+xml,x', '/status/logos/../secret', `${safe}?token=private`, `${safe}#x`, `/status/logos/${'a'.repeat(64)}.html`, null]) {
    assert.equal(safeLogoUrl(value), null);
  }
});

test('network states retain availability distinctions, failed imports and active retries', () => {
  const available = { availability: 'available', coverage: 'current' };
  assert.equal(networkState(available).tone, 'good');
  assert.deepEqual(networkState({ ...available, import: { status: 'failed' } }), { label: 'Mise à jour échouée', tone: 'warning', attention: true });
  assert.equal(networkState({ availability: 'unavailable', import: { status: 'failed' } }).tone, 'bad');
  assert.equal(networkState({ ...available, lastCheckStatus: 'failed', import: { status: 'running' } }).tone, 'info');
  assert.equal(networkState({ ...available, coverage: 'expired' }).attention, true);
  assert.equal(networkState({ availability: 'pending' }).tone, 'neutral');
  assert.equal(networkState({ availability: 'disabled', lastCheckStatus: 'failed' }).tone, 'neutral');
});

test('filters support accented network names and exact display identities without mutating IDs', () => {
  const network = { networkId: 'tbm', name: 'Métropole Bordeaux', availability: 'available', coverage: 'current' };
  assert.equal(matchesNetwork(network, 'METROPOLE', 'all'), true);
  assert.equal(matchesNetwork(network, 'TBM', 'available'), true);
  assert.equal(matchesNetwork(network, 'STAR', 'all'), false);
  assert.equal(matchesNetwork(network, '', 'attention'), false);
  assert.equal(matchesNetwork({ ...network, lastCheckStatus: 'failed' }, '', 'attention'), true);
  assert.equal(network.networkId, 'tbm');
});

test('progress percentages describe one measurable stage only and scheduling is not fabricated', () => {
  assert.deepEqual(importProgress({ status: 'running', stage: 'import', percent: 42.7 }), { label: 'Import des horaires', percent: 43 });
  assert.equal(importProgress({ stage: 'upload', percent: 90 }).percent, null);
  assert.equal(importProgress({ stage: 'download', percent: null }).percent, null);
  assert.equal(importProgress({ stage: 'download', percent: 150 }).percent, 100);
  assert.equal(importProgress({ status: 'queued', percent: 5 }).percent, null);
  assert.equal(updateCadence({ automaticUpdates: true, intervalMinutes: 360 }), 'Vérification toutes les 6 h');
  assert.equal(updateCadence({ automaticUpdates: true, intervalMinutes: null }), 'Mises à jour automatiques');
  assert.equal(updateCadence({ automaticUpdates: false, intervalMinutes: 360 }), 'Mises à jour automatiques désactivées');
});

test('invalid status cannot replace a previously displayed successful response', () => {
  const status = { schemaVersion: 1, generatedAt: '2026-10-06T15:40:00Z', status: 'operational', networks: [{ networkId: 'STAR', name: 'STAR', counts: null }] };
  assert.equal(validateStatus(status), status);
  for (const value of [null, {}, { ...status, schemaVersion: 2 }, { ...status, generatedAt: null }, { ...status, networks: [null] }, { ...status, status: 'fine' }]) assert.throws(() => validateStatus(value));
});

function refreshFixture(overrides = {}) {
  let now = 1000, visible = true, nextId = 0;
  const timers = new Map(), requests = [], successes = [], errors = [], busy = [];
  const refresher = createStatusRefresher({
    read(signal) {
      return new Promise((resolve, reject) => {
        requests.push({ signal, resolve, reject });
        signal.addEventListener('abort', () => reject(new Error('aborted')), { once: true });
      });
    },
    onData: value => successes.push(value), onError: error => errors.push(error), onBusy: value => busy.push(value),
    isVisible: () => visible, now: () => now,
    setTimer(callback, delay) { const id = ++nextId; timers.set(id, { callback, at: now + delay }); return id; },
    clearTimer(id) { timers.delete(id); }, ...overrides,
  });
  return { refresher, requests, successes, errors, busy, timers,
    async flush() { for (let index = 0; index < 8; index++) await Promise.resolve(); },
    async hide() { visible = false; refresher.visibilityChanged(); await this.flush(); },
    async show() { visible = true; refresher.visibilityChanged(); await this.flush(); },
    async advance(ms) {
      now += ms;
      const expired = [...timers].filter(([, timer]) => timer.at <= now);
      for (const [id, timer] of expired) if (timers.delete(id)) timer.callback();
      await this.flush();
    },
  };
}

test('refresh coalesces clicks, polls after 60 seconds, and leaves no background timer', async () => {
  const f = refreshFixture();
  f.refresher.start();
  await f.flush();
  f.refresher.refresh(true);
  f.refresher.refresh(true);
  await f.flush();
  assert.equal(f.requests.length, 1);
  f.requests[0].resolve({ ok: 1 });
  await f.flush();
  await f.advance(59_999);
  assert.equal(f.requests.length, 1);
  await f.advance(1);
  assert.equal(f.requests.length, 2);
  await f.hide();
  assert.equal(f.requests[1].signal.aborted, true);
  assert.equal(f.errors.length, 0);
  assert.equal(f.timers.size, 0);
  await f.advance(300_000);
  assert.equal(f.requests.length, 2);
  await f.show();
  assert.equal(f.requests.length, 3);
  f.refresher.stop();
  await f.flush();
  assert.equal(f.timers.size, 0);
});

test('quick visibility changes do not produce overlapping requests or a request storm', async () => {
  const f = refreshFixture();
  f.refresher.start();
  await f.flush();
  f.requests[0].resolve({ ok: 1 });
  await f.flush();
  for (let index = 0; index < 10; index++) { await f.hide(); await f.show(); }
  assert.equal(f.requests.length, 1);
  assert.equal(f.timers.size, 1);
  f.refresher.stop();
  assert.equal(f.timers.size, 0);
});

test('requests time out once and retain the last success until a later refresh', async () => {
  const f = refreshFixture();
  f.refresher.start();
  await f.flush();
  f.requests[0].resolve({ ok: 1 });
  await f.flush();
  f.refresher.refresh(true);
  await f.flush();
  await f.advance(12_000);
  assert.equal(f.requests[1].signal.aborted, true);
  assert.equal(f.errors.length, 1);
  assert.deepEqual(f.successes, [{ ok: 1 }]);
  assert.equal(f.busy.at(-1), false);
  assert.equal(f.timers.size, 1);
  f.refresher.stop();
});

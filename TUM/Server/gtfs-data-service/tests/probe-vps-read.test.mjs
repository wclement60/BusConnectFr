import test from 'node:test';
import assert from 'node:assert/strict';
import { setTimeout as sleep } from 'node:timers/promises';
import { probeVpsReads } from '../scripts/probe-vps-read.mjs';

const VERSION = 'a'.repeat(64);
function fakeApi({ changeReference = false, failMeasured = false } = {}) {
  let active = 0, maxActive = 0, calls = 0;
  const paths = [];
  return {
    paths, stats: () => ({ calls, maxActive }),
    async fetchImpl(raw, options) {
      calls++; active++; maxActive = Math.max(active, maxActive);
      paths.push(raw);
      assert.equal(options.method, 'GET');
      const url = new URL(raw);
      assert.ok(url.pathname.startsWith('/v1/'));
      assert.ok(!url.pathname.includes('/admin/'));
      await sleep(1);
      active--;
      if (failMeasured && calls > 10 && calls % 5 === 0) return Response.json({ error: 'unavailable' }, { status: 503 });
      const common = { networkId: 'STAR', version: VERSION, generatedAt: '2026-10-06T01:00:00Z' };
      const resource = url.pathname.split('/').at(-1);
      if (resource === 'networks') return Response.json({ networks: [{ ...common, serviceStart: '20261001', serviceEnd: '20261031', timezone: 'Europe/Paris' }] });
      assert.equal(url.searchParams.get('version'), VERSION);
      if (resource === 'routes') return Response.json({ ...common, items: [{ route_id: 'C1/raw-id', route_short_name: 'C1' }], hasMore: false });
      if (resource === 'trips') return Response.json({ ...common, items: [
        { trip_id: 'trip/0', direction_id: 0, first_departure_seconds: 28800 },
        { trip_id: 'trip/1', direction_id: 1, first_departure_seconds: 32400 },
      ] });
      if (resource === 'trip') return Response.json({ ...common, trip: { trip_id: url.searchParams.get('trip_id') },
        stopTimes: [{ stop_id: 'stop/A', departure_seconds: 28800, stop_sequence: 0, pickup_type: 0 },
          { stop_id: 'stop/B', departure_seconds: 30000, stop_sequence: 1, drop_off_type: 0 }] });
      if (resource === 'stop-routes') return Response.json({ ...common,
        items: [{ route_id: changeReference && url.hostname === 'reference.test' ? 'DIFFERENT' : 'C1/raw-id' }] });
      if (resource === 'itineraries') return Response.json({ ...common, items: [{ segments: [{ trip_id: 'trip/0' }] }] });
      throw new Error('Unexpected probe route');
    },
  };
}

test('probe issues exactly 200 measured GET reads with bounded concurrency and identical pinned responses', async () => {
  const api = fakeApi();
  const result = await probeVpsReads({ base: 'https://vps.test', count: 200, concurrency: 20,
    now: Date.parse('2026-10-06T12:00:00Z'), fetchImpl: api.fetchImpl });
  assert.equal(result.requests, 200);
  assert.equal(result.identicalResponses, 200);
  assert.equal(result.maxActive, 20);
  assert.ok(api.stats().maxActive <= 20);
  assert.equal(result.ok, true);
  assert.deepEqual(result.errors, {});
  assert.equal(result.serviceDate, '2026-10-06');
  assert.equal(result.routeId, 'C1/raw-id');
  assert.equal(result.endpoints.length, 6);
  assert.equal(api.stats().calls, result.setup.requests + 200);
  assert.ok(result.latency.p50Ms <= result.latency.p95Ms && result.latency.p95Ms <= result.latency.maxMs);
  assert.ok(result.limitations.some(value => value.includes('1500')));
});

test('reference comparisons detect changed data separately from successful VPS reads', async () => {
  const api = fakeApi({ changeReference: true });
  const result = await probeVpsReads({ base: 'http://127.0.0.1:8787', reference: 'https://reference.test',
    count: 12, concurrency: 2, fetchImpl: api.fetchImpl, now: Date.parse('2026-10-06') });
  assert.equal(result.identicalResponses, 12);
  assert.equal(result.ok, false);
  assert.equal(result.referenceChecks.filter(item => !item.identical).length, 2);
  assert.ok(result.referenceChecks.filter(item => !item.identical).every(item => item.error === 'response_mismatch'));
});

test('measurement failures remain bounded and produce error counts instead of false success', async () => {
  const api = fakeApi({ failMeasured: true });
  const result = await probeVpsReads({ base: 'https://vps.test', count: 20, concurrency: 1,
    fetchImpl: api.fetchImpl, now: Date.parse('2026-10-06') });
  assert.equal(result.requests, 20);
  assert.ok(result.errors.HTTP_503 > 0);
  assert.equal(result.identicalResponses + result.errors.HTTP_503, 20);
  assert.equal(result.ok, false);
});

test('probe rejects workloads above the approved 200 reads and 20 concurrent requests', async () => {
  const api = fakeApi();
  for (const options of [{ count: 201 }, { concurrency: 21 }, { spreadMs: 600_001 }]) {
    await assert.rejects(probeVpsReads({ base: 'https://vps.test', fetchImpl: api.fetchImpl, ...options }), { code: 'invalid_options' });
  }
  for (const base of ['http://remote.test', 'https://user:secret@vps.test', 'https://vps.test?token=secret']) {
    await assert.rejects(probeVpsReads({ base, fetchImpl: api.fetchImpl }), { code: 'invalid_base' });
  }
  assert.equal(api.stats().calls, 0);
});

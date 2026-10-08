import { createHash } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import { performance } from 'node:perf_hooks';
import { setTimeout as sleep } from 'node:timers/promises';

const fail = code => Object.assign(new Error('GTFS read probe failed'), { code });
const stableJSON = value => JSON.stringify(value, (_key, item) => item && typeof item === 'object' && !Array.isArray(item)
  ? Object.fromEntries(Object.keys(item).sort().map(key => [key, item[key]])) : item);
const digest = value => createHash('sha256').update(stableJSON(value)).digest('hex');
function checkedBase(value) {
  const url = new URL(value);
  const local = ['127.0.0.1', 'localhost', '[::1]'].includes(url.hostname);
  if ((url.protocol !== 'https:' && !(url.protocol === 'http:' && local))
      || url.username || url.password || url.search || url.hash || url.pathname !== '/') throw fail('invalid_base');
  return url.origin;
}
const round = value => Math.round(value * 100) / 100;
function stats(samples) {
  const sorted = [...samples].sort((a, b) => a - b);
  const percentile = fraction => sorted.length ? round(sorted[Math.max(0, Math.ceil(sorted.length * fraction) - 1)]) : null;
  return { count: sorted.length, p50Ms: percentile(0.5), p95Ms: percentile(0.95), maxMs: percentile(1) };
}
function errorCode(error) {
  if (/^(?:HTTP_\d{3}|invalid_json|response_too_large|wrong_identity|response_mismatch)$/.test(error?.code ?? '')) return error.code;
  return ['TimeoutError', 'AbortError'].includes(error?.name) ? 'timeout' : 'request_failed';
}

/** GET-only warm-cache smoke/load probe; never starts or changes an import. */
export async function probeVpsReads({ base, reference = null, count = 200, concurrency = 20,
  spreadMs = 0, timeoutMs = 30_000, serviceDate = null, fetchImpl = fetch, now = Date.now() } = {}) {
  base = checkedBase(base);
  if (reference !== null) reference = checkedBase(reference);
  if (!Number.isSafeInteger(count) || count < 1 || count > 200
      || !Number.isSafeInteger(concurrency) || concurrency < 1 || concurrency > 20
      || !Number.isSafeInteger(spreadMs) || spreadMs < 0 || spreadMs > 600_000
      || !Number.isSafeInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 60_000) throw fail('invalid_options');
  if (serviceDate !== null && (!/^\d{4}-\d\d-\d\d$/.test(serviceDate)
      || new Date(`${serviceDate}T12:00:00Z`).toISOString().slice(0, 10) !== serviceDate)) throw fail('invalid_service_date');
  let setupRequests = 0;
  const setupTimes = [];
  async function read(origin, resource) {
    if (!resource.startsWith('/v1/')) throw fail('invalid_endpoint');
    const response = await fetchImpl(origin + resource, { method: 'GET', redirect: 'error',
      signal: AbortSignal.timeout(timeoutMs), headers: { Accept: 'application/json' } });
    if (!response.ok) { await response.body?.cancel?.(); throw fail(`HTTP_${response.status}`); }
    const parts = []; let bytes = 0;
    for await (const chunk of response.body) {
      bytes += chunk.byteLength;
      if (bytes > 8 * 1024 ** 2) throw fail('response_too_large');
      parts.push(Buffer.from(chunk));
    }
    try { return JSON.parse(Buffer.concat(parts)); } catch { throw fail('invalid_json'); }
  }
  async function setupRead(resource) {
    const started = performance.now();
    try { return await read(base, resource); }
    catch (error) {
      error.probePhase = 'setup';
      error.probeEndpoint = resource.split('?')[0].split('/').at(-1);
      error.setupRequestsCompleted = setupRequests;
      throw error;
    }
    finally { setupRequests++; setupTimes.push(performance.now() - started); }
  }
  const catalogue = await setupRead('/v1/networks');
  const network = catalogue.networks?.find(item => item.networkId === 'STAR');
  if (!network || !/^[a-f0-9]{64}$/.test(network.version ?? '')) throw fail('star_unavailable');
  const version = network.version;
  const query = (resource, params = {}) => `/v1/networks/STAR/${resource}?${new URLSearchParams({ version, ...params })}`;
  const verify = value => { if (value?.networkId !== 'STAR' || value.version !== version) throw fail('wrong_identity'); return value; };
  let route;
  for (let offset = 0; offset < 20_000; offset += 1000) {
    const page = verify(await setupRead(query('routes', { limit: '1000', offset: String(offset) })));
    const matching = page.items?.filter(item => item.route_short_name?.trim().toUpperCase() === 'C1') ?? [];
    if (matching.length > 1) throw fail('ambiguous_c1');
    if (matching.length === 1) { route = matching[0]; break; }
    if (!page.hasMore) break;
  }
  if (!route) throw fail('c1_unavailable');
  const compactDate = value => /^\d{8}$/.test(value ?? '') ? `${value.slice(0, 4)}-${value.slice(4, 6)}-${value.slice(6)}` : null;
  const dateParts = new Intl.DateTimeFormat('en-CA', { timeZone: network.timezone ?? 'Europe/Paris',
    year: 'numeric', month: '2-digit', day: '2-digit' }).formatToParts(new Date(now));
  const part = type => dateParts.find(item => item.type === type).value;
  let selectedDate = serviceDate ?? `${part('year')}-${part('month')}-${part('day')}`;
  const startDate = compactDate(network.serviceStart), endDate = compactDate(network.serviceEnd);
  if (serviceDate === null) {
    if (startDate && selectedDate < startDate) selectedDate = startDate;
    if (endDate && selectedDate > endDate) selectedDate = endDate;
  }
  let trips;
  for (let attempt = 0; attempt < 7; attempt++) {
    const result = verify(await setupRead(query('trips', { route_id: route.route_id, service_date: selectedDate, limit: '1000' })));
    trips = result.items?.filter(item => item.trip_id && Number.isFinite(item.first_departure_seconds));
    if (trips?.length) break;
    if (serviceDate !== null) break;
    const next = new Date(`${selectedDate}T12:00:00Z`); next.setUTCDate(next.getUTCDate() - 1);
    selectedDate = next.toISOString().slice(0, 10);
    if (startDate && selectedDate < startDate) break;
  }
  if (!trips?.length) throw fail('c1_no_trips');
  const chosen = [...new Map([
    trips.find(item => (item.direction_id ?? 0) === 0), trips.find(item => item.direction_id === 1),
    trips[Math.floor(trips.length / 2)],
  ].filter(Boolean).map(item => [item.trip_id, item])).values()];
  const endpoints = [];
  for (const [index, trip] of chosen.entries()) {
    const resource = query('trip', { trip_id: trip.trip_id });
    const detail = verify(await setupRead(resource));
    if (detail.trip?.trip_id !== trip.trip_id || !Array.isArray(detail.stopTimes)) throw fail('invalid_trip');
    const originIndex = detail.stopTimes.findIndex(item => Number.isFinite(item.departure_seconds) && item.pickup_type !== 1);
    const origin = detail.stopTimes[originIndex];
    const destination = detail.stopTimes.slice(originIndex + 1).findLast(item => item.drop_off_type !== 1 && item.stop_id !== origin?.stop_id);
    if (!origin || !destination) throw fail('invalid_trip');
    endpoints.push({ label: `trip-${index + 1}`, resource, hash: digest(detail) });
    endpoints.push({ label: `stop-routes-${index + 1}`, resource: query('stop-routes', { stop_id: origin.stop_id, limit: '1000' }) });
    const seconds = Math.max(0, origin.departure_seconds - 60);
    const from = [Math.floor(seconds / 3600), Math.floor(seconds / 60) % 60, seconds % 60].map(value => String(value).padStart(2, '0')).join(':');
    endpoints.push({ label: `itineraries-${index + 1}`, resource: query('itineraries', {
      origin_stop_id: origin.stop_id, destination_stop_id: destination.stop_id,
      service_date: selectedDate, from, max_transfers: '1', limit: '5',
    }) });
  }
  for (const endpoint of endpoints) {
    if (!endpoint.hash) {
      const baseline = verify(await setupRead(endpoint.resource));
      if (!Array.isArray(baseline.items) || !baseline.items.length) throw fail('empty_baseline');
      endpoint.hash = digest(baseline);
    }
  }
  const referenceChecks = [];
  if (reference) for (const endpoint of endpoints) {
    try {
      const identical = digest(verify(await read(reference, endpoint.resource))) === endpoint.hash;
      referenceChecks.push({ endpoint: endpoint.label, identical, ...(identical ? {} : { error: 'response_mismatch' }) });
    } catch (error) { referenceChecks.push({ endpoint: endpoint.label, identical: false, error: errorCode(error) }); }
  }
  let next = 0, active = 0, maxActive = 0;
  const started = performance.now(), samples = [];
  await Promise.all(Array.from({ length: Math.min(count, concurrency) }, async () => {
    while (next < count) {
      const index = next++, endpoint = endpoints[index % endpoints.length];
      const due = started + (count > 1 ? spreadMs * index / (count - 1) : 0);
      const delay = due - performance.now();
      if (delay > 0) await sleep(delay);
      const began = performance.now();
      active++; maxActive = Math.max(maxActive, active);
      try {
        const value = verify(await read(base, endpoint.resource));
        if (digest(value) !== endpoint.hash) throw fail('response_mismatch');
        samples.push({ endpoint: endpoint.label, durationMs: performance.now() - began, error: null });
      } catch (error) { samples.push({ endpoint: endpoint.label, durationMs: performance.now() - began, error: errorCode(error) }); }
      finally { active--; }
    }
  }));
  const errors = {};
  for (const sample of samples) if (sample.error) errors[sample.error] = (errors[sample.error] ?? 0) + 1;
  return { schemaVersion: 1, base, reference, networkId: 'STAR', routeId: route.route_id, routeShortName: route.route_short_name,
    version, serviceDate: selectedDate, tripIds: chosen.map(trip => trip.trip_id),
    requests: samples.length, concurrency, maxActive, spreadMs, durationMs: round(performance.now() - started),
    latency: stats(samples.map(sample => sample.durationMs)),
    successfulLatency: stats(samples.filter(sample => !sample.error).map(sample => sample.durationMs)),
    errors, identicalResponses: samples.filter(sample => !sample.error).length,
    endpoints: endpoints.map(endpoint => { const group = samples.filter(sample => sample.endpoint === endpoint.label);
      return { endpoint: endpoint.label, ...stats(group.map(sample => sample.durationMs)), errors: group.filter(sample => sample.error).length,
        baselineSha256: endpoint.hash }; }),
    setup: { requests: setupRequests, latency: stats(setupTimes) }, referenceChecks,
    ok: Object.keys(errors).length === 0 && referenceChecks.every(item => item.identical),
    limitations: ['Warm cache: repeated immutable URLs after discovery and baseline reads.',
      'At most 200 measured requests and 20 concurrent requests; this does not validate 1500 simultaneous users.'],
  };
}

async function main() {
  const names = new Map([['--base', 'base'], ['--reference', 'reference'], ['--count', 'count'],
    ['--concurrency', 'concurrency'], ['--spread-ms', 'spreadMs'], ['--timeout-ms', 'timeoutMs'], ['--service-date', 'serviceDate']]);
  const options = {}, args = process.argv.slice(2);
  if (args.length % 2) throw fail('invalid_options');
  for (let index = 0; index < args.length; index += 2) {
    const key = names.get(args[index]);
    if (!key || Object.hasOwn(options, key)) throw fail('invalid_options');
    options[key] = ['count', 'concurrency', 'spreadMs', 'timeoutMs'].includes(key) ? Number(args[index + 1]) : args[index + 1];
  }
  const result = await probeVpsReads(options);
  console.info(JSON.stringify(result));
  if (!result.ok) process.exitCode = 1;
}
if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  await main().catch(error => {
    const code = /^(?:invalid_options|invalid_base|invalid_service_date|star_unavailable|ambiguous_c1|c1_unavailable|c1_no_trips|invalid_trip|empty_baseline)$/.test(error?.code ?? '')
      ? error.code : errorCode(error);
    const diagnostic = { event: 'gtfs_read_probe', ok: false, error: code,
      ...(error?.probePhase === 'setup' ? { phase: 'setup', endpoint: error.probeEndpoint,
        setupRequestsCompleted: error.setupRequestsCompleted } : {}) };
    console.error(JSON.stringify(diagnostic));
    console.info(JSON.stringify(diagnostic));
    process.exitCode = 1;
  });
}

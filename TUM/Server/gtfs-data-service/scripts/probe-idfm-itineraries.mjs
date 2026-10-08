import { randomUUID } from 'node:crypto';
import { link, mkdir, mkdtemp, readFile, readdir, realpath, rm, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { performance } from 'node:perf_hooks';
import { parseArgs } from 'node:util';
import { createVpsQueryExecutor } from '../src/vps-query-executor.mjs';

// Private candidate validation only. Uses the production query subprocess and
// never reads/writes a registry, current pointer, import configuration or URL.
const { values } = parseArgs({ options: { 'data-dir': { type: 'string' }, output: { type: 'string' }, date: { type: 'string' } } });
const directory = await realpath(values['data-dir']);
if (!directory.startsWith('/var/tmp/busconnect-idfm-validation-') || !path.isAbsolute(values.output ?? '')
    || !/^\d{4}-\d\d-\d\d$/.test(values.date ?? '')) throw new Error('Isolated validation directory, output and service date required');
const manifests = (await readdir(path.join(directory, 'versions'))).filter(name => /^[a-f0-9]{64}\.json$/.test(name));
if (manifests.length !== 1) throw new Error('Exactly one isolated snapshot required');
const manifest = JSON.parse(await readFile(path.join(directory, 'versions', manifests[0]), 'utf8'));
if (manifest.networkId !== 'IDFM' || manifests[0] !== `${manifest.version}.json`) throw new Error('Wrong snapshot identity');
const cacheRoot = await mkdtemp(path.join(directory, 'planner-probe-'));
const dataDir = path.join(cacheRoot, `gtfs-read-${process.pid}-${randomUUID()}`);
await mkdir(path.join(dataDir, 'versions'), { recursive: true });
for (const extension of ['json', 'sqlite']) await link(path.join(directory, 'versions', `${manifest.version}.${extension}`), path.join(dataDir, 'versions', `${manifest.version}.${extension}`));
const execute = createVpsQueryExecutor({ cacheRoot, timeoutMs: 5000, maxOldSpaceSizeMb: 256 });
const db = new DatabaseSync(path.join(dataDir, 'versions', `${manifest.version}.sqlite`), { readOnly: true });
db.exec('PRAGMA query_only=ON; PRAGMA cache_size=-8192;');
const clock = seconds => [Math.floor(seconds / 3600), Math.floor(seconds / 60) % 60, seconds % 60].map(v => String(v).padStart(2, '0')).join(':');
const day = values.date, compact = day.replaceAll('-', ''), weekday = ['sunday','monday','tuesday','wednesday','thursday','friday','saturday'][new Date(`${day}T12:00:00Z`).getUTCDay()];
const service = db.prepare(`SELECT EXISTS(SELECT 1 FROM calendar_dates WHERE service_id=? AND date=? AND exception_type=1)
  OR (EXISTS(SELECT 1 FROM calendar WHERE service_id=? AND start_date<=? AND end_date>=? AND ${weekday}=1)
  AND NOT EXISTS(SELECT 1 FROM calendar_dates WHERE service_id=? AND date=? AND exception_type=2)) AS active`);
const event = db.prepare('SELECT st.*,t.route_id,t.service_id FROM stop_times st JOIN trips t ON t.trip_id=st.trip_id WHERE st.trip_id=? AND st.stop_sequence=?');
const transfer = db.prepare('SELECT * FROM transfers WHERE from_stop_id=? LIMIT 201');
const setup = [], results = [], seeds = [];
const report = { schemaVersion: 1, checkedAt: new Date().toISOString(), networkId: 'IDFM', version: manifest.version,
  serviceDate: day, counts: manifest.counts, limits: { queryHeapMiB: 256, queryTimeoutMs: 5000, plannerMilliseconds: 2000,
    events: 200000, transfers: 20000, expansions: 400000 }, setup, results, published: false };
function request(resource, params = {}) {
  const query = new URLSearchParams(params);
  query.set('version', manifest.version);
  return `/v1/networks/IDFM/${resource}?${query}`;
}
async function memory() {
  const pid = execute.stats().pid;
  if (!pid) return null;
  try {
    const text = await readFile(`/proc/${pid}/status`, 'utf8');
    return { pid, rssKiB: Number(text.match(/^VmRSS:\s+(\d+)/m)?.[1] ?? 0), hwmKiB: Number(text.match(/^VmHWM:\s+(\d+)/m)?.[1] ?? 0) };
  } catch { return null; }
}
async function query(resource, params, label, measured = false) {
  let peak = null, sampling = false;
  const sample = async () => { if (sampling) return; sampling = true; try {
    const value = await memory(); if (value && (!peak || value.hwmKiB > peak.hwmKiB)) peak = value;
  } finally { sampling = false; } };
  const timer = measured ? setInterval(() => void sample(), 25) : null;
  const started = performance.now();
  try {
    const body = await execute({ dataDir, networkId: 'IDFM' }, request(resource, params));
    await sample();
    const row = { label, status: 'ok', durationMs: Math.round(performance.now() - started), memory: peak };
    if (!measured) setup.push(row);
    return { body, row };
  } catch (error) {
    await sample();
    const row = { label, status: 'error', code: error.code ?? 'unavailable', httpStatus: error.status,
      durationMs: Math.round(performance.now() - started), memory: peak };
    if (!measured) setup.push(row);
    return { row };
  } finally { if (timer) clearInterval(timer); }
}
function verify(body, test) {
  if (body.networkId !== 'IDFM' || body.version !== manifest.version || body.windowSeconds !== 21600 || body.items.length > test.limit) return false;
  for (const itinerary of body.items) {
    if (!itinerary.segments.length || itinerary.segments.length > test.maxTransfers + 1 || itinerary.transfers.length !== itinerary.segments.length - 1) return false;
    if (!test.origins.includes(itinerary.segments[0].from_stop_id) || !test.destinations.includes(itinerary.segments.at(-1).to_stop_id)) return false;
    let previousArrival = test.from;
    for (let i = 0; i < itinerary.segments.length; i++) {
      const segment = itinerary.segments[i], first = event.get(segment.trip_id, segment.from_sequence), last = event.get(segment.trip_id, segment.to_sequence);
      if (!first || !last || segment.service_date !== day || first.route_id !== segment.route_id || first.stop_id !== segment.from_stop_id
          || last.stop_id !== segment.to_stop_id || segment.from_sequence >= segment.to_sequence || first.pickup_type === 1 || last.drop_off_type === 1
          || first.departure_time !== segment.departure_time || last.arrival_time !== segment.arrival_time
          || last.arrival_seconds < first.departure_seconds || last.arrival_seconds > test.from + 21600
          || !service.get(first.service_id, compact, first.service_id, compact, compact, first.service_id, compact).active) return false;
      const seconds = i ? itinerary.transfers[i - 1].walk_seconds : 0;
      if (i) {
        const previous = itinerary.segments[i - 1], change = itinerary.transfers[i - 1];
        if (change.from_stop_id !== previous.to_stop_id || change.to_stop_id !== segment.from_stop_id) return false;
        const allRules = transfer.all(change.from_stop_id);
        if (allRules.length > 200) return false; // bounded verifier must not silently truncate a rule set
        const applicable = allRules.filter(row => row.to_stop_id === change.to_stop_id
          && (!row.from_trip_id || row.from_trip_id === previous.trip_id) && (!row.to_trip_id || row.to_trip_id === segment.trip_id)
          && (!row.from_route_id || row.from_route_id === previous.route_id) && (!row.to_route_id || row.to_route_id === segment.route_id));
        const specificity = row => (row.from_trip_id ? 4 : 0) + (row.to_trip_id ? 4 : 0) + (row.from_route_id ? 1 : 0) + (row.to_route_id ? 1 : 0);
        const rank = Math.max(-1, ...applicable.map(specificity)), best = applicable.filter(row => specificity(row) === rank);
        if (best.some(row => ![0,1,2].includes(row.transfer_type))) return false;
        if (!best.length && change.from_stop_id !== change.to_stop_id) return false;
        const required = best.length ? Math.max(...best.map(row => row.transfer_type === 1 ? 0 : row.min_transfer_time ?? 120)) : 120;
        if (seconds !== required) return false;
      }
      if (!Number.isInteger(seconds) || seconds < 0 || first.departure_seconds < previousArrival + seconds) return false;
      previousArrival = last.arrival_seconds;
    }
  }
  return true;
}
async function measure(test) {
  const params = new URLSearchParams({ service_date: day, from: clock(test.from), max_transfers: String(test.maxTransfers), limit: String(test.limit), version: manifest.version });
  for (const stop of test.origins) params.append('origin_stop_id', stop);
  for (const stop of test.destinations) params.append('destination_stop_id', stop);
  const { body, row } = await query('itineraries', params, test.label, true);
  const result = { ...row, origins: test.origins, destinations: test.destinations, from: clock(test.from), maxTransfers: test.maxTransfers, limit: test.limit,
    ...(body ? { count: body.items.length, verified: verify(body, test), withCorrespondence: body.items.filter(item => item.segments.length > 1).length,
      sample: body.items.slice(0, 2) } : {}) };
  results.push(result); console.info(JSON.stringify({ event: 'idfm_itinerary_probe', ...result, sample: undefined }));
  await writeFile(values.output, JSON.stringify(report, null, 2) + '\n');
  return result;
}
try {
  for (const [mode, route] of [['bus35','IDFM:C01680'], ['metro2','IDFM:C01372'], ['rerA','IDFM:C01742'], ['trainH','IDFM:C01737'], ['tramT1','IDFM:C01389']]) {
    const list = await query('next-route-trips', { route_id: route, service_date: day, from: '07:30:00', lookahead_days: '0', limit: '1' }, `discover-${mode}`);
    const trip = list.body?.items[0]; if (!trip) continue;
    const detail = await query('trip', { trip_id: trip.trip_id }, `detail-${mode}`);
    const stops = detail.body?.stopTimes; if (!stops?.length) continue;
    const first = stops.find(row => row.pickup_type !== 1 && row.departure_seconds !== null), last = stops.findLast(row => row.drop_off_type !== 1 && row.stop_id !== first?.stop_id);
    if (!first || !last || last.stop_sequence <= first.stop_sequence) continue;
    const seed = { mode, route, trip: trip.trip_id, stops, first, last }; seeds.push(seed);
    const test = { label: `${mode}-direct`, origins: [first.stop_id], destinations: [last.stop_id], from: Math.max(0, first.departure_seconds - 1), maxTransfers: 0, limit: 3 };
    await measure(test);
    await measure({ ...test, label: `${mode}-ios-two-changes`, maxTransfers: 2, limit: 20 });
  }
  // Discover a corroborated two-course chain from actual transfer rows, not
  // coordinate/name guesses. Discovery is bounded and is not a result cap.
  let chains = 0;
  for (const seed of seeds) {
    if (chains >= 3 || setup.length >= 100) break;
    const ownStops = new Set(seed.stops.map(row => row.stop_id));
    for (const stop of seed.stops.slice(1, -1).filter(row => row.drop_off_type !== 1).slice(0, 12)) {
      if (setup.length >= 100) break;
      const links = transfer.all(stop.stop_id).filter(row => [0,1,2].includes(row.transfer_type)
        && (!row.from_trip_id || row.from_trip_id === seed.trip) && (!row.from_route_id || row.from_route_id === seed.route)).slice(0, 3);
      links.unshift({ to_stop_id: stop.stop_id, min_transfer_time: 120, transfer_type: 2 });
      let chosen = false;
      for (const link of links) {
        const after = stop.arrival_seconds + (link.transfer_type === 1 ? 0 : link.min_transfer_time ?? 120);
        const departures = await query('departures', { stop_id: link.to_stop_id, service_date: day, from: clock(after), limit: '10' }, `discover-connection-${seed.mode}`);
        const candidate = departures.body?.items.find(row => row.route_id !== seed.route && row.departure_seconds <= after + 1800
          && (!link.to_trip_id || link.to_trip_id === row.trip_id) && (!link.to_route_id || link.to_route_id === row.route_id));
        if (!candidate) continue;
        const detail = await query('trip', { trip_id: candidate.trip_id }, `connection-detail-${seed.mode}`);
        const last = detail.body?.stopTimes.findLast(row => row.stop_sequence > candidate.stop_sequence && row.drop_off_type !== 1 && !ownStops.has(row.stop_id));
        if (!last) continue;
        await measure({ label: `${seed.mode}-transfer-chain-${++chains}`, origins: [seed.first.stop_id], destinations: [last.stop_id],
          from: Math.max(0, seed.first.departure_seconds - 1), maxTransfers: 2, limit: 20 });
        chosen = true; break;
      }
      if (chosen) break;
    }
  }
  const train = seeds.find(s => s.mode === 'trainH'), rer = seeds.find(s => s.mode === 'rerA');
  if (train && rer) await measure({ label: 'regional-trainH-to-rerA', origins: [train.first.stop_id], destinations: [rer.last.stop_id],
    from: 7 * 3600 + 30 * 60, maxTransfers: 2, limit: 20 });
  report.executor = execute.stats();
  report.summary = { requests: results.length, successful: results.filter(row => row.status === 'ok').length,
    nonempty: results.filter(row => row.count > 0).length, invalid: results.filter(row => row.verified === false).length,
    boundedErrors: results.filter(row => ['search_too_large','query_timeout'].includes(row.code)).length,
    correspondenceCases: results.filter(row => row.withCorrespondence > 0).length,
    maximumObservedWorkerHwmKiB: Math.max(0, ...results.map(row => row.memory?.hwmKiB ?? 0)),
    directModesWithResults: results.filter(row => row.label.endsWith('-direct') && row.status === 'ok' && row.verified && row.count > 0).length,
    allRequestedModesDiscovered: seeds.length === 5 };
  report.ok = report.summary.invalid === 0 && report.summary.directModesWithResults === 5
    && report.summary.correspondenceCases > 0 && results.every(row => row.status === 'ok');
  report.limitations = ['Representative isolated snapshot checks, not a full-network coverage or concurrency guarantee.',
    'RSS sampling includes native SQLite/cache; HWM is cumulative for each worker PID, not a per-query allocation; heap remains 256 MiB.',
    'Some searches may fail explicitly within the unchanged bounded budget. Inspect each result before activation.'];
} finally {
  await execute.close(); db.close();
  await writeFile(values.output, JSON.stringify(report, null, 2) + '\n');
  await rm(cacheRoot, { recursive: true, force: true });
}
console.info(JSON.stringify({ event: 'idfm_itinerary_probe_complete', summary: report.summary }));

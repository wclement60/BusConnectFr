/**
 * Pipeline bus — build
 *
 * Telecharge le GTFS (URL directe ou PAN), genere :
 *   {networkId}/manifest.json
 *   {networkId}/routes.json
 *   {networkId}/schedules/{stopId_b64}.json
 *
 * Usage:
 *   node build.js
 *   PILOT_CONFIG=./pilot-star.json node build.js
 *
 * Env:
 *   NETWORK_ID, PAN_DATASET_ID, GTFS_URL  (override pilot config)
 *   PILOT_CONFIG  (defaut : ./pilot-star.json)
 *   OUT_DIR       (defaut : ./out)
 */

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const os = require('os');
const AdmZip = require('adm-zip');

const OUT_DIR = process.env.OUT_DIR || path.join(__dirname, 'out');
const PILOT_CONFIG = process.env.PILOT_CONFIG || path.join(__dirname, 'pilot-star.json');

function loadPilotConfig() {
  if (fs.existsSync(PILOT_CONFIG)) {
    return JSON.parse(fs.readFileSync(PILOT_CONFIG, 'utf-8'));
  }
  return {};
}

function pilotValue(key, envKey, fallback = '') {
  if (process.env[envKey]) return process.env[envKey];
  const cfg = loadPilotConfig();
  return cfg[key] ?? fallback;
}

const NETWORK_ID = pilotValue('networkId', 'NETWORK_ID');
const NETWORK_NAME = pilotValue('networkName', 'NETWORK_NAME', NETWORK_ID);
const PAN_DATASET_ID = pilotValue('panDatasetId', 'PAN_DATASET_ID');
const GTFS_URL_ENV = pilotValue('gtfsUrl', 'GTFS_URL');

if (!NETWORK_ID) {
  console.error('❌ NETWORK_ID requis (pilot config ou env).');
  process.exit(1);
}

function parseCSV(content) {
  const lines = content.split(/\r?\n/).filter(Boolean);
  if (lines.length === 0) return [];
  const headers = lines[0].split(',');
  const rows = [];
  for (let i = 1; i < lines.length; i++) {
    const values = [];
    let cur = '';
    let inQuotes = false;
    for (let j = 0; j < lines[i].length; j++) {
      const ch = lines[i][j];
      if (ch === '"') {
        inQuotes = !inQuotes;
        continue;
      }
      if (ch === ',' && !inQuotes) {
        values.push(cur);
        cur = '';
        continue;
      }
      cur += ch;
    }
    values.push(cur);
    const row = {};
    headers.forEach((h, idx) => {
      row[h.trim()] = (values[idx] ?? '').trim();
    });
    rows.push(row);
  }
  return rows;
}

function readGtfsFile(gtfsDir, name) {
  const p = path.join(gtfsDir, name);
  if (!fs.existsSync(p)) return [];
  return parseCSV(fs.readFileSync(p, 'utf-8'));
}

function encodeStopId(stopId) {
  return Buffer.from(stopId, 'utf8').toString('base64url');
}

function timeToSeconds(time) {
  const parts = time.split(':').map(Number);
  if (parts.length < 2 || parts.some(Number.isNaN)) return 0;
  const h = parts[0];
  const m = parts[1];
  const s = parts.length > 2 ? parts[2] : 0;
  return h * 3600 + m * 60 + s;
}

function buildServiceCalendars(calendarRows, calendarDatesRows) {
  const cals = {};
  for (const c of calendarRows) {
    const dow = [];
    const flags = [
      c.monday, c.tuesday, c.wednesday, c.thursday,
      c.friday, c.saturday, c.sunday,
    ];
    for (let i = 0; i < 7; i++) {
      if (flags[i] === '1') dow.push((i + 1) % 7); // 0=dimanche … 6=samedi
    }
    cals[c.service_id] = {
      start: c.start_date,
      end: c.end_date,
      dow,
      added: [],
      removed: [],
    };
  }
  for (const cd of calendarDatesRows) {
    const cal = cals[cd.service_id];
    if (!cal) continue;
    if (cd.exception_type === '1') cal.added.push(cd.date);
    else if (cd.exception_type === '2') cal.removed.push(cd.date);
  }
  return cals;
}

async function resolveGtfsUrl() {
  if (PAN_DATASET_ID) {
    console.log(`  → PAN dataset ${PAN_DATASET_ID}`);
    const res = await fetch(`https://transport.data.gouv.fr/api/datasets/${PAN_DATASET_ID}`);
    if (!res.ok) throw new Error(`PAN API HTTP ${res.status}`);
    const data = await res.json();
    const gtfs = (data.resources || []).find(r => r.format === 'GTFS' && r.is_available);
    if (!gtfs) throw new Error('Aucune ressource GTFS disponible sur le PAN');
    const candidates = [gtfs.original_url, gtfs.url, GTFS_URL_ENV].filter(Boolean);
    console.log(`    ${data.title}`);
    for (const url of candidates) {
      console.log(`    essai → ${url}`);
      const head = await fetch(url, { method: 'HEAD' });
      if (head.ok) return { url, panTitle: data.title };
    }
    throw new Error(`Aucune URL GTFS accessible (${candidates.join(', ')})`);
  }
  if (!GTFS_URL_ENV) throw new Error('GTFS_URL ou PAN_DATASET_ID requis');
  return { url: GTFS_URL_ENV, panTitle: NETWORK_NAME };
}

async function downloadAndExtract(url) {
  console.log('  → telechargement GTFS…');
  const res = await fetch(url);
  if (!res.ok) throw new Error(`Download HTTP ${res.status}`);
  const buf = Buffer.from(await res.arrayBuffer());
  const hash = crypto.createHash('sha256').update(buf).digest('hex').slice(0, 16);
  console.log(`    ${(buf.length / 1024 / 1024).toFixed(1)} Mo (hash ${hash})`);

  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'gtfs-bus-'));
  const zipPath = path.join(tmpDir, 'gtfs.zip');
  fs.writeFileSync(zipPath, buf);
  const zip = new AdmZip(zipPath);
  const extractDir = path.join(tmpDir, 'extract');
  zip.extractAllTo(extractDir, true);

  let gtfsDir = extractDir;
  const entries = fs.readdirSync(extractDir);
  if (entries.length === 1 && fs.statSync(path.join(extractDir, entries[0])).isDirectory()) {
    gtfsDir = path.join(extractDir, entries[0]);
  }
  return { gtfsDir, hash, tmpDir };
}

function readGtfs(gtfsDir) {
  console.log('  → routes.txt');
  const routes = readGtfsFile(gtfsDir, 'routes.txt');
  const routesMap = {};
  for (const r of routes) {
    routesMap[r.route_id] = {
      routeShortName: r.route_short_name || null,
      routeLongName: r.route_long_name || null,
      routeColor: r.route_color || null,
      routeTextColor: r.route_text_color || null,
      routeType: parseInt(r.route_type || '3', 10) || 3,
    };
  }
  console.log(`    ${routes.length} routes`);

  console.log('  → calendar + calendar_dates');
  const calendarRows = readGtfsFile(gtfsDir, 'calendar.txt');
  const calendarDatesRows = readGtfsFile(gtfsDir, 'calendar_dates.txt');
  const serviceCalendars = buildServiceCalendars(calendarRows, calendarDatesRows);
  console.log(`    ${calendarRows.length} services, ${calendarDatesRows.length} exceptions`);

  console.log('  → trips.txt');
  const trips = readGtfsFile(gtfsDir, 'trips.txt');
  const tripsMap = {};
  for (const t of trips) {
    tripsMap[t.trip_id] = {
      routeId: t.route_id,
      serviceId: t.service_id,
      tripHeadsign: t.trip_headsign || null,
      directionId: t.direction_id !== '' ? parseInt(t.direction_id, 10) : null,
    };
  }
  console.log(`    ${trips.length} trips`);

  console.log('  → stops.txt');
  const stopsRows = readGtfsFile(gtfsDir, 'stops.txt');
  const stopsMap = {};
  for (const s of stopsRows) {
    stopsMap[s.stop_id] = s.stop_name || null;
  }
  console.log(`    ${stopsRows.length} stops`);

  console.log('  → stop_times.txt (streaming)');
  const stopTimesPath = path.join(gtfsDir, 'stop_times.txt');
  const schedulesByStop = {};
  const tripStops = {};
  let stCount = 0;
  let skipped = 0;

  const content = fs.readFileSync(stopTimesPath, 'utf-8');
  const lines = content.split(/\r?\n/);
  const headers = lines[0].split(',');

  const idx = {};
  headers.forEach((h, i) => { idx[h.trim()] = i; });

  for (let i = 1; i < lines.length; i++) {
    if (!lines[i].trim()) continue;
    const cols = lines[i].split(',');
    const tripId = cols[idx.trip_id]?.trim();
    const stopId = cols[idx.stop_id]?.trim();
    const departureTime = cols[idx.departure_time]?.trim();
    const arrivalTime = cols[idx.arrival_time]?.trim();
    const stopSequence = parseInt(cols[idx.stop_sequence]?.trim() || '0', 10);

    if (!tripId || !stopId) { skipped++; continue; }
    const time = departureTime || arrivalTime;
    if (!time) { skipped++; continue; }

    const trip = tripsMap[tripId];
    if (!trip) { skipped++; continue; }
    const route = routesMap[trip.routeId];
    if (!route) { skipped++; continue; }
    const calendar = serviceCalendars[trip.serviceId];
    if (!calendar) { skipped++; continue; }

    if (!schedulesByStop[stopId]) schedulesByStop[stopId] = [];
    schedulesByStop[stopId].push({
      tripId,
      routeId: trip.routeId,
      routeShortName: route.routeShortName,
      routeColor: route.routeColor,
      routeTextColor: route.routeTextColor,
      tripHeadsign: trip.tripHeadsign,
      departureTime: time,
      stopSequence: stopSequence || null,
      routeType: route.routeType,
      calendar,
    });

    if (!tripStops[tripId]) tripStops[tripId] = [];
    tripStops[tripId].push({
      stopId,
      stopName: stopsMap[stopId] || null,
      stopSequence: stopSequence || tripStops[tripId].length + 1,
      arrivalTime: arrivalTime || null,
      departureTime: departureTime || null,
    });
    stCount++;
  }

  console.log(`    ${stCount} passages, ${Object.keys(schedulesByStop).length} arrets, ${Object.keys(tripStops).length} trips (${skipped} ignores)`);

  for (const stopId of Object.keys(schedulesByStop)) {
    schedulesByStop[stopId].sort(
      (a, b) => timeToSeconds(a.departureTime) - timeToSeconds(b.departureTime)
    );
  }
  for (const tripId of Object.keys(tripStops)) {
    tripStops[tripId].sort((a, b) => a.stopSequence - b.stopSequence);
  }

  return {
    routesMap,
    schedulesByStop,
    tripStops,
    tripsMap,
    routeCount: routes.length,
    stopCount: Object.keys(schedulesByStop).length,
    tripCount: Object.keys(tripStops).length,
  };
}

function writeOutputs({ routesMap, schedulesByStop, tripStops, tripsMap, gtfsHash, panDatasetId, panTitle, tripCount }) {
  const networkDir = path.join(OUT_DIR, NETWORK_ID);
  const schedulesDir = path.join(networkDir, 'schedules');
  const tripsDir = path.join(networkDir, 'trips');
  fs.rmSync(networkDir, { recursive: true, force: true });
  fs.mkdirSync(schedulesDir, { recursive: true });
  fs.mkdirSync(tripsDir, { recursive: true });

  const generatedAt = new Date().toISOString();

  const routesOut = Object.entries(routesMap).map(([routeId, r]) => ({
    routeId,
    ...r,
  }));

  fs.writeFileSync(
    path.join(networkDir, 'routes.json'),
    JSON.stringify({ networkId: NETWORK_ID, generatedAt, routes: routesOut })
  );

  let fileCount = 0;
  for (const [stopId, departures] of Object.entries(schedulesByStop)) {
    const fileName = `${encodeStopId(stopId)}.json`;
    fs.writeFileSync(
      path.join(schedulesDir, fileName),
      JSON.stringify({
        networkId: NETWORK_ID,
        stopId,
        generatedAt,
        departures,
      })
    );
    fileCount++;
  }

  let tripFileCount = 0;
  for (const [tripId, stopTimes] of Object.entries(tripStops)) {
    const fileName = `${encodeStopId(tripId)}.json`;
    fs.writeFileSync(
      path.join(tripsDir, fileName),
      JSON.stringify({
        networkId: NETWORK_ID,
        tripId,
        routeId: tripsMap[tripId]?.routeId || null,
        generatedAt,
        stopTimes,
      })
    );
    tripFileCount++;
  }

  const manifest = {
    networkId: NETWORK_ID,
    networkName: panTitle || NETWORK_NAME,
    generatedAt,
    gtfsHash,
    panDatasetId: panDatasetId || null,
    routeCount: routesOut.length,
    stopCount: fileCount,
    tripCount: tripFileCount,
    scheduleEncoding: 'base64url',
  };
  fs.writeFileSync(path.join(networkDir, 'manifest.json'), JSON.stringify(manifest, null, 2));

  console.log(`\n  manifest + routes + ${fileCount} schedules + ${tripFileCount} trips`);
  return { fileCount, tripFileCount, generatedAt };
}

async function main() {
  console.log(`📦 Build bus — reseau ${NETWORK_ID}`);
  const { url, panTitle } = await resolveGtfsUrl();
  const { gtfsDir, hash, tmpDir } = await downloadAndExtract(url);
  try {
    const gtfs = readGtfs(gtfsDir);
    writeOutputs({
      ...gtfs,
      gtfsHash: hash,
      panDatasetId: PAN_DATASET_ID || null,
      panTitle,
    });
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
  console.log(`\n✅ Termine. Sortie : ${path.join(OUT_DIR, NETWORK_ID)}`);
}

main().catch(err => {
  console.error('❌ Echec du build :', err);
  process.exit(1);
});

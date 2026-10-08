/**
 * Pipeline SNCF — etape 1 : build
 *
 * Telecharge le GTFS SNCF, le decompresse, et genere les JSON consommes par
 * l'app native (et le web) :
 *   - sncf_lines.json          : index des lignes par region
 *   - sncf_stations.json       : index des gares -> lignes (autocomplete / itineraire)
 *   - lines/<hash>.json        : detail par ligne (trips, stops, dates de circulation)
 *
 * Sortie dans ./out (configurable via OUT_DIR).
 *
 * Usage: node build.js
 * Env:
 *   GTFS_URL  (defaut : export OpenData SNCF GTFS NewTripId)
 *   OUT_DIR   (defaut : ./out)
 */

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const os = require('os');
const AdmZip = require('adm-zip');

const GTFS_URL =
  process.env.GTFS_URL ||
  'https://eu.ftp.opendatasoft.com/sncf/plandata/Export_OpenData_SNCF_GTFS_NewTripId.zip';
const OUT_DIR = process.env.OUT_DIR || path.join(__dirname, 'out');
const LINES_DIR = path.join(OUT_DIR, 'lines');

function hashId(id) {
  return crypto.createHash('md5').update(id).digest('hex').substring(0, 12);
}

// Mapping villes -> regions (pour deviner la region d'une ligne depuis son nom)
const CITY_REGION_MAP = {
  'lille': 'Hauts-de-France', 'amiens': 'Hauts-de-France', 'calais': 'Hauts-de-France',
  'dunkerque': 'Hauts-de-France', 'valenciennes': 'Hauts-de-France', 'laon': 'Hauts-de-France',
  'compiegne': 'Hauts-de-France', 'compiègne': 'Hauts-de-France', 'saint-quentin': 'Hauts-de-France',
  'creil': 'Hauts-de-France', 'beauvais': 'Hauts-de-France', 'arras': 'Hauts-de-France',
  'lens': 'Hauts-de-France', 'boulogne': 'Hauts-de-France', 'douai': 'Hauts-de-France',
  'maubeuge': 'Hauts-de-France', 'tergnier': 'Hauts-de-France', 'aulnoye': 'Hauts-de-France',
  'longueau': 'Hauts-de-France', 'abbeville': 'Hauts-de-France', 'hazebrouck': 'Hauts-de-France',
  'béthune': 'Hauts-de-France', 'bethune': 'Hauts-de-France', 'hirson': 'Hauts-de-France',
  'paris': 'Île-de-France',
  'strasbourg': 'Grand Est', 'metz': 'Grand Est', 'nancy': 'Grand Est',
  'reims': 'Grand Est', 'troyes': 'Grand Est', 'mulhouse': 'Grand Est',
  'colmar': 'Grand Est', 'épinal': 'Grand Est', 'epinal': 'Grand Est',
  'charleville': 'Grand Est', 'sarrebourg': 'Grand Est', 'sarreguemines': 'Grand Est',
  'sedan': 'Grand Est', 'bar-le-duc': 'Grand Est', 'lunéville': 'Grand Est',
  'saverne': 'Grand Est', 'haguenau': 'Grand Est', 'sélestat': 'Grand Est', 'selestat': 'Grand Est',
  'remiremont': 'Grand Est', 'forbach': 'Grand Est', 'thionville': 'Grand Est',
  'longwy': 'Grand Est', 'bening': 'Grand Est', 'wissembourg': 'Grand Est', 'molsheim': 'Grand Est',
  'rouen': 'Normandie', 'caen': 'Normandie', 'le havre': 'Normandie',
  'cherbourg': 'Normandie', 'dieppe': 'Normandie', 'lisieux': 'Normandie',
  'évreux': 'Normandie', 'evreux': 'Normandie', 'deauville': 'Normandie',
  'granville': 'Normandie', 'argentan': 'Normandie', 'alençon': 'Normandie',
  'rennes': 'Bretagne', 'brest': 'Bretagne', 'quimper': 'Bretagne',
  'saint-brieuc': 'Bretagne', 'vannes': 'Bretagne', 'lorient': 'Bretagne',
  'auray': 'Bretagne', 'saint-malo': 'Bretagne', 'morlaix': 'Bretagne',
  'guingamp': 'Bretagne', 'landerneau': 'Bretagne', 'redon': 'Bretagne',
  'quiberon': 'Bretagne', 'lamballe': 'Bretagne', 'carhaix': 'Bretagne',
  'nantes': 'Pays de la Loire', 'le mans': 'Pays de la Loire', 'angers': 'Pays de la Loire',
  'laval': 'Pays de la Loire', 'saint-nazaire': 'Pays de la Loire',
  'saumur': 'Pays de la Loire', 'cholet': 'Pays de la Loire', 'le croisic': 'Pays de la Loire',
  'orleans': 'Centre-Val de Loire', 'orléans': 'Centre-Val de Loire',
  'tours': 'Centre-Val de Loire', 'bourges': 'Centre-Val de Loire',
  'chartres': 'Centre-Val de Loire', 'blois': 'Centre-Val de Loire',
  'vierzon': 'Centre-Val de Loire', 'châteauroux': 'Centre-Val de Loire',
  'vendôme': 'Centre-Val de Loire', 'dreux': 'Centre-Val de Loire',
  'dijon': 'Bourgogne-Franche-Comté', 'besançon': 'Bourgogne-Franche-Comté',
  'besancon': 'Bourgogne-Franche-Comté', 'auxerre': 'Bourgogne-Franche-Comté',
  'mâcon': 'Bourgogne-Franche-Comté', 'macon': 'Bourgogne-Franche-Comté',
  'nevers': 'Bourgogne-Franche-Comté', 'belfort': 'Bourgogne-Franche-Comté',
  'dole': 'Bourgogne-Franche-Comté', 'avallon': 'Bourgogne-Franche-Comté',
  'montbard': 'Bourgogne-Franche-Comté', 'chalon': 'Bourgogne-Franche-Comté',
  'sens': 'Bourgogne-Franche-Comté', 'laroche': 'Bourgogne-Franche-Comté', 'pontarlier': 'Bourgogne-Franche-Comté',
  'bordeaux': 'Nouvelle-Aquitaine', 'limoges': 'Nouvelle-Aquitaine',
  'poitiers': 'Nouvelle-Aquitaine', 'la rochelle': 'Nouvelle-Aquitaine',
  'angoulême': 'Nouvelle-Aquitaine', 'angouleme': 'Nouvelle-Aquitaine',
  'périgueux': 'Nouvelle-Aquitaine', 'perigueux': 'Nouvelle-Aquitaine',
  'agen': 'Nouvelle-Aquitaine', 'pau': 'Nouvelle-Aquitaine',
  'bayonne': 'Nouvelle-Aquitaine', 'brive': 'Nouvelle-Aquitaine',
  'niort': 'Nouvelle-Aquitaine', 'dax': 'Nouvelle-Aquitaine',
  'hendaye': 'Nouvelle-Aquitaine', 'arcachon': 'Nouvelle-Aquitaine',
  'saintes': 'Nouvelle-Aquitaine', 'rochefort': 'Nouvelle-Aquitaine',
  'uzerche': 'Nouvelle-Aquitaine', 'tulle': 'Nouvelle-Aquitaine',
  'toulouse': 'Occitanie', 'montpellier': 'Occitanie', 'perpignan': 'Occitanie',
  'nîmes': 'Occitanie', 'nimes': 'Occitanie', 'béziers': 'Occitanie', 'beziers': 'Occitanie',
  'carcassonne': 'Occitanie', 'tarbes': 'Occitanie', 'rodez': 'Occitanie',
  'albi': 'Occitanie', 'cahors': 'Occitanie', 'millau': 'Occitanie',
  'narbonne': 'Occitanie', 'auch': 'Occitanie', 'lourdes': 'Occitanie',
  'mende': 'Occitanie', 'figeac': 'Occitanie', 'cerbère': 'Occitanie',
  'foix': 'Occitanie', 'sète': 'Occitanie', 'sete': 'Occitanie',
  'aurillac': 'Occitanie', 'ussel': 'Occitanie',
  'lyon': 'Auvergne-Rhône-Alpes', 'grenoble': 'Auvergne-Rhône-Alpes',
  'saint-étienne': 'Auvergne-Rhône-Alpes', 'saint-etienne': 'Auvergne-Rhône-Alpes',
  'clermont': 'Auvergne-Rhône-Alpes', 'annecy': 'Auvergne-Rhône-Alpes',
  'chambéry': 'Auvergne-Rhône-Alpes', 'chambery': 'Auvergne-Rhône-Alpes',
  'valence': 'Auvergne-Rhône-Alpes', 'bourg-en-bresse': 'Auvergne-Rhône-Alpes',
  'roanne': 'Auvergne-Rhône-Alpes', 'vichy': 'Auvergne-Rhône-Alpes',
  'le puy': 'Auvergne-Rhône-Alpes', 'ambérieu': 'Auvergne-Rhône-Alpes',
  'brignais': 'Auvergne-Rhône-Alpes', 'saint-gervais': 'Auvergne-Rhône-Alpes',
  'annemasse': 'Auvergne-Rhône-Alpes', 'évian': 'Auvergne-Rhône-Alpes',
  'thonon': 'Auvergne-Rhône-Alpes', 'bellegarde': 'Auvergne-Rhône-Alpes',
  'modane': 'Auvergne-Rhône-Alpes', 'vienne': 'Auvergne-Rhône-Alpes',
  'montluçon': 'Auvergne-Rhône-Alpes', 'moulins': 'Auvergne-Rhône-Alpes',
  'montélimar': 'Auvergne-Rhône-Alpes', 'montelimar': 'Auvergne-Rhône-Alpes',
  'marseille': "Provence-Alpes-Côte d'Azur", 'nice': "Provence-Alpes-Côte d'Azur",
  'toulon': "Provence-Alpes-Côte d'Azur", 'avignon': "Provence-Alpes-Côte d'Azur",
  'aix-en-provence': "Provence-Alpes-Côte d'Azur", 'cannes': "Provence-Alpes-Côte d'Azur",
  'antibes': "Provence-Alpes-Côte d'Azur", 'hyères': "Provence-Alpes-Côte d'Azur",
  'gap': "Provence-Alpes-Côte d'Azur", 'briançon': "Provence-Alpes-Côte d'Azur",
  'menton': "Provence-Alpes-Côte d'Azur", 'grasse': "Provence-Alpes-Côte d'Azur",
  'fréjus': "Provence-Alpes-Côte d'Azur", 'miramas': "Provence-Alpes-Côte d'Azur",
  'arles': "Provence-Alpes-Côte d'Azur", 'manosque': "Provence-Alpes-Côte d'Azur",
  'ajaccio': 'Corse', 'bastia': 'Corse', 'corte': 'Corse', 'calvi': 'Corse',
};

function getTrainType(shortName, routeType) {
  if (!shortName) return 'Autre';
  const s = shortName.toUpperCase();
  if (s.match(/^\d{3}[A-Z]?$/) || s.includes('TGV')) return 'TGV INOUI';
  if (s.startsWith('K')) return 'Intercités';
  if (s.startsWith('C') || s.startsWith('P') || s.startsWith('L') || s.startsWith('S') || s.startsWith('E') || s.startsWith('R')) return 'TER';
  if (s.includes('NAV')) return 'Navette';
  if (routeType === '2') return 'TER';
  if (routeType === '3') return 'Car TER';
  return 'Autre';
}

function detectRegion(routeLongName) {
  if (!routeLongName) return null;
  const nameLower = routeLongName.toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g, '');
  for (const [city, region] of Object.entries(CITY_REGION_MAP)) {
    const cityNorm = city.toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g, '');
    if (nameLower.includes(cityNorm)) return region;
  }
  return null;
}

function normalizeStation(name) {
  return name.toLowerCase().normalize('NFD').replace(/[\u0300-\u036f]/g, '').replace(/[^a-z0-9 ]/g, '').trim();
}

function parseCSV(content) {
  const lines = content.split('\n').filter(l => l.trim());
  if (lines.length === 0) return [];
  const headers = lines[0].split(',').map(h => h.trim());
  const rows = [];
  for (let i = 1; i < lines.length; i++) {
    const values = lines[i].split(',').map(v => v.trim());
    const row = {};
    headers.forEach((h, idx) => { row[h] = values[idx] || ''; });
    rows.push(row);
  }
  return rows;
}

async function downloadAndExtract() {
  console.log(`⬇️  Telechargement du GTFS SNCF : ${GTFS_URL}`);
  const res = await fetch(GTFS_URL);
  if (!res.ok) throw new Error(`Telechargement echoue : HTTP ${res.status}`);
  const buf = Buffer.from(await res.arrayBuffer());
  console.log(`    ${(buf.length / 1024 / 1024).toFixed(1)} Mo telecharges`);

  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'sncf-gtfs-'));
  const zip = new AdmZip(buf);
  zip.extractAllTo(tmpDir, true);
  console.log(`    Decompresse dans ${tmpDir}`);
  return tmpDir;
}

function readGtfs(gtfsDir) {
  const read = (name) => parseCSV(fs.readFileSync(path.join(gtfsDir, name), 'utf-8'));

  console.log('  → routes.txt');
  const routes = read('routes.txt');
  console.log(`    ${routes.length} routes`);

  console.log('  → stops.txt');
  const allStops = read('stops.txt');
  const stopsMap = {};
  allStops.forEach(s => {
    stopsMap[s.stop_id] = {
      name: s.stop_name,
      lat: parseFloat(s.stop_lat) || 0,
      lon: parseFloat(s.stop_lon) || 0,
      parent: s.parent_station || null,
    };
  });
  console.log(`    ${Object.keys(stopsMap).length} stops`);

  console.log('  → trips.txt');
  const trips = read('trips.txt');
  const tripsByRoute = {};
  const tripRouteMap = {};
  trips.forEach(t => {
    if (!tripsByRoute[t.route_id]) tripsByRoute[t.route_id] = [];
    tripsByRoute[t.route_id].push(t);
    tripRouteMap[t.trip_id] = t.route_id;
  });
  console.log(`    ${trips.length} trips`);

  console.log('  → calendar_dates.txt');
  const calDates = read('calendar_dates.txt');
  const servicesDates = {};
  calDates.forEach(cd => {
    if (cd.exception_type === '1') {
      if (!servicesDates[cd.service_id]) servicesDates[cd.service_id] = [];
      servicesDates[cd.service_id].push(cd.date);
    }
  });
  console.log(`    ${calDates.length} calendar_dates`);

  console.log('  → stop_times.txt (streaming)');
  const stopTimesContent = fs.readFileSync(path.join(gtfsDir, 'stop_times.txt'), 'utf-8');
  const stLines = stopTimesContent.split('\n');
  const stopTimesByRoute = {};
  let stCount = 0;
  for (let i = 1; i < stLines.length; i++) {
    if (!stLines[i].trim()) continue;
    const vals = stLines[i].split(',').map(v => v.trim());
    const tripId = vals[0];
    const routeId = tripRouteMap[tripId];
    if (!routeId) continue;
    if (!stopTimesByRoute[routeId]) stopTimesByRoute[routeId] = {};
    if (!stopTimesByRoute[routeId][tripId]) stopTimesByRoute[routeId][tripId] = [];
    stopTimesByRoute[routeId][tripId].push({
      s: vals[3],
      a: vals[1] ? vals[1].substring(0, 5) : '',
      d: vals[2] ? vals[2].substring(0, 5) : '',
      q: parseInt(vals[4]) || 0,
    });
    stCount++;
  }
  console.log(`    ${stCount} stop_times`);

  return { routes, stopsMap, tripsByRoute, servicesDates, stopTimesByRoute };
}

function resolveStopName(stopsMap, stopId) {
  const info = stopsMap[stopId];
  let name = (info && info.name) || stopId;
  if (info && info.parent && stopsMap[info.parent]) name = stopsMap[info.parent].name;
  return name;
}

function buildLineFiles({ routes, stopsMap, tripsByRoute, servicesDates, stopTimesByRoute }) {
  if (!fs.existsSync(LINES_DIR)) fs.mkdirSync(LINES_DIR, { recursive: true });

  const lineIndex = [];
  let lineFileCount = 0;

  for (const route of routes) {
    const routeId = route.route_id;
    const hash = hashId(routeId);
    const routeTrips = tripsByRoute[routeId] || [];
    const routeStopTimes = stopTimesByRoute[routeId] || {};
    if (routeTrips.length === 0) continue;

    const region = detectRegion(route.route_long_name) || 'Grandes Lignes';
    const trainType = getTrainType(route.route_short_name, route.route_type);

    const repTrip = routeTrips.find(t => t.direction_id === '0') || routeTrips[0];
    const repStops = (routeStopTimes[repTrip.trip_id] || []).sort((a, b) => a.q - b.q);
    const stopsList = repStops.map(st => resolveStopName(stopsMap, st.s));

    lineIndex.push({
      id: routeId,
      h: hash,
      sn: route.route_short_name,
      ln: route.route_long_name,
      type: trainType,
      color: route.route_color || '0749FF',
      textColor: route.route_text_color || 'FFFFFF',
      region,
      stopsCount: stopsList.length,
      tripsCount: routeTrips.length,
      firstStop: stopsList[0] || '',
      lastStop: stopsList[stopsList.length - 1] || '',
    });

    const tripsData = [];
    for (const trip of routeTrips) {
      const sts = (routeStopTimes[trip.trip_id] || []).sort((a, b) => a.q - b.q);
      const dates = servicesDates[trip.service_id] || [];
      const stops = sts.map(st => ({ n: resolveStopName(stopsMap, st.s), a: st.a, d: st.d }));
      if (stops.length === 0) continue;
      tripsData.push({
        id: trip.trip_id,
        headsign: trip.trip_headsign || '',
        dir: parseInt(trip.direction_id) || 0,
        dates,
        stops,
      });
    }

    const lineDetail = {
      id: routeId,
      shortName: route.route_short_name,
      longName: route.route_long_name,
      type: trainType,
      color: route.route_color || '0749FF',
      textColor: route.route_text_color || 'FFFFFF',
      region,
      trips: tripsData,
    };

    fs.writeFileSync(path.join(LINES_DIR, `${hash}.json`), JSON.stringify(lineDetail));
    lineFileCount++;
  }

  const byRegion = {};
  lineIndex.forEach(line => {
    if (!byRegion[line.region]) byRegion[line.region] = [];
    byRegion[line.region].push(line);
  });
  const typeOrder = { 'TER': 0, 'Car TER': 1, 'Intercités': 2, 'TGV INOUI': 3, 'Navette': 4, 'Autre': 5 };
  for (const region of Object.keys(byRegion)) {
    byRegion[region].sort((a, b) => {
      const diff = (typeOrder[a.type] || 5) - (typeOrder[b.type] || 5);
      if (diff !== 0) return diff;
      return (a.sn || '').localeCompare(b.sn || '');
    });
  }

  const output = {
    generatedAt: new Date().toISOString(),
    source: 'SNCF Open Data GTFS',
    totalLines: lineIndex.length,
    regions: Object.keys(byRegion).sort(),
    byRegion,
  };
  fs.writeFileSync(path.join(OUT_DIR, 'sncf_lines.json'), JSON.stringify(output));
  console.log(`✅ sncf_lines.json — ${lineIndex.length} lignes, ${lineFileCount} fichiers detail`);
  return output.generatedAt;
}

function buildStationsIndex(generatedAt) {
  const files = fs.readdirSync(LINES_DIR).filter(f => f.endsWith('.json'));
  const stationMap = new Map();

  for (const file of files) {
    const data = JSON.parse(fs.readFileSync(path.join(LINES_DIR, file), 'utf-8'));
    const h = file.replace('.json', '');
    const lineInfo = {
      h,
      sn: data.shortName || '',
      ln: data.longName || '',
      color: data.color || '0749FF',
      textColor: data.textColor || 'FFFFFF',
      type: data.type || 'TER',
      region: data.region || '',
    };

    const seen = new Set();
    for (const trip of data.trips) {
      for (const stop of trip.stops) {
        const norm = normalizeStation(stop.n);
        if (!norm || seen.has(norm)) continue;
        seen.add(norm);
        if (!stationMap.has(norm)) stationMap.set(norm, { name: stop.n, lineKeys: new Set(), lines: [] });
        const entry = stationMap.get(norm);
        if (!entry.lineKeys.has(h)) {
          entry.lineKeys.add(h);
          entry.lines.push(lineInfo);
        }
      }
    }
  }

  const names = [];
  const stations = {};
  for (const [norm, entry] of stationMap) {
    names.push(entry.name);
    stations[norm] = { name: entry.name, lines: entry.lines };
  }
  names.sort((a, b) => a.localeCompare(b, 'fr'));

  fs.writeFileSync(path.join(OUT_DIR, 'sncf_stations.json'), JSON.stringify({ generatedAt, names, stations }));
  console.log(`✅ sncf_stations.json — ${names.length} gares`);
}

async function main() {
  console.log('📦 Build des donnees SNCF...');
  if (fs.existsSync(OUT_DIR)) fs.rmSync(OUT_DIR, { recursive: true, force: true });
  fs.mkdirSync(OUT_DIR, { recursive: true });

  const gtfsDir = await downloadAndExtract();
  try {
    const gtfs = readGtfs(gtfsDir);
    const generatedAt = buildLineFiles(gtfs);
    buildStationsIndex(generatedAt);
  } finally {
    fs.rmSync(gtfsDir, { recursive: true, force: true });
  }
  console.log(`\n✅ Termine. Sortie : ${OUT_DIR}`);
}

main().catch(err => {
  console.error('❌ Echec du build :', err);
  process.exit(1);
});

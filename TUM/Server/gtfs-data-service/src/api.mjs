import { createServer } from 'node:http';
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { planItineraries } from './itineraries.mjs';
import { queryPlannerTimetable, queryPlannerDepartures, queryNextRouteTrips, queryNearbyStops, nearbyPredicate, PlannerDataError } from './web-planner-data.mjs';
import { queryMapData } from './public-map-data.mjs';
import { enrichRouteDisplayNames } from './route-display-names.mjs';
import { enrichStopCities } from './stop-cities.mjs';
import { enrichTripDisplayHeadsigns, enrichDirectionDisplayNames } from './trip-display-headsigns.mjs';

const DAYS = ['sunday', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday'];
const VERSION = /^[a-f0-9]{64}$/;
const MAX_RESPONSE_BYTES = 8 * 1024 * 1024;
const DEMO_ASSETS = new Map([
  ['/', ['index.html', 'text/html; charset=utf-8']],
  ['/test', ['index.html', 'text/html; charset=utf-8']],
  ['/test/', ['index.html', 'text/html; charset=utf-8']],
  ['/test/app.js', ['app.js', 'text/javascript; charset=utf-8']],
  ['/test/style.css', ['style.css', 'text/css; charset=utf-8']],
]);

class ApiError extends Error {
  constructor(status, code, message) { super(message); this.status = status; this.code = code; }
}
function bad(message) { throw new ApiError(400, 'invalid_request', message); }
function one(params, name) {
  if (params.getAll(name).length > 1) bad(`Duplicate parameter: ${name}`);
  return params.get(name);
}
function required(params, name) {
  const value = one(params, name);
  if (!value || value.length > 1024) bad(`Missing or invalid parameter: ${name}`);
  return value;
}
function integer(params, name, fallback, max) {
  const raw = one(params, name);
  if (raw === null) return fallback;
  if (!/^\d+$/.test(raw)) bad(`Invalid ${name}`);
  const n = Number(raw);
  if (!Number.isSafeInteger(n) || n > max || (name === 'limit' && n === 0)) bad(`Invalid ${name}`);
  return n;
}
function day(params) {
  const raw = required(params, 'service_date');
  if (!/^\d{4}-\d{2}-\d{2}$/.test(raw)) bad('service_date must be YYYY-MM-DD');
  const date = new Date(`${raw}T12:00:00Z`);
  if (Number.isNaN(date.getTime()) || date.toISOString().slice(0, 10) !== raw) bad('Invalid service_date');
  return { raw, compact: raw.replaceAll('-', ''), weekday: DAYS[date.getUTCDay()] };
}
function clock(params) {
  const raw = one(params, 'from') ?? '00:00:00';
  if (!/^\d{1,3}:[0-5]\d:[0-5]\d$/.test(raw)) bad('from must be a GTFS HH:mm:ss time');
  const [h, m, s] = raw.split(':').map(Number);
  if (h > 167) bad('from exceeds the prototype range (167:59:59)');
  return h * 3600 + m * 60 + s;
}
function activeServices(date) {
  // weekday is selected exclusively from DAYS, never from request text.
  return `WITH active_services AS (
    SELECT service_id FROM calendar WHERE start_date <= ? AND end_date >= ? AND ${date.weekday} = 1
    UNION SELECT service_id FROM calendar_dates WHERE date = ? AND exception_type = 1
    EXCEPT SELECT service_id FROM calendar_dates WHERE date = ? AND exception_type = 2
  )`;
}
function calendarBindings(date) { return [date.compact, date.compact, date.compact, date.compact]; }
function loadManifest(dataDir, networkId, version) {
  if (version !== null && !VERSION.test(version)) bad('Invalid version');
  const file = version === null ? path.join(dataDir, 'current.json') : path.join(dataDir, 'versions', `${version}.json`);
  let manifest;
  try { manifest = JSON.parse(readFileSync(file, 'utf8')); }
  catch (err) {
    if (err.code === 'ENOENT') throw new ApiError(version ? 404 : 503, 'version_unavailable', 'No imported data for this version');
    throw new ApiError(503, 'invalid_manifest', 'Imported data is unavailable');
  }
  if (manifest.networkId !== networkId) throw new ApiError(404, 'network_not_found', 'Unknown network');
  if (manifest.schemaVersion !== 1 || !VERSION.test(manifest.version) || (version && manifest.version !== version)) {
    throw new ApiError(503, 'invalid_manifest', 'Unsupported data version');
  }
  return manifest;
}
function exists(db, table, column, id) {
  // table/column are constants at call sites; identifiers are bound values.
  if (!db.prepare(`SELECT 1 FROM ${table} WHERE ${column} = ? LIMIT 1`).get(id)) {
    throw new ApiError(404, 'not_found', `Unknown ${column}`);
  }
}

// Match the app's diacritic-insensitive stop suggestions without changing raw
// identifiers or metadata. Name mode additionally uses Unicode case folding
// for the itinerary field's caseInsensitive comparison.
function foldedSearch(value, nameMode = false) {
  const folded = String(value ?? '').normalize('NFD').replace(/\p{M}/gu, '').toLowerCase();
  const caseExpansions = { 'ß': 'ss', 'ς': 'σ', 'ſ': 's', 'ﬀ': 'ff', 'ﬁ': 'fi', 'ﬂ': 'fl', 'ﬃ': 'ffi', 'ﬄ': 'ffl', 'ﬅ': 'st', 'ﬆ': 'st' };
  return nameMode ? folded.replace(/[ßςſﬀﬁﬂﬃﬄﬅﬆ]/gu, character => caseExpansions[character]) : folded;
}

function stopSearchScore(query, mode) {
  const key = foldedSearch(query, mode === 'name').trim();
  const normalizedQuery = key.replace(/\s+/gu, ' ');
  let tokens = key.split(/[^\p{L}\p{N}]+/u).filter(token => [...token].length >= 2);
  if (!tokens.length && key) tokens = [key];
  return (name, code, description) => {
    const normalizedName = foldedSearch(name, mode === 'name');
    if (mode === 'name') {
      if (!normalizedName.includes(key)) return -1;
    } else {
      const haystack = foldedSearch([name, code, description].filter(value => value !== null).join(' ')).replace(/\s+/gu, ' ').trim();
      if (!tokens.every(token => haystack.includes(token))) return -1;
    }
    const rankedName = mode === 'name' ? normalizedName : normalizedName.replace(/\s+/gu, ' ').trim();
    const rankedQuery = mode === 'name' ? key : normalizedQuery;
    return rankedName === rankedQuery ? 0 : rankedName.startsWith(rankedQuery) ? 1 : 2;
  };
}

/** Pure request dispatch for the local read-only prototype. No Supabase dependency. */
export function queryApi({ dataDir, networkId, cityLookup }, requestUrl) {
  const url = new URL(requestUrl, 'http://localhost');
  let parts;
  try { parts = url.pathname.split('/').filter(Boolean).map(decodeURIComponent); }
  catch { bad('Invalid path encoding'); }
  if (parts.length === 1 && parts[0] === 'health') return { status: 'ok', prototype: true };
  if (parts[0] !== 'v1' || parts[1] !== 'networks' || parts[2] !== networkId || parts.length < 4) {
    throw new ApiError(404, 'not_found', 'Unknown endpoint');
  }
  const resource = parts[3];
  const manifest = loadManifest(dataDir, networkId, one(url.searchParams, 'version'));
  if (resource === 'manifest' && parts.length === 4) return manifest;
  const common = { networkId, version: manifest.version, generatedAt: manifest.generatedAt };
  const limit = integer(url.searchParams, 'limit', 100, 1000);
  const offset = integer(url.searchParams, 'offset', 0, 10_000_000);
  const page = (rows) => ({ ...common, items: rows.slice(0, limit), hasMore: rows.length > limit });
  let db;
  try {
    db = new DatabaseSync(path.join(dataDir, 'versions', `${manifest.version}.sqlite`), { readOnly: true });
    db.exec('PRAGMA query_only=ON; PRAGMA cache_size=-8192;');
    const routePage = rows => {
      const result = page(rows);
      result.items = enrichRouteDisplayNames(db, networkId, result.items);
      return result;
    };
    const enrichStops = rows => enrichStopCities(db, networkId, rows, cityLookup ? { lookup: cityLookup } : undefined);
    const enrichTrips = rows => enrichTripDisplayHeadsigns(db, networkId, rows);
    const tripPage = rows => {
      const result = page(rows);
      result.items = enrichTrips(result.items);
      return result;
    };
    const stopPage = rows => {
      const result = page(rows);
      result.items = enrichStops(result.items);
      return result;
    };
    if (resource === 'map-data' && parts.length === 4) return { ...common, ...queryMapData(db, { enrichStops }) };
    const projection = { 'planner-timetable': queryPlannerTimetable, 'planner-departures': queryPlannerDepartures, 'next-route-trips': queryNextRouteTrips, 'nearby-stops': queryNearbyStops }[resource];
    if (projection && parts.length === 4) {
      try {
        const result = projection(db, url.searchParams, manifest.timezone);
        if (resource === 'nearby-stops') result.items = enrichStops(result.items);
        if (resource === 'planner-timetable') {
          result.stopTimes = enrichStops(result.stopTimes);
          result.trips = enrichTrips(result.trips);
        }
        if (resource === 'planner-departures' || resource === 'next-route-trips') result.items = enrichTrips(result.items);
        return { ...common, ...result };
      }
      catch (error) {
        if (error instanceof PlannerDataError) throw new ApiError(error.status, error.code, error.message);
        throw error;
      }
    }
    if (resource === 'route-shape-index' && parts.length === 4) {
      return page(db.prepare(`SELECT DISTINCT route_id, shape_id FROM trips WHERE shape_id IS NOT NULL
        ORDER BY route_id, shape_id LIMIT ? OFFSET ?`).all(limit + 1, offset));
    }
    if (resource === 'stop-route-index' && parts.length === 4) {
      return page(db.prepare(`SELECT DISTINCT st.stop_id, t.route_id FROM stop_times st
        JOIN trips t ON t.trip_id = st.trip_id ORDER BY st.stop_id, t.route_id LIMIT ? OFFSET ?`).all(limit + 1, offset));
    }
    if (resource === 'shapes' && parts.length === 4) {
      const route = one(url.searchParams, 'route_id');
      if (route !== null) exists(db, 'routes', 'route_id', route);
      return page(db.prepare(`SELECT * FROM shapes ${route === null ? '' : 'WHERE shape_id IN (SELECT shape_id FROM trips WHERE route_id = ?)'}
        ORDER BY shape_id, shape_pt_sequence LIMIT ? OFFSET ?`).all(...(route === null ? [] : [route]), limit + 1, offset));
    }
    if (resource === 'itineraries' && parts.length === 4) {
      const stopIds = name => {
        const values = url.searchParams.getAll(name);
        if (!values.length || values.length > 40 || values.some(value => !value || value.length > 1024)) bad(`Invalid ${name}`);
        for (const id of values) exists(db, 'stops', 'stop_id', id);
        return [...new Set(values)];
      };
      const date = day(url.searchParams);
      const result = planItineraries(db, { networkId, origins: stopIds('origin_stop_id'), destinations: stopIds('destination_stop_id'),
        from: clock(url.searchParams), maxTransfers: integer(url.searchParams, 'max_transfers', 2, 2),
        limit: integer(url.searchParams, 'limit', 10, 20), serviceDate: date.raw,
        activeServicesSQL: activeServices(date), calendarBindings: calendarBindings(date) });
      if (networkId === 'IDFM') {
        const segments = enrichTrips(result.items.flatMap(item => item.segments));
        let index = 0;
        for (const item of result.items) item.segments = item.segments.map(() => segments[index++]);
      }
      return { ...common, ...result, hasMore: false };
    }
    if (resource === 'routes' && parts.length === 4) {
      return routePage(db.prepare('SELECT * FROM routes ORDER BY route_id LIMIT ? OFFSET ?').all(limit + 1, offset));
    }
    if (resource === 'route' && parts.length === 4) {
      const routeId = required(url.searchParams, 'route_id');
      const route = db.prepare('SELECT * FROM routes WHERE route_id = ?').get(routeId);
      if (!route) throw new ApiError(404, 'route_not_found', 'Unknown route_id');
      return { ...common, route: enrichRouteDisplayNames(db, networkId, [route])[0] };
    }
    if (['trip-service', 'trip-calendar'].includes(resource) && parts.length === 4) {
      const tripId = required(url.searchParams, 'trip_id');
      const trip = db.prepare('SELECT service_id FROM trips WHERE trip_id = ?').get(tripId);
      if (!trip) throw new ApiError(404, 'trip_not_found', 'Unknown trip_id');
      if (resource === 'trip-service') {
        const date = day(url.searchParams);
        const runs = !!db.prepare(`${activeServices(date)} SELECT 1 FROM active_services WHERE service_id = ?`)
          .get(...calendarBindings(date), trip.service_id);
        return { ...common, tripId, serviceDate: date.raw, runs };
      }
      const calendar = db.prepare('SELECT * FROM calendar WHERE service_id = ?').get(trip.service_id) ?? null;
      const rows = db.prepare('SELECT * FROM calendar_dates WHERE service_id = ? ORDER BY date LIMIT ? OFFSET ?')
        .all(trip.service_id, limit + 1, offset);
      return { ...common, tripId, serviceId: trip.service_id, calendar,
        calendarDates: rows.slice(0, limit), hasMore: rows.length > limit };
    }
    if (resource === 'agencies' && parts.length === 4) {
      return page(db.prepare('SELECT * FROM agency ORDER BY agency_id LIMIT ? OFFSET ?').all(limit + 1, offset));
    }
    if (resource === 'stops' && parts.length === 4) {
      const query = one(url.searchParams, 'query') ?? '';
      if (query.length > 200) bad('query too long');
      // Instr is a literal search, avoiding wildcards accidentally broadening a search.
      return stopPage(db.prepare(`SELECT * FROM stops
        WHERE ? = '' OR instr(lower(stop_name), lower(?)) > 0 OR stop_id = ?
        ORDER BY stop_name, stop_id LIMIT ? OFFSET ?`).all(query, query, query, limit + 1, offset));
    }
    if (resource === 'stop-bounds' && parts.length === 4) {
      const bounds = db.prepare(`SELECT COUNT(*) AS count, MIN(stop_lat) AS minLat, MAX(stop_lat) AS maxLat,
        MIN(stop_lon) AS minLon, MAX(stop_lon) AS maxLon, AVG(stop_lat) AS centerLat, AVG(stop_lon) AS centerLon
        FROM stops WHERE stop_lat IS NOT NULL AND stop_lon IS NOT NULL`).get();
      return { ...common, ...bounds };
    }
    if (resource === 'stop-search' && parts.length === 4) {
      const query = required(url.searchParams, 'query');
      const mode = one(url.searchParams, 'mode') ?? 'map';
      if (!query.trim() || query.length > 256 || !['map', 'name'].includes(mode) || limit > 200) bad('Invalid stop search');
      db.function('gtfs_stop_search_score', { deterministic: true }, stopSearchScore(query, mode));
      let near;
      if (['lat', 'lon', 'radius'].some(key => url.searchParams.has(key))) {
        try { near = nearbyPredicate(db, url.searchParams); }
        catch (error) { if (error instanceof PlannerDataError) throw new ApiError(error.status, error.code, error.message); throw error; }
      }
      // A bounded, ranked suggestion page; never materialize the whole stop
      // catalogue in the client. No FTS migration/reimport is needed.
      const rows = db.prepare(`WITH ranked AS MATERIALIZED (
        SELECT *, gtfs_stop_search_score(stop_name, stop_code, stop_desc) AS search_rank
        FROM stops WHERE stop_lat IS NOT NULL AND stop_lon IS NOT NULL
        ${mode === 'name' ? 'AND stop_name IS NOT NULL AND COALESCE(location_type, 0) = 0' : ''}
        ${near ? 'AND stop_lat BETWEEN ? AND ? AND stop_distance(stop_lat, stop_lon) <= ?' : ''}
      ) SELECT * FROM ranked WHERE search_rank >= 0
      ORDER BY search_rank, stop_name, stop_id LIMIT ? OFFSET ?`).all(...(near ? [near.minLat, near.maxLat, near.radius] : []), limit + 1, offset);
      return stopPage(rows.map(({ search_rank: _rank, ...row }) => row));
    }
    if (resource === 'directions' && parts.length === 4) {
      const route = required(url.searchParams, 'route_id');
      exists(db, 'routes', 'route_id', route);
      // Keep all feed destinations, including services inactive on a selected
      // date. A missing direction is the conventional outbound direction 0.
      const rows = db.prepare(`WITH names AS (
        SELECT DISTINCT COALESCE(t.direction_id, 0) AS direction_id,
          COALESCE(NULLIF(TRIM(t.trip_headsign), ''),
            (SELECT NULLIF(TRIM(s.stop_name), '') FROM stop_times st
              JOIN stops s ON s.stop_id = st.stop_id
              WHERE st.trip_id = t.trip_id ORDER BY st.stop_sequence DESC LIMIT 1)
          ) AS terminus_name
        FROM trips t WHERE t.route_id = ?
      ), directions AS (SELECT DISTINCT direction_id FROM names)
      SELECT d.direction_id,
        (SELECT json_group_array(terminus_name) FROM (
          SELECT terminus_name FROM names
          WHERE direction_id = d.direction_id AND terminus_name IS NOT NULL
          ORDER BY terminus_name
        )) AS terminus_names
      FROM directions d ORDER BY d.direction_id LIMIT ? OFFSET ?`).all(route, limit + 1, offset);
      const result = page(rows.map((row) => ({ direction_id: row.direction_id, terminus_names: JSON.parse(row.terminus_names) })));
      result.items = enrichDirectionDisplayNames(db, networkId, route, result.items);
      return result;
    }
    if (resource === 'route-patterns' && parts.length === 4) {
      const route = required(url.searchParams, 'route_id');
      exists(db, 'routes', 'route_id', route);
      return tripPage(db.prepare(`SELECT MIN(trip_id) AS trip_id, COALESCE(direction_id, 0) AS direction_id, trip_headsign
        FROM trips WHERE route_id = ? GROUP BY COALESCE(direction_id, 0), trip_headsign
        ORDER BY direction_id, trip_headsign, trip_id LIMIT ? OFFSET ?`).all(route, limit + 1, offset));
    }
    if (resource === 'route-stops' && parts.length === 4) {
      const route = required(url.searchParams, 'route_id');
      exists(db, 'routes', 'route_id', route);
      // This is the line's map catalogue, not a single trip's exact sequence.
      // /trip remains authoritative for a particular departure's timeline.
      return stopPage(db.prepare(`WITH route_stops AS (
        SELECT st.stop_id, MIN(st.stop_sequence) AS stop_sequence
        FROM trips t JOIN stop_times st ON st.trip_id = t.trip_id
        WHERE t.route_id = ? GROUP BY st.stop_id
      )
      SELECT s.*, rs.stop_sequence FROM route_stops rs
      JOIN stops s ON s.stop_id = rs.stop_id
      ORDER BY rs.stop_sequence, s.stop_id LIMIT ? OFFSET ?`).all(route, limit + 1, offset));
    }
    if (resource === 'route-shapes' && parts.length === 4) {
      const route = required(url.searchParams, 'route_id');
      exists(db, 'routes', 'route_id', route);
      return page(db.prepare(`SELECT s.* FROM shapes s
        WHERE s.shape_id IN (SELECT DISTINCT shape_id FROM trips WHERE route_id = ? AND shape_id IS NOT NULL)
        ORDER BY s.shape_id, s.shape_pt_sequence LIMIT ? OFFSET ?`).all(route, limit + 1, offset));
    }
    if (resource === 'stop-routes' && parts.length === 4) {
      const stop = required(url.searchParams, 'stop_id');
      exists(db, 'stops', 'stop_id', stop);
      return routePage(db.prepare(`SELECT r.* FROM routes r
        WHERE r.route_id IN (
          SELECT DISTINCT t.route_id FROM stop_times st
          JOIN trips t ON t.trip_id = st.trip_id WHERE st.stop_id = ?
        ) ORDER BY r.route_id LIMIT ? OFFSET ?`).all(stop, limit + 1, offset));
    }
    if (resource === 'stop-routes-batch' && parts.length === 4) {
      const requested = url.searchParams.getAll('stop_id');
      if (!requested.length || requested.length > 100 || requested.some(id => !id || id.length > 1024)) {
        bad('stop_id must contain between 1 and 100 valid identifiers');
      }
      const ids = [...new Set(requested)].sort();
      const placeholders = ids.map(() => '?').join(',');
      const known = db.prepare(`SELECT stop_id FROM stops WHERE stop_id IN (${placeholders})`).all(...ids);
      if (known.length !== ids.length) throw new ApiError(404, 'not_found', 'Unknown stop_id');
      // Page distinct stop/route associations, not groups. Even a hub with more
      // than 1,000 routes remains complete through pagination. Every requested
      // stop is present on every page; clients merge pages before caching empties.
      const rows = db.prepare(`WITH links AS (
        SELECT DISTINCT st.stop_id, t.route_id FROM stop_times st
        JOIN trips t ON t.trip_id = st.trip_id WHERE st.stop_id IN (${placeholders})
      ) SELECT links.stop_id, r.* FROM links JOIN routes r ON r.route_id = links.route_id
        ORDER BY links.stop_id, r.route_id LIMIT ? OFFSET ?`).all(...ids, limit + 1, offset);
      const groups = new Map(ids.map(id => [id, { stop_id: id, routes: [] }]));
      for (const { stop_id, ...route } of enrichRouteDisplayNames(db, networkId, rows.slice(0, limit))) groups.get(stop_id).routes.push(route);
      return { ...common, items: [...groups.values()], hasMore: rows.length > limit };
    }
    if (resource === 'departures' && parts.length === 4) {
      const stop = required(url.searchParams, 'stop_id');
      const date = day(url.searchParams);
      const from = clock(url.searchParams);
      exists(db, 'stops', 'stop_id', stop);
      const rows = db.prepare(`${activeServices(date)}
        SELECT st.*, t.route_id, t.service_id, t.trip_headsign, t.direction_id,
          r.route_short_name, r.route_long_name, r.route_color, r.route_text_color, r.route_type,
          s.stop_name, s.stop_desc, s.stop_lat, s.stop_lon, s.parent_station, ? AS service_date
        FROM stop_times st JOIN trips t ON t.trip_id = st.trip_id
        JOIN routes r ON r.route_id = t.route_id JOIN stops s ON s.stop_id = st.stop_id
        WHERE st.stop_id = ? AND st.departure_seconds >= ? AND COALESCE(st.pickup_type, 0) <> 1
          AND t.service_id IN (SELECT service_id FROM active_services)
        ORDER BY st.departure_seconds, st.trip_id, st.stop_sequence LIMIT ? OFFSET ?`)
        .all(...calendarBindings(date), date.raw, stop, from, limit + 1, offset);
      const result = stopPage(rows);
      result.items = enrichTrips(result.items);
      return result;
    }
    if (resource === 'trips' && parts.length === 4) {
      const route = required(url.searchParams, 'route_id');
      const date = day(url.searchParams);
      const direction = one(url.searchParams, 'direction_id');
      if (direction !== null && !['0', '1'].includes(direction)) bad('direction_id must be 0 or 1');
      exists(db, 'routes', 'route_id', route);
      const rows = db.prepare(`${activeServices(date)}
        SELECT t.*,
          (SELECT departure_time FROM stop_times st WHERE st.trip_id = t.trip_id AND departure_seconds IS NOT NULL ORDER BY stop_sequence LIMIT 1) AS first_departure_time,
          (SELECT departure_seconds FROM stop_times st WHERE st.trip_id = t.trip_id AND departure_seconds IS NOT NULL ORDER BY stop_sequence LIMIT 1) AS first_departure_seconds,
          (SELECT arrival_time FROM stop_times st WHERE st.trip_id = t.trip_id ORDER BY stop_sequence DESC LIMIT 1) AS last_arrival_time
        FROM trips t WHERE route_id = ? AND service_id IN (SELECT service_id FROM active_services)
          ${direction === null ? '' : 'AND COALESCE(direction_id, 0) = ?'}
        ORDER BY first_departure_seconds IS NULL, first_departure_seconds, trip_id LIMIT ? OFFSET ?`)
        .all(...calendarBindings(date), route, ...(direction === null ? [] : [Number(direction)]), limit + 1, offset);
      return tripPage(rows);
    }
    // Query IDs also support literal "." and "..", which URL paths normalize.
    if ((resource === 'trip' && parts.length === 4) || (resource === 'trips' && parts.length === 5)) {
      const tripId = resource === 'trip' ? required(url.searchParams, 'trip_id') : parts[4];
      const trip = db.prepare('SELECT * FROM trips WHERE trip_id = ?').get(tripId);
      if (!trip) throw new ApiError(404, 'trip_not_found', 'Unknown trip_id');
      const stopTimes = db.prepare(`SELECT st.*, s.stop_name, s.stop_desc, s.stop_lat, s.stop_lon, s.parent_station, s.stop_timezone, s.location_type
        FROM stop_times st JOIN stops s ON s.stop_id = st.stop_id
        WHERE st.trip_id = ? ORDER BY st.stop_sequence LIMIT 10001`).all(tripId);
      if (stopTimes.length > 10000) throw new ApiError(422, 'trip_too_large', 'Trip exceeds prototype response limit');
      // Current imports reject frequency-based feeds. Keep the contract explicit
      // and compatible with a future importer that adds this optional GTFS table.
      const frequencies = db.prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'frequencies'").get()
        ? db.prepare('SELECT * FROM frequencies WHERE trip_id = ? ORDER BY start_time LIMIT 101').all(tripId) : [];
      return { ...common, trip: enrichTrips([trip])[0], stopTimes: enrichStops(stopTimes), frequencies: frequencies.slice(0, 100), frequenciesComplete: frequencies.length <= 100 };
    }
    if ((resource === 'shape' && parts.length === 4) || (resource === 'shapes' && parts.length === 5)) {
      const shapeId = resource === 'shape' ? required(url.searchParams, 'shape_id') : parts[4];
      exists(db, 'shapes', 'shape_id', shapeId);
      return page(db.prepare('SELECT * FROM shapes WHERE shape_id = ? ORDER BY shape_pt_sequence LIMIT ? OFFSET ?')
        .all(shapeId, limit + 1, offset));
    }
    throw new ApiError(404, 'not_found', 'Unknown endpoint');
  } finally { db?.close(); }
}

export function createApiServer(options) {
  const server = createServer((req, res) => {
    let status = 200;
    let body;
    let contentType = 'application/json; charset=utf-8';
    try {
      if (req.method !== 'GET') throw new ApiError(405, 'method_not_allowed', 'Only GET is supported');
      if ((req.url?.length ?? 0) > 8192) throw new ApiError(414, 'url_too_long', 'Request URL too long');
      const pathname = new URL(req.url ?? '/', 'http://localhost').pathname;
      const asset = DEMO_ASSETS.get(pathname);
      if (asset) {
        body = readFileSync(new URL(`../public/${asset[0]}`, import.meta.url), 'utf8');
        contentType = asset[1];
      } else if (pathname === '/demo-config') {
        body = JSON.stringify({ networkId: options.networkId });
      } else {
        body = JSON.stringify(queryApi(options, req.url ?? '/'));
      }
      if (Buffer.byteLength(body) > MAX_RESPONSE_BYTES) throw new ApiError(413, 'response_too_large', 'Response exceeds prototype limit');
    } catch (err) {
      status = Number.isInteger(err.status) && err.status >= 400 && err.status <= 599 ? err.status : 503;
      contentType = 'application/json; charset=utf-8';
      body = JSON.stringify({ error: { code: err instanceof ApiError || err.code === 'search_too_large' ? err.code : 'data_unavailable',
        message: err instanceof ApiError || err.code === 'search_too_large' ? err.message : 'Imported data is unavailable' } });
    }
    res.writeHead(status, { 'Content-Type': contentType,
      'Content-Length': Buffer.byteLength(body), 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff',
      'Content-Security-Policy': "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'self'; frame-ancestors 'none'",
      ...(status === 405 ? { Allow: 'GET' } : {}) });
    res.end(body);
  });
  server.requestTimeout = 15000;
  server.headersTimeout = 10000;
  return server;
}

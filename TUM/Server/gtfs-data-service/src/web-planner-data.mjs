/** Bounded timetable projections for the web planner. All data belongs to the pinned snapshot. */
export class PlannerDataError extends Error {
  constructor(message, status = 400, code = 'invalid_request') { super(message); this.status = status; this.code = code; }
}
const invalid = message => { throw new PlannerDataError(message); };
const DAYS = ['sunday', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday'];
function value(p, name, fallback = null) {
  if (p.getAll(name).length > 1) invalid(`Duplicate ${name}`);
  return p.get(name) ?? fallback;
}
function integer(p, name, fallback, min, max) {
  const raw = value(p, name); if (raw === null) return fallback;
  if (!/^\d+$/.test(raw) || Number(raw) < min || Number(raw) > max) invalid(`Invalid ${name}`);
  return Number(raw);
}
function time(p, name, fallback) {
  const raw = value(p, name, fallback);
  if (!/^\d{1,3}:[0-5]\d:[0-5]\d$/.test(raw)) invalid(`Invalid ${name}`);
  const [h, m, s] = raw.split(':').map(Number);
  if (h > 167) invalid(`Invalid ${name}`);
  return h * 3600 + m * 60 + s;
}
function date(p) {
  const raw = value(p, 'service_date');
  if (!/^\d{4}-\d{2}-\d{2}$/.test(raw ?? '') || !Number.isFinite(Date.parse(`${raw}T12:00:00Z`)) || new Date(`${raw}T12:00:00Z`).toISOString().slice(0, 10) !== raw) invalid('Invalid service_date');
  return raw;
}
function shift(day, count) { return new Date(Date.parse(`${day}T12:00:00Z`) + count * 86400000).toISOString().slice(0, 10); }
function active(day) {
  const compact = day.replaceAll('-', '');
  return { sql: `WITH active_services AS (
    SELECT service_id FROM calendar WHERE start_date <= ? AND end_date >= ? AND ${DAYS[new Date(`${day}T12:00:00Z`).getUTCDay()]} = 1
    UNION SELECT service_id FROM calendar_dates WHERE date = ? AND exception_type = 1
    EXCEPT SELECT service_id FROM calendar_dates WHERE date = ? AND exception_type = 2
  )`, bindings: [compact, compact, compact, compact] };
}
function stopIds(db, p) {
  const values = p.getAll('stop_id');
  if (!values.length || values.length > 80 || values.some(id => !id || id.length > 1024)) invalid('Invalid stop_id');
  const ids = [...new Set(values)];
  const placeholders = ids.map(() => '?').join(',');
  if (db.prepare(`SELECT COUNT(*) AS n FROM stops WHERE stop_id IN (${placeholders})`).get(...ids).n !== ids.length) throw new PlannerDataError('Unknown stop_id', 404, 'not_found');
  return { ids, placeholders };
}
function modes(p) {
  const requested = p.getAll('mode');
  if (requested.length > 4 || requested.some(v => !['bus', 'tram', 'metro', 'train'].includes(v))) invalid('Invalid mode');
  const clauses = {
    bus: '(r.route_type IN (3,11,800) OR r.route_type BETWEEN 200 AND 209 OR r.route_type BETWEEN 700 AND 716)',
    tram: '(r.route_type = 0 OR r.route_type BETWEEN 900 AND 906)',
    metro: '(r.route_type IN (1,109) OR r.route_type BETWEEN 400 AND 405)',
    train: '(r.route_type IN (2,300) OR (r.route_type BETWEEN 100 AND 117 AND r.route_type <> 109))',
  };
  return `(${[...new Set(requested.length ? requested : Object.keys(clauses))].map(mode => clauses[mode]).join(' OR ')})`;
}
export function queryPlannerTimetable(db, p) {
  const day = date(p), from = time(p, 'from', '00:00:00'), until = time(p, 'until', '04:00:00');
  if (until < from || until - from > 6 * 3600) invalid('Invalid timetable window');
  const limit = integer(p, 'limit', 220, 1, 220), stops = stopIds(db, p), services = active(day);
  const candidates = db.prepare(`${services.sql}, candidates AS (
    SELECT st.trip_id, MIN(COALESCE(st.departure_seconds, st.arrival_seconds)) AS first_event
    FROM stop_times st JOIN trips t ON t.trip_id = st.trip_id JOIN routes r ON r.route_id = t.route_id
    WHERE st.stop_id IN (${stops.placeholders}) AND t.service_id IN (SELECT service_id FROM active_services)
      AND (st.departure_seconds BETWEEN ? AND ? OR st.arrival_seconds BETWEEN ? AND ?) AND ${modes(p)}
    GROUP BY st.trip_id
  ) SELECT t.*, r.route_short_name, r.route_long_name, r.route_color, r.route_text_color, r.route_type, c.first_event
    FROM candidates c JOIN trips t ON t.trip_id = c.trip_id JOIN routes r ON r.route_id = t.route_id
    ORDER BY c.first_event, t.trip_id LIMIT ?`).all(...services.bindings, ...stops.ids, from, until, from, until, limit + 1);
  const trips = candidates.slice(0, limit).map(row => ({ ...row, service_date: day }));
  if (!trips.length) return { trips: [], stopTimes: [], transfers: [], limited: false, hasMore: false };
  const marks = trips.map(() => '?').join(',');
  const stopTimes = db.prepare(`SELECT st.*, s.stop_name, s.stop_desc, s.stop_lat, s.stop_lon, s.parent_station, s.stop_timezone, s.location_type
    FROM stop_times st JOIN stops s ON s.stop_id = st.stop_id WHERE st.trip_id IN (${marks})
    ORDER BY st.trip_id, st.stop_sequence LIMIT 20001`).all(...trips.map(t => t.trip_id));
  if (stopTimes.length > 20000) throw new PlannerDataError('Timetable exceeds the supported size', 422, 'search_too_large');
  const transferIds = [...new Set(stopTimes.flatMap(row => [row.stop_id, row.parent_station].filter(Boolean)))];
  const transfers = [];
  for (let i = 0; i < transferIds.length; i += 200) {
    const batch = transferIds.slice(i, i + 200);
    transfers.push(...db.prepare(`SELECT * FROM transfers WHERE from_stop_id IN (${batch.map(() => '?').join(',')}) LIMIT ?`).all(...batch, 20001 - transfers.length));
    if (transfers.length > 20000) throw new PlannerDataError('Transfers exceed the supported size', 422, 'search_too_large');
  }
  return { trips, stopTimes, transfers, limited: candidates.length > limit, hasMore: false };
}
export function queryPlannerDepartures(db, p) {
  const first = date(p), from = time(p, 'from', '00:00:00'), count = integer(p, 'days', 7, 0, 8), stops = stopIds(db, p), mode = modes(p);
  const items = [];
  for (let d = 0; d <= count; d++) {
    const day = shift(first, d), services = active(day);
    const rows = db.prepare(`${services.sql} SELECT st.trip_id, t.route_id, st.stop_id, st.departure_time, st.departure_seconds, ? AS service_date
      FROM stop_times st JOIN trips t ON t.trip_id = st.trip_id JOIN routes r ON r.route_id = t.route_id
      WHERE st.stop_id IN (${stops.placeholders}) AND t.service_id IN (SELECT service_id FROM active_services)
        AND COALESCE(st.pickup_type, 0) = 0 AND st.departure_seconds >= ? AND ${mode}
      ORDER BY st.departure_seconds, st.trip_id, st.stop_sequence LIMIT ?`)
      .all(...services.bindings, day, ...stops.ids, d ? 0 : from, 10001 - items.length);
    items.push(...rows);
    if (items.length > 10000) return { items: items.slice(0, 10000), limited: true, hasMore: false };
  }
  return { items, limited: false, hasMore: false };
}
function serviceBase(day, timezone) {
  const [year, month, date] = day.split('-').map(Number), desired = Date.UTC(year, month - 1, date, 12);
  let absolute = desired;
  const format = new Intl.DateTimeFormat('en-GB', { timeZone: timezone, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23' });
  for (let i = 0; i < 4; i++) {
    const parts = Object.fromEntries(format.formatToParts(new Date(absolute)).map(row => [row.type, row.value]));
    const difference = desired - Date.UTC(Number(parts.year), Number(parts.month) - 1, Number(parts.day), Number(parts.hour), Number(parts.minute), Number(parts.second));
    absolute += difference; if (!difference) break;
  }
  return absolute / 1000 - 43200;
}
export function queryNextRouteTrips(db, p, timezone = 'Europe/Paris') {
  const route = value(p, 'route_id'); if (!route || route.length > 1024) invalid('Invalid route_id');
  if (!db.prepare('SELECT 1 FROM routes WHERE route_id = ?').get(route)) throw new PlannerDataError('Unknown route_id', 404, 'not_found');
  const first = date(p), from = time(p, 'from', '00:00:00'), days = integer(p, 'lookahead_days', 120, 0, 120), limit = integer(p, 'limit', 3, 1, 20);
  const direction = value(p, 'direction_id'); if (direction !== null && !['0', '1'].includes(direction)) invalid('Invalid direction_id');
  const offset = integer(p, 'offset', 0, 0, 1000), maximum = offset + limit + 1;
  const collected = [];
  for (let d = 0; d <= days; d++) {
    const day = shift(first, d), services = active(day);
    const items = db.prepare(`${services.sql}, first_times AS (
      SELECT t.*, (SELECT departure_seconds FROM stop_times st WHERE st.trip_id = t.trip_id AND departure_seconds IS NOT NULL ORDER BY stop_sequence LIMIT 1) AS first_departure_seconds,
        (SELECT departure_time FROM stop_times st WHERE st.trip_id = t.trip_id AND departure_seconds IS NOT NULL ORDER BY stop_sequence LIMIT 1) AS first_departure_time
      FROM trips t WHERE route_id = ? AND service_id IN (SELECT service_id FROM active_services)
        ${direction === null ? '' : 'AND COALESCE(direction_id,0) = ?'}
    ) SELECT *, ? AS service_date FROM first_times WHERE first_departure_seconds >= ? ORDER BY first_departure_seconds, trip_id LIMIT ?`)
      .all(...services.bindings, route, ...(direction === null ? [] : [Number(direction)]), day, d ? 0 : from, maximum);
    collected.push(...items.map(item => ({ ...item, _order: serviceBase(day, timezone) + item.first_departure_seconds })));
    collected.sort((a, b) => a._order - b._order || a.trip_id.localeCompare(b.trip_id));
    if (collected.length > maximum) collected.length = maximum;
    // A 25:00 trip of today must not hide tomorrow's 00:30 departure.
    // Check the next day's earliest possible time before closing the search.
    if (collected.length === maximum && serviceBase(shift(day, 1), timezone) > collected.at(-1)._order) break;
  }
  return { items: collected.slice(offset, offset + limit).map(({ _order, ...item }) => item), hasMore: collected.length > offset + limit };
}
export function nearbyPredicate(db, p) {
  const read = (name, min, max) => {
    const raw = value(p, name); const n = Number(raw);
    if (raw === null || !raw.trim() || !Number.isFinite(n) || n < min || n > max) invalid(`Invalid ${name}`);
    return n;
  };
  const lat = read('lat', -90, 90), lon = read('lon', -180, 180), radius = read('radius', 1, 50000);
  const rad = Math.PI / 180;
  db.function('stop_distance', { deterministic: true }, (a, b) => {
    if (a === null || b === null) return Infinity;
    const x = Math.sin((a - lat) * rad / 2) ** 2 + Math.cos(lat * rad) * Math.cos(a * rad) * Math.sin((b - lon) * rad / 2) ** 2;
    return 12742000 * Math.asin(Math.sqrt(Math.max(0, Math.min(1, x))));
  });
  return { radius, minLat: Math.max(-90, lat - radius / 110574), maxLat: Math.min(90, lat + radius / 110574) };
}
export function queryNearbyStops(db, p) {
  const { radius, minLat, maxLat } = nearbyPredicate(db, p);
  const limit = integer(p, 'limit', 100, 1, 1000), offset = integer(p, 'offset', 0, 0, 10000);
  const rows = db.prepare(`SELECT *, stop_distance(stop_lat, stop_lon) AS distance_meters FROM stops
    WHERE COALESCE(location_type,0) = 0 AND stop_lat BETWEEN ? AND ? AND stop_lon IS NOT NULL
      AND stop_distance(stop_lat, stop_lon) <= ? ORDER BY distance_meters, stop_id LIMIT ? OFFSET ?`)
    .all(minLat, maxLat, radius, limit + 1, offset);
  return { items: rows.slice(0, limit), hasMore: rows.length > limit };
}

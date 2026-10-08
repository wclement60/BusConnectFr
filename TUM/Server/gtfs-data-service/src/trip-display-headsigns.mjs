const clean = value => typeof value === 'string' ? value.trim() : '';
const folded = value => clean(value).normalize('NFD').replace(/\p{M}/gu, '').toLowerCase()
  .replace(/[<>↔/|→←:()–—-]+/gu, ' ').replace(/\s+/gu, ' ').trim();

// These are direction labels, not destinations. Match complete labels only:
// a stop named "Chemin du Retour" must retain its real name.
export function isGenericDestination(value, routeShortName = '') {
  let label = folded(value), route = folded(routeShortName);
  if (!label || label === route || /^\d+$/.test(label)) return true;
  if (route) {
    for (const prefix of [route, `ligne ${route}`, `line ${route}`]) {
      if (label.startsWith(`${prefix} `)) { label = label.slice(prefix.length).trim(); break; }
    }
    if (label.endsWith(` ${route}`)) label = label.slice(0, -route.length).trim();
  }
  label = label.replace(/^sens /, '');
  return /^(?:aller|retour|aller retour|retour aller)$/.test(label);
}

const isRailway = routeType => routeType === 2 || routeType === 300 || (routeType >= 100 && routeType <= 199 && routeType !== 109);
export function usableIDFMHeadsign(headsign, routeShortName, routeType) {
  return isRailway(routeType) || isGenericDestination(headsign, routeShortName) ? null : clean(headsign);
}

/** Repeated courses share a handful of labels. Bound memoization to one DB
 * connection; exact nested keys avoid both delimiter collisions and repeated
 * JSON serialization/Unicode folding on hundreds of thousands of courses. */
export function createIDFMHeadsignResolver({ maxEntries = 8192, maxBytes = 2 * 1024 * 1024 } = {}) {
  if (!Number.isSafeInteger(maxEntries) || maxEntries < 1 || maxEntries > 8192
      || !Number.isSafeInteger(maxBytes) || maxBytes < 1 || maxBytes > 2 * 1024 * 1024) throw new RangeError('Invalid destination cache limits');
  const byType = new Map(), fifo = new Map();
  let bytes = 0, hits = 0, calculations = 0, railBypasses = 0, sequence = 0;
  const resolve = (headsign, routeShortName, routeType) => {
    // Most rail mission labels are distinct, while their display rule is the
    // same. They need neither allocation nor cache space.
    if (isRailway(routeType)) { railBypasses++; return null; }
    const cached = byType.get(routeType)?.get(routeShortName)?.get(headsign);
    if (cached) { hits++; return cached.value; }
    calculations++;
    const value = usableIDFMHeadsign(headsign, routeShortName, routeType);
    // Raw keys are retained, including whitespace; include conservative Map/
    // entry overhead even when each tuple has its own route/type containers.
    const weight = 512 + 2 * ((typeof headsign === 'string' ? headsign.length : 0)
      + (typeof routeShortName === 'string' ? routeShortName.length : 0) + (value?.length ?? 0));
    if (weight > maxBytes) return value;
    while (fifo.size >= maxEntries || bytes + weight > maxBytes) {
      const oldest = fifo.entries().next().value;
      if (!oldest) break;
      const [id, entry] = oldest;
      fifo.delete(id); bytes -= entry.weight;
      entry.names.delete(entry.headsign);
      if (!entry.names.size) entry.routes.delete(entry.routeShortName);
      if (!entry.routes.size) byType.delete(entry.routeType);
    }
    let routes = byType.get(routeType);
    if (!routes) { routes = new Map(); byType.set(routeType, routes); }
    let names = routes.get(routeShortName);
    if (!names) { names = new Map(); routes.set(routeShortName, names); }
    names.set(headsign, { value });
    fifo.set(++sequence, { headsign, routeShortName, routeType, names, routes, weight });
    bytes += weight;
    return value;
  };
  resolve.stats = () => ({ entries: fifo.size, bytes, hits, calculations, railBypasses });
  return resolve;
}

const configured = new WeakSet();
export function registerIDFMDestinationFunction(db) {
  if (!configured.has(db)) {
    db.function('gtfs_idfm_usable_headsign', { deterministic: true }, createIDFMHeadsignResolver());
    configured.add(db);
  }
}

// The existing (trip_id, stop_sequence) unique index resolves an exact trip's
// final call without reading all its stop_times or guessing from a mission.
export const IDFM_DISPLAY_HEADSIGN_SQL = `COALESCE(
  gtfs_idfm_usable_headsign(t.trip_headsign, r.route_short_name, r.route_type),
  (SELECT NULLIF(TRIM(s.stop_name), '') FROM stop_times st JOIN stops s ON s.stop_id = st.stop_id
    WHERE st.trip_id = t.trip_id ORDER BY st.stop_sequence DESC LIMIT 1), '')`;

/** Add display-only text. Raw headsigns and all timetable/matching keys survive. */
export function enrichTripDisplayHeadsigns(db, networkId, rows) {
  if (networkId !== 'IDFM' || !rows.length) return rows;
  if (rows.length > 10000) throw new RangeError('Trip display-name page exceeds limit');
  registerIDFMDestinationFunction(db);
  const ids = [...new Set(rows.map(row => row.trip_id))], names = new Map();
  for (let offset = 0; offset < ids.length; offset += 500) {
    const batch = ids.slice(offset, offset + 500);
    const found = db.prepare(`SELECT t.trip_id, ${IDFM_DISPLAY_HEADSIGN_SQL} AS name
      FROM trips t JOIN routes r ON r.route_id = t.route_id
      WHERE t.trip_id IN (${batch.map(() => '?').join(',')}) ORDER BY t.trip_id`).all(...batch);
    for (const row of found) names.set(row.trip_id, row.name);
  }
  // Empty is intentional: clients must not fall back to an opaque mission code
  // when the feed lacks a usable final stop. Absence remains the legacy contract.
  return rows.map(row => ({ ...row, trip_display_headsign: names.get(row.trip_id) ?? '' }));
}

export function enrichDirectionDisplayNames(db, networkId, routeId, rows) {
  if (networkId !== 'IDFM' || !rows.length) return rows;
  registerIDFMDestinationFunction(db);
  const names = db.prepare(`WITH route_trips AS MATERIALIZED (
    SELECT t.trip_id, t.trip_headsign, t.direction_id, r.route_short_name, r.route_type
      FROM trips t JOIN routes r ON r.route_id = t.route_id WHERE t.route_id = ? ORDER BY t.trip_id
  ), names AS MATERIALIZED (
    SELECT COALESCE(t.direction_id, 0) AS direction_id,
      COALESCE(gtfs_idfm_usable_headsign(t.trip_headsign, t.route_short_name, t.route_type),
        (SELECT NULLIF(TRIM(s.stop_name), '') FROM stop_times st JOIN stops s ON s.stop_id = st.stop_id
          WHERE st.trip_id = t.trip_id ORDER BY st.stop_sequence DESC LIMIT 1), '') AS name
    FROM route_trips t
  ) SELECT direction_id, name FROM names WHERE name <> ''
    GROUP BY direction_id, name ORDER BY direction_id, name`).all(routeId);
  const byDirection = new Map();
  for (const row of names) {
    if (!byDirection.has(row.direction_id)) byDirection.set(row.direction_id, []);
    byDirection.get(row.direction_id).push(row.name);
  }
  return rows.map(row => ({ ...row, display_terminus_names: byDirection.get(row.direction_id) ?? [] }));
}

import { DatabaseSync } from 'node:sqlite';
import { fileURLToPath } from 'node:url';

const DEFAULT_DATABASE = fileURLToPath(new URL('../data/municipalities.sqlite', import.meta.url));
const clean = value => typeof value === 'string' ? value.trim() : '';
const validPoint = (lat, lon) => Number.isFinite(lat) && Number.isFinite(lon)
  && lat >= -90 && lat <= 90 && lon >= -180 && lon <= 180;

// 0 outside, 1 inside, 2 on the boundary. Holes and exact shared borders must
// not become an arbitrary neighbouring municipality or a nearest-centre guess.
export function classifyRing(ring, x, y) {
  let inside = false;
  for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
    const [ax, ay] = ring[j], [bx, by] = ring[i];
    const dx = bx - ax, dy = by - ay;
    const cross = (x - ax) * dy - (y - ay) * dx;
    if (Math.abs(cross) <= 1e-12 * Math.max(1, Math.abs(dx) + Math.abs(dy))
        && x >= Math.min(ax, bx) - 1e-12 && x <= Math.max(ax, bx) + 1e-12
        && y >= Math.min(ay, by) - 1e-12 && y <= Math.max(ay, by) + 1e-12) return 2;
    if ((ay > y) !== (by > y) && x < ax + (y - ay) * dx / dy) inside = !inside;
  }
  return inside ? 1 : 0;
}

export function classifyPolygon(rings, lon, lat) {
  const outer = classifyRing(rings[0], lon, lat);
  if (outer !== 1) return outer;
  for (const hole of rings.slice(1)) {
    const position = classifyRing(hole, lon, lat);
    if (position === 2) return 2;
    if (position === 1) return 0;
  }
  return 1;
}

/** Small read-only spatial index; never loads the national GeoJSON in a worker. */
export function createMunicipalityLookup(databasePath, {
  maximumCoordinates = 20_000, maximumGeometryBytes = 8 * 1024 ** 2,
} = {}) {
  if (!Number.isSafeInteger(maximumCoordinates) || maximumCoordinates < 1
      || !Number.isSafeInteger(maximumGeometryBytes) || maximumGeometryBytes < 1) {
    throw new TypeError('Invalid municipality cache limits');
  }
  const db = new DatabaseSync(databasePath, { readOnly: true });
  let candidates;
  try {
    db.exec('PRAGMA query_only=ON; PRAGMA cache_size=-2048;');
    if (db.prepare("SELECT value FROM metadata WHERE key='schema_version'").get()?.value !== '1') {
      throw new Error('Unsupported municipality reference');
    }
    candidates = db.prepare(`SELECT p.id, p.commune_code, m.name, p.rings
      FROM polygon_bounds b JOIN polygons p ON p.id = b.id
      JOIN municipalities m ON m.code = p.commune_code
      WHERE b.min_lon <= ? AND b.max_lon >= ? AND b.min_lat <= ? AND b.max_lat >= ?
      LIMIT 65`);
  } catch (error) { db.close(); throw error; }
  const coordinates = new Map(), geometries = new Map();
  let geometryBytes = 0, queries = 0, closed = false;
  const rememberCoordinate = (key, name) => {
    if (coordinates.size >= maximumCoordinates) coordinates.delete(coordinates.keys().next().value);
    coordinates.set(key, name);
    return name;
  };
  function ringsFor(row) {
    const existing = geometries.get(row.id);
    if (existing) {
      geometries.delete(row.id); geometries.set(row.id, existing);
      return existing.rings;
    }
    // Builder validates geometry; cap an individual record before parsing it.
    const bytes = Buffer.byteLength(row.rings);
    if (bytes > 8 * 1024 ** 2) throw new Error('Municipality geometry exceeds limit');
    const rings = JSON.parse(row.rings);
    if (!Array.isArray(rings) || !rings.length || rings.some(ring => !Array.isArray(ring) || ring.length < 4
        || ring.some(point => !Array.isArray(point) || point.length !== 2 || !validPoint(point[1], point[0])))) {
      throw new Error('Invalid municipality geometry');
    }
    // JSON arrays use more memory than their text representation. Account for
    // coordinates and array/object overhead, not only serialized byte length.
    const weight = Math.max(bytes, rings.reduce((total, ring) => total + ring.length * 96 + 64, 64));
    if (weight <= maximumGeometryBytes) {
      while (geometries.size && geometryBytes + weight > maximumGeometryBytes) {
        const key = geometries.keys().next().value;
        geometryBytes -= geometries.get(key).weight; geometries.delete(key);
      }
      geometries.set(row.id, { rings, weight }); geometryBytes += weight;
    }
    return rings;
  }
  return {
    cityAt(lat, lon) {
      if (closed || !validPoint(lat, lon)) return null;
      const key = `${lat},${lon}`; // No rounding across municipal boundaries.
      if (coordinates.has(key)) {
        const value = coordinates.get(key);
        coordinates.delete(key); coordinates.set(key, value);
        return value;
      }
      queries++;
      const rows = candidates.all(lon, lon, lat, lat);
      if (rows.length > 64) return rememberCoordinate(key, null);
      const matches = new Map();
      for (const row of rows) {
        const location = classifyPolygon(ringsFor(row), lon, lat);
        if (location === 2) return rememberCoordinate(key, null);
        if (location === 1) matches.set(row.commune_code, clean(row.name));
      }
      const name = matches.size === 1 ? [...matches.values()][0] : null;
      return rememberCoordinate(key, name || null);
    },
    stats: () => ({ coordinates: coordinates.size, geometryBytes, geometries: geometries.size, queries }),
    close() { if (!closed) { closed = true; db.close(); coordinates.clear(); geometries.clear(); geometryBytes = 0; } },
  };
}

let reference;
function lookupDefault(lat, lon) {
  if (reference === undefined) {
    try { reference = createMunicipalityLookup(DEFAULT_DATABASE); }
    catch { reference = null; }
  }
  // A missing/corrupt optional geographical resource must not hide timetables.
  try { return reference?.cityAt(lat, lon) ?? null; }
  catch { return null; }
}

/** Add display geography, keeping names, descriptions, coordinates and IDs raw. */
export function enrichStopCities(db, networkId, rows, { lookup = lookupDefault } = {}) {
  if (!rows.length) return rows;
  if (rows.length > 50_000) throw new RangeError('Stop geography page exceeds limit');
  const parents = new Map();
  let pending = [...new Set(rows.filter(row => !validPoint(row.stop_lat, row.stop_lon))
    .map(row => row.parent_station).filter(id => typeof id === 'string' && id))];
  // Resolve station/boarding-area hierarchy in batches, never one GTFS query
  // per row. Valid coordinates outside coverage do not inherit another city.
  for (let depth = 0; depth < 3 && pending.length; depth++) {
    const next = new Set();
    for (let offset = 0; offset < pending.length; offset += 500) {
      const ids = pending.slice(offset, offset + 500);
      const found = db.prepare(`SELECT stop_id, stop_desc, stop_lat, stop_lon, parent_station
        FROM stops WHERE stop_id IN (${ids.map(() => '?').join(',')})`).all(...ids);
      for (const parent of found) {
        parents.set(parent.stop_id, parent);
        if (!validPoint(parent.stop_lat, parent.stop_lon) && parent.parent_station
            && !parents.has(parent.parent_station)) next.add(parent.parent_station);
      }
    }
    pending = [...next];
  }
  const locations = new Map();
  return rows.map(row => {
    let city = clean(row.stop_city) || (networkId === 'STAR' ? clean(row.stop_desc) : '');
    let point = row;
    const visited = new Set();
    while (!city && !validPoint(point.stop_lat, point.stop_lon)
        && point.parent_station && !visited.has(point.parent_station)) {
      visited.add(point.parent_station);
      point = parents.get(point.parent_station);
      if (!point) break;
      if (networkId === 'STAR') city = clean(point.stop_desc);
    }
    if (!city && point && validPoint(point.stop_lat, point.stop_lon)) {
      const key = `${point.stop_lat},${point.stop_lon}`;
      if (!locations.has(key)) locations.set(key, clean(lookup(point.stop_lat, point.stop_lon)));
      city = locations.get(key);
    }
    return city ? { ...row, stop_city: city } : row;
  });
}

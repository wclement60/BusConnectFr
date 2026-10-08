// One bounded read replaces hundreds of shape/stop pages on the website map.
const MAX_ROUTES = 2000, MAX_STOPS = 30000, MAX_POINTS = 60000;
const MAX_BYTES = 3500000;
const valid = (x, y) => Number.isFinite(x) && Number.isFinite(y) && Math.abs(x) <= 180 && Math.abs(y) <= 85 && (x !== 0 || y !== 0);
export function simplifyPublicPath(points, tolerance = 3) {
  if (points.length < 3) return points;
  const scale = 111195 * Math.cos(points[0][1] * Math.PI / 180), kept = new Uint8Array(points.length);
  kept[0] = kept[points.length - 1] = 1;
  const stack = [[0, points.length - 1]];
  while (stack.length) {
    const [a, b] = stack.pop(), [ax, ay] = points[a], [bx, by] = points[b];
    const dx = (bx - ax) * scale, dy = (by - ay) * 111195, length = dx * dx + dy * dy;
    let index = -1, maximum = tolerance ** 2;
    for (let i = a + 1; i < b; i++) {
      const x = (points[i][0] - ax) * scale, y = (points[i][1] - ay) * 111195;
      const t = length ? Math.max(0, Math.min(1, (x * dx + y * dy) / length)) : 0;
      const distance = (x - t * dx) ** 2 + (y - t * dy) ** 2;
      if (distance > maximum) { maximum = distance; index = i; }
    }
    if (index >= 0) { kept[index] = 1; stack.push([a, index], [index, b]); }
  }
  return points.filter((_, i) => kept[i]);
}

export function queryMapData(db, { enrichStops = rows => rows } = {}) {
  const routes = db.prepare('SELECT * FROM routes ORDER BY route_id LIMIT ?').all(MAX_ROUTES + 1);
  let stops = db.prepare('SELECT stop_id,stop_name,stop_desc,stop_lat,stop_lon,parent_station FROM stops WHERE stop_lat IS NOT NULL AND stop_lon IS NOT NULL ORDER BY stop_id LIMIT ?').all(MAX_STOPS + 1);
  let limited = routes.length > MAX_ROUTES || stops.length > MAX_STOPS;
  routes.length = Math.min(routes.length, MAX_ROUTES); stops.length = Math.min(stops.length, MAX_STOPS);
  // Add the shared municipality metadata before enforcing the response byte
  // limit. Descriptions and parent IDs are only enrichment inputs here.
  stops = enrichStops(stops).map(({ stop_desc: _description, parent_station: _parent, ...stop }) => stop);
  const wantedRoutes = new Set(routes.map(r => r.route_id)), wantedStops = new Set(stops.map(s => s.stop_id));
  const route_shapes = [], shapes = Object.create(null), stop_routes = Object.create(null);
  const byRoute = new Map(), shapeIds = new Set();
  const associations = db.prepare('SELECT DISTINCT route_id,shape_id FROM trips WHERE shape_id IS NOT NULL ORDER BY route_id,shape_id LIMIT 40001').all();
  limited ||= associations.length > 40000;
  for (const row of associations.slice(0, 40000)) if (wantedRoutes.has(row.route_id)) {
    if (!byRoute.has(row.route_id)) byRoute.set(row.route_id, []);
    byRoute.get(row.route_id).push(row.shape_id); shapeIds.add(row.shape_id);
  }
  for (const [route_id, shape_ids] of byRoute) route_shapes.push({ route_id, shape_ids });
  let currentId = null, points = [], paths = [], accepted = 0, scanned = 0;
  const finishSegment = () => { if (points.length > 1) paths.push(simplifyPublicPath(points)); points = []; };
  const finishShape = () => {
    finishSegment();
    const count = paths.reduce((n, part) => n + part.length, 0);
    if (currentId !== null && paths.length && accepted + count <= MAX_POINTS) { shapes[currentId] = paths; accepted += count; }
    else if (count) limited = true;
    paths = [];
  };
  for (const row of db.prepare('SELECT shape_id,shape_pt_lon,shape_pt_lat FROM shapes ORDER BY shape_id,shape_pt_sequence').iterate()) {
    if (++scanned > 2000000) { limited = true; points = []; paths = []; break; }
    if (row.shape_id !== currentId) { finishShape(); currentId = row.shape_id; }
    if (!shapeIds.has(row.shape_id)) continue;
    if (!valid(row.shape_pt_lon, row.shape_pt_lat)) { finishSegment(); continue; }
    const p = [row.shape_pt_lon, row.shape_pt_lat], previous = points.at(-1);
    if (!previous || p[0] !== previous[0] || p[1] !== previous[1]) points.push(p);
  }
  finishShape();
  const links = db.prepare('SELECT DISTINCT st.stop_id,t.route_id FROM stop_times st JOIN trips t ON t.trip_id=st.trip_id ORDER BY st.stop_id,t.route_id LIMIT 200001').all();
  limited ||= links.length > 200000;
  for (const row of links.slice(0, 200000)) if (wantedStops.has(row.stop_id) && wantedRoutes.has(row.route_id)) (stop_routes[row.stop_id] ??= []).push(row.route_id);
  const result = { routes, stops, route_shapes, shapes, stop_routes, limited };
  // Include whole shapes and whole stop records only; never cut JSON or bridge a branch.
  const bytes = () => Buffer.byteLength(JSON.stringify(result));
  const largest = Object.keys(shapes).sort((a, b) => shapes[b].reduce((n,p)=>n+p.length,0) - shapes[a].reduce((n,p)=>n+p.length,0));
  while (bytes() > MAX_BYTES && largest.length) { delete shapes[largest.shift()]; result.limited = true; }
  while (bytes() > MAX_BYTES && stops.length) {
    for (const stop of stops.splice(Math.max(0, stops.length - 500))) delete stop_routes[stop.stop_id];
    result.limited = true;
  }
  if (bytes() > MAX_BYTES) throw Object.assign(new Error('Map metadata exceeds limit'), { status: 413, code: 'response_too_large' });
  return result;
}

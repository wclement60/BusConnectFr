import { isGenericDestination, registerIDFMDestinationFunction } from './trip-display-headsigns.mjs';
const clean = value => typeof value === 'string' ? value.trim() : '';

/**
 * IDFM often supplies the same public number in both GTFS route-name fields.
 * Add an indicative list of feed destinations without changing those fields,
 * the route identity, or the service/direction of any individual trip.
 */
export function enrichRouteDisplayNames(db, networkId, routes) {
  if (networkId !== 'IDFM' || !routes.length) return routes;
  const ids = [...new Set(routes.filter(route => {
    const long = clean(route.route_long_name);
    return isGenericDestination(long, route.route_short_name);
  }).map(route => route.route_id))];
  if (!ids.length) return routes;
  if (ids.length > 1000) throw new RangeError('Route display-name page exceeds limit');
  registerIDFMDestinationFunction(db);
  const placeholders = ids.map(() => '?').join(',');
  const headsign = "TRIM(COALESCE(t.trip_headsign, ''))";
  // On trains/RER, headsigns are mission codes, not place names. Other modes
  // publish text destinations; absent, numeric or number-only headsigns use
  // the real final call instead. No representative trip or branch is sampled.
  const fallback = 'gtfs_idfm_usable_headsign(t.trip_headsign, r.route_short_name, r.route_type) IS NULL';
  const names = db.prepare(`WITH route_page AS MATERIALIZED (
    SELECT route_id, route_short_name, route_type FROM routes WHERE route_id IN (${placeholders})
  ), fallback_trips AS MATERIALIZED (
    SELECT t.route_id, t.trip_id FROM route_page r JOIN trips t ON t.route_id = r.route_id
    WHERE ${fallback} ORDER BY t.trip_id
  ), names AS (
    SELECT t.route_id, ${headsign} AS name FROM route_page r JOIN trips t ON t.route_id = r.route_id
    WHERE NOT ${fallback} GROUP BY t.route_id, ${headsign}
    UNION
    SELECT t.route_id, (SELECT s.stop_name FROM stop_times st JOIN stops s ON s.stop_id = st.stop_id
      WHERE st.trip_id = t.trip_id ORDER BY st.stop_sequence DESC LIMIT 1) AS name
    FROM fallback_trips t
  ) SELECT route_id, TRIM(name) AS name FROM names
    WHERE NULLIF(TRIM(name), '') IS NOT NULL
    GROUP BY route_id, TRIM(name) ORDER BY route_id, name`).all(...ids);
  const byRoute = new Map();
  for (const { route_id, name } of names) {
    if (!byRoute.has(route_id)) byRoute.set(route_id, []);
    byRoute.get(route_id).push(name);
  }
  return routes.map(route => {
    const destinations = byRoute.get(route.route_id);
    return destinations ? { ...route,
      route_display_name: destinations.join(destinations.length === 2 ? ' ↔ ' : ' / ') } : route;
  });
}

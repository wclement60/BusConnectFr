import assert from 'node:assert/strict';
import { GTFSNotificationResolver } from '../../functions/_shared/gtfsNotificationContext.ts';

// Public identities from the failing cancellation; all transport is intercepted.
export const IDFM_TRIP = 'IDFM:RATP:COU_RATP_01DIADELAIDE_2026_Vinc02Vinc01-2';
export const IDFM_ROUTE = 'IDFM:C01371';
export const SERVICE_DAY = '2026-10-08';
export const STAR_TRIP = 'STAR:fixture-course';
const version = 'c'.repeat(64);
const entries = {
  IDFM: { tripId: IDFM_TRIP, routeId: IDFM_ROUTE, shortName: '1', name: 'Île-de-France Mobilités' },
  STAR: { tripId: STAR_TRIP, routeId: '0001', shortName: 'C1', name: 'STAR' },
};

export function idfmNotificationGTFS({ disabled = false, offline = false } = {}) {
  const calls = [];
  const fetcher = async (url, options) => {
    const u = new URL(url); calls.push(u);
    assert.equal(options.redirect, 'error');
    assert.equal(options.headers.Authorization, undefined);
    if (offline) return Response.json({ error: { code: 'unavailable' } }, { status: 503 });
    if (u.pathname === '/v1/networks') {
      // Match the VPS capability gate: legacy clients must not see IDFM.
      const ids = u.searchParams.get('idfm_static') === '1' ? ['STAR', 'IDFM'] : ['STAR'];
      return Response.json({ schemaVersion: 1, managedNetworkIds: ids,
        networks: ids.filter(id => !(disabled && id === 'IDFM')).map(networkId => ({
          networkId, name: entries[networkId].name, version, timezone: 'Europe/Paris',
        })) });
    }
    const [, , , networkId, endpoint] = u.pathname.split('/');
    const source = entries[networkId]; assert.ok(source);
    assert.equal(u.searchParams.get('version'), version);
    const base = { networkId, version };
    if (endpoint === 'manifest') return Response.json({ ...base, schemaVersion: 1, timezone: 'Europe/Paris' });
    if (endpoint === 'trip' || endpoint === 'trip-service') assert.equal(u.searchParams.get('trip_id'), source.tripId);
    if (endpoint === 'trip') return Response.json({ ...base, trip: { trip_id: source.tripId, route_id: source.routeId }, stopTimes: [
      { trip_id: source.tripId, stop_id: 'IDFM:22091', stop_sequence: 0, departure_time: '05:30:00', stop_name: 'Hôtel de Ville' },
      { trip_id: source.tripId, stop_id: 'IDFM:463193', stop_sequence: 15, departure_time: '05:50:56', stop_name: 'La Défense' },
    ] });
    if (endpoint === 'route') {
      assert.equal(u.searchParams.get('route_id'), source.routeId);
      return Response.json({ ...base, route: { route_id: source.routeId, route_short_name: source.shortName } });
    }
    if (endpoint === 'trip-service') {
      assert.equal(u.searchParams.get('service_date'), SERVICE_DAY);
      return Response.json({ ...base, tripId: source.tripId, serviceDate: SERVICE_DAY, runs: true });
    }
    throw Error(`Unexpected GTFS endpoint ${u.pathname}`);
  };
  return { calls, fetcher, resolver: new GTFSNotificationResolver('https://fixture.invalid', fetcher) };
}

import test from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { queryMapData, simplifyPublicPath } from '../src/public-map-data.mjs';
test('map keeps exact identities, separate branches and complete stop associations', () => {
  const db = new DatabaseSync(':memory:');
  try {
    db.exec(`CREATE TABLE routes(route_id TEXT, route_short_name TEXT); CREATE TABLE stops(stop_id TEXT,stop_name TEXT,stop_lat REAL,stop_lon REAL,stop_desc TEXT,parent_station TEXT);
      CREATE TABLE trips(trip_id TEXT,route_id TEXT,shape_id TEXT); CREATE TABLE stop_times(trip_id TEXT,stop_id TEXT);
      CREATE TABLE shapes(shape_id TEXT,shape_pt_lon REAL,shape_pt_lat REAL,shape_pt_sequence INTEGER);
      INSERT INTO routes VALUES ('01','C1'); INSERT INTO stops VALUES ('__proto__','Gare',49,2,NULL,NULL);
      INSERT INTO trips VALUES ('t','01','__proto__'); INSERT INTO stop_times VALUES ('t','__proto__'),('t','__proto__');
      INSERT INTO shapes VALUES ('__proto__',2,49,1),('__proto__',2.01,49,2),('__proto__',NULL,49,3),('__proto__',2.02,49,4),('__proto__',2.03,49,5);`);
    const map = queryMapData(db);
    assert.equal(map.routes[0].route_id, '01');
    assert.deepEqual(map.stop_routes.__proto__, ['01']);
    assert.deepEqual(map.shapes.__proto__, [[[2,49],[2.01,49]],[[2.02,49],[2.03,49]]]);
    assert.equal(map.limited, false);
    assert.ok(Buffer.byteLength(JSON.stringify(map)) < 3500000);
    const enriched = queryMapData(db, { enrichStops: rows => rows.map(row => ({ ...row, stop_city: 'City' })) });
    assert.equal(enriched.stops[0].stop_city, 'City');
    assert.equal(enriched.stops[0].stop_name, 'Gare');
    const oversized = queryMapData(db, { enrichStops: rows => rows.map(row => ({ ...row, stop_city: 'X'.repeat(3500001) })) });
    assert.equal(oversized.limited, true);
    assert.deepEqual(oversized.stops, [], 'city metadata participates in the map payload cap');
    assert.ok(Buffer.byteLength(JSON.stringify(oversized)) <= 3500000);
  } finally { db.close(); }
});
test('map simplifies collinear vertices while preserving endpoints and road corners', () => {
  assert.deepEqual(simplifyPublicPath([[2,49],[2.005,49],[2.01,49],[2.01,49.005],[2.01,49.01]]), [[2,49],[2.01,49],[2.01,49.01]]);
});

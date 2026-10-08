import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { classifyPolygon, createMunicipalityLookup, enrichStopCities } from '../src/stop-cities.mjs';

const rectangle = (x1, y1, x2, y2) => [[x1,y1],[x2,y1],[x2,y2],[x1,y2],[x1,y1]];
function reference(t) {
  const directory = mkdtempSync(path.join(os.tmpdir(), 'gtfs-city-test-'));
  const file = path.join(directory, 'cities.sqlite');
  const db = new DatabaseSync(file);
  db.exec(`CREATE TABLE metadata(key TEXT PRIMARY KEY,value TEXT);
    INSERT INTO metadata VALUES('schema_version','1');
    CREATE TABLE municipalities(code TEXT PRIMARY KEY,name TEXT);
    CREATE TABLE polygons(id INTEGER PRIMARY KEY,commune_code TEXT,rings TEXT);
    CREATE VIRTUAL TABLE polygon_bounds USING rtree(id,min_lon,max_lon,min_lat,max_lat);`);
  const add = (id, code, name, rings) => {
    db.prepare('INSERT OR IGNORE INTO municipalities VALUES(?,?)').run(code,name);
    db.prepare('INSERT INTO polygons VALUES(?,?,?)').run(id,code,JSON.stringify(rings));
    const points = rings.flat();
    db.prepare('INSERT INTO polygon_bounds VALUES(?,?,?,?,?)').run(id,
      Math.min(...points.map(p=>p[0])),Math.max(...points.map(p=>p[0])),
      Math.min(...points.map(p=>p[1])),Math.max(...points.map(p=>p[1])));
  };
  add(1,'A','Commune A',[rectangle(0,0,10,10),rectangle(4,4,6,6)]);
  add(2,'B','Commune B',[rectangle(10,0,20,10)]);
  add(3,'A','Commune A',[rectangle(25,0,26,1)]); // MultiPolygon island.
  add(4,'C','Commune C',[rectangle(15,5,25,15)]); // Deliberate overlap.
  db.close();
  t.after(()=>rmSync(directory,{recursive:true,force:true}));
  return file;
}

test('polygon containment respects concavity, holes, islands, shared borders and overlaps', t => {
  const lookup = createMunicipalityLookup(reference(t)); t.after(()=>lookup.close());
  assert.equal(lookup.cityAt(2,2),'Commune A');
  assert.equal(lookup.cityAt(5,5),null,'hole is outside the commune');
  assert.equal(lookup.cityAt(0.5,25.5),'Commune A');
  assert.equal(lookup.cityAt(3,10),null,'shared border has no invented side');
  assert.equal(lookup.cityAt(5,4),null,'hole border is uncertain');
  assert.equal(lookup.cityAt(7,17),null,'overlapping municipalities are uncertain');
  assert.equal(lookup.cityAt(3,11),'Commune B');
  assert.equal(lookup.cityAt(50,50),null);
  assert.equal(lookup.cityAt(NaN,2),null);
  assert.equal(lookup.cityAt(null,2),null);
  const concave = [[[0,0],[3,0],[3,1],[1,1],[1,3],[0,3],[0,0]]];
  assert.equal(classifyPolygon(concave,0.5,2),1);
  assert.equal(classifyPolygon(concave,2,2),0);
});

test('coordinate/geometry caches are bounded, cache misses too, and never round across borders', t => {
  const lookup = createMunicipalityLookup(reference(t), {maximumCoordinates:2,maximumGeometryBytes:1000});
  t.after(()=>lookup.close());
  assert.equal(lookup.cityAt(3,9.99999),'Commune A');
  assert.equal(lookup.cityAt(3,10.00001),'Commune B');
  const before=lookup.stats().queries;
  assert.equal(lookup.cityAt(3,10.00001),'Commune B');
  assert.equal(lookup.stats().queries,before);
  lookup.cityAt(50,50);
  const misses=lookup.stats().queries; lookup.cityAt(50,50);
  assert.equal(lookup.stats().queries,misses);
  assert.ok(lookup.stats().coordinates<=2);
  assert.ok(lookup.stats().geometryBytes<=1000);
  lookup.close(); assert.equal(lookup.cityAt(2,2),null);
});

test('enrichment preserves raw data, uses STAR descriptions only and deduplicates exact coordinates', () => {
  const unavailable = {prepare(){ throw new Error('no GTFS query with complete coordinates'); }};
  const rows=[{stop_id:'raw:/é?x=%25',stop_name:'Porte de Clignancourt',stop_desc:'Bus replacement outside',stop_lat:48.8975,stop_lon:2.344},
    {stop_id:'second',stop_lat:48.8975,stop_lon:2.344}];
  let calls=0;
  const result=enrichStopCities(unavailable,'IDFM',rows,{lookup(lat,lon){calls++;assert.equal(lat,48.8975);assert.equal(lon,2.344);return 'Paris';}});
  assert.equal(calls,1); assert.equal(result[0].stop_city,'Paris');
  assert.equal(result[0].stop_desc,'Bus replacement outside');
  assert.equal(result[0].stop_id,rows[0].stop_id);
  assert.deepEqual(rows.map(r=>r.stop_city),[undefined,undefined]);
  const star=enrichStopCities(unavailable,'STAR',[{...rows[0],stop_desc:' Chantepie '}],{lookup(){throw Error('unnecessary lookup');}});
  assert.equal(star[0].stop_city,'Chantepie');
  const unknown=enrichStopCities(unavailable,'tbm',[rows[0]],{lookup(){return null;}});
  assert.equal(unknown[0].stop_city,undefined,'free-form descriptions are not cities');
});

test('missing coordinates inherit a station through batched, bounded parents; valid uncovered points do not', () => {
  const db=new DatabaseSync(':memory:');
  db.exec(`CREATE TABLE stops(stop_id TEXT,stop_desc TEXT,stop_lat REAL,stop_lon REAL,parent_station TEXT);
    INSERT INTO stops VALUES('station',NULL,48.8,2.3,NULL),('area',NULL,NULL,NULL,'station'),
      ('cycle1',NULL,NULL,NULL,'cycle2'),('cycle2',NULL,NULL,NULL,'cycle1');`);
  let calls=0;
  const lookup=(lat,lon)=>{calls++;return lat===48.8&&lon===2.3?'Paris':null;};
  const rows=[{stop_id:'child',parent_station:'area'},{stop_id:'other',parent_station:'station'},
    {stop_id:'uncovered',stop_lat:0,stop_lon:0,parent_station:'station'},
    {stop_id:'cycle',parent_station:'cycle1'},{stop_id:'unknown',parent_station:'missing'}];
  const result=enrichStopCities(db,'IDFM',rows,{lookup});
  assert.deepEqual(result.map(r=>r.stop_city),['Paris','Paris',undefined,undefined,undefined]);
  assert.equal(calls,2); assert.equal(result[0].stop_lat,undefined,'do not overwrite original coordinates');
  db.close();
});

test('a new reference gets its own coordinate cache and invalid metadata is rejected', t => {
  const file=reference(t); const first=createMunicipalityLookup(file);
  assert.equal(first.cityAt(2,2),'Commune A'); first.close();
  const writer=new DatabaseSync(file); writer.prepare('UPDATE municipalities SET name=? WHERE code=?').run('Updated commune','A'); writer.close();
  const next=createMunicipalityLookup(file); assert.equal(next.cityAt(2,2),'Updated commune'); next.close();
  const invalid=new DatabaseSync(file); invalid.exec("UPDATE metadata SET value='99'"); invalid.close();
  assert.throws(()=>createMunicipalityLookup(file),/Unsupported/);
});

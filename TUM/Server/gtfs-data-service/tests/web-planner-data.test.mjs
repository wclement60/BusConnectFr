import test from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import { queryPlannerTimetable, queryPlannerDepartures, queryNextRouteTrips, queryNearbyStops } from '../src/web-planner-data.mjs';
function fixture() {
  const db = new DatabaseSync(':memory:');
  db.exec(`CREATE TABLE routes(route_id TEXT,route_type INTEGER,route_short_name TEXT,route_long_name TEXT,route_color TEXT,route_text_color TEXT);
    CREATE TABLE trips(trip_id TEXT,route_id TEXT,service_id TEXT,direction_id INTEGER,trip_headsign TEXT,block_id TEXT);
    CREATE TABLE stops(stop_id TEXT,stop_name TEXT,stop_desc TEXT,stop_lat REAL,stop_lon REAL,parent_station TEXT,stop_timezone TEXT,location_type INTEGER);
    CREATE TABLE stop_times(trip_id TEXT,stop_id TEXT,stop_sequence INTEGER,arrival_time TEXT,departure_time TEXT,arrival_seconds INTEGER,departure_seconds INTEGER,pickup_type INTEGER,drop_off_type INTEGER);
    CREATE TABLE transfers(from_stop_id TEXT,to_stop_id TEXT,transfer_type INTEGER,min_transfer_time INTEGER);
    CREATE TABLE calendar(service_id TEXT,monday INTEGER,tuesday INTEGER,wednesday INTEGER,thursday INTEGER,friday INTEGER,saturday INTEGER,sunday INTEGER,start_date TEXT,end_date TEXT);
    CREATE TABLE calendar_dates(service_id TEXT,date TEXT,exception_type INTEGER);
    INSERT INTO routes VALUES('R',3,'C1','Actual bus','123456','ffffff'),('METRO',109,'M','Metro','123456','ffffff');
    INSERT INTO stops VALUES('A','Origin',NULL,48.1,-1.6,'P',NULL,0),('B','Destination',NULL,48.101,-1.61,NULL,NULL,0),('P','Parent',NULL,48.1,-1.6,NULL,NULL,1);
    INSERT INTO transfers VALUES('P','B',2,180);
    INSERT INTO calendar VALUES('WEEK',1,1,1,1,1,0,0,'20261001','20261031');
    INSERT INTO calendar_dates VALUES('WEEK','20261005',2),('EXTRA','20261005',1);
    INSERT INTO trips VALUES('daily','R','WEEK',0,'B',NULL),('extra','R','EXTRA',0,'B','block'),('night','R','EXTRA',1,'B',NULL),('metro','METRO','EXTRA',0,'B',NULL),('reserved','R','EXTRA',0,'B',NULL);
  `);
  for (const [trip, hour, pickup] of [['daily',8,0],['extra',9,0],['night',25,0],['metro',9,0],['reserved',10,2]]) {
    for (const [index, stop] of ['A','B'].entries()) db.prepare('INSERT INTO stop_times VALUES(?,?,?,?,?,?,?,?,?)').run(trip,stop,index+1,`${hour}:0${index}:00`,`${hour}:0${index}:00`,hour*3600+index*60,hour*3600+index*60,pickup,0);
  }
  return db;
}
const params = change => new URLSearchParams({service_date:'2026-10-05',from:'08:00:00',until:'12:00:00',stop_id:'A',mode:'bus',...change});
test('web timetable applies exceptions, modes and exact stop sequence/parent transfers', () => {
  const db=fixture(); try {
    const result=queryPlannerTimetable(db,params());
    assert.deepEqual(result.trips.map(t=>t.trip_id),['extra','reserved']);
    assert.equal(result.trips[0].service_date,'2026-10-05');
    assert.deepEqual(result.stopTimes.filter(s=>s.trip_id==='extra').map(s=>s.stop_id),['A','B']);
    assert.equal(result.transfers[0].from_stop_id,'P');
    assert.equal(result.limited,false);
    assert.deepEqual(queryPlannerTimetable(db,params({mode:'train'})).trips,[],'extended metro type109 is not a train');
    assert.deepEqual(queryPlannerTimetable(db,params({mode:'metro'})).trips.map(t=>t.trip_id),['metro']);
    assert.deepEqual(queryPlannerTimetable(db,params({service_date:'2026-10-06'})).trips.map(t=>t.trip_id),['daily']);
  } finally {db.close();}
});
test('web projections preserve 24+ service dates and exclude reservation-only departures', () => {
  const db=fixture(); try {
    assert.deepEqual(queryPlannerTimetable(db,params({from:'24:00:00',until:'28:00:00'})).trips.map(t=>t.trip_id),['night']);
    const data=queryPlannerDepartures(db,params({days:'1'}));
    assert.deepEqual(data.items.map(x=>[x.trip_id,x.service_date]),[['extra','2026-10-05'],['night','2026-10-05'],['daily','2026-10-06']]);
    const next=queryNextRouteTrips(db,new URLSearchParams({route_id:'R',service_date:'2026-10-05',from:'26:00:00',limit:'1'}));
    assert.equal(next.items[0].trip_id,'daily'); assert.equal(next.items[0].service_date,'2026-10-06');
  } finally {db.close();}
});
test('bounds invalid, duplicate and oversized requests and explicitly marks course selection cap', () => {
  const db=fixture(); try {
    assert.equal(queryPlannerTimetable(db,params({limit:'1'})).limited,true);
    for(const input of [params({until:'20:00:00'}),params({service_date:'2026-02-30'}),params({mode:'spaceship'}),params({limit:'221'})]) assert.throws(()=>queryPlannerTimetable(db,input),e=>e.status===400);
    const duplicate=params(); duplicate.append('from','09:00:00'); assert.throws(()=>queryPlannerTimetable(db,duplicate),e=>e.status===400);
    assert.throws(()=>queryPlannerTimetable(db,params({stop_id:'unknown'})),e=>e.status===404);
    assert.throws(()=>queryPlannerDepartures(db,params({days:'9'})),e=>e.status===400);
    assert.throws(()=>queryNextRouteTrips(db,params({route_id:'unknown'})),e=>e.status===404);
  } finally {db.close();}
});
test('nearby stops rank actual platforms by metres, preserve identifiers and paginate', () => {
  const db=fixture(); try {
    const p=new URLSearchParams({lat:'48.1',lon:'-1.6',radius:'2000',limit:'1'});
    const first=queryNearbyStops(db,p); assert.equal(first.items[0].stop_id,'A'); assert.equal(first.hasMore,true); assert.equal(first.items[0].distance_meters,0);
    p.set('offset','1'); assert.equal(queryNearbyStops(db,p).items[0].stop_id,'B');
    p.set('radius','50001'); assert.throws(()=>queryNearbyStops(db,p),e=>e.status===400);
  } finally {db.close();}
});
test('next-route pagination is chronological across 24+ services and the next service day', () => {
  const db=fixture(); try {
    db.exec("UPDATE stop_times SET departure_time='00:30:00', arrival_time='00:30:00', departure_seconds=1800, arrival_seconds=1800 WHERE trip_id='daily' AND stop_sequence=1");
    const p=new URLSearchParams({route_id:'R',service_date:'2026-10-05',from:'23:00:00',limit:'1'});
    const first=queryNextRouteTrips(db,p); assert.equal(first.items[0].trip_id,'daily'); assert.equal(first.items[0].service_date,'2026-10-06'); assert.equal(first.hasMore,true);
    p.set('offset','1'); const second=queryNextRouteTrips(db,p); assert.equal(second.items[0].trip_id,'night'); assert.equal(second.items[0].service_date,'2026-10-05');
  } finally {db.close();}
});

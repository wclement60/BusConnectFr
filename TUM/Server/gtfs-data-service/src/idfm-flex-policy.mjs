import { importValidationError } from './import-diagnostics.mjs';

export const IDFM_FIXED_TIMETABLE_POLICY = 'idfm-flex-windows-v1';
export function checkedImportPolicy(value, networkId) {
  if (value == null) return null;
  if (networkId !== 'IDFM' || value !== IDFM_FIXED_TIMETABLE_POLICY) throw new TypeError('Invalid network import policy');
  return value;
}
const invalid = () => importValidationError('gtfs_invalid_flex_window', 'Invalid flexible reservation window');
function seconds(raw) {
  if (!/^\d+:[0-5]\d:[0-5]\d$/.test(raw ?? '')) throw invalid();
  const [hours, minutes, seconds] = raw.split(':').map(Number);
  const value = hours * 3600 + minutes * 60 + seconds;
  if (!Number.isSafeInteger(value)) throw invalid();
  return value;
}

/** Preserve unsupported source records separately; never turn a window into an event. */
export function createIDFMFlexInspector(db, bookingRules) {
  db.exec(`CREATE TABLE excluded_flex_windows (
    trip_id TEXT NOT NULL, stop_sequence INTEGER NOT NULL,
    start_pickup_drop_off_window TEXT NOT NULL, end_pickup_drop_off_window TEXT NOT NULL,
    pickup_booking_rule_id TEXT, drop_off_booking_rule_id TEXT,
    PRIMARY KEY (trip_id, stop_sequence)) STRICT;
    CREATE TEMP TABLE flex_unclassified_missing (trip_id TEXT PRIMARY KEY) WITHOUT ROWID;`);
  const record = db.prepare('INSERT INTO excluded_flex_windows VALUES (?,?,?,?,?,?)');
  const unclassified = db.prepare('INSERT OR IGNORE INTO flex_unclassified_missing VALUES (?)');
  return {
    inspect(row) {
      const hasWindow = row.start_pickup_drop_off_window != null || row.end_pickup_drop_off_window != null;
      if (!hasWindow) {
        if (row.arrival_seconds == null || row.departure_seconds == null) unclassified.run(row.trip_id);
        return;
      }
      if (row.arrival_seconds != null || row.departure_seconds != null || row.timepoint !== 0
          || ![1, 2].includes(row.pickup_type) || ![1, 2].includes(row.drop_off_type)
          || (row.pickup_type !== 2 && row.drop_off_type !== 2)
          || seconds(row.end_pickup_drop_off_window) <= seconds(row.start_pickup_drop_off_window)) throw invalid();
      for (const [kind, field] of [[row.pickup_type, 'pickup_booking_rule_id'], [row.drop_off_type, 'drop_off_booking_rule_id']]) {
        const id = row[field];
        if ((kind === 2 && !id) || (id != null && !bookingRules.has(id))) throw invalid();
      }
      record.run(row.trip_id, row.stop_sequence, row.start_pickup_drop_off_window, row.end_pickup_drop_off_window,
        row.pickup_booking_rule_id ?? null, row.drop_off_booking_rule_id ?? null);
    },
    exclude(counts) {
      if (db.prepare(`SELECT 1 FROM flex_unclassified_missing m JOIN excluded_flex_windows f USING(trip_id) LIMIT 1`).get()) throw invalid();
      // Called only after source identities and references have been checked.
      db.exec(`CREATE TABLE excluded_flex_trips AS SELECT t.* FROM trips t
        WHERE trip_id IN (SELECT trip_id FROM excluded_flex_windows);
        CREATE UNIQUE INDEX excluded_flex_trip_identity ON excluded_flex_trips(trip_id);
        CREATE TABLE excluded_flex_stop_times AS SELECT s.* FROM stop_times s
        WHERE trip_id IN (SELECT trip_id FROM excluded_flex_trips);
        CREATE UNIQUE INDEX excluded_flex_visit_identity ON excluded_flex_stop_times(trip_id, stop_sequence);
        CREATE TABLE excluded_flex_transfers AS SELECT * FROM transfers
        WHERE from_trip_id IN (SELECT trip_id FROM excluded_flex_trips)
          OR to_trip_id IN (SELECT trip_id FROM excluded_flex_trips);
        DELETE FROM transfers WHERE from_trip_id IN (SELECT trip_id FROM excluded_flex_trips)
          OR to_trip_id IN (SELECT trip_id FROM excluded_flex_trips);
        DELETE FROM stop_times WHERE trip_id IN (SELECT trip_id FROM excluded_flex_trips);
        DELETE FROM trips WHERE trip_id IN (SELECT trip_id FROM excluded_flex_trips);`);
      const count = table => db.prepare(`SELECT COUNT(*) AS n FROM ${table}`).get().n;
      const trips = count('excluded_flex_trips'), stopTimes = count('excluded_flex_stop_times'), transfers = count('excluded_flex_transfers');
      counts.trips -= trips; counts.stop_times -= stopTimes; counts.transfers -= transfers;
      if (!counts.trips || !counts.stop_times) throw invalid();
      const samples = db.prepare('SELECT trip_id, route_id FROM excluded_flex_trips ORDER BY trip_id LIMIT 51').all();
      return { reason: 'flex_reservation_windows_unsupported', trips, stopTimes, transfers,
        samples: samples.slice(0, 50).map(row => ({ ...row })), samplesTruncated: samples.length > 50,
        auditTables: ['excluded_flex_trips', 'excluded_flex_stop_times', 'excluded_flex_windows', 'excluded_flex_transfers'] };
    },
  };
}

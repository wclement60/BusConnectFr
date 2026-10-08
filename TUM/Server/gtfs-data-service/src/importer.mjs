import { createHash, randomUUID } from 'node:crypto';
import { createReadStream } from 'node:fs';
import { link, mkdir, open, readFile, rename, rm, stat, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { parse } from 'csv-parse';
import yauzl from 'yauzl';
import { importValidationError } from './import-diagnostics.mjs';
import { checkedImportPolicy, createIDFMFlexInspector } from './idfm-flex-policy.mjs';

export const schemaVersion = 1;
export function normalizedAgencyIds(values = []) {
  if (!Array.isArray(values) || values.length > 100 || values.some(id => typeof id !== 'string' || !id.length || id.length > 256 || /[\x00-\x1f]/.test(id))) throw new Error('Invalid agencyIds');
  return [...new Set(values)].sort();
}
export function snapshotVersion({ networkId, sourceSha256, agencyIds = [], importPolicy = null }) {
  agencyIds = normalizedAgencyIds(agencyIds);
  importPolicy = checkedImportPolicy(importPolicy, networkId);
  return createHash('sha256').update(JSON.stringify({ schemaVersion, networkId, sourceSha256,
    ...(agencyIds.length ? { agencyIds } : {}), ...(importPolicy ? { importPolicy } : {}) })).digest('hex');
}
const BATCH_SIZE = 5_000;
const MAX_ENTRIES = 1_024;
const MAX_UNCOMPRESSED_BYTES = 12 * 1024 ** 3;

// Each SQLite file contains one network. IDs remain the original feed strings.
const TABLES = {
  agency: {
    columns: 'agency_id TEXT, agency_name TEXT, agency_url TEXT, agency_timezone TEXT, agency_lang TEXT, agency_phone TEXT, agency_fare_url TEXT, agency_email TEXT',
    required: ['agency_name', 'agency_url', 'agency_timezone'], key: ['agency_id'],
  },
  routes: {
    columns: 'route_id TEXT, agency_id TEXT, route_short_name TEXT, route_long_name TEXT, route_desc TEXT, route_type INTEGER, route_url TEXT, route_color TEXT, route_text_color TEXT, route_sort_order INTEGER',
    required: ['route_id', 'route_type'], key: ['route_id'], integers: ['route_type', 'route_sort_order'],
  },
  stops: {
    columns: 'stop_id TEXT, stop_code TEXT, stop_name TEXT, stop_desc TEXT, stop_lat REAL, stop_lon REAL, zone_id TEXT, stop_url TEXT, location_type INTEGER, parent_station TEXT, stop_timezone TEXT, wheelchair_boarding INTEGER, platform_code TEXT, level_id TEXT',
    required: ['stop_id'], key: ['stop_id'], integers: ['location_type', 'wheelchair_boarding'], numbers: ['stop_lat', 'stop_lon'],
  },
  trips: {
    columns: 'trip_id TEXT, route_id TEXT, service_id TEXT, trip_headsign TEXT, trip_short_name TEXT, direction_id INTEGER, block_id TEXT, shape_id TEXT, wheelchair_accessible INTEGER, bikes_allowed INTEGER',
    required: ['trip_id', 'route_id', 'service_id'], key: ['trip_id'], integers: ['direction_id', 'wheelchair_accessible', 'bikes_allowed'],
  },
  stop_times: {
    columns: 'trip_id TEXT, arrival_time TEXT, departure_time TEXT, stop_id TEXT, stop_sequence INTEGER, stop_headsign TEXT, pickup_type INTEGER, drop_off_type INTEGER, shape_dist_traveled REAL, timepoint INTEGER, arrival_seconds INTEGER, departure_seconds INTEGER',
    required: ['trip_id', 'stop_id', 'stop_sequence'], key: ['trip_id', 'stop_sequence'],
    // Columns are mandatory; values may be absent at intermediate stops only.
    requiredHeaders: ['arrival_time', 'departure_time'],
    integers: ['stop_sequence', 'pickup_type', 'drop_off_type', 'timepoint'], numbers: ['shape_dist_traveled'],
  },
  calendar: {
    columns: 'service_id TEXT, monday INTEGER, tuesday INTEGER, wednesday INTEGER, thursday INTEGER, friday INTEGER, saturday INTEGER, sunday INTEGER, start_date TEXT, end_date TEXT',
    required: ['service_id', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday', 'start_date', 'end_date'],
    key: ['service_id'], integers: ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'], dates: ['start_date', 'end_date'],
  },
  calendar_dates: {
    columns: 'service_id TEXT, date TEXT, exception_type INTEGER',
    required: ['service_id', 'date', 'exception_type'], key: ['service_id', 'date'], integers: ['exception_type'], dates: ['date'],
  },
  shapes: {
    columns: 'shape_id TEXT, shape_pt_lat REAL, shape_pt_lon REAL, shape_pt_sequence INTEGER, shape_dist_traveled REAL',
    required: ['shape_id', 'shape_pt_lat', 'shape_pt_lon', 'shape_pt_sequence'], key: ['shape_id', 'shape_pt_sequence'],
    integers: ['shape_pt_sequence'], numbers: ['shape_pt_lat', 'shape_pt_lon', 'shape_dist_traveled'],
  },
  transfers: {
    columns: 'from_stop_id TEXT, to_stop_id TEXT, transfer_type INTEGER, min_transfer_time INTEGER, from_route_id TEXT, to_route_id TEXT, from_trip_id TEXT, to_trip_id TEXT',
    required: ['from_stop_id', 'to_stop_id', 'transfer_type'], integers: ['transfer_type', 'min_transfer_time'],
  },
};
const COUNTED_TABLES = ['agency', 'routes', 'stops', 'trips', 'stop_times', 'calendar', 'calendar_dates', 'shapes'];
const q = (identifier) => `"${identifier}"`;

async function fileSha256(file) {
  const hash = createHash('sha256');
  for await (const chunk of createReadStream(file)) hash.update(chunk);
  return hash.digest('hex');
}

async function zipEntries(zipPath, maxUncompressedBytes) {
  const zip = await new Promise((resolve, reject) => {
    yauzl.open(zipPath, { lazyEntries: true, autoClose: false, strictFileNames: true, validateEntrySizes: true }, (error, result) => error ? reject(error) : resolve(result));
  });
  try {
    const entries = await new Promise((resolve, reject) => {
      const found = new Map();
      let total = 0;
      let seen = 0;
      const fail = (error) => reject(error);
      zip.on('error', fail);
      zip.on('entry', (entry) => {
        try {
          if (++seen > MAX_ENTRIES) throw new Error('GTFS ZIP has too many entries');
          if (entry.fileName.endsWith('/')) return zip.readEntry();
          const base = path.posix.basename(entry.fileName).toLowerCase();
          if (found.has(base)) throw new Error(`Duplicate ZIP basename: ${base}`);
          if (entry.generalPurposeBitFlag & 1) throw new Error('Encrypted GTFS ZIP entries are unsupported');
          total += entry.uncompressedSize;
          if (total > maxUncompressedBytes) throw new Error('GTFS ZIP exceeds the uncompressed size limit');
          found.set(base, entry);
          zip.readEntry();
        } catch (error) { reject(error); }
      });
      zip.once('end', () => resolve(found));
      zip.readEntry();
    });
    return { zip, entries };
  } catch (error) {
    zip.close();
    throw error;
  }
}

async function* csvRows(zip, entry, requiredHeaders = [], withProgress = false) {
  const input = await new Promise((resolve, reject) => zip.openReadStream(entry, (error, result) => error ? reject(error) : resolve(result)));
  let sawHeader = false;
  const parser = parse({
    info: withProgress,
    bom: true, skip_empty_lines: true, max_record_size: 1024 * 1024,
    columns(headers) {
      sawHeader = true;
      const normalized = headers.map((header) => header.trim());
      if (normalized.some((header) => !header) || new Set(normalized).size !== normalized.length) {
        throw new Error(`${entry.fileName}: empty or duplicate CSV header`);
      }
      for (const field of requiredHeaders) {
        if (!normalized.includes(field)) throw new Error(`${entry.fileName}: missing column ${field}`);
      }
      return normalized;
    },
  });
  input.on('error', (error) => parser.destroy(error));
  input.pipe(parser);
  try {
    for await (const row of parser) yield row;
    if (!sawHeader) throw new Error(`${entry.fileName}: empty CSV without headers`);
  } finally {
    input.destroy();
    parser.destroy();
  }
}

function numeric(value, field, integer = false) {
  if (value == null) return null;
  if (typeof value !== 'string' || value.trim() === '' || !/^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$/.test(value)) {
    throw new Error(`Invalid ${field}`);
  }
  const n = Number(value);
  if (!Number.isFinite(n) || (integer && (!Number.isSafeInteger(n) || n < 0))) throw new Error(`Invalid ${field}`);
  return n;
}

function clockSeconds(value, field) {
  if (value == null) return null;
  const match = /^(\d+):([0-5]\d):([0-5]\d)$/.exec(value);
  if (!match) throw new Error(`Invalid GTFS clock in ${field}`);
  const seconds = Number(match[1]) * 3600 + Number(match[2]) * 60 + Number(match[3]);
  if (!Number.isSafeInteger(seconds)) throw new Error(`Invalid GTFS clock in ${field}`);
  return seconds;
}

function validateDate(value, field) {
  if (!/^\d{8}$/.test(value ?? '')) throw new Error(`Invalid GTFS date in ${field}`);
  const iso = `${value.slice(0, 4)}-${value.slice(4, 6)}-${value.slice(6, 8)}`;
  const date = new Date(`${iso}T00:00:00Z`);
  if (!Number.isFinite(date.getTime()) || date.toISOString().slice(0, 10) !== iso) throw new Error(`Invalid GTFS date in ${field}`);
}

function normalizeRow(table, raw, defaultAgency) {
  const definition = TABLES[table];
  const row = Object.fromEntries(Object.entries(raw).map(([key, value]) => [key, value === '' ? null : value]));
  for (const field of definition.required) {
    if (row[field] == null || row[field].trim() === '') throw new Error(`${table}: missing ${field}`);
  }
  for (const [key, value] of Object.entries(row)) {
    if (typeof value === 'string' && value.includes('\0')) throw new Error(`${table}: NUL in ${key}`);
  }
  for (const field of definition.integers ?? []) row[field] = numeric(row[field] ?? null, `${table}.${field}`, true);
  for (const field of definition.numbers ?? []) row[field] = numeric(row[field] ?? null, `${table}.${field}`);
  for (const field of definition.dates ?? []) validateDate(row[field], `${table}.${field}`);
  if (table === 'agency') {
    row.agency_id ??= '';
    try { new Intl.DateTimeFormat('en', { timeZone: row.agency_timezone }); }
    catch { throw new Error('agency: invalid agency_timezone'); }
  }
  if (table === 'routes' && row.agency_id == null) {
    if (defaultAgency === undefined) throw new Error('routes: agency_id is required for a multi-agency feed');
    row.agency_id = defaultAgency;
  }
  if (table === 'stop_times') {
    row.arrival_seconds = clockSeconds(row.arrival_time, 'arrival_time');
    row.departure_seconds = clockSeconds(row.departure_time, 'departure_time');
    if (row.arrival_seconds != null && row.departure_seconds != null && row.departure_seconds < row.arrival_seconds) {
      throw new Error('stop_times: departure precedes arrival');
    }
  }
  if (table === 'calendar') {
    if (row.start_date > row.end_date) throw new Error('calendar: start_date exceeds end_date');
    for (const field of definition.integers) if (![0, 1].includes(row[field])) throw new Error(`calendar: invalid ${field}`);
  }
  if (table === 'calendar_dates' && ![1, 2].includes(row.exception_type)) throw new Error('calendar_dates: invalid exception_type');
  for (const field of ['stop_lat', 'shape_pt_lat']) {
    if (row[field] != null && Math.abs(row[field]) > 90) throw new Error(`Invalid ${field}`);
  }
  for (const field of ['stop_lon', 'shape_pt_lon']) {
    if (row[field] != null && Math.abs(row[field]) > 180) throw new Error(`Invalid ${field}`);
  }
  return row;
}

async function loadTable(db, zip, entry, table, defaultAgency, keep = () => true, onProgress) {
  if (!entry) return 0;
  const definition = TABLES[table];
  const columns = definition.columns.split(',').map((column) => column.trim().split(' ')[0]);
  const insert = db.prepare(`INSERT INTO ${q(table)} (${columns.map(q)}) VALUES (${columns.map(() => '?')})`);
  let count = 0;
  let processedRows = 0;
  async function report(completedBytes) {
    try { await onProgress?.({ completedBytes, processedRows }); }
    catch { /* Optional telemetry cannot invalidate the staging database. */ }
  }
  await report(0);
  db.exec('BEGIN');
  try {
    for await (const parsed of csvRows(zip, entry, [...definition.required, ...(definition.requiredHeaders ?? [])], !!onProgress)) {
      const raw = onProgress ? parsed.record : parsed;
      const row = normalizeRow(table, raw, defaultAgency);
      if (keep(row)) {
        insert.run(...columns.map((column) => row[column] ?? null));
        count++;
        if (count % BATCH_SIZE === 0) db.exec('COMMIT; BEGIN');
      }
      processedRows++;
      if (onProgress && processedRows % BATCH_SIZE === 0) await report(parsed.info.bytes);
    }
    db.exec('COMMIT');
    // Yauzl validates the actual uncompressed size, including trailing CSV
    // whitespace; this is emitted only after the complete entry was parsed.
    await report(entry.uncompressedSize);
    return count;
  } catch (error) {
    try { db.exec('ROLLBACK'); } catch { /* the staging file is discarded */ }
    if (error.code === 'gtfs_invalid_flex_window') throw error;
    throw importValidationError(`gtfs_invalid_${table}`, `${table}, data row ${count + 1}: ${error.message}`, error);
  }
}

function validateDatabase(db, counts, afterReferences) {
  for (const table of ['agency', 'routes', 'stops', 'trips', 'stop_times']) {
    if (counts[table] === 0) throw importValidationError(`gtfs_empty_${table}`, `GTFS has no ${table}`);
  }
  if (!counts.calendar && !counts.calendar_dates) throw importValidationError('gtfs_missing_services', 'GTFS has no calendar or calendar_dates services');
  for (const [table, definition] of Object.entries(TABLES)) {
    if (!definition.key) continue;
    try { db.exec(`CREATE UNIQUE INDEX ${q(`${table}_identity`)} ON ${q(table)} (${definition.key.map(q)})`); }
    catch (error) {
      // Disk/database limits are not duplicate GTFS IDs. Keep the SQLite cause
      // intact so the cloud import can report its actual bounded-size failure.
      if (!Number.isInteger(error.errcode) || (error.errcode & 0xff) !== 19) throw error;
      throw importValidationError(`gtfs_duplicate_${table}`, `Duplicate IDs in ${table}`, error);
    }
  }
  if (counts.agency > 1 && db.prepare("SELECT 1 FROM agency WHERE agency_id = '' LIMIT 1").get()) {
    throw importValidationError('gtfs_missing_agency_id', 'agency_id is required for every agency in a multi-agency feed');
  }
  const timezones = db.prepare('SELECT DISTINCT agency_timezone FROM agency').all();
  if (timezones.length !== 1) throw importValidationError('gtfs_multiple_timezones', 'Agencies must use a single agency_timezone');
  const references = [
    ['routes agency_id', 'SELECT 1 FROM routes r WHERE NOT EXISTS (SELECT 1 FROM agency a WHERE a.agency_id = r.agency_id) LIMIT 1'],
    ['stops parent_station', 'SELECT 1 FROM stops s WHERE parent_station IS NOT NULL AND NOT EXISTS (SELECT 1 FROM stops p WHERE p.stop_id = s.parent_station) LIMIT 1'],
    ['trips route_id', 'SELECT 1 FROM trips t WHERE NOT EXISTS (SELECT 1 FROM routes r WHERE r.route_id = t.route_id) LIMIT 1'],
    ['trips service_id', 'SELECT 1 FROM trips t WHERE NOT EXISTS (SELECT 1 FROM calendar c WHERE c.service_id = t.service_id) AND NOT EXISTS (SELECT 1 FROM calendar_dates c WHERE c.service_id = t.service_id AND c.exception_type = 1) LIMIT 1'],
    ['trips shape_id', 'SELECT 1 FROM trips t WHERE t.shape_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM shapes s WHERE s.shape_id = t.shape_id) LIMIT 1'],
    ['stop_times trip_id', 'SELECT 1 FROM stop_times s WHERE NOT EXISTS (SELECT 1 FROM trips t WHERE t.trip_id = s.trip_id) LIMIT 1'],
    ['stop_times stop_id', 'SELECT 1 FROM stop_times s WHERE NOT EXISTS (SELECT 1 FROM stops t WHERE t.stop_id = s.stop_id) LIMIT 1'],
    ['trips without stop_times', 'SELECT 1 FROM trips t WHERE NOT EXISTS (SELECT 1 FROM stop_times s WHERE s.trip_id = t.trip_id) LIMIT 1'],
    ['transfers from_stop_id', 'SELECT 1 FROM transfers t WHERE NOT EXISTS (SELECT 1 FROM stops s WHERE s.stop_id = t.from_stop_id) LIMIT 1'],
    ['transfers to_stop_id', 'SELECT 1 FROM transfers t WHERE NOT EXISTS (SELECT 1 FROM stops s WHERE s.stop_id = t.to_stop_id) LIMIT 1'],
  ];
  for (const [name, sql] of references) if (db.prepare(sql).get()) {
    throw importValidationError(`gtfs_reference_${name.replaceAll(' ', '_')}`, `Invalid reference: ${name}`);
  }
  afterReferences?.();
  // The trip identity index makes these first/last checks bounded even for a
  // large feed. Missing intermediate times stay null; no time is fabricated.
  const missingEndpointTime = db.prepare(`SELECT 1 FROM stop_times s
    WHERE (arrival_seconds IS NULL OR departure_seconds IS NULL)
      AND (
        NOT EXISTS (SELECT 1 FROM stop_times p WHERE p.trip_id = s.trip_id AND p.stop_sequence < s.stop_sequence)
        OR NOT EXISTS (SELECT 1 FROM stop_times p WHERE p.trip_id = s.trip_id AND p.stop_sequence > s.stop_sequence)
      ) LIMIT 1`).get();
  if (missingEndpointTime) throw importValidationError('gtfs_missing_endpoint_time', 'stop_times: first and last stops require arrival_time and departure_time');
  db.exec(`
    CREATE INDEX stop_times_stop_departure ON stop_times(stop_id, departure_seconds, trip_id);
    CREATE INDEX trips_route_service ON trips(route_id, service_id);
    CREATE INDEX trips_service ON trips(service_id);
    CREATE INDEX calendar_dates_date_service ON calendar_dates(date, service_id);
    CREATE INDEX stops_parent ON stops(parent_station);
    CREATE INDEX transfers_from ON transfers(from_stop_id);
    ANALYZE;
  `);
  const envelope = db.prepare(`SELECT MIN(start) AS serviceStart, MAX(end) AS serviceEnd FROM (
    SELECT start_date AS start, end_date AS end FROM calendar
    UNION ALL SELECT date AS start, date AS end FROM calendar_dates WHERE exception_type = 1
  )`).get();
  if (!envelope.serviceStart || !envelope.serviceEnd) throw importValidationError('gtfs_missing_service_dates', 'GTFS has no usable service dates');
  if (db.prepare('PRAGMA quick_check').get().quick_check !== 'ok') throw importValidationError('gtfs_integrity', 'SQLite integrity check failed');
  return { timezone: timezones[0].agency_timezone, ...envelope };
}

async function readCurrent(dataDir) {
  try { return JSON.parse(await readFile(path.join(dataDir, 'current.json'), 'utf8')); }
  catch (error) { if (error.code === 'ENOENT') return null; throw new Error('Cannot read existing current.json', { cause: error }); }
}

async function verifiedVersion(dataDir, expected) {
  if (!/^[a-f0-9]{64}$/.test(expected.version ?? '')) return null;
  const file = path.join(dataDir, 'versions', `${expected.version}.sqlite`);
  let db;
  try {
    if (!(await stat(file)).isFile()) return null;
    db = new DatabaseSync(file, { readOnly: true });
    const actual = JSON.parse(db.prepare("SELECT value FROM metadata WHERE key = 'manifest'").get()?.value ?? 'null');
    for (const key of ['schemaVersion', 'version', 'networkId', 'sourceSha256']) {
      if (actual?.[key] !== expected[key]) return null;
    }
    if (db.prepare('PRAGMA quick_check').get().quick_check !== 'ok') return null;
    return actual;
  } catch { return null; }
  finally { db?.close(); }
}

async function syncFile(file) {
  const handle = await open(file, 'r');
  try { await handle.sync(); } finally { await handle.close(); }
}

async function syncDirectory(directory) {
  const handle = await open(directory, 'r');
  try { await handle.sync(); } finally { await handle.close(); }
}

async function publishManifest(dataDir, manifest) {
  const temporary = path.join(dataDir, `.current-${randomUUID()}.json`);
  try {
    await writeFile(temporary, `${JSON.stringify(manifest, null, 2)}\n`, { flag: 'wx', mode: 0o600 });
    await syncFile(temporary);
    await rename(temporary, path.join(dataDir, 'current.json'));
    await syncDirectory(dataDir);
  } finally { await rm(temporary, { force: true }); }
}

/** Compile a trusted GTFS ZIP locally. No Supabase connection or production writes. */
export async function importGtfs({ zipPath, dataDir, networkId, sourceUrl = null, maxDatabaseBytes = null, maxUncompressedBytes = MAX_UNCOMPRESSED_BYTES, sqliteTempStore = 'MEMORY', agencyIds = [], importPolicy = null, onProgress, onStage }) {
  if (!Number.isSafeInteger(maxUncompressedBytes) || maxUncompressedBytes < 1 || maxUncompressedBytes > MAX_UNCOMPRESSED_BYTES) {
    throw new Error('Invalid uncompressed size limit');
  }
  if (!['FILE', 'MEMORY'].includes(sqliteTempStore)) throw new Error('Invalid SQLite temporary storage');
  if (maxDatabaseBytes !== null && (!Number.isSafeInteger(maxDatabaseBytes) || maxDatabaseBytes < 4096)) {
    throw new Error('Invalid database size limit');
  }
  if (typeof networkId !== 'string' || !networkId.trim() || networkId.length > 120 || /[\x00-\x1f]/.test(networkId)) {
    throw new Error('Invalid networkId');
  }
  if (sourceUrl != null) {
    const source = new URL(sourceUrl);
    if (!['http:', 'https:'].includes(source.protocol) || source.username || source.password) throw new Error('Invalid sourceUrl');
    sourceUrl = source.href;
  }
  agencyIds = normalizedAgencyIds(agencyIds);
  importPolicy = checkedImportPolicy(importPolicy, networkId);
  dataDir = path.resolve(dataDir);
  await mkdir(dataDir, { recursive: true });
  const lock = path.join(dataDir, '.import.lock');
  try { await mkdir(lock); }
  catch (error) {
    if (error.code === 'EEXIST') throw new Error('An import lock already exists; inspect it before manually removing a stale lock');
    throw error;
  }
  let staging;
  let db;
  let zip;
  try {
    await writeFile(path.join(lock, 'owner.json'), JSON.stringify({ pid: process.pid, createdAt: new Date().toISOString(), networkId }), { flag: 'wx' });
    const current = await readCurrent(dataDir);
    if (current && current.networkId !== networkId) throw new Error('dataDir already belongs to another network');
    const sourceSha256 = await fileSha256(zipPath);
    const version = snapshotVersion({ networkId, sourceSha256, agencyIds, importPolicy });
    const expected = { schemaVersion, networkId, sourceSha256, version };
    const versions = path.join(dataDir, 'versions');
    await mkdir(versions, { recursive: true });
    const existing = await verifiedVersion(dataDir, expected);
    if (existing) {
      await writeVersionManifest(versions, existing);
      await publishManifest(dataDir, existing);
      return { ...existing, unchanged: current?.version === version };
    }
    const archive = await zipEntries(zipPath, maxUncompressedBytes);
    zip = archive.zip;
    const { entries } = archive;
    const totalBytes = Object.keys(TABLES).reduce((sum, table) => sum + (entries.get(`${table}.txt`)?.uncompressedSize ?? 0), 0);
    let completedBytes = 0, processedRows = 0;
    for (const name of ['agency', 'routes', 'stops', 'trips', 'stop_times']) {
      if (!entries.has(`${name}.txt`)) throw new Error(`GTFS ZIP is missing ${name}.txt`);
    }
    if (!entries.has('calendar.txt') && !entries.has('calendar_dates.txt')) throw new Error('GTFS ZIP needs calendar.txt or calendar_dates.txt');
    if (entries.has('frequencies.txt')) {
      for await (const _row of csvRows(zip, entries.get('frequencies.txt'))) throw new Error('Nonempty frequencies.txt is unsupported by this prototype');
    }
    staging = path.join(versions, `.${version}-${randomUUID()}.sqlite.tmp`);
    db = new DatabaseSync(staging);
    db.exec('PRAGMA journal_mode = DELETE; PRAGMA synchronous = FULL; PRAGMA temp_store = FILE; PRAGMA cache_size = -8192; PRAGMA mmap_size = 0;');
    if (maxDatabaseBytes !== null) {
      const pageSize = db.prepare('PRAGMA page_size').get().page_size;
      db.exec(`PRAGMA max_page_count = ${Math.floor(maxDatabaseBytes / pageSize)}; PRAGMA temp_store = ${sqliteTempStore};`);
    }
    for (const [name, definition] of Object.entries(TABLES)) db.exec(`CREATE TABLE ${q(name)} (${definition.columns}) STRICT`);
    let flex;
    if (importPolicy) {
      const bookingRules = new Set();
      const bookingEntry = entries.get('booking_rules.txt');
      if (bookingEntry) for await (const row of csvRows(zip, bookingEntry, ['booking_rule_id', 'booking_type'])) {
        if (!row.booking_rule_id || row.booking_rule_id.length > 512 || /[\x00-\x1f]/.test(row.booking_rule_id)
            || !['0', '1', '2'].includes(row.booking_type) || bookingRules.has(row.booking_rule_id) || bookingRules.size >= 100_000) {
          throw importValidationError('gtfs_invalid_flex_window', 'Invalid booking rule identity');
        }
        bookingRules.add(row.booking_rule_id);
      }
      flex = createIDFMFlexInspector(db, bookingRules);
    }
    const allCounts = {};
    let defaultAgency;
    const selected = new Set(agencyIds);
    let keptRoutes, keptTrips, keptServices, keptShapes;
    for (const name of Object.keys(TABLES)) {
      const selectedRow = !agencyIds.length ? () => true : row => {
        if (name === 'routes') return selected.has(row.agency_id);
        if (name === 'trips') return keptRoutes.has(row.route_id);
        if (name === 'stop_times') return keptTrips.has(row.trip_id);
        if (name === 'calendar' || name === 'calendar_dates') return keptServices.has(row.service_id);
        if (name === 'shapes') return keptShapes.has(row.shape_id);
        return true;
      };
      const keep = row => {
        if (!selectedRow(row)) return false;
        if (name === 'stop_times') flex?.inspect(row);
        return true;
      };
      let tableRows = 0;
      const entry = entries.get(`${name}.txt`);
      allCounts[name] = await loadTable(db, zip, entry, name, defaultAgency, keep, onProgress ? async (progress) => {
        tableRows = progress.processedRows;
        await onProgress({ stage: 'import', table: name, totalBytes,
          completedBytes: completedBytes + progress.completedBytes, processedRows: processedRows + tableRows });
      } : undefined);
      completedBytes += entry?.uncompressedSize ?? 0;
      processedRows += tableRows;
      if (agencyIds.length && name === 'routes') keptRoutes = new Set(db.prepare('SELECT route_id FROM routes').all().map(row => row.route_id));
      if (agencyIds.length && name === 'trips') {
        const rows = db.prepare('SELECT trip_id, service_id, shape_id FROM trips').all();
        keptTrips = new Set(rows.map(row => row.trip_id)); keptServices = new Set(rows.map(row => row.service_id));
        keptShapes = new Set(rows.map(row => row.shape_id).filter(Boolean));
      }
      if (name === 'agency' && allCounts.agency === 1) defaultAgency = db.prepare('SELECT agency_id FROM agency').get().agency_id;
    }
    // Await this boundary before the synchronous filtering/indexing work so
    // another Function can report the validation stage while SQLite is busy.
    try { await onStage?.('validate'); } catch { /* Telemetry only. */ }
    if (agencyIds.length) {
      // Scope the feed by agency while retaining every raw GTFS identifier.
      // Filter dependent tables before validation and preserve parent stations.
      const known = new Set(db.prepare('SELECT agency_id FROM agency').all().map(row => row.agency_id));
      if (agencyIds.some(id => !known.has(id))) throw new Error('Unknown selected agency_id');
      db.exec('CREATE TEMP TABLE selected_agencies (id TEXT PRIMARY KEY)');
      const addAgency = db.prepare('INSERT INTO selected_agencies VALUES (?)');
      for (const id of agencyIds) addAgency.run(id);
      db.exec(`DELETE FROM routes WHERE agency_id NOT IN (SELECT id FROM selected_agencies);
        DELETE FROM trips WHERE route_id NOT IN (SELECT route_id FROM routes);
        DELETE FROM stop_times WHERE trip_id NOT IN (SELECT trip_id FROM trips);
        DELETE FROM shapes WHERE shape_id NOT IN (SELECT shape_id FROM trips WHERE shape_id IS NOT NULL);
        DELETE FROM calendar WHERE service_id NOT IN (SELECT service_id FROM trips);
        DELETE FROM calendar_dates WHERE service_id NOT IN (SELECT service_id FROM trips);
        DELETE FROM agency WHERE agency_id NOT IN (SELECT id FROM selected_agencies);
        CREATE TEMP TABLE retained_stops AS WITH RECURSIVE retained(stop_id) AS (
          SELECT DISTINCT stop_id FROM stop_times UNION SELECT s.parent_station FROM stops s
          JOIN retained r ON r.stop_id = s.stop_id WHERE s.parent_station IS NOT NULL
        ) SELECT stop_id FROM retained;
        DELETE FROM stops WHERE stop_id NOT IN (SELECT stop_id FROM retained_stops);
        DELETE FROM transfers WHERE from_stop_id NOT IN (SELECT stop_id FROM stops)
          OR to_stop_id NOT IN (SELECT stop_id FROM stops)
          OR (from_route_id IS NOT NULL AND from_route_id NOT IN (SELECT route_id FROM routes))
          OR (to_route_id IS NOT NULL AND to_route_id NOT IN (SELECT route_id FROM routes))
          OR (from_trip_id IS NOT NULL AND from_trip_id NOT IN (SELECT trip_id FROM trips))
          OR (to_trip_id IS NOT NULL AND to_trip_id NOT IN (SELECT trip_id FROM trips));`);
      for (const name of Object.keys(TABLES)) allCounts[name] = db.prepare(`SELECT COUNT(*) AS n FROM ${q(name)}`).get().n;
    }
    let excludedServices;
    const validated = validateDatabase(db, allCounts, () => { excludedServices = flex?.exclude(allCounts); });
    // Persist this tiny aggregate after agency filtering. The public map can
    // locate newly imported networks without downloading their SQLite snapshot.
    // Older immutable schema-1 manifests remain valid without this field.
    const stopBounds = db.prepare(`SELECT COUNT(*) AS count, MIN(stop_lat) AS minLat, MAX(stop_lat) AS maxLat,
      MIN(stop_lon) AS minLon, MAX(stop_lon) AS maxLon, AVG(stop_lat) AS centerLat, AVG(stop_lon) AS centerLon
      FROM stops WHERE stop_lat IS NOT NULL AND stop_lon IS NOT NULL`).get();
    const manifest = {
      schemaVersion, version, networkId, generatedAt: new Date().toISOString(), sourceSha256, sourceUrl,
      timezone: validated.timezone, ...(agencyIds.length ? { agencyIds } : {}),
      ...(importPolicy ? { importPolicy, excludedServices } : {}),
      counts: Object.fromEntries(COUNTED_TABLES.map((name) => [name, allCounts[name]])),
      serviceStart: validated.serviceStart, serviceEnd: validated.serviceEnd,
      stopBounds: { ...stopBounds },
    };
    db.exec('CREATE TABLE metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL) STRICT');
    db.prepare('INSERT INTO metadata(key,value) VALUES (?,?)').run('manifest', JSON.stringify(manifest));
    db.close(); db = undefined;
    zip.close(); zip = undefined;
    await syncFile(staging);
    // link is atomic and refuses to replace an existing immutable version.
    const versionFile = path.join(versions, `${version}.sqlite`);
    await link(staging, versionFile);
    await writeVersionManifest(versions, manifest);
    await syncDirectory(versions);
    await publishManifest(dataDir, manifest);
    return { ...manifest, unchanged: false };
  } catch (error) {
    let cause = error;
    for (let depth = 0; cause && depth < 8; depth++, cause = cause.cause) {
      if (maxDatabaseBytes !== null && (cause.errcode === 13 || cause.code === 'SQLITE_FULL')) {
        throw Object.assign(new Error('Snapshot exceeds cloud database size limit', { cause: error }), { code: 'snapshot_too_large' });
      }
    }
    throw error;
  } finally {
    db?.close();
    zip?.close();
    if (staging) {
      await rm(staging, { force: true });
      await rm(`${staging}-journal`, { force: true });
    }
    await rm(lock, { recursive: true, force: true });
  }
}

async function writeVersionManifest(directory, manifest) {
  const target = path.join(directory, `${manifest.version}.json`);
  // SQLite metadata is authoritative. A process interrupted after publishing
  // the database may have left a missing/corrupt sidecar from an older build.
  // Reconstruct it without rebuilding or mutating the verified SQLite file.
  try {
    const previous = JSON.parse(await readFile(target, 'utf8'));
    if (JSON.stringify(previous) === JSON.stringify(manifest)) return;
  } catch (error) {
    if (error.code !== 'ENOENT' && !(error instanceof SyntaxError)) throw error;
  }
  const temporary = path.join(directory, `.${manifest.version}-${randomUUID()}.json.tmp`);
  try {
    await writeFile(temporary, `${JSON.stringify(manifest, null, 2)}\n`, { flag: 'wx', mode: 0o600 });
    await syncFile(temporary);
    await rename(temporary, target);
    await syncDirectory(directory);
  } finally { await rm(temporary, { force: true }); }
}

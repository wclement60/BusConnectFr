// Diagnostics crossing the child/parent boundary are identifiers from this
// closed vocabulary. Never include a feed value, URL or exception message.
const tables = ['agency', 'routes', 'stops', 'trips', 'stop_times', 'calendar', 'calendar_dates', 'shapes', 'transfers'];
const references = ['routes_agency_id', 'stops_parent_station', 'trips_route_id', 'trips_service_id',
  'trips_shape_id', 'stop_times_trip_id', 'stop_times_stop_id', 'trips_without_stop_times',
  'transfers_from_stop_id', 'transfers_to_stop_id'];
export const IMPORT_VALIDATION_CODES = Object.freeze([
  ...tables.flatMap(table => [`gtfs_empty_${table}`, `gtfs_duplicate_${table}`, `gtfs_invalid_${table}`]),
  ...references.map(reference => `gtfs_reference_${reference}`),
  'gtfs_missing_services', 'gtfs_missing_agency_id', 'gtfs_multiple_timezones',
  'gtfs_missing_endpoint_time', 'gtfs_missing_service_dates', 'gtfs_integrity', 'gtfs_invalid_flex_window',
]);
const safeCodes = new Set([...IMPORT_VALIDATION_CODES, 'snapshot_too_large', 'ENOSPC', 'EACCES',
  'ENOENT', 'ECONNRESET', 'ETIMEDOUT', 'ERR_SQLITE_ERROR', 'SQLITE_FULL']);
export function safeImportErrorCode(error) {
  return safeCodes.has(error?.code) ? error.code : 'import_failed';
}
export function importValidationError(code, message, cause) {
  if (!IMPORT_VALIDATION_CODES.includes(code)) throw new TypeError('Unknown import diagnostic');
  return Object.assign(new Error(message, { cause }), { code });
}

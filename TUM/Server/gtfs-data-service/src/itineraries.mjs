import { performance } from 'node:perf_hooks';

const MAX_EVENTS = 200_000;
const MAX_EXPANSIONS = 400_000;
const MAX_SEARCH_MS = 2_000;
const IDFM_MAX_SEARCH_MS = 3_500;
const WINDOW_SECONDS = 6 * 3600;
export class ItineraryLimitError extends Error {
  constructor() { super('Journey search exceeds the bounded search budget'); this.status = 422; this.code = 'search_too_large'; }
}

/** Timetable search over a single immutable feed and a single GTFS service day.
 * Walking links come exclusively from transfers.txt. A change at the same stop
 * uses 120 seconds unless an applicable GTFS transfer rule overrides it.
 * No live times, user data, cross-network guesses or geographic shortcuts.
 */
export function planItineraries(db, { networkId, origins, destinations, from, maxTransfers, limit, serviceDate,
  activeServicesSQL, calendarBindings }, { now = () => performance.now(), maxMilliseconds = networkId === 'IDFM' ? IDFM_MAX_SEARCH_MS : MAX_SEARCH_MS } = {}) {
  if (!Number.isFinite(maxMilliseconds) || maxMilliseconds <= 0 || maxMilliseconds > 10_000) {
    throw new TypeError('Invalid journey search time budget');
  }
  const deadline = now() + maxMilliseconds;
  const checkTime = () => { if (now() >= deadline) throw new ItineraryLimitError(); };
  const until = from + WINDOW_SECONDS;
  const regional = networkId === 'IDFM';
  const trips = new Map(), boardingByStop = new Map(), transfers = new Map();
  const wanted = new Set(destinations), destinationAlights = new Map(), finalBoardingByStop = new Map();
  const eventSelect = `SELECT st.trip_id, t.route_id, st.stop_id, st.stop_sequence, st.arrival_time, st.departure_time,
      st.arrival_seconds, st.departure_seconds, COALESCE(st.pickup_type, 0) AS pickup_type,
      COALESCE(st.drop_off_type, 0) AS drop_off_type
    FROM trips t JOIN stop_times st ON st.trip_id = t.trip_id`;
  let eventCount = 0, transferCount = 0;
  function addEvents(events) {
    eventCount += events.length;
    if (eventCount > MAX_EVENTS) throw new ItineraryLimitError();
    for (const event of events) {
      if (!trips.has(event.trip_id)) trips.set(event.trip_id, []);
      const stops = trips.get(event.trip_id); event.index = stops.length; stops.push(event);
      if (regional && wanted.has(event.stop_id) && event.drop_off_type !== 1) {
        if (!destinationAlights.has(event.trip_id)) destinationAlights.set(event.trip_id, []);
        destinationAlights.get(event.trip_id).push(event);
      }
      if (event.pickup_type !== 1 && event.departure_seconds <= until) {
        if (!boardingByStop.has(event.stop_id)) boardingByStop.set(event.stop_id, []);
        boardingByStop.get(event.stop_id).push(event);
      }
    }
  }
  function sortBoarding() {
    for (const [stop, rows] of boardingByStop) {
      rows.sort((a, b) => a.departure_seconds - b.departure_seconds || a.trip_id.localeCompare(b.trip_id)
        // SQL's original trip/sequence order breaks collation ties. Lazy batch
        // insertion must not change that order for equivalent Unicode IDs.
        || (regional ? Buffer.compare(Buffer.from(a.trip_id), Buffer.from(b.trip_id)) || a.stop_sequence - b.stop_sequence : 0));
      if (regional) finalBoardingByStop.set(stop, rows.filter(board => destinationAlights.get(board.trip_id)?.some(end =>
        end.index > board.index && end.arrival_seconds >= board.departure_seconds)));
      checkTime();
    }
  }
  function addTransfers(rows) {
    transferCount += rows.length;
    if (transferCount > 20000) throw new ItineraryLimitError();
    for (const row of rows) {
      if (!transfers.has(row.from_stop_id)) transfers.set(row.from_stop_id, []);
      transfers.get(row.from_stop_id).push(row);
    }
  }
  if (!regional) {
    const events = db.prepare(`${activeServicesSQL}
      ${eventSelect}
      WHERE t.service_id IN (SELECT service_id FROM active_services)
        AND st.arrival_seconds IS NOT NULL AND st.departure_seconds IS NOT NULL
        AND st.departure_seconds >= ? AND st.arrival_seconds <= ?
      ORDER BY t.trip_id, st.stop_sequence LIMIT ?`).all(...calendarBindings, from, until, MAX_EVENTS + 1);
    // DatabaseSync cannot interrupt SQL from a JS timer. The VPS also runs query
    // work outside the HTTP process; this deadline bounds the subsequent search.
    checkTime();
    addEvents(events);
    sortBoarding();
    addTransfers(db.prepare('SELECT * FROM transfers LIMIT 20001').all());
  }

  // A regional feed can contain millions of unrelated daily events. Keep the
  // same budgets, but materialize only courses boardable in each search round.
  // This is an exact reachability restriction, not a geographical corridor or
  // an arbitrary first-N shortlist. Every reachable candidate is loaded or the
  // entire request fails explicitly when its cumulative budget is exceeded.
  const loadedTransferStops = new Set();
  // One remaining connection imposes a necessary reverse reachability set:
  // alight at the destination, or at a stop from which a final destination
  // course can be boarded. Ignore prohibitions/minimum times here only to make
  // this set conservative; the forward search still applies each exact rule.
  function penultimateAlights(latestUsefulArrival) {
    const cutoff = Math.min(until, latestUsefulArrival);
    const rows = db.prepare(`${activeServicesSQL}, destination_visits AS MATERIALIZED (
      SELECT st.trip_id, st.stop_sequence, st.arrival_seconds FROM stop_times st
      JOIN trips t ON t.trip_id = st.trip_id
      WHERE st.stop_id IN (${destinations.map(() => '?').join(',')})
        AND t.service_id IN (SELECT service_id FROM active_services)
        AND st.departure_seconds >= ? AND st.arrival_seconds BETWEEN ? AND ?
        AND COALESCE(st.drop_off_type,0) <> 1), final_starts AS MATERIALIZED (
      SELECT st.stop_id, MAX(st.departure_seconds) AS latest FROM destination_visits d
      CROSS JOIN stop_times st WHERE st.trip_id = d.trip_id AND st.stop_sequence < d.stop_sequence
        AND st.arrival_seconds IS NOT NULL AND st.departure_seconds >= ?
        AND st.departure_seconds <= d.arrival_seconds AND COALESCE(st.pickup_type,0) <> 1
      GROUP BY st.stop_id), possible_alights AS (
      SELECT stop_id, latest FROM final_starts UNION ALL
      SELECT x.from_stop_id AS stop_id, f.latest FROM transfers x
        JOIN final_starts f ON f.stop_id = x.to_stop_id)
      SELECT stop_id, MAX(latest) AS latest FROM possible_alights GROUP BY stop_id LIMIT ?`)
      .all(...calendarBindings, ...destinations, from, from, cutoff, from, MAX_EVENTS + 1);
    checkTime();
    if (rows.length > MAX_EVENTS) throw new ItineraryLimitError();
    const reachable = new Map(rows.map(row => [row.stop_id, row.latest]));
    for (const stop of destinations) reachable.set(stop, cutoff);
    return reachable;
  }
  function prepareRegionalRound(labels, latestUsefulArrival, remainingRides) {
    const finalRide = remainingRides === 1;
    const usefulAlights = remainingRides === 2 ? penultimateAlights(latestUsefulArrival) : null;
    const pendingTransfers = [];
    for (const [stop, variants] of labels) {
      if (!loadedTransferStops.has(stop) && variants.some(label => label.segments.length && label.arrival <= latestUsefulArrival)) {
        pendingTransfers.push(stop);
      }
    }
    for (let offset = 0; offset < pendingTransfers.length; offset += 200) {
      const batch = pendingTransfers.slice(offset, offset + 200);
      const rows = db.prepare(`SELECT * FROM transfers WHERE from_stop_id IN (${batch.map(() => '?').join(',')}) LIMIT ?`)
        .all(...batch, 20001 - transferCount);
      checkTime();
      addTransfers(rows);
      for (const stop of batch) loadedTransferStops.add(stop);
    }
    const boardingStarts = new Map();
    for (const [stop, variants] of labels) {
      for (const label of variants) {
        if (label.arrival > latestUsefulArrival) continue;
        const previous = label.segments.at(-1);
        const rules = previous ? (transfers.get(stop) ?? []).filter(row =>
          (!row.from_trip_id || row.from_trip_id === previous.trip_id)
            && (!row.from_route_id || row.from_route_id === previous.route_id)) : [];
        for (const target of [stop, ...rules.map(row => row.to_stop_id)]) {
          // A timed/specific transfer may require zero minutes: the exact
          // minimum and prohibitions are still applied by the search below.
          boardingStarts.set(target, Math.min(boardingStarts.get(target) ?? Infinity, label.arrival));
        }
      }
      checkTime();
    }
    const starts = [...boardingStarts], candidateTrips = new Set();
    const boardingUntil = Math.min(until, latestUsefulArrival);
    for (let offset = 0; offset < starts.length; offset += 200) {
      const batch = starts.slice(offset, offset + 200);
      const destinationFilter = finalRide ? `, destination_trips AS MATERIALIZED (
        SELECT DISTINCT trip_id FROM stop_times WHERE stop_id IN (${destinations.map(() => '?').join(',')})
          AND departure_seconds >= ? AND arrival_seconds BETWEEN ? AND ? AND COALESCE(drop_off_type,0) <> 1)` : '';
      const candidates = db.prepare(`${activeServicesSQL}, boarding_stops(stop_id, ready) AS (VALUES ${batch.map(() => '(?,?)').join(',')})${destinationFilter},
        boardable_trips AS MATERIALIZED (
          SELECT DISTINCT st.trip_id FROM boarding_stops b CROSS JOIN stop_times st
          WHERE st.stop_id = b.stop_id
            AND st.arrival_seconds IS NOT NULL AND st.departure_seconds IS NOT NULL
            AND st.departure_seconds >= b.ready AND st.departure_seconds <= ? AND st.arrival_seconds <= ?
            AND COALESCE(st.pickup_type, 0) <> 1
            ${finalRide ? 'AND st.trip_id IN (SELECT trip_id FROM destination_trips)' : ''})
        SELECT b.trip_id FROM boardable_trips b CROSS JOIN trips t
        WHERE t.trip_id = b.trip_id AND t.service_id IN (SELECT service_id FROM active_services) LIMIT ?`)
        .all(...calendarBindings, ...batch.flat(), ...(finalRide ? [...destinations, from, from, boardingUntil] : []),
          boardingUntil, until, MAX_EVENTS + 1);
      checkTime();
      if (candidates.length > MAX_EVENTS) throw new ItineraryLimitError();
      for (const row of candidates) if (!trips.has(row.trip_id)) candidateTrips.add(row.trip_id);
      // Every candidate has at least one timed event. Bound identifiers before
      // materializing their complete stop lists, then apply the event budget.
      if (candidateTrips.size + eventCount > MAX_EVENTS) throw new ItineraryLimitError();
    }
    let ids = [...candidateTrips];
    if (usefulAlights) {
      const usefulIds = [], stopIds = JSON.stringify([...usefulAlights.keys()]);
      for (let offset = 0; offset < ids.length; offset += 200) {
        const batch = ids.slice(offset, offset + 200);
        const rows = db.prepare(`SELECT DISTINCT trip_id FROM stop_times
          WHERE trip_id IN (${batch.map(() => '?').join(',')})
            AND stop_id IN (SELECT value FROM json_each(?)) AND departure_seconds >= ?
            AND arrival_seconds BETWEEN ? AND ? AND COALESCE(drop_off_type,0) <> 1`)
          .all(...batch, stopIds, from, from, boardingUntil);
        checkTime();
        usefulIds.push(...rows.map(row => row.trip_id));
      }
      ids = usefulIds;
    }
    for (let offset = 0; offset < ids.length; offset += 200) {
      const batch = ids.slice(offset, offset + 200);
      const events = db.prepare(`${eventSelect}
        WHERE t.trip_id IN (${batch.map(() => '?').join(',')})
          AND st.arrival_seconds IS NOT NULL AND st.departure_seconds IS NOT NULL
          AND st.departure_seconds >= ? AND st.arrival_seconds <= ?
        ORDER BY t.trip_id, st.stop_sequence LIMIT ?`).all(...batch, from, until, MAX_EVENTS + 1 - eventCount);
      checkTime();
      addEvents(events);
    }
    if (ids.length) sortBoarding();
    return usefulAlights;
  }
  const results = new Map();
  let labels = new Map(origins.map(stop => [stop, [{ stop, arrival: from, segments: [], transfers: [], signature: '' }]]));
  let expansions = 0, ordinal = 0;
  const tick = () => {
    if (++expansions > MAX_EXPANSIONS) throw new ItineraryLimitError();
    if ((expansions & 255) === 0) checkTime();
  };
  const order = (a, b) => a.arrival - b.arrival || a.segments.length - b.segments.length
    || (a.segments[0]?._departure ?? 0) - (b.segments[0]?._departure ?? 0) || a.signature.localeCompare(b.signature);
  const bestArrivals = [];
  let latestUsefulArrival = Infinity;

  function rememberResult(key, item) {
    const fresh = !results.has(key);
    results.set(key, item);
    if (!fresh) return;
    // Only the arrival cutoff is needed for safe pruning. Equality is retained
    // because ride count, initial departure and exact IDs still break ties.
    let position = 0;
    while (position < bestArrivals.length && bestArrivals[position] <= item.arrival) position++;
    bestArrivals.splice(position, 0, item.arrival);
    if (bestArrivals.length > limit) bestArrivals.pop();
    if (bestArrivals.length === limit) latestUsefulArrival = bestArrivals.at(-1);
  }

  function rememberLabel(next, stop, trip, item) {
    let incoming = next.get(stop);
    if (!incoming) { incoming = new Map(); next.set(stop, incoming); }
    let bucket = incoming.get(trip);
    if (!bucket) { bucket = { items: [], signatures: new Set() }; incoming.set(trip, bucket); }
    if (bucket.signatures.has(item.signature)) return;
    const rows = bucket.items;
    if (rows.length === limit && order(item, rows.at(-1)) >= 0) return;
    let low = 0, high = rows.length;
    while (low < high) {
      const middle = (low + high) >>> 1;
      if (order(rows[middle], item) <= 0) low = middle + 1;
      else high = middle;
    }
    rows.splice(low, 0, item);
    bucket.signatures.add(item.signature);
    if (rows.length > limit) bucket.signatures.delete(rows.pop().signature);
  }

  for (let ride = 0; ride <= maxTransfers && labels.size; ride++) {
    const usefulAlights = regional ? prepareRegionalRound(labels, latestUsefulArrival, maxTransfers - ride + 1) : null;
    const next = new Map();
    for (const [fromStop, variants] of labels) {
      for (const label of variants) {
        if (label.arrival > latestUsefulArrival) continue;
        const previous = label.segments.at(-1);
        const rules = (transfers.get(fromStop) ?? []).filter(row => !previous
          || ((!row.from_trip_id || row.from_trip_id === previous.trip_id) && (!row.from_route_id || row.from_route_id === previous.route_id)));
        const boardingStops = previous ? new Set([fromStop, ...rules.map(row => row.to_stop_id)]) : new Set([fromStop]);
        for (const stop of boardingStops) {
          const boards = (regional && ride === maxTransfers ? finalBoardingByStop : boardingByStop).get(stop) ?? [];
          let start = 0;
          if (regional) {
            // Even a timed transfer cannot board before arrival. Skip the
            // sorted prefix without spending one expansion per expired bus.
            let high = boards.length;
            while (start < high) {
              const middle = (start + high) >>> 1;
              if (boards[middle].departure_seconds < label.arrival) start = middle + 1;
              else high = middle;
            }
          }
          for (let boardingIndex = start; boardingIndex < boards.length; boardingIndex++) {
            const board = boards[boardingIndex];
            tick();
            if (board.departure_seconds > latestUsefulArrival) break;
            if (previous?.trip_id === board.trip_id) continue;
            let seconds = previous ? 120 : 0;
            if (previous) {
              const applicable = rules.filter(row => row.to_stop_id === stop
                && (!row.to_trip_id || row.to_trip_id === board.trip_id)
                && (!row.to_route_id || row.to_route_id === board.route_id));
              // Specific trip rules precede route rules, which precede stop rules.
              const specificity = row => (row.from_trip_id ? 4 : 0) + (row.to_trip_id ? 4 : 0)
                + (row.from_route_id ? 1 : 0) + (row.to_route_id ? 1 : 0);
              applicable.sort((a, b) => specificity(b) - specificity(a));
              const best = applicable.length ? applicable.filter(row => specificity(row) === specificity(applicable[0])) : [];
              if (best.some(row => row.transfer_type === 3)) continue;
              if (best.length) {
                // Types 4/5 (in-seat transfers) are unsupported; never treat
                // them as pedestrian interchange links.
                if (best.some(row => ![0, 1, 2].includes(row.transfer_type))) continue;
                seconds = Math.max(...best.map(row => row.transfer_type === 1 ? 0 : (row.min_transfer_time ?? 120)));
              } else if (stop !== fromStop) continue;
            }
            if (board.departure_seconds < label.arrival + seconds) continue;
            const finalRide = regional && ride === maxTransfers;
            const stopTimes = finalRide ? destinationAlights.get(board.trip_id) ?? [] : trips.get(board.trip_id);
            for (let index = finalRide ? 0 : board.index + 1; index < stopTimes.length; index++) {
              const end = stopTimes[index];
              if (finalRide && end.index <= board.index) continue;
              tick();
              if (usefulAlights && end.arrival_seconds > (usefulAlights.get(end.stop_id) ?? -Infinity)) continue;
              if (end.drop_off_type === 1 || end.arrival_seconds < board.departure_seconds
                  || end.arrival_seconds > until || end.arrival_seconds > latestUsefulArrival) continue;
              const segment = { trip_id: board.trip_id, route_id: board.route_id, service_date: serviceDate,
                from_stop_id: board.stop_id, to_stop_id: end.stop_id,
                departure_time: board.departure_time, arrival_time: end.arrival_time,
                from_sequence: board.stop_sequence, to_sequence: end.stop_sequence, _departure: board.departure_seconds };
              const segmentKey = `${board.trip_id.length}:${board.trip_id}:${board.stop_sequence}:${end.stop_sequence}`;
              const key = label.signature ? `${label.signature}|${segmentKey}` : segmentKey;
              const item = { stop: end.stop_id, arrival: end.arrival_seconds, signature: key, ordinal: ordinal++,
                segments: [...label.segments, segment], transfers: [...label.transfers,
                  ...(previous ? [{ from_stop_id: fromStop, to_stop_id: board.stop_id, walk_seconds: seconds }] : [])] };
              if (wanted.has(end.stop_id)) rememberResult(key, item);
              // No following ride will consume labels from the final round.
              if (ride === maxTransfers) continue;
              // At most 20 labels per (stop, incoming trip), never a global
              // stop limit: transfer eligibility can depend on trip identity.
              rememberLabel(next, end.stop_id, board.trip_id, item);
            }
          }
        }
      }
    }
    labels = new Map();
    for (const [stop, incoming] of next) {
      checkTime();
      const rows = [...incoming.values()].flatMap(bucket => bucket.items);
      // Sort once per stop/round. Ordinal retains the previous stable sort's
      // insertion order even for distinct Unicode IDs that collate equally.
      rows.sort((a, b) => order(a, b) || a.ordinal - b.ordinal);
      labels.set(stop, rows);
    }
  }
  checkTime();
  const selected = [...results.values()].sort(order).slice(0, limit);
  checkTime();
  return { items: selected.map(item => ({
    segments: item.segments.map(({ _departure, ...segment }) => segment), transfers: item.transfers,
  })), windowSeconds: WINDOW_SECONDS };
}

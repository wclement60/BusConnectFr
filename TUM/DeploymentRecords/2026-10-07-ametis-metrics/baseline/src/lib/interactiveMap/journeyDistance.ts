import { journeyMatchesSelection } from "./journeyPresentation";
import type { MapVehicle, MapVehicleJourneyResponse, MapVehicleStop } from "./types";

type Point = [number, number];
type StopPoint = Pick<MapVehicleStop, "id" | "sequence" | "lat" | "lon">;
type Segment = { a: Point; b: Point; run: number; along: number; length: number };
type Match = { run: number; along: number; distance: number };
type Window = { run: number; minimum: number; maximum: number };
type Input = { vehicle: MapVehicle; journey: MapVehicleJourneyResponse | null; stops: MapVehicleStop[]; nextIndex: number; now?: number };
type Reason = "missing-journey" | "missing-shape" | "estimated-shape" | "unknown-next-stop" | "unmatched-stop" | "ambiguous-position" | "off-route" | "geometry-limit";
export type JourneyDistance = {
  status: "ready" | "unavailable";
  reason?: Reason;
  /** Measured along the exact shape; null never means zero metres. */
  metersToNext: number | null;
  metersByStop: (number | null)[];
  /** Stop index plus fraction between adjacent timeline dots. */
  timelinePosition: number | null;
  segmentProgress: number | null;
  /** Whole course measured from its first stop to its last stop on one continuous shape. */
  totalJourneyMeters: number | null;
  /** GPS distance from the course origin, never a count of passed stops. */
  traveledJourneyMeters: number | null;
  /** Cumulative distances from the same origin, aligned with the supplied stop list. */
  stopJourneyMeters: (number | null)[];
};

const MAX_SEGMENTS = 20_000;
const MAX_PROJECTIONS = 2_000_000;
const MAX_CANDIDATES = 64;
const STOP_SNAP_METERS = 75;
const GPS_SNAP_METERS = 100;
const NEAR_BEST_METERS = 12;
const radians = (degrees: number) => degrees * Math.PI / 180;
function valid(point: Point): boolean {
  return Array.isArray(point) && point.length === 2 && Number.isFinite(point[0]) && Math.abs(point[0]) <= 85
    && Number.isFinite(point[1]) && Math.abs(point[1]) <= 180 && (point[0] !== 0 || point[1] !== 0);
}
function meters(a: Point, b: Point): number {
  const h = Math.sin(radians(b[0] - a[0]) / 2) ** 2
    + Math.cos(radians(a[0])) * Math.cos(radians(b[0])) * Math.sin(radians(b[1] - a[1]) / 2) ** 2;
  return 12_742_000 * Math.asin(Math.min(1, Math.sqrt(h)));
}
function stopPoint(stop: StopPoint): Point | null {
  const point: Point = [stop.lat ?? NaN, stop.lon ?? NaN];
  return valid(point) ? point : null;
}

/** Preserve supplied travel order, breaking at gaps instead of adding connectors. */
function segmentsOf(paths: Point[][]): Segment[] | null {
  const segments: Segment[] = [];
  let run = 0;
  for (const path of paths) {
    run++;
    let along = 0;
    for (let i = 1; i < path.length; i++) {
      const a = path[i - 1], b = path[i];
      if (!valid(a) || !valid(b) || Math.abs(a[1] - b[1]) > 180) { run++; along = 0; continue; }
      const length = meters(a, b);
      if (length < .01) continue;
      segments.push({ a, b, run, along, length });
      along += length;
      if (segments.length > MAX_SEGMENTS) return null;
    }
  }
  return segments;
}
function project(point: Point, segment: Segment): Match {
  const longitudeScale = Math.cos(radians(point[0]));
  const dx = (segment.b[1] - segment.a[1]) * longitudeScale, dy = segment.b[0] - segment.a[0];
  const t = Math.max(0, Math.min(1, ((point[1] - segment.a[1]) * longitudeScale * dx + (point[0] - segment.a[0]) * dy) / (dx * dx + dy * dy)));
  const projected: Point = [segment.a[0] + (segment.b[0] - segment.a[0]) * t, segment.a[1] + (segment.b[1] - segment.a[1]) * t];
  return { run: segment.run, along: segment.along + segment.length * t, distance: meters(point, projected) };
}
function candidates(point: Point, segments: Segment[], maximum: number, window?: Window): Match[] {
  // Scope BEFORE selecting local minima: a later return leg can be physically
  // closer than the current leg, without belonging to the vehicle's next visit.
  const projections = segments.flatMap(segment => {
    if (window && (segment.run !== window.run || segment.along > window.maximum || segment.along + segment.length < window.minimum)) return [];
    const match = project(point, segment);
    return !window || match.along >= window.minimum && match.along <= window.maximum ? [match] : [];
  });
  const matches: Match[] = [];
  for (let i = 0; i < projections.length; i++) {
    const match = projections[i], before = projections[i - 1], after = projections[i + 1];
    if (match.distance > maximum || before?.run === match.run && before.distance < match.distance
      || after?.run === match.run && after.distance < match.distance) continue;
    const previous = matches.at(-1);
    if (previous?.run === match.run && Math.abs(previous.along - match.along) < 2) {
      if (match.distance < previous.distance) matches[matches.length - 1] = match;
    } else matches.push(match);
  }
  if (!matches.length) return [];
  const best = Math.min(...matches.map(match => match.distance));
  const nearby = matches.filter(match => match.distance <= best + NEAR_BEST_METERS);
  return nearby.length <= MAX_CANDIDATES ? nearby : [];
}
function precedes(a: Match, b: Match, repeated: boolean): boolean {
  return a.run < b.run || a.run === b.run && b.along >= a.along + (repeated ? 1 : -.1);
}
function samePlace(a: Match, b: Match, tolerance = 2): boolean {
  return a.run === b.run && Math.abs(a.along - b.along) <= tolerance;
}

/** Forward/backward reachability only accepts visits with one possible position. */
function anchorsFor(stops: StopPoint[], segments: Segment[]): (Match | null)[] {
  const result: (Match | null)[] = stops.map(() => null);
  const visits = stops.flatMap((stop, index) => {
    const point = stopPoint(stop);
    const matches = point ? candidates(point, segments, STOP_SNAP_METERS) : [];
    return matches.length ? [{ index, stop, matches }] : [];
  });
  if (!visits.length) return result;
  const forward: boolean[][] = [], backward: boolean[][] = [];
  for (let i = 0; i < visits.length; i++) {
    forward[i] = visits[i].matches.map(match => !i || visits[i - 1].matches.some((previous, j) => forward[i - 1][j]
      && precedes(previous, match, visits[i - 1].stop.id === visits[i].stop.id)));
  }
  for (let i = visits.length - 1; i >= 0; i--) {
    backward[i] = visits[i].matches.map(match => i === visits.length - 1 || visits[i + 1].matches.some((next, j) => backward[i + 1][j]
      && precedes(match, next, visits[i].stop.id === visits[i + 1].stop.id)));
    const possible = visits[i].matches.filter((_match, j) => forward[i][j] && backward[i][j]);
    if (possible.length && possible.every(match => samePlace(match, possible[0]))) result[visits[i].index] = possible.reduce((a, b) => a.distance <= b.distance ? a : b);
  }
  return result;
}

/** A line branch can represent a course only when every ordered visit has one position. */
export function fitOrderedCourseShape(path: Point[], stops: StopPoint[]): Point[] | null {
  if (stops.length < 2 || path.length < 2 || path.some(point => !valid(point))) return null;
  let segments = segmentsOf([path]);
  if (!segments?.length || segments.length * stops.length > MAX_PROJECTIONS) return null;
  let anchors = anchorsFor(stops, segments);
  let maximum = Infinity;
  // WKT rings have an arbitrary first vertex. A course may start halfway round
  // the same ring; unwrap one additional turn only when linear matching fails.
  if (anchors.some(anchor => !anchor) && path[0][0] === path.at(-1)![0] && path[0][1] === path.at(-1)![1]) {
    const last = segments.at(-1)!;
    maximum = last.along + last.length;
    segments = segmentsOf([path.concat(path.slice(1))]);
    if (!segments?.length || segments.length * stops.length > MAX_PROJECTIONS) return null;
    anchors = anchorsFor(stops, segments);
  }
  const start = anchors[0], end = anchors.at(-1);
  if (!start || !end || end.along - start.along <= 1 || end.along - start.along > maximum + .1 || anchors.some(anchor => !anchor || anchor.run !== start.run)) return null;
  const result: Point[] = [];
  for (const segment of segments) {
    if (segment.along + segment.length < start.along || segment.along > end.along) continue;
    const from = Math.max(0, (start.along - segment.along) / segment.length);
    const to = Math.min(1, (end.along - segment.along) / segment.length);
    if (to <= from) continue;
    const at = (fraction: number): Point => fraction === 0 ? segment.a : fraction === 1 ? segment.b
      : [segment.a[0] + (segment.b[0] - segment.a[0]) * fraction, segment.a[1] + (segment.b[1] - segment.a[1]) * fraction];
    const first = at(from), last = at(to), previous = result.at(-1);
    if (!previous || meters(previous, first) > .01) result.push(first);
    result.push(last);
  }
  return result.length >= 2 ? result : null;
}
function sameStops(a: StopPoint[], b: MapVehicleStop[]): boolean {
  return a.length === b.length && a.every((stop, i) => stop.id === b[i].id && stop.sequence === b[i].sequence && stop.lat === b[i].lat && stop.lon === b[i].lon);
}
function endpointMatches(actual: StopPoint, expected: StopPoint, course: StopPoint[]): boolean {
  return actual.id === expected.id && (actual.sequence === expected.sequence || course.filter(stop => stop.id === expected.id).length === 1);
}
function wholeCourse(anchors: (Match | null)[], journey: MapVehicleJourneyResponse, stops: MapVehicleStop[]) {
  const start = anchors[0], end = anchors.at(-1);
  const origin = journey.stops[0], terminal = journey.stops.at(-1);
  // A remaining-stop subset cannot silently become the origin of the full course.
  if (!journey.fullJourney || stops.length < 2 || !origin || !terminal || !start || !end || start.run !== end.run
    || !endpointMatches(stops[0], origin, journey.stops) || !endpointMatches(stops[stops.length - 1], terminal, journey.stops)
    || end.along - start.along <= 1) return null;
  return { start, end, total: end.along - start.along,
    stops: anchors.map(anchor => anchor?.run === start.run && anchor.along >= start.along - .1 && anchor.along <= end.along + .1
      ? Math.max(0, Math.min(end.along - start.along, anchor.along - start.along)) : null) };
}
function uniquePosition(matches: Match[], run: number, minimum: number, maximum: number): Match | null {
  const options = matches.filter(match => match.run === run && match.along >= minimum && match.along <= maximum);
  return options.length && matches.every(match => match.run === run) && options.every(match => samePlace(match, options[0], 30))
    ? options.reduce((a, b) => a.distance <= b.distance ? a : b) : null;
}
function sameResult(a: JourneyDistance, b: JourneyDistance): boolean {
  return a.status === b.status && a.reason === b.reason && a.metersToNext === b.metersToNext && a.timelinePosition === b.timelinePosition
    && a.segmentProgress === b.segmentProgress && a.metersByStop.length === b.metersByStop.length && a.metersByStop.every((value, i) => value === b.metersByStop[i])
    && a.totalJourneyMeters === b.totalJourneyMeters && a.traveledJourneyMeters === b.traveledJourneyMeters
    && a.stopJourneyMeters.length === b.stopJourneyMeters.length && a.stopJourneyMeters.every((value, i) => value === b.stopJourneyMeters[i]);
}

/**
 * Pure measurement, memoized per mounted timeline. Static projections are reused
 * across prediction-only frames; GPS only projects once onto the prepared shape.
 * No straight-line fallback, guessed speed, persisted state or passage inference.
 */
export function createJourneyDistanceSelector() {
  let prepared: { paths: Point[][]; stops: StopPoint[]; segments: Segment[] | null; anchors: (Match | null)[] } | undefined;
  let previous: JourneyDistance | undefined;
  let lastLocated: { preparation: typeof prepared; identity: string; nextIndex: number; at: number; observedAt: number; position: Match } | undefined;
  return ({ vehicle, journey, stops, nextIndex, now = Date.now() }: Input): JourneyDistance => {
    const unavailable = (reason: Reason): JourneyDistance => ({ status: "unavailable", reason, metersToNext: null,
      metersByStop: stops.map(() => null), timelinePosition: null, segmentProgress: null,
      totalJourneyMeters: null, traveledJourneyMeters: null, stopJourneyMeters: stops.map(() => null) });
    let result: JourneyDistance;
    if (!journeyMatchesSelection(journey, vehicle) || journey.status !== "ready") result = unavailable("missing-journey");
    else if (journey.geometrySource === "directions") result = unavailable("estimated-shape");
    else if (!journey.paths.length) result = unavailable("missing-shape");
    else {
      if (!prepared || prepared.paths !== journey.paths || !sameStops(prepared.stops, stops)) {
        const segments = segmentsOf(journey.paths);
        const usable = segments && segments.length * stops.length <= MAX_PROJECTIONS ? segments : null;
        prepared = { paths: journey.paths, stops: stops.map(({ id, sequence, lat, lon }) => ({ id, sequence, lat, lon })),
          segments: usable, anchors: usable ? anchorsFor(stops, usable) : [] };
      }
      // A cancelled call can still lie ahead of GPS. It is not evidence that
      // the bus has reached that platform on its way to the next served stop.
      let priorIndex = nextIndex - 1;
      while (priorIndex >= 0 && stops[priorIndex]?.cancelled && !stops[priorIndex].passed) priorIndex--;
      const next = prepared.anchors[nextIndex], prior = priorIndex >= 0 ? prepared.anchors[priorIndex] : null;
      const whole = wholeCourse(prepared.anchors, journey, stops);
      const visitKnown = Number.isInteger(nextIndex) && nextIndex >= 0 && nextIndex < stops.length && !stops[nextIndex].passed && !stops[nextIndex].cancelled;
      const window = visitKnown && next ? { run: next.run, minimum: prior?.run === next.run ? prior.along - 30 : 0, maximum: next.along + 15 } : null;
      const gpsMatches = window && prepared.segments && valid([vehicle.lat, vehicle.lon]) ? candidates([vehicle.lat, vehicle.lon], prepared.segments, GPS_SNAP_METERS, window) : [];
      let position: Match | null = null;
      if (!prepared.segments) result = unavailable("geometry-limit");
      else if (!visitKnown) result = unavailable("unknown-next-stop");
      else if (!next) result = unavailable("unmatched-stop");
      else if (!valid([vehicle.lat, vehicle.lon])) result = unavailable("off-route");
      else {
        position = uniquePosition(gpsMatches, next.run, window!.minimum, window!.maximum);
        if (!position) result = unavailable(gpsMatches.length ? "ambiguous-position" : "off-route");
        else {
          const along = Math.min(next.along, Math.max(prior?.run === next.run ? prior.along : 0, position.along));
          position = { ...position, along };
          const length = prior?.run === next.run ? next.along - prior.along : 0;
          const segmentProgress = length > 1 ? Math.max(0, Math.min(1, (along - prior!.along) / length)) : null;
          const metersByStop: (number | null)[] = stops.map(() => null);
          for (let i = nextIndex; i < stops.length; i++) {
            const anchor = prepared.anchors[i];
            if (!anchor || anchor.run !== next.run || anchor.along + 1 < along) break;
            if (!stops[i].passed && !stops[i].cancelled) metersByStop[i] = Math.max(0, anchor.along - along);
          }
          result = { status: "ready", metersToNext: Math.max(0, next.along - along), metersByStop,
            timelinePosition: segmentProgress !== null && priorIndex === nextIndex - 1 ? priorIndex + segmentProgress : nextIndex === 0 ? 0 : null, segmentProgress,
            totalJourneyMeters: null, traveledJourneyMeters: null, stopJourneyMeters: stops.map(() => null) };
        }
      }
      const identity = JSON.stringify([vehicle.networkId, vehicle.id, vehicle.journeyId, vehicle.source, vehicle.serviceDate, vehicle.tripStartTime]);
      const at = Date.parse(vehicle.recordedAt ?? "");
      if (position) {
        const sameFrame = lastLocated?.preparation === prepared && lastLocated.identity === identity && lastLocated.nextIndex === nextIndex && lastLocated.at === at;
        lastLocated = { preparation: prepared, identity, nextIndex, at, observedAt: sameFrame && lastLocated ? lastLocated.observedAt : now, position };
      }
      // A transient GPS ambiguity freezes the last confirmed drawing for this
      // exact visit. It never advances the visit, refreshes its age or fabricates
      // remaining metres. A new course/visit/shape cannot inherit this position.
      const retained = !position && (result.reason === "ambiguous-position" || result.reason === "off-route")
        && lastLocated?.preparation === prepared && lastLocated.identity === identity && lastLocated.nextIndex === nextIndex
        && window !== null && lastLocated.position.run === window.run && lastLocated.position.along >= window.minimum && lastLocated.position.along <= window.maximum
        && Number.isFinite(at) && at >= lastLocated.at && at - lastLocated.at <= 30_000
        && now >= lastLocated.observedAt && now - lastLocated.observedAt <= 30_000 ? lastLocated.position : null;
      if (retained && next) {
        const length = prior?.run === next.run ? next.along - prior.along : 0;
        result.timelinePosition = length > 1 && priorIndex === nextIndex - 1 ? priorIndex + Math.max(0, Math.min(1, (retained.along - prior!.along) / length)) : nextIndex === 0 ? 0 : null;
      }
      if (whole) {
        // Both diagrams use the SAME provider-bounded location. A global nearest
        // point fallback would jump to future calls when driving past a loop.
        const bounded = position ?? retained;
        const located = bounded?.run === whole.start.run ? bounded : null;
        result.totalJourneyMeters = whole.total;
        const previousOffsets = previous?.stopJourneyMeters;
        result.stopJourneyMeters = previous?.totalJourneyMeters === whole.total && previousOffsets?.length === whole.stops.length
          && whole.stops.every((value, i) => value === previousOffsets[i]) ? previousOffsets : whole.stops;
        result.traveledJourneyMeters = located ? Math.max(0, Math.min(whole.total, located.along - whole.start.along)) : null;
      }
    }
    if (previous && sameResult(previous, result)) return previous;
    previous = result;
    return result;
  };
}

/**
 * Position on either a vertical or horizontal stop diagram. Cumulative GPS
 * distance stays inside the provider's confirmed next-visit interval. Interpolate only
 * between adjacent located visits, never across an unknown stop or a shape gap.
 */
export function journeyDiagramPosition(distance: JourneyDistance): number | null {
  const local = distance.timelinePosition;
  const fallback = typeof local === "number" && Number.isFinite(local) && local >= 0 && local <= distance.metersByStop.length - 1 ? local : null;
  const total = distance.totalJourneyMeters, traveled = distance.traveledJourneyMeters;
  const offsets = distance.stopJourneyMeters;
  if (total === null || !Number.isFinite(total) || total <= 0 || traveled === null || !Number.isFinite(traveled)
    || traveled < 0 || traveled > total || !Array.isArray(offsets) || offsets.length < 2) return fallback;
  const epsilon = .001;
  let previous = -Infinity;
  for (const offset of offsets) {
    if (offset === null) continue;
    if (!Number.isFinite(offset) || offset < 0 || offset > total + epsilon || offset + epsilon < previous) return fallback;
    previous = offset;
  }
  // A shared physical coordinate can represent two distinct visits. Only the
  // already-validated local window may disambiguate their exact boundary.
  const atStops = offsets.flatMap((offset, index) => offset !== null && Math.abs(offset - traveled) <= epsilon ? [index] : []);
  if (atStops.length) return atStops.length === 1 ? atStops[0] : fallback;
  let position: number | null = null;
  for (let index = 0; index < offsets.length - 1; index++) {
    const from = offsets[index], to = offsets[index + 1];
    if (from === null || to === null || to - from <= epsilon || traveled <= from || traveled >= to) continue;
    if (position !== null) return fallback;
    position = index + (traveled - from) / (to - from);
  }
  return position ?? fallback;
}

/** TUM's metre/kilometre precision, localized for the French map. */
export function formatJourneyDistance(value: number | null | undefined): string | null {
  if (value == null || !Number.isFinite(value) || value < 0) return null;
  const rounded = Math.round(value);
  return rounded < 1000 ? `${rounded} m` : `${(value / 1000).toFixed(1).replace(".", ",")} km`;
}

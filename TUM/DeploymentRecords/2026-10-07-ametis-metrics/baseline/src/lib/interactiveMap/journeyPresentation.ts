import type { MapVehicle, MapVehicleJourneyResponse, MapVehicleStop, MapVehicleStopsResponse } from "./types";

type TimelineProgress = Pick<MapVehicle, "source" | "currentStopSequence" | "stopId" | "upcomingStopVisits">;
type StopVisit = Pick<MapVehicleStop, "id" | "sequence">;

/** Locate a unique visit using the provider evidence delivered with this GPS frame. */
function currentVisit(base: MapVehicleStop[], source: string | undefined, progress?: TimelineProgress): number {
  if ((source === "cityway-server-r" || source === "siri") && progress?.source === source && progress.upcomingStopVisits?.length) {
    const visits = progress.upcomingStopVisits;
    if (source === "cityway-server-r" && progress.stopId && visits[0].id !== progress.stopId) return -1;
    // The whole prefix must agree on the visit, including repeated stops and
    // catalogs whose order numbers differ. Never choose the closest platform.
    return matchVisits(base, visits, source)?.[0] ?? -1;
  }
  if (source !== "gtfs-rt" || progress?.source !== "gtfs-rt") return -1;
  const sequence = progress.currentStopSequence;
  // VehiclePosition.stop_id independently identifies the current visit. STAR
  // supplies it without current_stop_sequence; only a unique visit is usable.
  // A supplied sequence remains authoritative, even when it is inconsistent.
  if (sequence == null) {
    if (!progress.stopId) return -1;
    const visits = base.flatMap((stop, index) => stop.id === progress.stopId ? [index] : []);
    return visits.length === 1 ? visits[0] : -1;
  }
  if (typeof sequence !== "number" || !Number.isSafeInteger(sequence) || sequence < 0) return -1;
  const visits = base.flatMap((stop, index) => stop.sequence === sequence ? [index] : []);
  return visits.length === 1 && (!progress.stopId || base[visits[0]].id === progress.stopId) ? visits[0] : -1;
}

/**
 * Match an ordered list of visits, rather than independently choosing the first
 * occurrence of each stop. Earliest and latest monotone assignments must agree;
 * a repeated stop with two possible visits remains deliberately unresolved.
 */
function matchVisits(base: MapVehicleStop[], remaining: StopVisit[], source: string | undefined): number[] | null {
  const byId = new Map<string, number[]>();
  base.forEach((stop, index) => {
    const visits = byId.get(stop.id) ?? [];
    visits.push(index);
    byId.set(stop.id, visits);
  });
  const visits = remaining.map((stop) => byId.get(stop.id) ?? []);
  const exact = remaining.map((stop, i) => stop.sequence === null ? [] : visits[i].filter((index) => base[index].sequence === stop.sequence));
  // A Cityway/SIRI course can use a mapped GTFS catalog. Its order numbers
  // belong to another namespace if even one known visit contradicts them.
  // GTFS stop_sequence, however, is always scoped to the exact GTFS course.
  const sameSequenceSpace = source === "gtfs-rt" || source !== "siri" && remaining.every((stop, i) => !visits[i].length || stop.sequence === null || exact[i].length > 0);
  const candidates = visits.map((items, i) => sameSequenceSpace && remaining[i].sequence !== null ? exact[i] : items);
  const known = visits.flatMap((items, i) => items.length ? [i] : []);
  if (!known.length) return null;
  const earliest = new Array<number>(remaining.length).fill(-1);
  const latest = new Array<number>(remaining.length).fill(-1);
  let previous = -1;
  for (const i of known) {
    const match = candidates[i].find((index) => index > previous);
    if (match === undefined) return null;
    earliest[i] = previous = match;
  }
  let following = base.length;
  for (let j = known.length - 1; j >= 0; j--) {
    const i = known[j];
    const match = candidates[i].findLast((index) => index < following);
    if (match === undefined) return null;
    latest[i] = following = match;
  }
  return known.every((i) => earliest[i] === latest[i]) ? earliest : null;
}

/** A visit is scoped to its exact course and position, never GPS proximity or ETA. */
export function mergeJourneyTimeline(journey: MapVehicleJourneyResponse | null, live: MapVehicleStopsResponse | null, progress?: TimelineProgress) {
  const compatible = !journey || !live || journey.networkId === live.networkId && journey.vehicleId === live.vehicleId && journey.journeyId === live.journeyId && journey.source === live.source
    && (journey.source !== "gtfs-rt" || (journey.serviceDate ?? null) === (live.serviceDate ?? null) && (journey.tripStartTime ?? null) === (live.tripStartTime ?? null))
    && (!journey.sourceVersion || !live.sourceVersion || journey.sourceVersion === live.sourceVersion);
  // A late response from another selected course must never replace this course
  // or bypass its manual cancellation/removal rules.
  const acceptedLive = compatible ? live : null;
  const incoming = acceptedLive?.stops ?? [];
  const base = journey?.stops ?? [];
  if (journey?.cancelled) return {stops:[] as MapVehicleStop[],nextIndex:-1,fullJourney:true};
  const restricted=journey?.stopListRestricted;
  // SIRI calls can arrive from another server/cache after this GPS frame.
  // Only its same-frame onward prefix may establish the current visit.
  const predictionsOnly = acceptedLive?.remainingOnly === false || acceptedLive?.source === "siri";
  const remaining=restricted?incoming.filter(stop=>base.some(candidate=>candidate.id===stop.id&&(stop.sequence===null||candidate.sequence===null||candidate.sequence===stop.sequence))):incoming;
  const liveOnly = () => ({ stops: remaining, nextIndex: predictionsOnly && !remaining[0]?.passed ? -1 : remaining.findIndex((stop) => !stop.cancelled && !stop.passed), fullJourney: false });
  if (!base.length) return restricted ? {stops:[] as MapVehicleStop[],nextIndex:-1,fullJourney:journey?.fullJourney===true}:liveOnly();
  const current = currentVisit(base, journey?.source, progress);
  const staticOnly = () => {
    const stops = current >= 0 ? base.map((stop, index) => ({ ...stop, passed: index < current })) : base;
    return { stops, nextIndex: current >= 0 || stops.some((stop) => stop.passed) ? stops.findIndex((stop) => !stop.passed && !stop.cancelled) : -1, fullJourney: journey?.fullJourney === true };
  };
  if (!remaining.length) return staticOnly();
  const matches = matchVisits(base, remaining, journey?.source);
  // Independent timetable updates cannot move the visit delivered with GPS.
  if (!matches) return restricted || current >= 0 ? staticOnly() : liveOnly();
  const firstRemaining = matches.find((index) => index >= 0)!;
  const frontier = current >= 0 ? current : firstRemaining;
  const byIndex = new Map(matches.flatMap((index, i) => index >= 0 ? [[index, remaining[i]] as const] : []));
  const merged: MapVehicleStop[] = base.map((stop, index) => {
    const update = byIndex.get(index);
    // GTFS TripUpdates can retain past calls or omit arbitrary predictions.
    // Their first stop is not evidence of the vehicle's current/next stop.
    const passed = current >= 0 ? index < current : !predictionsOnly && index < frontier || update?.passed === true || stop.passed === true;
    return update ? { ...stop, ...update, cancelled: stop.cancelled || update.cancelled, sequence: stop.sequence, city: update.city || stop.city, lat: update.lat ?? stop.lat, lon: update.lon ?? stop.lon,
      connections: predictionsOnly ? stop.connections ?? update.connections : update.connections ?? stop.connections, mapStopId: stop.mapStopId ?? update.mapStopId, scheduledAt: stop.manualDelayMinutes ? stop.scheduledAt : update.scheduledAt ?? stop.scheduledAt,
      ...(stop.manualDelayMinutes && !(update.timeKind==="realtime"&&update.expectedAt)?{expectedAt:stop.expectedAt,timeKind:stop.timeKind}:{}), passed }
      : { ...stop, passed };
  });
  // Preserve unplanned calls in provider order, between their neighboring matched visits.
  const stops = merged.slice();
  let position = stops.length;
  for (let i = remaining.length - 1; i >= 0; i--) {
    if (matches[i] >= 0) position = stops.indexOf(merged[matches[i]]);
    else stops.splice(position, 0, remaining[i]);
  }
  // Both GTFS VehiclePosition and Cityway's same-frame stop prefix remain
  // authoritative when independent predictions lag or already omit this visit.
  if (current >= 0) {
    const anchor = stops.indexOf(merged[current]);
    const positioned = stops.map((stop, index) => stop.passed === (index < anchor) ? stop : { ...stop, passed: index < anchor });
    return { stops: positioned,
      nextIndex: positioned.findIndex((stop, index) => index >= anchor && !stop.passed && !stop.cancelled), fullJourney: journey?.fullJourney === true };
  }
  if (predictionsOnly) return { stops, nextIndex: stops[0]?.passed ? stops.findIndex((stop) => !stop.passed && !stop.cancelled) : -1, fullJourney: journey?.fullJourney === true };
  const next = remaining.findIndex((stop, index) => !stop.cancelled && !stop.passed && !(matches[index] >= 0 && (merged[matches[index]].passed || merged[matches[index]].cancelled)));
  const nextIndex = next < 0 ? -1 : stops.indexOf(matches[next] >= 0 ? merged[matches[next]] : remaining[next]);
  return { stops, nextIndex, fullJourney: journey?.fullJourney === true };
}

export function journeyMatchesSelection(journey: MapVehicleJourneyResponse | null, vehicle: { networkId: string; id: string; journeyId?: string | null; source: string; serviceDate?: string | null; tripStartTime?: string | null }): journey is MapVehicleJourneyResponse {
  return Boolean(journey && journey.networkId === vehicle.networkId && journey.vehicleId === vehicle.id && journey.journeyId === (vehicle.journeyId ?? null) && journey.source === vehicle.source
    && (vehicle.source !== "gtfs-rt" || (journey.serviceDate ?? null) === (vehicle.serviceDate ?? null) && (journey.tripStartTime ?? null) === (vehicle.tripStartTime ?? null)));
}

/** Retain estimates actually observed before a visit passed; never infer an actual arrival. */
export function restorePassedStopTimes(stops: MapVehicleStop[], history: ReadonlyMap<string, MapVehicleStop>): MapVehicleStop[] {
  return stops.map(stop => {
    if (!stop.passed) return stop;
    const seen = history.get(JSON.stringify([stop.id, stop.sequence]));
    if (!seen || seen.timeKind !== "realtime" || !seen.expectedAt) return stop;
    return { ...stop, expectedAt: seen.expectedAt, scheduledAt: stop.scheduledAt ?? seen.scheduledAt, timeKind: "realtime" };
  });
}

/** One selector per selected course; estimates use its canonical visit sequences. */
export function createObservedTimelineSelector() {
  const history = new Map<string, MapVehicleStop>();
  let previous: MapVehicleStop[] | null = null;
  let result: MapVehicleStop[] = [];
  return (stops: MapVehicleStop[]): MapVehicleStop[] => {
    if (stops === previous) return result;
    for (const stop of stops) {
      if (stop.passed || stop.timeKind !== "realtime" || !stop.expectedAt || stop.sequence === null) continue;
      const key = JSON.stringify([stop.id, stop.sequence]);
      history.delete(key);
      history.set(key, stop);
      if (history.size > 1000) history.delete(history.keys().next().value!);
    }
    previous = stops;
    return result = restorePassedStopTimes(stops, history);
  };
}

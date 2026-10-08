import { journeyDiagramPosition, type JourneyDistance } from "./journeyDistance";
import { journeyMatchesSelection, mergeJourneyTimeline } from "./journeyPresentation";
import type { MapVehicle, MapVehicleJourneyResponse, MapVehicleStop } from "./types";

export type JourneyProgress = {
  mode: "distance" | "stops" | "unknown";
  completion: number | null;
  timelinePosition: number | null;
  passedStops: number;
  confirmedStops: number;
  totalStops: number;
  atStop: boolean;
};

/** A stop-count fallback never invents metres, arrival times or movement between stops. */
export function journeyProgress({ vehicle, journey, stops, distance, now }: {
  vehicle: MapVehicle; journey: MapVehicleJourneyResponse | null; stops: MapVehicleStop[]; distance: JourneyDistance; now: number;
}): JourneyProgress {
  const unknown: JourneyProgress = { mode: "unknown", completion: null, timelinePosition: null, passedStops: 0, confirmedStops: 0, totalStops: 0, atStop: false };
  if (!journeyMatchesSelection(journey, vehicle) || journey.status !== "ready" || journey.cancelled) return unknown;
  const measured = journeyDiagramPosition(distance);
  const total = distance.totalJourneyMeters, traveled = distance.traveledJourneyMeters;
  if (journey.fullJourney && total != null && traveled != null && Number.isFinite(total) && Number.isFinite(traveled) && total > 0 && traveled >= 0) {
    return { ...unknown, mode: "distance", completion: Math.min(100, traveled / total * 100), timelinePosition: measured };
  }
  // A partial metric placement remains useful even when total route length is unknown.
  const unavailable = { ...unknown, timelinePosition: measured };
  if (!journey.fullJourney) return unavailable;
  const at = Date.parse(vehicle.recordedAt ?? "");
  if (!Number.isFinite(at) || !Number.isFinite(now) || now - at > 120_000 || at - now > 60_000) return unavailable;
  // No unplanned calls or independently received predictions may move this gauge.
  if (!stops.length || stops.length !== journey.stops.length || !stops.every((stop, index) => stop.id === journey.stops[index].id && stop.sequence === journey.stops[index].sequence)) return unavailable;
  // A previously merged ETA frame can contain passed flags. Only this vehicle's
  // provider evidence is allowed to recreate them for the stop-count gauge.
  const clean = { ...journey, stops: journey.stops.map(stop => ({ ...stop, passed: false })) };
  const confirmed = mergeJourneyTimeline(clean, null, vehicle);
  if (!confirmed.fullJourney || confirmed.nextIndex < 0) return unavailable;
  const current = confirmed.stops.findIndex(stop => !stop.passed);
  if (current < 0) return unavailable;
  const usable = stops.flatMap((stop, index) => !stop.cancelled ? [index] : []);
  if (usable.length < 2) return unavailable;
  const passed = usable.filter(index => index < current);
  const atStop = vehicle.stopStatus === "at-stop" && !stops[current].cancelled && (!vehicle.stopId || vehicle.stopId === stops[current].id);
  const confirmedStops = passed.length + (atStop ? 1 : 0);
  // At a skipped terminal, passing its location is not proof the course finished.
  if (!atStop && confirmedStops === usable.length) return unavailable;
  const position = atStop ? current : passed.at(-1) ?? null;
  return { mode: "stops", completion: confirmedStops / usable.length * 100,
    timelinePosition: measured ?? position, passedStops: passed.length, confirmedStops, totalStops: usable.length, atStop };
}

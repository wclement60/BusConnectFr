/** Public map contracts. Feed URLs and provider credentials stay on the server. */
export type MapSource = "cityway-server-r" | "gtfs-rt" | "siri" | "none";
export type MapVehicleType = "bus" | "shuttle" | "coach" | "tram" | "metro" | "train" | "ferry" | "cable-car";
export type MapGeometrySource = "cityway" | "database" | "directions" | "none";

export type MapNetwork = {
  id: string;
  name: string;
  region: string;
  city: string;
  color: string;
  source: MapSource;
  logoUrl?: string | null;
};

export type MapVehicle = {
  id: string;
  /** Native vehicle identifier for display; never an internal fleet/course identity. */
  displayId?: string | null;
  /** Verified fleet metadata, scoped to this network and exact provider vehicle ID. */
  brand?: string | null;
  model?: string | null;
  networkId: string;
  routeId: string | null;
  line: string;
  destination: string | null;
  lat: number;
  lon: number;
  bearing: number | null;
  recordedAt: string | null;
  color: string;
  source: MapSource;
  vehicleType?: MapVehicleType;
  /** Exact provider course identifier; never inferred from a line or its destination. */
  journeyId?: string | null;
  directionId?: number | null;
  /** GTFS TripDescriptor.start_date, normalized to a verified calendar date. */
  serviceDate?: string | null;
  /** GTFS TripDescriptor.start_time; distinguishes frequency-based trip instances. */
  tripStartTime?: string | null;
  /** Native GTFS VehiclePosition.current_stop_sequence, never a SIRI order. */
  currentStopSequence?: number | null;
  /** Explicit provider state only; neither GPS proximity nor speed implies a stop. */
  stopStatus?: "at-stop" | "approaching" | "in-transit" | null;
  /** Current/next physical stop identified by the provider, scoped to its source. */
  stopId?: string | null;
  /** Contiguous Cityway/SIRI remaining-visit prefix from the same frame as GPS. SIRI Order is not a GTFS stop_sequence. */
  upcomingStopVisits?: { id: string; sequence: number | null }[];
};

export type MapStopConnection = { id: string; shortName: string; color: string };

export type MapVehicleStop = {
  id: string;
  /** Native platform code; validate it before using it as a GTFS map-stop identity. */
  providerStopCode?: string | null;
  /** Verified GTFS map-stop identity in this network; native id and sequence remain unchanged. */
  mapStopId?: string | null;
  name: string;
  sequence: number | null;
  scheduledAt: string | null;
  expectedAt: string | null;
  /** Admin adjustment, never presented as a live operator prediction. */
  manualDelayMinutes?: number;
  timeKind: "realtime" | "scheduled" | "unknown";
  cancelled: boolean;
  city?: string | null;
  lat?: number | null;
  lon?: number | null;
  connections?: MapStopConnection[];
  /** Explicit provider passage information; an old prediction alone is insufficient. */
  passed?: boolean;
};

/** Static detail for one exact course, loaded independently of live predictions. */
export type MapVehicleJourneyResponse = {
  /** Immutable GTFS snapshot shared by the stop and enrichment phases. */
  sourceVersion?: string;
  cancelled?: boolean;
  /** Manual removals must not be restored by a provider snapshot. */
  stopListRestricted?: boolean;
  networkId: string;
  vehicleId: string;
  journeyId: string | null;
  source: MapSource;
  /** Streaming geometry can arrive before the final timetable and interchange details. */
  partial?: boolean;
  serviceDate?: string | null;
  tripStartTime?: string | null;
  status: "ready" | "empty" | "unavailable";
  stops: MapVehicleStop[];
  paths: [number, number][][];
  fullJourney: boolean;
  /** Directions is an estimated road path, never an authoritative course shape. */
  geometrySource?: MapGeometrySource;
  /** Exact geometry lookup failed transiently; keep useful stops and retry the request. */
  geometryPending?: boolean;
  /** The complete stop list is ready; shapes and connection metadata follow separately. */
  detailsPending?: boolean;
  message?: string;
};

export type MapVehicleStopsResponse = {
  /** Exact GTFS instance requested by the client (provider fields may be absent). */
  serviceDate?: string | null;
  tripStartTime?: string | null;
  sourceVersion?: string;
  /** False for TripUpdates: predictions can include past calls and prove no passage. */
  remainingOnly?: boolean;
  networkId: string;
  vehicleId: string;
  journeyId: string | null;
  source: MapSource;
  status: "ready" | "empty" | "unavailable";
  updatedAt: string;
  recordedAt: string | null;
  stops: MapVehicleStop[];
  partial?: boolean;
  /** A healthy Cityway subscription can be renewed immediately after its final frame. */
  continuous?: boolean;
  message?: string;
};

export type MapVehiclesResponse = {
  networkId: string;
  source: MapSource;
  status: "live" | "empty" | "unavailable";
  updatedAt: string;
  vehicles: MapVehicle[];
  /** Streaming snapshots are cumulative; false marks the completed collection. */
  partial?: boolean;
  /** Cityway pushes are followed continuously; renew a healthy session on completion. */
  continuous?: boolean;
  /** Explicit provider removals, including vehicles retained from an earlier snapshot. */
  removedVehicleIds?: string[];
  message?: string;
};

export type MapRoute = {
  id: string;
  name: string;
  shortName: string;
  color: string;
  textColor: string;
  paths: [number, number][][];
  geometrySource?: MapGeometrySource;
};

/** Small line catalog used before any route geometry or vehicle feed is loaded. */
export type MapLine = Omit<MapRoute, "paths">;

export type MapLinesResponse = {
  networkId: string;
  routes: MapLine[];
  status: "ready" | "unavailable";
  message?: string;
};

export type MapStop = {
  id: string;
  name: string;
  lat: number;
  lon: number;
  routeIds: string[];
};

export type MapGeometryResponse = {
  networkId: string;
  routes: MapRoute[];
  stops: MapStop[];
  status: "ready" | "empty" | "unavailable";
  /** Useful fallback geometry is shown while a preferred provider is retried. */
  geometryPending?: boolean;
  message?: string;
};

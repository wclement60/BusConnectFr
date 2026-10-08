/* eslint-disable @typescript-eslint/no-require-imports -- Exercise provider payloads and versioned GTFS without live requests. */
const { test } = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { runInNewContext } = require("node:vm");
const ts = require("typescript");
const bindings = require("gtfs-realtime-bindings");

function load(file, imports = {}, globals = {}) {
  const exports = {};
  runInNewContext(ts.transpileModule(readFileSync(file, "utf8"), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022, esModuleInterop: true },
  }).outputText, { exports, URL, Request, Response, AbortSignal, AbortController, DOMException, ReadableStream,
    TextEncoder, TextDecoder, Uint8Array, setTimeout, clearTimeout, process: { env: {} }, ...globals,
    require(name) { if (name in imports) return imports[name]; throw new Error(`Unexpected import ${name}`); },
  });
  return exports;
}
const clocks = load("src/lib/interactiveMap/gtfsJourneyTime.ts");
const fixture = JSON.parse(readFileSync("tests/fixtures/star-trip-update.json", "utf8"));
const staticFixture = JSON.parse(readFileSync("tests/fixtures/star-trip-update-static.json", "utf8"));
const instant = Number(fixture.header.timestamp) * 1000;
class FixtureDate extends Date { static now() { return instant; } }
const rawUpdate = fixture.entity[0].tripUpdate;
const selection = { vehicleId: rawUpdate.vehicle.id, journeyId: rawUpdate.trip.tripId, routeId: rawUpdate.trip.routeId, source: "gtfs-rt", serviceDate: null, tripStartTime: null };
const endpoint = { source: "gtfs-rt", group: "root", url: "https://public.operator.test/trip-updates", params: {}, forceProxy: false };
const config = { network: { id: "STAR" }, scheduleEndpoints: [endpoint] };
const emptyOverlays = () => ({ cancelledTripIds: new Set(), suppressedStopsByTrip: new Map(), departuresByTrip: new Map(), terminiByTrip: new Map(), delaysByTrip: new Map() });
function publicData(overrides = {}) {
  return load("src/lib/interactiveMap/publicData.ts", {
    "@/lib/gtfs/public": { readGtfs: async (_context, resource) => resource === "trip" ? staticFixture.trip : resource === "manifest" ? staticFixture.manifest : staticFixture.service },
    "@/lib/gtfs/catalog": { fetchGtfsStopCities: async () => new Map() },
    "@/lib/gtfs/disruptions": { fetchGtfsDisruptions: async () => emptyOverlays(), getGtfsStopWindow: (_trip, stops) => stops, ...overrides },
    "./gtfsJourneyTime": clocks,
  }, { Date: FixtureDate });
}
function api(options = {}) {
  const published = options.publicData ?? publicData();
  return load("src/lib/interactiveMap/gtfsTripUpdates.ts", {
    "server-only": {}, "gtfs-realtime-bindings": bindings, "./gtfsJourneyTime": clocks,
    "@/lib/gtfs/public": { getGtfsContext: async () => ({ networkId: "STAR", version: staticFixture.version }) },
    "./publicData": published,
  }, { Date: FixtureDate, fetch: async () => Response.json(fixture), ...options.globals });
}
const jsonBytes = value => new TextEncoder().encode(JSON.stringify(value));
const stop = (id, sequence, offset = 0) => ({ id, sequence, name: id, scheduledAt: new Date(instant + offset).toISOString(), expectedAt: null, timeKind: "scheduled", cancelled: false });
const update = (stops, values = {}) => ({ tripId: selection.journeyId, routeId: selection.routeId, vehicleId: selection.vehicleId, serviceDate: null, tripStartTime: null,
  recordedAt: new Date(instant).toISOString(), relationship: 0, delay: null, stops, ...values });
const prediction = (id, sequence, values = {}) => ({ id, sequence, relationship: 0, time: null, delay: null, ...values });

test("real STAR JSON and protobuf preserve predictions without optional date, start or sequence", () => {
  const subject = api();
  for (const bytes of [jsonBytes(fixture), bindings.transit_realtime.FeedMessage.encode(bindings.transit_realtime.FeedMessage.fromObject(fixture)).finish()]) {
    const feed = subject.parseMapTripUpdates(bytes);
    const trip = subject.selectMapTripUpdate(feed, selection);
    assert.ok(trip);
    assert.equal(trip.serviceDate, null);
    assert.equal(trip.tripStartTime, null);
    assert.equal(trip.stops.length, 41);
    assert.equal(trip.stops[0].sequence, null);
    assert.ok(trip.stops[0].time > 0);
    assert.ok(trip.stops.some(stop => stop.relationship === 1));
  }
});

test("real STAR end-to-end matches its VPS service window and exact stops with predictions", async () => {
  const result = await api().getGtfsMapTimeline(config, selection);
  assert.equal(result.status, "ready");
  assert.equal(result.sourceVersion, staticFixture.version);
  assert.equal(result.serviceDate, null);
  assert.equal(result.tripStartTime, null);
  assert.equal(result.remainingOnly, false);
  assert.equal(result.stops.length, 41);
  assert.ok(result.stops.filter(stop => stop.expectedAt && stop.timeKind === "realtime").length >= 35);
  assert.equal(result.stops.find(stop => stop.id === "7-1092").cancelled, true);
  assert.equal(result.stops.some(stop => stop.passed), false);
});

test("trip matching rejects stale, wrong vehicle, route, service day and ambiguous frequency instances", () => {
  const subject = api(), feed = subject.parseMapTripUpdates(jsonBytes(fixture));
  assert.equal(subject.selectMapTripUpdate(feed, { ...selection, vehicleId: "DIFFERENT" }), null);
  assert.equal(subject.selectMapTripUpdate(feed, { ...selection, routeId: "different" }), null);
  assert.equal(subject.selectMapTripUpdate(feed, selection, selection.vehicleId, instant + 121000), null);
  const trip = feed.trips.get(selection.journeyId)[0];
  trip.serviceDate = "2026-10-08";
  assert.equal(subject.selectMapTripUpdate(feed, { ...selection, serviceDate: "2026-10-07" }), null);
  feed.trips.set(selection.journeyId, [trip, { ...trip, tripStartTime: "17:00:00" }]);
  assert.equal(subject.selectMapTripUpdate(feed, selection), null);
});

test("malformed explicit trip timestamp and differential snapshots never become live via header defaults", () => {
  const subject = api(), invalid = structuredClone(fixture);
  invalid.entity[0].tripUpdate.timestamp = "not-an-epoch";
  assert.equal(subject.parseMapTripUpdates(jsonBytes(invalid)).trips.size, 0);
  invalid.header.incrementality = "DIFFERENTIAL";
  assert.throws(() => subject.parseMapTripUpdates(jsonBytes(invalid)), /incomplet/);
});

test("sequence-only updates and unique IDs match, repeated IDs and contradictory sequences do not", () => {
  const subject = api(), base = [stop("A", 1), stop("B", 2, 60000), stop("A", 3, 120000)];
  const precise = subject.applyMapTripUpdate(base, update([prediction("", 3, { delay: 60 })]));
  assert.equal(precise.length, 1); assert.equal(precise[0].sequence, 3); assert.equal(precise[0].timeKind, "realtime");
  assert.equal(subject.applyMapTripUpdate(base, update([prediction("A", null, { delay: 60 })])).length, 0);
  assert.equal(subject.applyMapTripUpdate(base, update([prediction("B", 1, { delay: 60 })])).length, 0);
  assert.equal(subject.applyMapTripUpdate([base[2]], update([prediction("A", null, { delay: 60 })]), base).length, 0);
});

test("zero and negative delays propagate, NO_DATA resets predictions and SKIPPED stays cancelled", () => {
  const subject = api(), base = [stop("A", 1), stop("B", 2, 60000), stop("C", 3, 120000), stop("D", 4, 180000), stop("E", 5, 240000)];
  const result = subject.applyMapTripUpdate(base, update([
    prediction("A", 1, { delay: -30 }), prediction("C", 3, { relationship: 1 }), prediction("D", 4, { relationship: 2 }),
  ]));
  assert.equal(result.length, 4);
  assert.equal(Date.parse(result[1].expectedAt) - Date.parse(base[1].scheduledAt), -30000);
  assert.equal(result[2].cancelled, true);
  assert.equal(result[3].expectedAt, null);
  const zero = subject.applyMapTripUpdate(base, update([], { delay: 0 }));
  assert.equal(zero.length, 5); assert.equal(zero[0].timeKind, "realtime");
});

test("a same-trip next-day forecast cannot overlay today's dated course", async () => {
  const subject = api(), base = [stop("A", 1)];
  assert.equal(subject.applyMapTripUpdate(base, update([prediction("A", 1, { time: instant + 86400000 })])).length, 0);
  const nextDay = structuredClone(fixture); nextDay.entity[0].tripUpdate.trip.startDate = "20261008";
  const result = await api({ globals: { fetch: async () => Response.json(nextDay) } }).getGtfsMapTimeline(config, selection);
  assert.equal(result.status, "unavailable");
});

test("an unresolved service or frequency instance is never relabelled realtime", async () => {
  for (const detail of [{ resolvedServiceDate: null, stops: [stop("A", 1)] }, { resolvedServiceDate: "2026-10-07", resolvedTripStartTime: null, routeId: selection.routeId, stops: [] }]) {
    const result = await api({ publicData: { readPublicMapTrip: async () => detail } }).getGtfsMapTimeline(config, selection);
    assert.equal(result.status, "unavailable");
  }
});

test("manual cancellations and filtered stop windows survive live provider data", async () => {
  const cancelled = publicData({ fetchGtfsDisruptions: async () => ({ ...emptyOverlays(), cancelledTripIds: new Set([selection.journeyId]) }) });
  assert.equal((await api({ publicData: cancelled }).getGtfsMapTimeline(config, selection)).status, "empty");
  const filtered = publicData({ getGtfsStopWindow: (_trip, stops) => stops.filter(stop => stop.stop_id !== "7-3028") });
  const result = await api({ publicData: filtered }).getGtfsMapTimeline(config, selection);
  assert.equal(result.status, "ready");
  assert.equal(result.stops.some(stop => stop.id === "7-3028"), false);
  const manual = { ...stop("A", 1), manualDelayMinutes: 5, expectedAt: new Date(instant + 300000).toISOString() };
  const merged = api().applyMapTripUpdate([manual], update([prediction("A", 1, { delay: 0 })]));
  assert.equal(merged[0].expectedAt, manual.expectedAt); assert.equal(merged[0].timeKind, "scheduled");
  const skipped = api().applyMapTripUpdate([manual], update([prediction("A", 1, { relationship: 1 })]));
  assert.equal(skipped[0].cancelled, true);
});

test("one feed request is coalesced across concurrent vehicles, retained for 10s and bounded", async () => {
  let requests = 0, clock = instant;
  class Clock extends Date { static now() { return clock; } }
  const subject = api({ globals: { Date: Clock, fetch: async () => { requests++; return Response.json(fixture); } } });
  await Promise.all(Array.from({ length: 25 }, () => subject.fetchMapTripUpdateFeed(endpoint)));
  assert.equal(requests, 1);
  await subject.fetchMapTripUpdateFeed(endpoint); assert.equal(requests, 1);
  clock += 10001; await subject.fetchMapTripUpdateFeed(endpoint); assert.equal(requests, 2);
  for (let i = 0; i < 15; i++) await subject.fetchMapTripUpdateFeed({ ...endpoint, url: `https://operator${i}.test/feed` });
  await assert.rejects(subject.fetchMapTripUpdateFeed({ ...endpoint, url: "https://overflow.test/feed" }), /occupée/);
});

test("provider failures stay unavailable and no endpoint parameters reach public output", async () => {
  const subject = api({ globals: { fetch: async () => { throw new Error("PRIVATE_TOKEN"); } } });
  const result = await subject.getGtfsMapTimeline({ ...config, scheduleEndpoints: [{ ...endpoint, params: { key: "PRIVATE_TOKEN" } }] }, selection);
  assert.equal(result.status, "unavailable"); assert.equal(JSON.stringify(result).includes("PRIVATE_TOKEN"), false);
  assert.equal(JSON.stringify(result).includes("operator.test"), false);
});


test("a TU departure time may fill the nonfrequency identity without changing the VP selection", async () => {
  const feed = structuredClone(fixture);
  feed.entity[0].tripUpdate.trip.startTime = staticFixture.trip.stopTimes[0].departure_time;
  const result = await api({ globals: { fetch: async () => Response.json(feed) } }).getGtfsMapTimeline(config, selection);
  assert.equal(result.status, "ready"); assert.equal(result.tripStartTime, null);
  feed.entity[0].tripUpdate.trip.startTime = "05:00:00";
  const wrong = await api({ globals: { fetch: async () => Response.json(feed) } }).getGtfsMapTimeline(config, selection);
  assert.equal(wrong.status, "unavailable");
});

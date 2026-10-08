/* eslint-disable @typescript-eslint/no-require-imports -- Exercise only pure geometry without MapKit or provider traffic. */
const { test } = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { runInNewContext } = require("node:vm");
const ts = require("typescript");
function load(path, imports = {}) {
  const exports = {};
  runInNewContext(ts.transpileModule(readFileSync(path, "utf8"), { fileName: path,
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 },
  }).outputText, { exports, require: name => imports[name] });
  return exports;
}
const { createJourneyDistanceSelector, formatJourneyDistance, journeyDiagramPosition } = load("src/lib/interactiveMap/journeyDistance.ts", {
  "./journeyPresentation": load("src/lib/interactiveMap/journeyPresentation.ts"),
});
const point = (x, y) => [48 + y / 111_195, 2 + x / (111_195 * Math.cos(48 * Math.PI / 180))];
const stop = (id, sequence, x, y) => ({ id, sequence, name: id, lat: point(x, y)[0], lon: point(x, y)[1], cancelled: false });
const a = stop("a", 1, 0, 0), b = stop("b", 2, 1000, 1000), c = stop("c", 3, 2000, 1000);
const stops = [a, b, c];
const vehicle = { networkId: "AXO", id: "bus", journeyId: "trip", source: "cityway-server-r", lat: point(0, 500)[0], lon: point(0, 500)[1] };
const journey = { networkId: vehicle.networkId, vehicleId: vehicle.id, journeyId: vehicle.journeyId, source: vehicle.source,
  status: "ready", fullJourney: true, stops, paths: [[point(0, 0), point(0, 1000), point(1000, 1000), point(2000, 1000)]] };
const input = { vehicle, journey, stops, nextIndex: 1 };
const near = (actual, expected, tolerance = 2) => assert.ok(Math.abs(actual - expected) <= tolerance, `expected ${actual} within ${tolerance} m of ${expected}`);

test("a Directions road estimate cannot advance either timeline or invent measured metres", () => {
  const selector = createJourneyDistanceSelector();
  assert.equal(selector(input).status, "ready");
  const result = selector({ ...input, journey: { ...journey, geometrySource: "directions" } });
  assert.equal(result.reason, "estimated-shape");
  assert.equal(result.metersToNext, null);
  assert.equal(result.timelinePosition, null);
  assert.equal(result.traveledJourneyMeters, null);
});

test("distance follows bends in the exact road shape and places the icon between the actual stops", () => {
  const result = createJourneyDistanceSelector()(input);
  assert.equal(result.status, "ready");
  near(result.metersToNext, 1500);
  near(result.metersByStop[2], 2500);
  assert.equal(result.metersByStop[0], null, "past calls don't acquire a distance");
  near(result.segmentProgress, .25, .002);
  near(result.timelinePosition, .25, .002);
  assert.ok(result.metersToNext > 1400, "the roughly 1118 m straight-line shortcut must never be used");
});

test("new GPS advances measured distance while cloned timetable-only frames retain the identical result", () => {
  const select = createJourneyDistanceSelector();
  const first = select(input);
  const timed = { ...input, stops: stops.map(stop => ({ ...stop, expectedAt: "new-estimate" })), vehicle: { ...vehicle, bearing: 100, recordedAt: "new-time" } };
  assert.equal(select(timed), first);
  const advanced = select({ ...timed, vehicle: { ...vehicle, lat: point(500, 1000)[0], lon: point(500, 1000)[1] } });
  near(advanced.metersToNext, 500);
  near(advanced.timelinePosition, .75, .002);
  assert.ok(advanced.timelinePosition > first.timelinePosition);
});

test("one loop is distinguished by ordered stop visits, including the repeated terminal coordinate", () => {
  const loopStops = [stop("gare", 1, 0, 0), stop("corner", 2, 1000, 0), stop("far", 3, 1000, 1000), stop("gare", 4, 0, 0)];
  const loop = { ...journey, stops: loopStops, paths: [[point(0, 0), point(1000, 0), point(1000, 1000), point(0, 1000), point(0, 0)]] };
  const result = createJourneyDistanceSelector()({ journey: loop, stops: loopStops, nextIndex: 3,
    vehicle: { ...vehicle, lat: point(0, 500)[0], lon: point(0, 500)[1] } });
  assert.equal(result.status, "ready");
  near(result.metersToNext, 500);
  near(result.timelinePosition, 2.75, .002);
});

test("ambiguous GPS on an out-and-back section never silently chooses a direction", () => {
  const visits = [stop("origin", 1, 0, 0), stop("end", 2, 2000, 0)];
  const doubled = { ...journey, stops: visits, paths: [[point(0, 0), point(1000, 0), point(0, 0), point(2000, 0)]] };
  const result = createJourneyDistanceSelector()({ journey: doubled, stops: visits, nextIndex: 1,
    vehicle: { ...vehicle, lat: point(500, 0)[0], lon: point(500, 0)[1] } });
  assert.equal(result.status, "unavailable");
  assert.equal(result.metersToNext, null);
  assert.equal(result.timelinePosition, null);
});

test("a gap between supplied paths never contributes an invented connecting segment", () => {
  const calls = [stop("a", 1, 0, 0), stop("b", 2, 2000, 0), stop("c", 3, 3000, 0)];
  const split = { ...journey, stops: calls, paths: [[point(0, 0), point(1000, 0)], [point(1500, 0), point(2000, 0)], [point(2000, 1000), point(3000, 0)]] };
  const select = createJourneyDistanceSelector();
  const beforeGap = select({ journey: split, stops: calls, nextIndex: 1, vehicle: { ...vehicle, lat: point(900, 0)[0], lon: point(900, 0)[1] } });
  assert.equal(beforeGap.status, "unavailable");
  const afterGap = select({ journey: split, stops: calls, nextIndex: 1, vehicle: { ...vehicle, lat: point(1750, 0)[0], lon: point(1750, 0)[1] } });
  assert.equal(afterGap.status, "ready");
  near(afterGap.metersToNext, 250);
  assert.equal(afterGap.segmentProgress, null, "an unknown prior segment cannot position the icon fractionally");
  assert.equal(afterGap.metersByStop[2], null);
});

test("invalid shape vertices split continuity, and off-route GPS or missing stop coordinates abstain", () => {
  const select = createJourneyDistanceSelector();
  for (const change of [
    { vehicle: { ...vehicle, lat: 49, lon: 3 } },
    { vehicle: { ...vehicle, lat: NaN } },
    { stops: [a, { ...b, lat: null, lon: null }, c] },
    { journey: { ...journey, paths: [[point(0, 0), point(0, 1000), [NaN, 2], point(1000, 1000), point(2000, 1000)]] } },
  ]) {
    const result = select({ ...input, ...change });
    assert.equal(result.status, "unavailable");
    assert.equal(result.metersToNext, null);
  }
});

test("no exact geometry or reliable next visit means no distances and no guessed icon progress", () => {
  for (const change of [{ journey: null }, { journey: { ...journey, paths: [] } }, { nextIndex: -1 }, { nextIndex: 99 },
    { stops: [a, { ...b, passed: true }, c] }, { stops: [a, { ...b, cancelled: true }, c] }]) {
    const result = createJourneyDistanceSelector()({ ...input, ...change });
    assert.equal(result.status, "unavailable");
    assert.equal(result.timelinePosition, null);
    assert.ok(result.metersByStop.every(value => value === null));
  }
});

test("old network, bus, course, provider or GTFS instance geometry is rejected", () => {
  for (const change of [{ networkId: "old" }, { vehicleId: "old" }, { journeyId: "old" }, { source: "gtfs-rt" }]) {
    const result = createJourneyDistanceSelector()({ ...input, journey: { ...journey, ...change } });
    assert.equal(result.reason, "missing-journey");
  }
  const gtfsVehicle = { ...vehicle, source: "gtfs-rt", serviceDate: "2026-09-20", tripStartTime: "08:00:00" };
  for (const change of [{ serviceDate: "2026-09-19", tripStartTime: "08:00:00" }, { serviceDate: "2026-09-20", tripStartTime: "09:00:00" }]) {
    assert.equal(createJourneyDistanceSelector()({ ...input, vehicle: gtfsVehicle, journey: { ...journey, source: "gtfs-rt", ...change } }).status, "unavailable");
  }
});

test("arrival has a genuine zero distance and advances to the next segment only when the provider does", () => {
  const select = createJourneyDistanceSelector();
  const atStop = { ...vehicle, lat: b.lat, lon: b.lon };
  const arrival = select({ ...input, vehicle: atStop });
  assert.equal(arrival.status, "ready");
  near(arrival.metersToNext, 0, .01);
  assert.equal(arrival.timelinePosition, 1);
  const departure = select({ ...input, vehicle: atStop, nextIndex: 2, stops: [a, { ...b, passed: true }, c] });
  near(departure.metersToNext, 1000);
  assert.equal(departure.timelinePosition, 1);
});

test("large geometry cannot monopolize the render, and distance labels switch cleanly from metres to kilometres", () => {
  const tooMany = Array.from({ length: 20_002 }, (_, i) => point(i, 0));
  assert.equal(createJourneyDistanceSelector()({ ...input, journey: { ...journey, paths: [tooMany] } }).reason, "geometry-limit");
  assert.equal(formatJourneyDistance(0), "0 m");
  assert.equal(formatJourneyDistance(321.6), "322 m");
  assert.equal(formatJourneyDistance(999.6), "1,0 km");
  assert.equal(formatJourneyDistance(1234), "1,2 km");
  for (const value of [null, undefined, NaN, Infinity, -1]) assert.equal(formatJourneyDistance(value), null);
});

test("every GPS update moves the icon by exactly the proportion of segment metres already travelled", () => {
  const select = createJourneyDistanceSelector();
  const measure = (x, y) => select({ ...input, vehicle: { ...vehicle, lat: point(x, y)[0], lon: point(x, y)[1] } });
  const entireSegment = measure(0, 0).metersToNext;
  let remaining = Infinity, position = -1;
  for (const [x, y] of [[0, 0], [0, 500], [0, 900], [250, 1000], [750, 1000], [990, 1000], [1000, 1000]]) {
    const result = measure(x, y);
    assert.equal(result.status, "ready");
    const travelledFraction = (entireSegment - result.metersToNext) / entireSegment;
    near(result.segmentProgress, travelledFraction, 1e-10);
    near(result.timelinePosition, input.nextIndex - 1 + travelledFraction, 1e-10);
    assert.ok(result.metersToNext < remaining);
    assert.ok(result.timelinePosition > position);
    remaining = result.metersToNext; position = result.timelinePosition;
  }
});

test("approaching a repeated loop terminus retains its remaining metres instead of snapping the bus to the endpoint", () => {
  const calls = [stop("gare", 1, 0, 0), stop("corner", 2, 1000, 0), stop("far", 3, 1000, 1000), stop("gare", 4, 0, 0)];
  const loop = { ...journey, stops: calls, paths: [[point(0, 0), point(1000, 0), point(1000, 1000), point(0, 1000), point(0, 0)]] };
  const select = createJourneyDistanceSelector();
  let previousPosition = 2;
  for (const remaining of [60, 20, 5]) {
    const result = select({ journey: loop, stops: calls, nextIndex: 3,
      vehicle: { ...vehicle, lat: point(0, remaining)[0], lon: point(0, remaining)[1] } });
    assert.equal(result.status, "ready");
    near(result.metersToNext, remaining, .05);
    assert.ok(result.timelinePosition > previousPosition && result.timelinePosition < 3);
    assert.ok(result.segmentProgress < 1);
    assert.equal(formatJourneyDistance(result.metersToNext), `${remaining} m`);
    previousPosition = result.timelinePosition;
  }
});

test("whole-course progress and stop offsets measure unequal route distances instead of counting stops", () => {
  const select = createJourneyDistanceSelector();
  const result = select(input);
  near(result.totalJourneyMeters, 3000);
  near(result.traveledJourneyMeters, 500);
  near(result.stopJourneyMeters[0], 0);
  near(result.stopJourneyMeters[1], 2000);
  near(result.stopJourneyMeters[2], 3000);
  near(result.traveledJourneyMeters / result.totalJourneyMeters, 1 / 6, .001);
  near(result.stopJourneyMeters[1] / result.totalJourneyMeters, 2 / 3, .001);
  const moved = select({ ...input, vehicle: { ...vehicle, lat: point(500, 1000)[0], lon: point(500, 1000)[1] } });
  near(moved.traveledJourneyMeters, 1500);
  assert.equal(moved.totalJourneyMeters, result.totalJourneyMeters);
  assert.equal(moved.stopJourneyMeters, result.stopJourneyMeters, "GPS updates retain the static stop offsets");
});

test("global origin and terminal are course stops rather than unused extensions of the supplied shape", () => {
  const extended = { ...journey, paths: [[point(-500, 0), ...journey.paths[0], point(2500, 1000)]] };
  const result = createJourneyDistanceSelector()({ ...input, journey: extended });
  near(result.totalJourneyMeters, 3000);
  near(result.traveledJourneyMeters, 500);
  near(result.stopJourneyMeters[0], 0);
});

test("whole-course loop progress reaches its repeated terminus without wrapping back to zero", () => {
  const calls = [stop("gare", 1, 0, 0), stop("corner", 2, 1000, 0), stop("far", 3, 1000, 1000), stop("gare", 4, 0, 0)];
  const loop = { ...journey, stops: calls, paths: [[point(0, 0), point(1000, 0), point(1000, 1000), point(0, 1000), point(0, 0)]] };
  const select = createJourneyDistanceSelector();
  for (const remaining of [500, 20, 0]) {
    const result = select({ journey: loop, stops: calls, nextIndex: 3,
      vehicle: { ...vehicle, lat: point(0, remaining)[0], lon: point(0, remaining)[1] } });
    near(result.totalJourneyMeters, 4000);
    near(result.totalJourneyMeters - result.traveledJourneyMeters, remaining, .1);
    assert.equal(result.stopJourneyMeters[0], 0);
    assert.equal(result.stopJourneyMeters[3], result.totalJourneyMeters);
  }
});

test("static cumulative stop distances survive missing GPS while the travelled amount remains unknown", () => {
  const result = createJourneyDistanceSelector()({ ...input, vehicle: { ...vehicle, lat: NaN } });
  assert.equal(result.status, "unavailable");
  near(result.totalJourneyMeters, 3000);
  assert.equal(result.traveledJourneyMeters, null);
  near(result.stopJourneyMeters[1], 2000);
});

test("a GPS location cannot assign a course visit without the provider next-stop index", () => {
  const result = createJourneyDistanceSelector()({ ...input, nextIndex: -1 });
  assert.equal(result.reason, "unknown-next-stop");
  assert.equal(result.timelinePosition, null, "global distance must not fabricate a next visit");
  near(result.totalJourneyMeters, 3000);
  assert.equal(result.traveledJourneyMeters, null);
  assert.equal(journeyDiagramPosition(result), null);
});

test("global totals abstain for incomplete courses, truncated stop lists, gaps and wrong identities", () => {
  for (const change of [
    { journey: { ...journey, fullJourney: false } },
    { stops: stops.slice(1), nextIndex: 0 },
    { journey: { ...journey, paths: [[point(0, 0), point(0, 1000)], [point(1000, 1000), point(2000, 1000)]] } },
    { journey: { ...journey, journeyId: "other-course" } },
  ]) {
    const result = createJourneyDistanceSelector()({ ...input, ...change });
    assert.equal(result.totalJourneyMeters, null);
    assert.equal(result.traveledJourneyMeters, null);
    assert.ok(result.stopJourneyMeters.every(value => value === null));
  }
});

test("unmatched middle stops keep null offsets and ambiguous vehicle projections never fill the global rail", () => {
  const missing = createJourneyDistanceSelector()({ ...input, nextIndex: -1, stops: [a, { ...b, lat: null, lon: null }, c] });
  near(missing.totalJourneyMeters, 3000);
  assert.equal(missing.stopJourneyMeters[1], null);
  const calls = [stop("origin", 1, -500, 0), stop("terminal", 2, 2000, 0)];
  const overlap = { ...journey, stops: calls, paths: [[point(-500, 0), point(1000, 0), point(0, 0), point(2000, 0)]] };
  const ambiguous = createJourneyDistanceSelector()({ journey: overlap, stops: calls, nextIndex: 1,
    vehicle: { ...vehicle, lat: point(500, 0)[0], lon: point(500, 0)[1] } });
  near(ambiguous.totalJourneyMeters, 4500);
  assert.equal(ambiguous.traveledJourneyMeters, null);
  assert.equal(ambiguous.timelinePosition, null);
});

test("neither diagram can pass the provider next visit when GPS is further ahead on the shape", () => {
  const select = createJourneyDistanceSelector();
  let last = 0;
  for (const x of [500, 1000, 1500, 1990, 2000]) {
    const distance = select({ ...input, vehicle: { ...vehicle, lat: point(x, 1000)[0], lon: point(x, 1000)[1] } });
    const position = journeyDiagramPosition(distance);
    if (x > 1000) {
      assert.equal(distance.timelinePosition, null);
      assert.equal(distance.traveledJourneyMeters, null, "global nearest projection must not bypass the confirmed visit");
      assert.equal(position, null);
    } else { assert.ok(position > last); last = position; }
  }
  assert.equal(last, 1);
});

test("passing beside a future loop stop keeps the bus on its confirmed outward leg", () => {
  const calls = [stop("origin", 1, 0, 0), stop("outward", 2, 1000, 0), stop("far", 3, 1000, 500), stop("return", 4, 0, 500), stop("future", 5, 500, 30), stop("terminal", 6, 1000, 30)];
  const loop = { ...journey, stops: calls, paths: [[point(0, 0), point(1000, 0), point(1000, 500), point(0, 500), point(0, 30), point(1000, 30)]] };
  const select = createJourneyDistanceSelector();
  for (const x of [400, 500, 600]) {
    const measured = select({ journey: loop, stops: calls, nextIndex: 1, vehicle: { ...vehicle, lat: point(x, 30)[0], lon: point(x, 30)[1] } });
    assert.equal(measured.status, "ready", "the current leg is chosen before the closer future leg");
    near(measured.metersToNext, 1000 - x);
    near(measured.traveledJourneyMeters, x);
    near(journeyDiagramPosition(measured), x / 1000, .001);
    assert.ok(measured.metersByStop[4] > 2000, "the future stop stays far along the trip even when GPS is beside it");
  }
  const afterLoop = select({ journey: loop, stops: calls, nextIndex: 5, vehicle: { ...vehicle, lat: point(600, 30)[0], lon: point(600, 30)[1] } });
  near(journeyDiagramPosition(afterLoop), 4.2, .001, "only a provider visit update permits selecting the return leg");
});

test("temporary contradictory GPS holds only the last drawing of the same visit and expires", () => {
  const select = createJourneyDistanceSelector();
  const at = Date.parse("2026-09-19T12:00:00Z");
  const first = select({ ...input, vehicle: { ...vehicle, recordedAt: new Date(at).toISOString() } });
  const bad = (elapsed, changes = {}) => select({ ...input, ...changes, vehicle: { ...vehicle, recordedAt: new Date(at + elapsed).toISOString(), lat: point(1800, 1000)[0], lon: point(1800, 1000)[1], ...changes.vehicle } });
  const held = bad(10_000);
  assert.equal(held.status, "unavailable");
  assert.equal(held.metersToNext, null, "remaining distances are not fabricated from old GPS");
  assert.equal(journeyDiagramPosition(held), journeyDiagramPosition(first));
  assert.equal(journeyDiagramPosition(bad(31_000)), null);
  assert.equal(journeyDiagramPosition(bad(5_000, { nextIndex: -1 })), null);
  assert.equal(journeyDiagramPosition(bad(5_000, { vehicle: { journeyId: "another-trip" } })), null);
  const moved = bad(12_000, { nextIndex: 2 });
  assert.equal(moved.status, "ready");
  assert.ok(journeyDiagramPosition(moved) > 1);
});

test("a frozen GPS timestamp cannot extend the local thirty-second hold", () => {
  const select = createJourneyDistanceSelector();
  const now = Date.parse("2026-09-19T12:00:00Z");
  const initial = { ...input, now, vehicle: { ...vehicle, recordedAt: new Date(now).toISOString() } };
  const good = select(initial);
  select({ ...initial, now: now + 20_000 });
  const bad = { ...input, vehicle: { ...vehicle, recordedAt: new Date(now + 10_000).toISOString(), lat: point(1800, 1000)[0], lon: point(1800, 1000)[1] } };
  assert.equal(journeyDiagramPosition(select({ ...bad, now: now + 25_000 })), journeyDiagramPosition(good));
  assert.equal(journeyDiagramPosition(select({ ...bad, now: now + 31_000 })), null, "neither repeated good nor repeated bad frames renew the observation age");
});

test("diagram positioning prefers cumulative metrics and retains the existing local fallback when globals are absent", () => {
  const measured = createJourneyDistanceSelector()(input);
  near(journeyDiagramPosition({ ...measured, timelinePosition: .9 }), .25, .001);
  assert.equal(journeyDiagramPosition({ ...measured, totalJourneyMeters: null, traveledJourneyMeters: null, timelinePosition: .9 }), .9);
  assert.equal(journeyDiagramPosition({ ...measured, totalJourneyMeters: null, timelinePosition: null }), null);
  assert.equal(journeyDiagramPosition({ ...measured, totalJourneyMeters: null, timelinePosition: NaN }), null);
  assert.equal(journeyDiagramPosition({ ...measured, totalJourneyMeters: null, timelinePosition: -1 }), null);
  assert.equal(journeyDiagramPosition({ ...measured, totalJourneyMeters: null, timelinePosition: 3 }), null);
});

test("unknown stops and co-located visits never receive a guessed diagram interpolation", () => {
  const measured = createJourneyDistanceSelector()(input);
  assert.equal(journeyDiagramPosition({ ...measured, timelinePosition: null, stopJourneyMeters: [0, null, measured.totalJourneyMeters] }), null);
  const colocated = { ...measured, timelinePosition: null, stopJourneyMeters: [0, 0, 1000], totalJourneyMeters: 1000, traveledJourneyMeters: 0 };
  assert.equal(journeyDiagramPosition(colocated), null);
  near(journeyDiagramPosition({ ...colocated, traveledJourneyMeters: 500 }), 1.5, 1e-10);
  assert.equal(journeyDiagramPosition({ ...colocated, traveledJourneyMeters: 1000 }), 2);
  assert.equal(journeyDiagramPosition({ ...colocated, timelinePosition: 1 }), 1, "a verified local visit can resolve its shared coordinate");
  assert.equal(journeyDiagramPosition({ ...colocated, stopJourneyMeters: [0, 900, 500], traveledJourneyMeters: 700 }), null);
});

test("the diagram reaches the repeated loop endpoint without selecting the course origin", () => {
  const calls = [stop("gare", 1, 0, 0), stop("corner", 2, 1000, 0), stop("far", 3, 1000, 1000), stop("gare", 4, 0, 0)];
  const loop = { ...journey, stops: calls, paths: [[point(0, 0), point(1000, 0), point(1000, 1000), point(0, 1000), point(0, 0)]] };
  const select = createJourneyDistanceSelector();
  for (const remaining of [500, 20, 0]) {
    const measured = select({ journey: loop, stops: calls, nextIndex: 3,
      vehicle: { ...vehicle, lat: point(0, remaining)[0], lon: point(0, remaining)[1] } });
    const position = journeyDiagramPosition(measured);
    assert.ok(position > 2 && position <= 3);
    if (!remaining) assert.equal(position, 3);
  }
});


test("GTFS stop-ID frames advance both diagram position and whole-course gauge with GPS", () => {
  const { mergeJourneyTimeline } = load("src/lib/interactiveMap/journeyPresentation.ts");
  const course = { ...journey, source: "gtfs-rt" };
  const firstVehicle = { ...vehicle, source: "gtfs-rt", currentStopSequence: null, stopId: "b", recordedAt: "2026-10-07T14:25:00Z" };
  const select = createJourneyDistanceSelector();
  const measure = gps => {
    const merged = mergeJourneyTimeline(course, null, gps);
    assert.equal(merged.nextIndex, 1);
    return select({ vehicle: gps, journey: course, stops: merged.stops, nextIndex: merged.nextIndex });
  };
  const first = measure(firstVehicle);
  const advanced = measure({ ...firstVehicle, lat: point(500, 1000)[0], lon: point(500, 1000)[1], recordedAt: "2026-10-07T14:25:15Z" });
  assert.equal(first.status, "ready");
  assert.equal(advanced.status, "ready");
  near(journeyDiagramPosition(first), .25, .002);
  near(journeyDiagramPosition(advanced), .75, .002);
  assert.ok(advanced.traveledJourneyMeters > first.traveledJourneyMeters + 900);
  assert.ok(advanced.traveledJourneyMeters / advanced.totalJourneyMeters > first.traveledJourneyMeters / first.totalJourneyMeters);
  assert.ok(advanced.metersToNext < first.metersToNext);
});

test("captured STAR C1 stop-ID-only frame produces a located timeline and measured gauge", () => {
  const { mergeJourneyTimeline } = load("src/lib/interactiveMap/journeyPresentation.ts");
  const sample = JSON.parse(readFileSync("tests/fixtures/star-c1-stop-id-progress.json", "utf8"));
  assert.equal(sample.vehicle.currentStopSequence, null);
  const merged = mergeJourneyTimeline(sample.journey, null, sample.vehicle);
  assert.equal(merged.nextIndex, 7);
  assert.equal(merged.stops.filter(s => s.passed).length, 7);
  const distance = createJourneyDistanceSelector()({ ...sample, stops: merged.stops, nextIndex: merged.nextIndex });
  assert.equal(distance.status, "ready");
  near(journeyDiagramPosition(distance), 6.969, .002);
  near(distance.traveledJourneyMeters, 2766, 2);
  near(distance.totalJourneyMeters, 15961, 2);
  near(distance.metersToNext, 28.3, 1);
});


test("a skipped call ahead of GPS cannot become the lower progress bound", () => {
  const skipped = [a, { ...b, cancelled: true }, c];
  const course = { ...journey, stops: skipped };
  const select = createJourneyDistanceSelector();
  const beforeSkipped = select({ vehicle, journey: course, stops: skipped, nextIndex: 2 });
  assert.equal(beforeSkipped.status, "ready");
  near(beforeSkipped.metersToNext, 2500);
  assert.equal(beforeSkipped.metersByStop[1], null, "a skipped call has no arrival distance");
  near(beforeSkipped.traveledJourneyMeters, 500);
  near(journeyDiagramPosition(beforeSkipped), .25, .002);
  const afterSkipped = select({ vehicle: { ...vehicle, lat: point(1500, 1000)[0], lon: point(1500, 1000)[1] }, journey: course, stops: skipped, nextIndex: 2 });
  assert.equal(afterSkipped.status, "ready");
  near(afterSkipped.traveledJourneyMeters, 2500);
  near(journeyDiagramPosition(afterSkipped), 1.5, .002);
  assert.ok(journeyDiagramPosition(afterSkipped) > journeyDiagramPosition(beforeSkipped));
});

test("a cancelled call already confirmed passed still bounds GPS and cannot rewind progress", () => {
  const passed = [a, { ...b, cancelled: true, passed: true }, c];
  const result = createJourneyDistanceSelector()({ vehicle, journey: { ...journey, stops: passed }, stops: passed, nextIndex: 2 });
  assert.equal(result.status, "unavailable");
  assert.equal(result.reason, "off-route");
  assert.equal(result.traveledJourneyMeters, null);
});


test("a retained GPS position cannot survive a newly confirmed passed skipped call", () => {
  const select = createJourneyDistanceSelector();
  const skipped = [a, { ...b, cancelled: true }, c];
  const tracked = { ...vehicle, recordedAt: "2026-10-07T10:00:00Z" };
  const at = Date.parse(tracked.recordedAt);
  assert.equal(select({ vehicle: tracked, journey: { ...journey, stops: skipped }, stops: skipped, nextIndex: 2, now: at }).status, "ready");
  const passed = [a, { ...b, cancelled: true, passed: true }, c];
  const result = select({ vehicle: tracked, journey: { ...journey, stops: passed }, stops: passed, nextIndex: 2, now: at + 1000 });
  assert.equal(result.status, "unavailable");
  assert.equal(result.timelinePosition, null);
  assert.equal(result.traveledJourneyMeters, null);
});

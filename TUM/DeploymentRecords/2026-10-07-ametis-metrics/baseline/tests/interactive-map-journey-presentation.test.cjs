/* eslint-disable @typescript-eslint/no-require-imports -- Verify exact visit matching independently of providers and UI. */
const { test } = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { runInNewContext } = require("node:vm");
const ts = require("typescript");
const api = {};
runInNewContext(ts.transpileModule(readFileSync("src/lib/interactiveMap/journeyPresentation.ts", "utf8"), { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022 } }).outputText, { exports: api });
const plain = value => JSON.parse(JSON.stringify(value));
const stop = (id, sequence, extra = {}) => ({ id, name: id, sequence, scheduledAt: null, expectedAt: null, timeKind: "unknown", cancelled: false, ...extra });
const identity = { networkId: "AXO", vehicleId: "bus", journeyId: "course", source: "cityway-server-r" };
const journey = stops => ({ ...identity, status: "ready", fullJourney: true, paths: [], stops });
const live = stops => ({ ...identity, status: "ready", stops });

test("all course stops stay present; the provider's first remaining visit sets progress", () => {
  const full = journey([stop("origin", 1), stop("middle", 2, { city: "Creil", lat: 49.2, lon: 2.3, connections: [{ id: "b", shortName: "B", color: "#00f" }] }), stop("end", 3)]);
  const result = api.mergeJourneyTimeline(full, live([stop("middle", 2, { expectedAt: "2026-09-19T12:05:00Z", timeKind: "realtime" }), stop("end", 3)]));
  assert.deepEqual(plain(result.stops.map(s => s.id)), ["origin", "middle", "end"]);
  assert.equal(result.stops[0].passed, true);
  assert.equal(result.nextIndex, 1);
  assert.equal(result.stops[1].city, "Creil");
  assert.equal(result.stops[1].connections[0].shortName, "B");
  assert.equal(result.stops[1].expectedAt, "2026-09-19T12:05:00Z");
  assert.equal(full.stops[0].passed, undefined, "no mutation of the static course");
});

test("a circular route uses stop sequence to distinguish repeated visits", () => {
  const full = journey([stop("gare", 1), stop("loop", 2), stop("gare", 3), stop("end", 4)]);
  const result = api.mergeJourneyTimeline(full, live([stop("gare", 3), stop("end", 4)]));
  assert.equal(result.nextIndex, 2);
  assert.equal(result.stops[0].passed, true);
  assert.equal(result.stops[2].passed, false);
});

test("live predictions preserve the server's map platform link without changing native visit IDs", () => {
  const full = journey([stop("81970", 2, { mapStopId: "monchau2" }), stop("81972", 3, { mapStopId: "monchev2" }), stop("81970", 8, { mapStopId: "monchau2" })]);
  const result = api.mergeJourneyTimeline(full, live([stop("81972", 3, { mapStopId: "incorrect-override", expectedAt: "2026-09-19T17:04:00Z" }), stop("81970", 8)]));
  assert.deepEqual(plain(result.stops.map(stop => [stop.id, stop.sequence, stop.mapStopId, stop.passed])), [
    ["81970", 2, "monchau2", true], ["81972", 3, "monchev2", false], ["81970", 8, "monchau2", false],
  ]);
});

test("old or future clocks do not mark scheduled stops as passed without provider evidence", () => {
  const result = api.mergeJourneyTimeline(journey([stop("old", 1, { scheduledAt: "2000-01-01T00:00:00Z" }), stop("new", 2)]), null);
  assert.equal(result.nextIndex, -1);
  assert.equal(result.stops[0].passed, undefined);
});

test("unknown calls preserve provider order between verified visits and at the end", () => {
  const result = api.mergeJourneyTimeline(journey([stop("origin", 1), stop("next", 2), stop("end", 3)]), live([stop("diversion-a", 10), stop("diversion-b", 11), stop("next", 2), stop("extra-a", 12), stop("extra-b", 13), stop("end", 3), stop("tail-a", 14), stop("tail-b", 15)]));
  assert.deepEqual(plain(result.stops.map(s => s.id)), ["origin", "diversion-a", "diversion-b", "next", "extra-a", "extra-b", "end", "tail-a", "tail-b"]);
  assert.equal(result.stops[result.nextIndex].id, "diversion-a");
});

test("mismatched visit order never shows an unrelated full course", () => {
  const full = journey([stop("a", 1), stop("b", 2)]);
  for (const rt of [live([stop("b", 2), stop("a", 1)]), live([stop("unknown", 10)])]) {
    const result = api.mergeJourneyTimeline(full, rt);
    assert.equal(result.fullJourney, false);
    assert.deepEqual(plain(result.stops), plain(rt.stops));
  }
});

test("cancelled calls remain visible but the next served stop is selected", () => {
  const full = journey([stop("old", 1), stop("skipped", 2), stop("next", 3)]);
  const result = api.mergeJourneyTimeline(full, live([stop("skipped", 2, { cancelled: true }), stop("next", 3)]));
  assert.equal(result.nextIndex, 2);
  assert.equal(result.stops[1].cancelled, true);
});

test("an ambiguous repeated visit is never inserted as a new diversion call", () => {
  const full = journey([stop("gare", 1), stop("loop", 2), stop("gare", 3), stop("end", 4)]);
  const update = live([stop("gare", null), stop("end", 4)]);
  const result = api.mergeJourneyTimeline(full, update);
  assert.equal(result.fullJourney, false);
  assert.deepEqual(plain(result.stops), plain(update.stops));
});

test("explicit passage flags from either provider list remain authoritative", () => {
  for (const passedInLive of [true, false]) {
    const full = journey([stop("old", 1, passedInLive ? {} : { passed: true }), stop("next", 2)]);
    const update = live([stop("old", 1, passedInLive ? { passed: true } : {}), stop("next", 2)]);
    const result = api.mergeJourneyTimeline(full, update);
    assert.equal(result.stops[0].passed, true);
    assert.equal(result.nextIndex, 1);
  }
});

test("native GTFS stop sequence locates the next visit without guessing from a scheduled clock", () => {
  const full = { ...journey([stop("gare", 1), stop("loop", 2), stop("gare", 3), stop("end", 4)]), source: "gtfs-rt" };
  const result = api.mergeJourneyTimeline(full, null, { source: "gtfs-rt", currentStopSequence: 3 });
  assert.equal(result.nextIndex, 2);
  assert.deepEqual(plain(result.stops.map(s => s.passed)), [true, true, false, false]);
  for (const progress of [{ source: "siri", currentStopSequence: 3 }, { source: "gtfs-rt", currentStopSequence: 99 }, { source: "gtfs-rt", currentStopSequence: null }]) {
    assert.equal(api.mergeJourneyTimeline(full, null, progress).nextIndex, -1);
  }
});

test("Cityway initializes the course from the ordered visits accompanying GPS before any timetable arrives", () => {
  const full = journey([stop("gare", 10), stop("loop", 20), stop("gare", 30), stop("end", 40)]);
  const progress = { source: "cityway-server-r", stopId: "loop", upcomingStopVisits: [stop("loop", 0), stop("gare", 1), stop("end", 2)] };
  const result = api.mergeJourneyTimeline(full, null, progress);
  assert.equal(result.fullJourney, true);
  assert.equal(result.nextIndex, 1);
  assert.deepEqual(plain(result.stops.map(s => [s.sequence, s.passed])), [[10, true], [20, false], [30, false], [40, false]]);
  assert.equal(full.stops[0].passed, undefined);
});

test("Cityway prediction streams ahead of or behind GPS cannot move its current visit", () => {
  const full = journey([stop("origin", 1), stop("current", 2), stop("end", 3)]);
  const progress = { source: "cityway-server-r", stopId: "current", upcomingStopVisits: [stop("current", 2), stop("end", 3)] };
  for (const remaining of [full.stops, full.stops.slice(2)]) {
    const result = api.mergeJourneyTimeline(full, live(remaining.map(s => ({ ...s, expectedAt: "2026-09-19T12:05:00Z", timeKind: "realtime" }))), progress);
    assert.equal(result.nextIndex, 1);
    assert.deepEqual(plain(result.stops.map(s => s.passed)), [true, false, false]);
    assert.equal(result.stops[2].expectedAt, "2026-09-19T12:05:00Z", "independent predictions still update times");
  }
  const advanced = api.mergeJourneyTimeline(full, live(full.stops), { ...progress, stopId: "end", upcomingStopVisits: [stop("end", 3)] });
  assert.equal(advanced.nextIndex, 2);
});

test("Cityway GPS prefixes never guess a repeated visit or skip an unknown first call", () => {
  const full = journey([stop("gare", 10), stop("loop", 20), stop("gare", 30), stop("end", 40)]);
  for (const progress of [
    { upcomingStopVisits: [stop("gare", null)] },
    { upcomingStopVisits: [stop("unknown", null), stop("end", 40)] },
    { upcomingStopVisits: [stop("end", 40), stop("loop", 20)] },
    { stopId: "gare", upcomingStopVisits: [stop("loop", 20)] },
    { stopId: "gare", upcomingStopVisits: [] },
  ]) {
    const result = api.mergeJourneyTimeline(full, null, { source: "cityway-server-r", ...progress });
    assert.equal(result.nextIndex, -1);
    assert.ok(result.stops.every(s => !s.passed));
  }
  assert.equal(api.mergeJourneyTimeline(full, null, { source: "siri", upcomingStopVisits: [stop("loop", 20)] }).nextIndex, -1);
});

test("newer static or live passage flags cannot move ahead of the authoritative GPS visit", () => {
  for (const source of ["cityway-server-r", "gtfs-rt"]) {
    const full = { ...journey([stop("origin", 1, { passed: true }), stop("current", 2, { passed: true }), stop("end", 3)]), source };
    const progress = { source, stopId: "current", currentStopSequence: 2, upcomingStopVisits: [stop("current", 2), stop("end", 3)] };
    for (const update of [null, { ...live(full.stops.map(s => ({ ...s, passed: true }))), source }]) {
      const result = api.mergeJourneyTimeline(full, update, progress);
      assert.equal(result.nextIndex, 1);
      assert.deepEqual(plain(result.stops.map(s => s.passed)), [true, false, false]);
    }
    assert.equal(full.stops[1].passed, true, "the independent course response remains unchanged");
  }
});

test("GTFS course selection distinguishes service day and frequency departure", () => {
  const full = { ...journey([]), source: "gtfs-rt", serviceDate: "2026-09-19", tripStartTime: "25:00:00" };
  const vehicle = { networkId: "AXO", id: "bus", journeyId: "course", source: "gtfs-rt", serviceDate: "2026-09-19", tripStartTime: "25:00:00" };
  assert.equal(api.journeyMatchesSelection(full, vehicle), true);
  assert.equal(api.journeyMatchesSelection(full, { ...vehicle, serviceDate: "2026-09-20" }), false);
  assert.equal(api.journeyMatchesSelection(full, { ...vehicle, tripStartTime: "25:30:00" }), false);
  assert.equal(api.journeyMatchesSelection(full, { ...vehicle, serviceDate: null }), false);
});

test("passed visits keep their last observed estimate without changing passage or future predictions", () => {
  const history = new Map([[JSON.stringify(["gare", 1]), stop("gare", 1, { expectedAt: "2026-09-19T12:05:00Z", timeKind: "realtime" })]]);
  const stops = [stop("gare", 1, { passed: true, scheduledAt: "2026-09-19T12:00:00Z" }), stop("gare", 3), stop("other", 4)];
  const result = api.restorePassedStopTimes(stops, history);
  assert.equal(result[0].expectedAt, "2026-09-19T12:05:00Z");
  assert.equal(result[0].scheduledAt, "2026-09-19T12:00:00Z");
  assert.equal(result[0].passed, true);
  assert.equal(result[1], stops[1]);
  assert.equal(result[2], stops[2]);
});

test("an ordered call chain identifies a repeated visit even when orders are absent", () => {
  const full = journey([stop("gare", 1), stop("loop", 2), stop("gare", 3), stop("end", 4)]);
  const result = api.mergeJourneyTimeline(full, live([stop("loop", null), stop("gare", null, { expectedAt: "2026-09-19T12:05:00Z", timeKind: "realtime" }), stop("end", null)]));
  assert.equal(result.fullJourney, true);
  assert.equal(result.nextIndex, 1);
  assert.deepEqual(plain(result.stops.map(s => [s.id, s.sequence, s.passed])), [["gare", 1, true], ["loop", 2, false], ["gare", 3, false], ["end", 4, false]]);
  assert.equal(result.stops[0].expectedAt, null);
  assert.equal(result.stops[2].expectedAt, "2026-09-19T12:05:00Z");
});

test("all repeated occurrences can be resolved together without a unique physical stop anchor", () => {
  const full = journey([stop("a", 1), stop("b", 2), stop("a", 3), stop("b", 4)]);
  const result = api.mergeJourneyTimeline(full, live([stop("b", null), stop("a", null), stop("b", null)]));
  assert.equal(result.fullJourney, true);
  assert.equal(result.nextIndex, 1);
  assert.deepEqual(plain(result.stops.map(s => s.sequence)), [1, 2, 3, 4]);
});

test("Cityway orders from another catalog never replace the complete course's visit identity", () => {
  const full = journey([stop("gare", 1), stop("loop", 2), stop("gare", 3), stop("end", 4)]);
  // The repeated gare's live order accidentally equals the FIRST static visit.
  // The preceding loop proves it is the SECOND visit; the catalogs use different orders.
  const result = api.mergeJourneyTimeline(full, live([stop("loop", 0), stop("gare", 1), stop("end", 2)]));
  assert.equal(result.fullJourney, true);
  assert.equal(result.nextIndex, 1);
  assert.deepEqual(plain(result.stops.map(s => [s.id, s.sequence])), [["gare", 1], ["loop", 2], ["gare", 3], ["end", 4]]);
  assert.equal(result.stops[0].passed, true);
  assert.equal(result.stops[2].passed, false);
});

test("a truncated ambiguous suffix does not imply the last visit of a circular route", () => {
  const full = journey([stop("gare", 1), stop("loop", 2), stop("gare", 3), stop("end", 4)]);
  for (const calls of [[stop("gare", null)], [stop("gare", 1), stop("end", 200)]]) {
    const result = api.mergeJourneyTimeline(full, live(calls));
    assert.equal(result.fullJourney, false);
    assert.deepEqual(plain(result.stops), plain(calls));
  }
});

test("GTFS VehiclePosition sequence wins over predictions retaining calls from before the loop", () => {
  const full = { ...journey([stop("gare", 10), stop("loop", 20), stop("gare", 30), stop("end", 40)]), source: "gtfs-rt" };
  const updates = { ...live(full.stops.map(s => ({ ...s, expectedAt: "2026-09-19T12:05:00Z", timeKind: "realtime" }))), source: "gtfs-rt" };
  const result = api.mergeJourneyTimeline(full, updates, { source: "gtfs-rt", currentStopSequence: 30, stopId: "gare" });
  assert.equal(result.fullJourney, true);
  assert.equal(result.nextIndex, 2);
  assert.deepEqual(plain(result.stops.map(s => s.passed)), [true, true, false, false]);
  assert.equal(result.stops[2].expectedAt, "2026-09-19T12:05:00Z");
});

test("GTFS predictions omitting the current visit cannot jump its native sequence forward", () => {
  const full = { ...journey([stop("gare", 10), stop("loop", 20), stop("gare", 30), stop("end", 40)]), source: "gtfs-rt" };
  const result = api.mergeJourneyTimeline(full, { ...live([stop("end", 40)]), source: "gtfs-rt" }, { source: "gtfs-rt", currentStopSequence: 30, stopId: "gare" });
  assert.equal(result.nextIndex, 2);
  assert.equal(result.stops[2].passed, false);
});

test("inconsistent GTFS sequence and stop ID never identify another occurrence", () => {
  const full = { ...journey([stop("gare", 10), stop("loop", 20), stop("gare", 30), stop("end", 40)]), source: "gtfs-rt" };
  const result = api.mergeJourneyTimeline(full, null, { source: "gtfs-rt", currentStopSequence: 30, stopId: "loop" });
  assert.equal(result.nextIndex, -1);
  assert.ok(result.stops.every(s => !s.passed));
  const duplicateSequence = { ...full, stops: [stop("gare", 10), stop("loop", 10)] };
  assert.equal(api.mergeJourneyTimeline(duplicateSequence, null, { source: "gtfs-rt", currentStopSequence: 10, stopId: "gare" }).nextIndex, -1);
});

test("GTFS native progression survives an incoherent live prediction list", () => {
  const full = { ...journey([stop("gare", 10), stop("loop", 20), stop("gare", 30), stop("end", 40)]), source: "gtfs-rt" };
  for (const calls of [[stop("end", 40), stop("gare", 30)], [stop("loop", 99)], [stop("gare", null)]]) {
    const result = api.mergeJourneyTimeline(full, { ...live(calls), source: "gtfs-rt" }, { source: "gtfs-rt", currentStopSequence: 30 });
    assert.equal(result.fullJourney, true);
    assert.equal(result.nextIndex, 2);
    assert.deepEqual(plain(result.stops.map(s => s.passed)), [true, true, false, false]);
  }
});

test("GTFS sequence discrepancies cannot be treated as another catalog's numbering", () => {
  const full = { ...journey([stop("a", 10), stop("b", 20)]), source: "gtfs-rt" };
  const calls = [stop("b", 2)];
  const result = api.mergeJourneyTimeline(full, { ...live(calls), source: "gtfs-rt" });
  assert.equal(result.fullJourney, false);
  assert.deepEqual(plain(result.stops), plain(calls));
});

test("observed timeline retains the last estimate for its canonical visit without an extra render", () => {
  const select = api.createObservedTimelineSelector();
  const estimate = "2026-09-19T12:05:00Z";
  const full = journey([stop("gare", 10), stop("loop", 20), stop("gare", 30), stop("end", 40)]);
  const current = api.mergeJourneyTimeline(full, live([stop("loop", 2), stop("gare", 3, { expectedAt: estimate, timeKind: "realtime" }), stop("end", 4)])).stops;
  const first = select(current);
  assert.equal(select(current), first, "the same canonical snapshot reuses its result");
  const passed = api.mergeJourneyTimeline(full, live([stop("end", 4)])).stops;
  const result = select(passed);
  assert.equal(result[2].sequence, 30);
  assert.equal(result[2].passed, true);
  assert.equal(result[2].expectedAt, estimate);
  assert.equal(result[0].expectedAt, null, "the first occurrence never borrows the return visit's estimate");
  assert.equal(api.createObservedTimelineSelector()(passed)[2].expectedAt, null, "a new selected course starts with no other course's history");
});

test("unsequenced or already-passed calls cannot seed an ambiguous observation history", () => {
  const select = api.createObservedTimelineSelector();
  select([stop("gare", null, { expectedAt: "2026-09-19T12:05:00Z", timeKind: "realtime" }), stop("past", 1, { expectedAt: "2026-09-19T12:04:00Z", timeKind: "realtime", passed: true })]);
  const result = select([stop("gare", null, { passed: true }), stop("past", 1, { passed: true })]);
  assert.ok(result.every(s => s.expectedAt === null));
});

test("observation history is bounded and preserves the newest confirmed estimates", () => {
  const select = api.createObservedTimelineSelector();
  const stops = Array.from({ length: 1001 }, (_, i) => stop(`stop-${i}`, i, { expectedAt: "2026-09-19T12:05:00Z", timeKind: "realtime" }));
  select(stops);
  const result = select(stops.map(s => ({ ...s, expectedAt: null, timeKind: "unknown", passed: true })));
  assert.equal(result[0].expectedAt, null);
  assert.equal(result[1].expectedAt, "2026-09-19T12:05:00Z");
  assert.equal(result[1000].expectedAt, "2026-09-19T12:05:00Z");
});

test("manual cancellation cannot be resurrected by a still-present realtime course",()=>{
 const full={...journey([]),sourceVersion:'a'.repeat(64),cancelled:true,stopListRestricted:true,status:'empty'};
 const result=api.mergeJourneyTimeline(full,live([stop('origin',1),stop('end',3)]));
 assert.deepEqual(plain(result.stops),[]);assert.equal(result.nextIndex,-1);assert.equal(result.fullJourney,true);
});
test("a manually restricted list never re-inserts suppressed or ambiguous live visits",()=>{
 const full={...journey([stop('origin',1),stop('end',3)]),stopListRestricted:true};
 const result=api.mergeJourneyTimeline(full,live([stop('origin',1),stop('suppressed',2),stop('end',3)]));
 assert.deepEqual(plain(result.stops.map(s=>s.id)),['origin','end']);
 const unmatched=api.mergeJourneyTimeline(full,live([stop('suppressed',2)]));
 assert.deepEqual(plain(unmatched.stops.map(s=>s.id)),['origin','end']);
});
test("a scheduled provider update cannot wipe a current manual delay",()=>{
 const original=stop('s',1,{scheduledAt:'2026-10-07T06:00:00Z',expectedAt:'2026-10-07T06:05:00Z',timeKind:'scheduled',manualDelayMinutes:5});
 const result=api.mergeJourneyTimeline(journey([original]),live([stop('s',1,{scheduledAt:original.scheduledAt,timeKind:'scheduled'})]));
 assert.equal(result.stops[0].expectedAt,original.expectedAt);assert.equal(result.stops[0].manualDelayMinutes,5);
});


test("unrelated live responses cannot replace the selected course or its manual rules", () => {
  const full = { ...journey([stop("a", 1), stop("b", 2)]), stopListRestricted: true };
  for (const changed of [{ networkId: "other" }, { vehicleId: "other" }, { journeyId: "other" }, { source: "gtfs-rt" }]) {
    const update = { ...live([stop("a", 1, { expectedAt: "2026-10-07T08:00:00Z", timeKind: "realtime" })]), ...changed };
    const result = api.mergeJourneyTimeline(full, update);
    assert.deepEqual(plain(result.stops), plain(full.stops));
    assert.equal(result.nextIndex, -1);
    assert.equal(result.fullJourney, true);
    assert.deepEqual(plain(api.mergeJourneyTimeline({ ...full, cancelled: true }, update).stops), []);
  }
});

test("GTFS TripUpdates update predictions without claiming a next stop or past passage", () => {
  const full = { ...journey([stop("origin", 1), stop("middle", 2), stop("end", 3)]), source: "gtfs-rt" };
  for (const calls of [full.stops, full.stops.slice(1), full.stops.slice(2)]) {
    const update = { ...live(calls.map(s => ({ ...s, expectedAt: "2000-01-01T00:00:00Z", timeKind: "realtime" }))), source: "gtfs-rt", remainingOnly: false };
    const result = api.mergeJourneyTimeline(full, update);
    assert.equal(result.nextIndex, -1);
    assert.equal(result.fullJourney, true);
    assert.ok(result.stops.every(s => !s.passed));
    assert.equal(result.stops.at(-1).expectedAt, "2000-01-01T00:00:00Z");
    assert.equal(api.mergeJourneyTimeline(null, update).nextIndex, -1);
  }
});

test("native GPS progression still wins when GTFS TripUpdates are predictions only", () => {
  const full = { ...journey([stop("origin", 1), stop("middle", 2), stop("end", 3)]), source: "gtfs-rt" };
  for (const calls of [full.stops, full.stops.slice(2)]) {
    const update = { ...live(calls), source: "gtfs-rt", remainingOnly: false };
    const result = api.mergeJourneyTimeline(full, update, { source: "gtfs-rt", currentStopSequence: 2, stopId: "middle" });
    assert.equal(result.nextIndex, 1);
    assert.deepEqual(plain(result.stops.map(s => s.passed)), [true, false, false]);
  }
});

test("GTFS predictions for another date, frequency instance or published version are ignored", () => {
  const full = { ...journey([stop("a", 1), stop("b", 2)]), source: "gtfs-rt", serviceDate: "2026-10-07", tripStartTime: "25:00:00", sourceVersion: "a".repeat(64) };
  const matching = { ...live([stop("b", 2, { expectedAt: "2026-10-08T00:01:00Z", timeKind: "realtime" })]), source: "gtfs-rt", remainingOnly: false, serviceDate: full.serviceDate, tripStartTime: full.tripStartTime, sourceVersion: full.sourceVersion };
  assert.equal(api.mergeJourneyTimeline(full, matching).stops[1].expectedAt, matching.stops[0].expectedAt);
  for (const changed of [{ serviceDate: "2026-10-08" }, { serviceDate: null }, { tripStartTime: "25:30:00" }, { tripStartTime: null }, { sourceVersion: "b".repeat(64) }]) {
    const result = api.mergeJourneyTimeline(full, { ...matching, ...changed });
    assert.deepEqual(plain(result.stops), plain(full.stops));
    assert.equal(result.nextIndex, -1);
    assert.equal(result.fullJourney, true);
  }
});

test("live predictions cannot undo a manually cancelled stop or select it as next", () => {
  const full = journey([stop("origin", 1), stop("cancelled", 2, { cancelled: true }), stop("end", 3)]);
  const result = api.mergeJourneyTimeline(full, live([stop("cancelled", 2, { cancelled: false }), stop("end", 3)]));
  assert.equal(result.stops[1].cancelled, true);
  assert.equal(result.nextIndex, 2);
});


test("GTFS predictions keep static interchanges and city details omitted by their lightweight lookup", () => {
  const original = stop("gare", 1, { name: "Gare", city: "Rennes", lat: 48.1, lon: -1.67, mapStopId: "gare", scheduledAt: "2026-10-07T12:00:00Z", connections: [{ id: "2", shortName: "C2", color: "#abcdef" }] });
  const full = { ...journey([original]), source: "gtfs-rt" };
  const update = { ...live([stop("gare", 1, { name: "Gare", city: null, lat: null, lon: null, connections: [], expectedAt: "2026-10-07T12:03:00Z", timeKind: "realtime" })]), source: "gtfs-rt", remainingOnly: false };
  const result = api.mergeJourneyTimeline(full, update).stops[0];
  assert.deepEqual(plain(result.connections), original.connections);
  assert.equal(result.city, original.city);
  assert.equal(result.lat, original.lat);
  assert.equal(result.lon, original.lon);
  assert.equal(result.mapStopId, original.mapStopId);
  assert.equal(result.scheduledAt, original.scheduledAt);
  assert.equal(result.expectedAt, update.stops[0].expectedAt);
  assert.equal(result.timeKind, "realtime");
});


test("GTFS stop ID alone locates one exact visit without a sequence or timetable", () => {
  const full = { ...journey([stop("origin", 10), stop("current", 20), stop("end", 30)]), source: "gtfs-rt" };
  for (const currentStopSequence of [null, undefined]) {
    const result = api.mergeJourneyTimeline(full, null, { source: "gtfs-rt", currentStopSequence, stopId: "current" });
    assert.equal(result.nextIndex, 1);
    assert.equal(result.fullJourney, true);
    assert.deepEqual(plain(result.stops.map(s => s.passed)), [true, false, false]);
  }
  assert.ok(full.stops.every(s => s.passed === undefined), "the static course stays immutable");
});

test("GTFS stop ID cannot override a supplied invalid or conflicting sequence", () => {
  const full = { ...journey([stop("origin", 10), stop("current", 20), stop("end", 30)]), source: "gtfs-rt" };
  for (const currentStopSequence of [10, 99, -1, 20.5, "20", NaN, Infinity]) {
    const result = api.mergeJourneyTimeline(full, null, { source: "gtfs-rt", currentStopSequence, stopId: "current" });
    assert.equal(result.nextIndex, -1, `sequence ${currentStopSequence} must not fall back to the ID`);
    assert.ok(result.stops.every(s => !s.passed));
  }
});

test("GTFS stop ID alone rejects a loop, unknown platform, or another provider", () => {
  const full = { ...journey([stop("gare", 10), stop("loop", 20), stop("gare", 30), stop("end", 40)]), source: "gtfs-rt" };
  for (const progress of [
    { source: "gtfs-rt", stopId: "gare" }, { source: "gtfs-rt", stopId: "missing" },
    { source: "gtfs-rt", stopId: "" }, { source: "siri", stopId: "loop" },
  ]) {
    const result = api.mergeJourneyTimeline(full, null, progress);
    assert.equal(result.nextIndex, -1);
    assert.ok(result.stops.every(s => !s.passed));
  }
  assert.equal(api.mergeJourneyTimeline(full, null, { source: "gtfs-rt", stopId: "gare", currentStopSequence: 30 }).nextIndex, 2);
});

test("GTFS stop-ID progression survives past and future predictions while keeping manual restrictions", () => {
  const full = { ...journey([stop("origin", 10), stop("current", 20), stop("end", 30)]), source: "gtfs-rt" };
  const progress = { source: "gtfs-rt", currentStopSequence: null, stopId: "current" };
  for (const calls of [full.stops, full.stops.slice(2)]) {
    const update = { ...live(calls.map(s => ({ ...s, expectedAt: "2026-10-07T14:30:00Z", timeKind: "realtime" }))), source: "gtfs-rt", remainingOnly: false };
    const result = api.mergeJourneyTimeline(full, update, progress);
    assert.equal(result.nextIndex, 1);
    assert.deepEqual(plain(result.stops.map(s => s.passed)), [true, false, false]);
    assert.equal(result.stops[2].timeKind, "realtime");
    const removed = { ...full, stopListRestricted: true, stops: [full.stops[0], full.stops[2]] };
    const restricted = api.mergeJourneyTimeline(removed, update, progress);
    assert.equal(restricted.nextIndex, -1, "a removed GPS visit is not guessed from later estimates");
    assert.deepEqual(plain(restricted.stops.map(s => s.id)), ["origin", "end"]);
    const cancelled = api.mergeJourneyTimeline({ ...full, cancelled: true }, update, progress);
    assert.equal(cancelled.nextIndex, -1);
    assert.equal(cancelled.stops.length, 0);
  }
  const skipped = { ...full, stops: full.stops.map(s => s.id === "current" ? { ...s, cancelled: true } : s) };
  const result = api.mergeJourneyTimeline(skipped, null, progress);
  assert.equal(result.nextIndex, 2);
  assert.equal(result.stops[1].cancelled, true);
});


test("SIRI same-frame onward visits establish progression even when MonitoredCall identifies the previous stop", () => {
  const full = { ...journey([stop("previous", 1), stop("current", 2), stop("end", 3)]), source: "siri" };
  const progress = { source: "siri", stopId: "previous", upcomingStopVisits: [stop("current", 20), stop("end", 21)] };
  const result = api.mergeJourneyTimeline(full, null, progress);
  assert.equal(result.nextIndex, 1);
  assert.deepEqual(plain(result.stops.map(s => s.passed)), [true, false, false]);
});

test("independent SIRI timetable snapshots cannot overtake or rewind the GPS visit prefix", () => {
  const full = { ...journey([stop("origin", 1), stop("current", 2), stop("end", 3)]), source: "siri" };
  const progress = { source: "siri", upcomingStopVisits: [stop("current", 12), stop("end", 13)] };
  for (const calls of [full.stops, full.stops.slice(2)]) {
    const result = api.mergeJourneyTimeline(full, { ...live(calls), source: "siri" }, progress);
    assert.equal(result.nextIndex, 1);
    assert.deepEqual(plain(result.stops.map(s => s.passed)), [true, false, false]);
  }
});

test("SIRI provider Order cannot accidentally resolve a repeated GTFS visit", () => {
  const full = { ...journey([stop("gare", 1), stop("loop", 2), stop("gare", 3), stop("end", 4)]), source: "siri" };
  for (const visits of [[stop("gare", 3)], [stop("missing", 3), stop("end", 4)], [stop("end", 4), stop("loop", 2)]]) {
    const result = api.mergeJourneyTimeline(full, { ...live([stop("end", 4)]), source: "siri" }, { source: "siri", upcomingStopVisits: visits });
    assert.equal(result.nextIndex, -1);
    assert.ok(result.stops.every(s => !s.passed));
  }
  const resolved = api.mergeJourneyTimeline(full, null, { source: "siri", upcomingStopVisits: [stop("loop", 100), stop("gare", 101), stop("end", 102)] });
  assert.equal(resolved.nextIndex, 1);
});

test("missing SIRI GPS visit prefixes cannot borrow progress from independently cached calls", () => {
  const full = { ...journey([stop("origin", 1), stop("next", 2)]), source: "siri" };
  for (const progress of [undefined, { source: "siri", stopId: "next" }, { source: "siri", upcomingStopVisits: [] }, { source: "gtfs-rt", currentStopSequence: 2 }, { source: "cityway-server-r", upcomingStopVisits: [stop("next", 2)] }]) {
    const result = api.mergeJourneyTimeline(full, { ...live([stop("next", 2)]), source: "siri" }, progress);
    assert.equal(result.nextIndex, -1);
    assert.ok(result.stops.every(s => !s.passed));
  }
});

test("SIRI progression preserves manual course and stop cancellations and restricted stop lists", () => {
  const full = { ...journey([stop("origin", 1), stop("cancelled", 2, { cancelled: true }), stop("end", 3)]), source: "siri", stopListRestricted: true };
  const progress = { source: "siri", upcomingStopVisits: [stop("cancelled", 12), stop("end", 13)] };
  const update = { ...live([stop("cancelled", 2), stop("suppressed", 9), stop("end", 3)]), source: "siri" };
  const result = api.mergeJourneyTimeline(full, update, progress);
  assert.equal(result.nextIndex, 2);
  assert.equal(result.stops[1].cancelled, true);
  assert.deepEqual(plain(result.stops.map(s => s.id)), ["origin", "cancelled", "end"]);
  assert.deepEqual(plain(api.mergeJourneyTimeline({ ...full, cancelled: true }, update, progress).stops), []);
});

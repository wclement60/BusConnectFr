/* eslint-disable @typescript-eslint/no-require-imports -- Exercise client effects with real stream readers and no provider traffic. */
const { test } = require("node:test");
const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { runInNewContext } = require("node:vm");
const ts = require("typescript");
const tick = () => new Promise(resolve => setImmediate(resolve));

function evaluate(path, imports = {}, globals = {}) {
  const exports = {};
  runInNewContext(ts.transpileModule(readFileSync(path, "utf8"), {
    fileName: path,
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2022, jsx: ts.JsxEmit.ReactJSX },
  }).outputText, { exports, TextDecoder, AbortController, require(name) { if(name==="@/lib/interactiveMap/publicData")return{getPublicMapGeometry:async()=>null,getPublicMapLines:async()=>null};
    if (!(name in imports)) throw new Error(`Missing test import: ${name}`);
    return imports[name];
  }, ...globals });
  return exports;
}
const presentation = evaluate("src/lib/interactiveMap/presentation.ts");
const timelinePresentation = evaluate("src/lib/interactiveMap/timelinePresentation.ts");
const journeyPresentation = evaluate("src/lib/interactiveMap/journeyPresentation.ts");
const journeyDistance = evaluate("src/lib/interactiveMap/journeyDistance.ts", { "./journeyPresentation": journeyPresentation });
const progress = evaluate("src/lib/interactiveMap/journeyProgress.ts", { "./journeyPresentation": journeyPresentation, "./journeyDistance": journeyDistance });
const updates = evaluate("src/lib/interactiveMap/liveUpdates.ts", { "./presentation": presentation, "./journeyPresentation": journeyPresentation });
const refresh = evaluate("src/lib/interactiveMap/refresh.ts");
const selection = evaluate("src/lib/interactiveMap/selection.ts", { "./presentation": presentation });
const network = { id: "AXO", name: "AXO", region: "Hauts-de-France", color: "#2563eb", source: "cityway-server-r" };
const vehicle = { networkId: "AXO", id: "bus-1", journeyId: "course-1", source: "cityway-server-r", line: "A", color: "#2563eb", destination: "Gare" };
const now = Date.now();
const stamp = new Date(now).toISOString();
const timetable = (extras = {}) => ({ networkId: "AXO", vehicleId: "bus-1", journeyId: "course-1", source: "cityway-server-r", status: "ready", updatedAt: stamp, recordedAt: stamp,
  stops: [{ id: "gare", name: "Gare", sequence: 1, scheduledAt: stamp, expectedAt: stamp, timeKind: "realtime", cancelled: false }], ...extras });

function harness(component = "VehicleTimeline", source = "cityway-server-r", options = {}) {
  const states = [], refs = [], effects = [], layoutEffects = [], memos = [], requests = [], pollers = [], timeouts = [], events = new Map();
  const frames = new Map(), cancelledFrames = [];
  const journeyPreparations = [];
  let frameId = 0, stateVersion = 0;
  const requestAnimationFrame = callback => { const id = ++frameId; frames.set(id, callback); return id; };
  const cancelAnimationFrame = id => { cancelledFrames.push(id); frames.delete(id); };
  const scrollCalls = [];
  const listElement = { scrollTop: 0, scrollLeft: 0, getBoundingClientRect: () => ({ top: 100 }), scrollTo(value) { scrollCalls.push(value); this.scrollTop = value.top ?? this.scrollTop; this.scrollLeft = value.left ?? this.scrollLeft; } };
  if (options.dotCenters) listElement.querySelectorAll = selector => selector === "[data-timeline-dot]" ? options.dotCenters.map(center => ({ getBoundingClientRect: () => ({ top: 100 + center - listElement.scrollTop - 6, height: 12 }) })) : [];
  const stored = options.storage ?? new Map();
  const storageCalls = { read: [], write: [], remove: [], history: [] };
  const pageUrl = new URL(options.url ?? "https://example.test/plan-interactif");
  const storage = {
    getItem(key) { storageCalls.read.push(key); return stored.get(key) ?? null; },
    setItem(key, value) { storageCalls.write.push([key, value]); stored.set(key, value); },
    removeItem(key) { storageCalls.remove.push(key); stored.delete(key); },
  };
  let stateIndex = 0, refIndex = 0, effectIndex = 0, layoutEffectIndex = 0, memoIndex = 0, queued = [], queuedLayouts = [];
  const doc = { hidden: false, addEventListener(name, callback) { if (!events.has(name)) events.set(name, new Set()); events.get(name).add(callback); }, removeEventListener(name, callback) { events.get(name)?.delete(callback); } };
  const react = {
    useState(initial) { const index = stateIndex++; if (!(index in states)) states[index] = typeof initial === "function" ? initial() : initial; return [states[index], value => { const next = typeof value === "function" ? value(states[index]) : value; if (!Object.is(next, states[index])) { states[index] = next; stateVersion++; } }]; },
    useRef(initial) { const index = refIndex++; return refs[index] ?? (refs[index] = { current: initial }); },
    useEffect(callback, dependencies) { const index = effectIndex++, previous = effects[index]; if (!previous || dependencies.some((value, i) => !Object.is(value, previous.dependencies[i]))) queued.push({ index, previous, callback, dependencies }); },
    useLayoutEffect(callback, dependencies) { const index = layoutEffectIndex++, previous = layoutEffects[index]; if (!previous || dependencies.some((value, i) => !Object.is(value, previous.dependencies[i]))) queuedLayouts.push({ index, previous, callback, dependencies }); },
    useMemo(callback, dependencies) { const index = memoIndex++, previous = memos[index]; if (!previous || dependencies.some((value, i) => !Object.is(value, previous.dependencies[i]))) memos[index] = { value: callback(), dependencies }; return memos[index].value; },
    useCallback(callback, dependencies) { return react.useMemo(() => callback, dependencies); },
    useDeferredValue(value) { return value; },
    useId() { return "timeline-heading"; },
  };
  const jsx = (type, props) => {
    if (options.mountTimelineRefs && props.ref && type === "ol") props.ref.current = listElement;
    if (options.mountTimelineRefs && props.ref && type === "li") props.ref.current = { getBoundingClientRect: () => ({ top: 600 - listElement.scrollTop }) };
    return { type, props };
  };
  const imports = {
    react, "react/jsx-runtime": { jsx, jsxs: jsx }, "lucide-react": new Proxy({}, { get: (_, name) => name }),
    "next/dynamic": { default: () => "NetworkMap" },
    "./MapFavoritesSignIn": { MapFavoritesSignIn: () => null },
    "@/hooks/useMapNetworkFavorites": { useMapNetworkFavorites: () => ({ ids: [], loading: false, error: false, refresh() {} }) },
    "@/hooks/useMapNetworkCounts": { useMapNetworkCounts: () => options.networkCounts ?? {} },
    "@/hooks/useVehicleJourney": { useVehicleJourney: () => ({ journey: options.journey ?? null, refresh() {} }) },
    "@/hooks/useJourneyTraffic": { useJourneyTraffic: () => options.traffic ?? ({ enabled: false, impacts: [], estimates: [] }) },
    "@/lib/interactiveMap/journeyPresentation": journeyPresentation,
    "@/lib/interactiveMap/journeyProgress": progress,
    "@/lib/interactiveMap/journeyLoader": { createJourneyLoader: () => ({ prepare(vehicles) { journeyPreparations.push(vehicles); }, dispose() {} }) },
    "@/lib/interactiveMap/journeyDistance": options.realDistance ? journeyDistance : { createJourneyDistanceSelector: () => ({stops}) => { const value = options.distance?.() ?? ({metersToNext:null,timelinePosition:null}); return {...value,metersByStop:value.metersByStop?.length ? value.metersByStop : stops.map(()=>null)}; }, formatJourneyDistance: () => null, journeyDiagramPosition: distance => distance.timelinePosition },
    "@/lib/interactiveMap/presentation": presentation, "@/lib/interactiveMap/timelinePresentation": timelinePresentation,
    "@/lib/interactiveMap/liveUpdates": updates,
    "@/lib/interactiveMap/refresh": { ...refresh, createNetworkPoller(options) {
      const controllers = new Set();
      const poller = { options, selected: [], paused: false, disposed: false,
        select(ids) { this.selected = ids; }, refresh() {},
        setPaused(value) { this.paused = value; if (value) for (const controller of controllers) controller.abort(); },
        dispose() { this.disposed = true; for (const controller of controllers) controller.abort(); },
        run(id = "AXO") { const controller = new AbortController(); controllers.add(controller); return options.run(id, controller.signal).finally(() => controllers.delete(controller)); },
      };
      pollers.push(poller); return poller;
    } },
    "./vehicleSymbols": { vehicleSymbol: () => "<svg />", vehicleTypeLabels: { bus: "Bus" } },
    "./VehicleTimeline.module.css": { default: new Proxy({}, { get: (_, name) => name }) },
    "./InteractivePlan.module.css": { default: new Proxy({}, { get: (_, name) => name }) },
    "./VehicleTimeline": { VehicleTimeline: () => null }, "./NetworkPickerCard": { NetworkPickerCard: () => null },
    "./AnimatedDigits": { AnimatedDigits: () => null },
    "@/lib/interactiveMap/selection": selection,
  };
  const api = evaluate(`src/components/interactive-map/${component}.tsx`, imports, {
    Date: options.Date ?? Date,
    AbortSignal: { any: AbortSignal.any.bind(AbortSignal), timeout(ms) { timeouts.push(ms); return new AbortController().signal; } },
    URLSearchParams, document: doc, localStorage: storage,
    window: { location: { search: pageUrl.search, href: pageUrl.href }, history: { replaceState(...args) { storageCalls.history.push(args); } }, matchMedia: () => ({ matches: false }), requestAnimationFrame, cancelAnimationFrame },
    requestAnimationFrame, cancelAnimationFrame,
    setInterval: () => 1, clearInterval() {},
    fetch(url, options) { return new Promise(resolve => requests.push({ url, options, resolve })); },
  });
  return {
    requests, pollers, states, timeouts, storageCalls, scrollCalls, frames, cancelledFrames, journeyPreparations,
    render() {
      for (let pass = 0; pass < 20; pass++) {
        stateIndex = refIndex = effectIndex = layoutEffectIndex = memoIndex = 0; queued = []; queuedLayouts = [];
        const tree = component === "VehicleTimeline" ? api.VehicleTimeline({ vehicle: { ...vehicle, ...options.vehicle, source }, network, now, onClose() {}, onJourneyChange: options.onJourneyChange, trafficEnabled: !!options.traffic }) : api.InteractivePlan();
        const renderedVersion = stateVersion;
        for (const item of queuedLayouts) { item.previous?.cleanup?.(); layoutEffects[item.index] = { dependencies: item.dependencies, cleanup: item.callback() }; }
        // Layout state updates must commit before the first visible paint. Passive
        // effects deliberately cannot repair the returned tree after it has painted.
        if (stateVersion !== renderedVersion) continue;
        for (const item of queued) { item.previous?.cleanup?.(); effects[item.index] = { dependencies: item.dependencies, cleanup: item.callback() }; }
        return tree;
      }
      throw new Error("Layout effects did not settle before paint");
    },
    frame() { const pending = [...frames]; for (const [id] of pending) frames.delete(id); for (const [, callback] of pending) callback(frameId * 16); },
    hidden(value) { doc.hidden = value; for (const callback of events.get("visibilitychange") ?? []) callback(); },
    unmount() { for (const effect of [...layoutEffects, ...effects]) effect?.cleanup?.(); },
  };
}

function stream(request) {
  let controller, cancelled = false;
  request.resolve(new Response(new ReadableStream({ start(value) { controller = value; }, cancel() { cancelled = true; } }), { headers: { "Content-Type": "application/x-ndjson" } }));
  return { push(value) { controller.enqueue(new TextEncoder().encode(JSON.stringify(value) + "\n")); }, close() { controller.close(); }, get cancelled() { return cancelled; } };
}
function textContent(node) {
  if (node === null || node === undefined || typeof node === "boolean") return "";
  if (typeof node !== "object") return String(node);
  return [node.props?.children].flat(Infinity).map(textContent).join(" ");
}
function networkCard(node) {
  if (!node || typeof node !== "object") return null;
  if (node.props?.network?.id === "AXO" && node.props?.onToggleLine) return node;
  for (const child of [node.props?.children].flat(Infinity)) { const card = networkCard(child); if (card) return card; }
  return null;
}
async function loadCatalog(app, networks = [network]) {
  app.requests.find(request => request.url === "/api/plan-interactif/networks").resolve(Response.json({ networks }));
  await tick();
  return app.render();
}

test("a global total reaches an unchecked network without selecting its lines or map layers", async () => {
  const count = { networkId: "AXO", count: 12, updatedAt: stamp, partial: false };
  const app = harness("InteractivePlan", "cityway-server-r", { networkCounts: { AXO: count } });
  app.render();
  const tree = await loadCatalog(app);
  const card = networkCard(tree);
  assert.equal(card.props.checked, false);
  assert.equal(card.props.selectedLines.length, 0);
  assert.equal(card.props.networkCount, count);
  assert.ok(card.props.now > 0, "unchecked networks also need a clock to expire stale totals");
  assert.equal(findNode(tree, node => node.type === "NetworkMap").props.layers.length, 0);
  assert.ok(app.pollers.every(poller => poller.selected.length === 0), "summary totals cannot start geometry, lines or vehicle streams");
  app.unmount();
});

test("traffic starts only with a displayed line while preserving the user's traffic preference", async () => {
  const app = harness("InteractivePlan");
  let tree = app.render();
  const map = () => findNode(tree, node => node.type === "NetworkMap");
  const toggle = () => findNode(tree, node => node.props?.["aria-label"] === "Trafic");
  assert.equal(map().props.showTraffic, false);
  assert.equal(toggle().props["aria-pressed"], true);
  tree = await loadCatalog(app);
  networkCard(tree).props.onToggleNetwork("AXO");
  tree = app.render();
  assert.equal(map().props.showTraffic, false, "enabling an empty network must not request worldwide traffic");
  const lines = app.pollers.find(poller => poller.options.intervalMs === 30_000).run(); await tick();
  app.requests.find(request => request.url.includes("/lines?")).resolve(Response.json({
    networkId: "AXO", status: "ready",
    routes: [{ id: "A", shortName: "A", name: "Ligne A", color: "#2563eb", textColor: "#ffffff" }],
  }));
  await lines;
  tree = app.render();
  assert.equal(map().props.showTraffic, false, "available line metadata is not a selected line");
  networkCard(tree).props.onToggleLine("AXO", "A");
  tree = app.render();
  assert.equal(map().props.layers.length, 1);
  assert.equal(map().props.showTraffic, true);
  networkCard(tree).props.onClearLines("AXO");
  tree = app.render();
  assert.equal(map().props.showTraffic, false);
  assert.equal(toggle().props["aria-pressed"], true, "clearing the map does not change the preference");
  networkCard(tree).props.onToggleLine("AXO", "A");
  tree = app.render();
  assert.equal(map().props.showTraffic, true);
  toggle().props.onClick();
  tree = app.render();
  assert.equal(map().props.showTraffic, false);
  assert.equal(map().props.layers.length, 1);
  app.unmount();
});

test("map choices stay in page memory and a normal reload starts empty without touching account storage", async () => {
  const storage = new Map([
    ["busconnect:map-selection:v2", JSON.stringify({ networks: ["AXO"], lines: { AXO: ["old-line"] } })],
    ["busconnect:map-networks:v1", '["AXO"]'], ["sb-auth-token", "account-session"], ["favorite-networks", "account-favorites"],
  ]);
  const app = harness("InteractivePlan", "cityway-server-r", { storage });
  app.render();
  assert.deepEqual(app.storageCalls.remove, ["busconnect:map-selection:v2", "busconnect:map-networks:v1"], "obsolete choices are deleted even before catalogue reception");
  let card = networkCard(await loadCatalog(app));
  assert.equal(card.props.checked, false);
  assert.equal(card.props.selectedLines.length, 0);
  card.props.onToggleNetwork("AXO");
  card = networkCard(app.render());
  card.props.onToggleLine("AXO", "route-a");
  card = networkCard(app.render());
  assert.equal(card.props.checked, true);
  assert.deepEqual([...card.props.selectedLines], ["route-a"]);
  assert.deepEqual(app.storageCalls.read, []);
  assert.deepEqual(app.storageCalls.write, []);
  assert.deepEqual(app.storageCalls.history, []);
  assert.deepEqual([...storage], [["sb-auth-token", "account-session"], ["favorite-networks", "account-favorites"]]);
  app.unmount();
  const reload = harness("InteractivePlan", "cityway-server-r", { storage });
  reload.render();
  const reset = networkCard(await loadCatalog(reload));
  assert.equal(reset.props.checked, false);
  assert.equal(reset.props.selectedLines.length, 0);
  reload.unmount();
});

test("an incoming explicit map link is read while subsequent choices never replace its URL", async () => {
  const url = new URL("https://example.test/plan-interactif?reseaux=AXO&other=keep#map");
  url.searchParams.append("ligne", JSON.stringify(["AXO", "op:line/A?x=1&b=2"]));
  const app = harness("InteractivePlan", "cityway-server-r", { url: url.href });
  app.render();
  let card = networkCard(await loadCatalog(app));
  assert.equal(card.props.checked, true);
  assert.deepEqual([...card.props.selectedLines], ["op:line/A?x=1&b=2"]);
  card.props.onClearLines("AXO");
  card = networkCard(app.render());
  assert.equal(card.props.selectedLines.length, 0);
  assert.deepEqual(app.storageCalls.write, []);
  assert.deepEqual(app.storageCalls.history, []);
  app.unmount();
  const reload = harness("InteractivePlan", "cityway-server-r", { url: url.href });
  reload.render();
  assert.deepEqual([...networkCard(await loadCatalog(reload)).props.selectedLines], ["op:line/A?x=1&b=2"], "reloading an explicit link restores only its original selection");
  reload.unmount();
});

test("Cityway timeline follows pushes, keeps data across renewal, and cancels when hidden or closed", async () => {
  const app = harness(); app.render();
  const poller = app.pollers[0];
  const firstRun = poller.run();
  assert.match(app.requests[0].url, /stream=1&follow=1/);
  assert.equal(new URL(app.requests[0].url, "https://example.test").searchParams.get("line"), "A");
  assert.equal(app.timeouts[0], 65_000);
  const first = stream(app.requests[0]);
  first.push(timetable({ partial: true, continuous: true }));
  await tick();
  assert.equal(app.states[1], false, "loading ends before the stream closes");
  assert.match(textContent(app.render()), /Actualisation en direct/);
  first.push(timetable({ partial: false, continuous: true })); first.close();
  assert.equal((await firstRun).delayMs, 250);
  const secondRun = poller.run();
  const second = stream(app.requests[1]); await tick();
  assert.equal(app.states[1], false, "renewal never flashes a loader");
  assert.equal(app.states[0].stops[0].name, "Gare", "the last complete timetable stays displayed");
  app.hidden(true); await secondRun;
  assert.equal(second.cancelled, true);
  app.hidden(false);
  const thirdRun = poller.run(); const third = stream(app.requests[2]); await tick();
  app.unmount(); await thirdRun;
  assert.equal(third.cancelled, true);
});

test("GTFS timelines keep JSON and the normal cadence; failed Cityway renewals retain displayed stops", async () => {
  const gtfs = harness("VehicleTimeline", "gtfs-rt"); gtfs.render();
  const ordinary = gtfs.pollers[0].run();
  assert.doesNotMatch(gtfs.requests[0].url, /stream=|follow=/);
  assert.equal(new URL(gtfs.requests[0].url, "https://example.test").searchParams.has("line"), false);
  gtfs.requests[0].resolve(Response.json(timetable({ source: "gtfs-rt" })));
  assert.equal(await ordinary, undefined);
  assert.match(textContent(gtfs.render()), /Actualisation auto · 15 s/);
  gtfs.unmount();
  const cityway = harness(); cityway.render();
  const first = cityway.pollers[0].run();
  cityway.requests[0].resolve(Response.json(timetable({ continuous: true })));
  await first;
  const retry = cityway.pollers[0].run();
  cityway.requests[1].resolve(Response.json(timetable({ status: "unavailable", stops: [], recordedAt: null, continuous: false })));
  assert.equal((await retry).delayMs, 1000);
  assert.equal(cityway.states[0].stops[0].name, "Gare");
  assert.equal(cityway.states[0].recordedAt, stamp);
  cityway.unmount();
});

test("map position subscriptions use 12 slots and stop loading on the first push", async () => {
  const app = harness("InteractivePlan"); app.render();
  const live = app.pollers.find(poller => poller.options.intervalMs === 15_000);
  assert.equal(live.options.concurrency, 12);
  const run = live.run();
  const request = app.requests.find(request => request.url.includes("/vehicles?"));
  assert.match(request.url, /stream=1&follow=1/);
  assert.ok(app.timeouts.includes(65_000));
  const connection = stream(request);
  const positions = { networkId: "AXO", source: "cityway-server-r", status: "live", updatedAt: stamp,
    vehicles: [{ ...vehicle, recordedAt: stamp, lat: 49.3, lon: 2.5 }], partial: true, continuous: true };
  connection.push(positions); await tick();
  const state = () => app.states.find(value => value?.AXO?.live)?.AXO;
  assert.equal(state().loading, false);
  assert.equal(state().live.vehicles.length, 1);
  connection.push({ ...positions, partial: false }); connection.close();
  assert.equal((await run).delayMs, 250);
  const next = live.run();
  assert.equal(state().loading, false);
  const broken = stream(app.requests.filter(request => request.url.includes("/vehicles?")).at(-1));
  broken.push({ ...positions, partial: false, continuous: false }); broken.close();
  assert.equal((await next).delayMs, 1000, "a disconnected subscription uses backoff even after valid GPS");
  assert.equal(state().live.vehicles.length, 1);
  app.unmount();
});

test("checking a network receives counts before line metadata and instantly reuses those positions when a line is followed", async () => {
  const app = harness("InteractivePlan");
  app.render();
  let tree = await loadCatalog(app);
  const map = () => findNode(tree, node => node.type === "NetworkMap");
  const live = app.pollers.find(poller => poller.options.intervalMs === 15_000);
  const lines = app.pollers.find(poller => poller.options.intervalMs === 30_000);
  const geometry = app.pollers.find(poller => poller.options.intervalMs === 60_000);
  assert.equal(live.selected.length, 0);
  networkCard(tree).props.onToggleNetwork("AXO");
  tree = app.render();
  assert.deepEqual([...lines.selected], ["AXO"]);
  assert.deepEqual([...live.selected], ["AXO"], "the live feed starts alongside line metadata, without a selected line");
  assert.equal(geometry.selected.length, 0);
  assert.equal(map().props.layers.length, 0);
  assert.equal(networkCard(tree).props.selectedLines.length, 0);
  assert.equal(app.journeyPreparations.at(-1).length, 0, "counting buses must not prepare hidden timelines");

  const metadataRun = lines.run();
  const liveRun = live.run();
  const positionRequest = app.requests.find(request => request.url.includes("/vehicles?"));
  const connection = stream(positionRequest);
  const positions = { networkId: "AXO", source: "cityway-server-r", status: "live", updatedAt: stamp,
    vehicles: [
      { ...vehicle, recordedAt: stamp, lat: 49.3, lon: 2.5 },
      { ...vehicle, id: "bus-2", line: "B", recordedAt: stamp, lat: 49.31, lon: 2.51 },
    ], partial: true, continuous: true };
  connection.push(positions);
  await tick();
  tree = app.render();
  const firstSnapshot = networkCard(tree).props.state.live;
  assert.equal(networkCard(tree).props.state.lines, undefined, "metadata is still pending when the positions arrive");
  assert.equal(firstSnapshot.vehicles.length, 2);
  assert.equal(map().props.layers.length, 0, "the shared feed cannot display unchecked lines or their vehicles");
  assert.equal(geometry.selected.length, 0);
  assert.equal(app.requests.filter(request => request.url.includes("/geometry?")).length, 0);
  assert.equal(app.journeyPreparations.at(-1).length, 0);

  app.requests.find(request => request.url.includes("/lines?")).resolve(Response.json({ networkId: "AXO", status: "ready",
    routes: ["A", "B"].map(id => ({ id, shortName: id, name: `Ligne ${id}`, color: "#2563eb", textColor: "#ffffff" })),
  }));
  await metadataRun;
  tree = app.render();
  assert.equal(networkCard(tree).props.state.live, firstSnapshot, "late metadata preserves the positions already available for line badges");
  assert.equal(networkCard(tree).props.selectedLines.length, 0, "metadata does not automatically select any line");
  const subscription = live.selected;
  networkCard(tree).props.onToggleLine("AXO", "A");
  tree = app.render();
  assert.equal(map().props.layers.length, 1);
  assert.deepEqual([...geometry.selected], ["AXO"]);
  assert.deepEqual([...map().props.layers[0].vehicles].map(item => item.id), ["bus-1"], "the first line render uses the earlier GPS frame immediately");
  assert.equal(map().props.layers[0].vehicles[0], firstSnapshot.vehicles[0]);
  assert.deepEqual([...app.journeyPreparations.at(-1)].map(item => item.id), ["bus-1"]);
  networkCard(tree).props.onToggleLine("AXO", "B");
  tree = app.render();
  assert.equal(map().props.layers[0].vehicles.length, 2);
  assert.equal(live.selected, subscription, "following another line must not reselect or reconnect the network feed");
  assert.equal(app.pollers.filter(poller => poller.options.intervalMs === 15_000).length, 1);
  assert.equal(app.requests.filter(request => request.url.includes("/vehicles?")).length, 1, "all line counts and displayed buses share one request");

  networkCard(tree).props.onClearLines("AXO");
  tree = app.render();
  assert.equal(map().props.layers.length, 0);
  assert.equal(geometry.selected.length, 0);
  assert.equal(live.selected, subscription, "counts continue for the checked network after clearing all followed lines");
  assert.equal(app.journeyPreparations.at(-1).length, 0);
  connection.push({ ...positions, vehicles: [{ ...positions.vehicles[0], lat: 49.32 }], partial: false });
  await tick();
  tree = app.render();
  assert.equal(networkCard(tree).props.state.live.vehicles.length, 1, "line-count data keeps updating with an empty map");
  assert.equal(map().props.layers.length, 0);
  networkCard(tree).props.onToggleNetwork("AXO");
  tree = app.render();
  assert.equal(networkCard(tree).props.checked, false);
  assert.equal(live.selected.length, 0, "unchecking the network withdraws its live subscription");
  assert.equal(lines.selected.length, 0);
  assert.equal(geometry.selected.length, 0);
  app.unmount();
  await liveRun;
  assert.equal(connection.cancelled, true, "closing the plan cancels an in-flight shared feed");
  assert.ok(app.pollers.every(poller => poller.disposed));
});

test("network-first live subscriptions support GTFS and SIRI but skip networks with no realtime source", async () => {
  for (const source of ["gtfs-rt", "siri", "none"]) {
    const app = harness("InteractivePlan");
    app.render();
    let tree = await loadCatalog(app, [{ ...network, source }]);
    networkCard(tree).props.onToggleNetwork("AXO");
    tree = app.render();
    const live = app.pollers.find(poller => poller.options.intervalMs === 15_000);
    const geometry = app.pollers.find(poller => poller.options.intervalMs === 60_000);
    assert.deepEqual([...live.selected], source === "none" ? [] : ["AXO"], source);
    assert.equal(geometry.selected.length, 0);
    assert.equal(findNode(tree, node => node.type === "NetworkMap").props.layers.length, 0);
    assert.equal(networkCard(tree).props.selectedLines.length, 0);
    assert.equal(app.journeyPreparations.at(-1).length, 0);
    networkCard(tree).props.onToggleNetwork("AXO");
    app.render();
    assert.equal(live.selected.length, 0);
    app.unmount();
    assert.ok(app.pollers.every(poller => poller.disposed));
  }
});

test("a temporary database fallback retries preferred Cityway geometry after 30 seconds and then resumes the normal static cadence", async () => {
  let instant = now;
  class Clock extends Date { static now() { return instant; } }
  const app = harness("InteractivePlan", "cityway-server-r", { Date: Clock }); app.render();
  const geometry = app.pollers.find(poller => poller.options.intervalMs === 60_000);
  const route = { id: "A", shortName: "A", name: "Ligne A", color: "#2563eb", textColor: "#ffffff", paths: [[[49, 2], [49.01, 2.01]]], geometrySource: "database" };
  const fallback = { networkId: "AXO", status: "ready", routes: [route], stops: [], geometryPending: true };
  const first = geometry.run(); await tick();
  app.requests.find(request => request.url.includes("/geometry?")).resolve(Response.json(fallback));
  assert.equal((await first).delayMs, 30_000);
  const count = app.requests.length;
  instant += 10_000;
  assert.equal((await geometry.run()).delayMs, 20_000);
  assert.equal(app.requests.length, count, "checking or resuming the page does not repeat the request before its retry deadline");
  instant += 20_000;
  const retry = geometry.run(); await tick();
  app.requests.filter(request => request.url.includes("/geometry?")).at(-1).resolve(Response.json({ ...fallback, geometryPending: false, routes: [{ ...route, geometrySource: "cityway" }] }));
  assert.equal((await retry).delayMs, 600_000);
  const state = app.states.find(value => value?.AXO?.geometry)?.AXO;
  assert.equal(state.geometry.routes[0].geometrySource, "cityway");
  assert.equal(state.geometry.geometryPending, false);
  app.unmount();
});

function findNode(node, predicate) {
  if (!node || typeof node !== "object") return null;
  if (predicate(node)) return node;
  for (const child of [node.props?.children].flat(Infinity)) { const match = findNode(child, predicate); if (match) return match; }
  return null;
}

test("live course passages are sent to the map without waiting for the static journey to reload", async () => {
  const stops = ["Origin", "Next", "Terminal"].map((name, index) => ({ id: name, name, sequence: index + 1, scheduledAt: stamp, expectedAt: null, timeKind: "scheduled", cancelled: false }));
  const journey = { networkId: "AXO", vehicleId: "bus-1", journeyId: "course-1", source: "cityway-server-r", status: "ready", fullJourney: true, paths: [], stops };
  const published = [];
  const app = harness("VehicleTimeline", "cityway-server-r", { journey, onJourneyChange: value => published.push(value) });
  app.render();
  const update = async (remaining) => {
    const run = app.pollers[0].run();
    app.requests.at(-1).resolve(Response.json(timetable({ stops: remaining, continuous: true })));
    await run; app.render();
  };
  await update(stops.slice(1));
  assert.equal(published.at(-1).stops[0].passed, true);
  assert.equal(published.at(-1).stops[1].passed, false, "the current stop remains white");
  assert.equal(journey.stops[0].passed, undefined, "live passages never mutate the shared static course cache");
  await update(stops.slice(2));
  assert.equal(published.at(-1).stops[1].passed, true);
  await update([{ ...stops[0], id: "unmatched", sequence: 99 }]);
  assert.equal(published.at(-1).stops.length, 3, "an ambiguous live subset cannot replace the complete course on the map");
  assert.equal(published.at(-1).stops[0].passed, undefined);
  app.unmount();
});

test("the drawer keeps every stop, scrolls once to the next visit, and respects manual history browsing", async () => {
  const call = (id, sequence) => ({ id, name: id, sequence, scheduledAt: stamp, expectedAt: null, timeKind: "scheduled", cancelled: false, city: "Creil" });
  const stops = [call("Origin", 1), call("Next", 2), call("Terminal", 3)];
  stops[1].connections = [{ id: "line-b", shortName: "B", color: "#005b8d" }];
  const journey = { networkId: "AXO", vehicleId: "bus-1", journeyId: "course-1", source: "cityway-server-r", status: "ready", fullJourney: true, paths: [], stops };
  const app = harness("VehicleTimeline", "cityway-server-r", { journey, mountTimelineRefs: true });
  let tree = app.render();
  assert.match(textContent(tree), /Origin/);
  assert.match(textContent(tree), /Terminal/);
  assert.equal(app.scrollCalls.length, 0, "no guessed first stop before progress arrives");
  const update = async (remaining) => {
    const run = app.pollers[0].run();
    app.requests.at(-1).resolve(Response.json(timetable({ stops: remaining, continuous: true })));
    await run; tree = app.render();
  };
  await update(stops.slice(1));
  assert.equal(app.scrollCalls.length, 1);
  assert.equal(app.scrollCalls[0].top, 486);
  assert.match(textContent(findNode(tree, node => node.props?.["aria-current"] === "step")), /Next/);
  assert.match(textContent(tree), /Déjà desservi/);
  assert.match(textContent(findNode(tree, node => node.props?.["aria-label"] === "Correspondances à Next")), /B/);
  await update(stops.slice(1).map(stop => ({ ...stop, expectedAt: stamp, timeKind: "realtime" })));
  assert.equal(app.scrollCalls.length, 1, "new timing frames don't move the list");
  findNode(tree, node => node.type === "ol").props.onWheel();
  await update(stops.slice(2));
  assert.equal(app.scrollCalls.length, 1, "manual browsing remains in place when the next stop advances");
  findNode(tree, node => node.type === "button" && textContent(node).includes("Prochain arrêt")).props.onClick();
  assert.equal(app.scrollCalls.length, 2);
  assert.equal(app.scrollCalls[1].behavior, "smooth");
  app.unmount();
});

test("the grey vertical rail fills exactly to the moving bus across unequal stop heights", () => {
  const stops = ["Origin", "Next", "Terminal"].map((name, index) => ({ id: name, name, sequence: index + 1, scheduledAt: stamp, expectedAt: null, timeKind: "scheduled", cancelled: false }));
  const journey = { networkId: "AXO", vehicleId: "bus-1", journeyId: "course-1", source: "cityway-server-r", status: "ready", fullJourney: true, paths: [], stops };
  let position = .25;
  const app = harness("VehicleTimeline", "cityway-server-r", { journey, mountTimelineRefs: true, dotCenters: [32, 132, 432], distance: () => ({ metersToNext: 100, metersByStop: [], timelinePosition: position }) });
  for (const [nextPosition, expectedBus] of [[.25, 57], [.75, 107], [1.5, 282], [2, 432]]) {
    position = nextPosition;
    app.render();
    const tree = app.render();
    const fill = findNode(tree, node => node.props?.["data-journey-fill"]);
    const bus = findNode(tree, node => node.props?.["data-journey-bus"]);
    assert.equal(fill.props.style.height, expectedBus - 32);
    assert.equal(bus.props.style.transform, `translateY(${expectedBus}px)`);
    assert.equal(findNode(tree, node => node.props?.className === "track").props.style.height, 400);
  }
  position = null; app.render();
  const unavailable = app.render();
  assert.equal(findNode(unavailable, node => node.props?.["data-journey-fill"]).props.style.height, 0);
  assert.equal(findNode(unavailable, node => node.props?.["data-journey-bus"]), null);
  const css = readFileSync("src/components/interactive-map/VehicleTimeline.module.css", "utf8");
  const fillMotion = css.match(/\.trackFill \{[^}]*transition: height ([^;]+);/)[1];
  const busMotion = css.match(/\.timelineBus \{[^}]*transition: transform ([^;]+);/)[1];
  assert.equal(fillMotion, busMotion, "identical duration and easing keep the fill attached during animation");
  const initialMotionRule = css.match(/([^{}]+)\{\s*transition:\s*none;\s*\}/g)
    .find(rule => rule.includes('.trackFill:not([data-animate="true"])'));
  assert.ok(initialMotionRule, "the first visible fill must bypass CSS movement as well as mark readiness");
  assert.ok(initialMotionRule.includes('.timelineBus:not([data-animate="true"])'));
  assert.ok(initialMotionRule.includes('.overviewProgress > span:not([data-animate="true"])'));
  app.unmount();
});

test("both gauges initialize from the clicked Cityway GPS frame and survive an ahead-of-GPS timetable", async () => {
  const stops = ["Origin", "Next", "Terminal"].map((name, index) => ({ id: name, name, sequence: index + 1,
    lat: 49 + index * .01, lon: 2, scheduledAt: stamp, expectedAt: null, timeKind: "scheduled", cancelled: false }));
  const journey = { networkId: "AXO", vehicleId: "bus-1", journeyId: "course-1", source: "cityway-server-r",
    status: "ready", fullJourney: true, geometrySource: "cityway", paths: [stops.map(s => [s.lat, s.lon])], stops };
  const tracked = { lat: 49.005, lon: 2, stopId: "Next", recordedAt: stamp,
    upcomingStopVisits: stops.slice(1).map(({ id, sequence }) => ({ id, sequence })) };
  const app = harness("VehicleTimeline", "cityway-server-r", {
    journey, vehicle: tracked, realDistance: true, mountTimelineRefs: true, dotCenters: [32, 132, 432],
  });
  const verify = (expectedPercent, expectedFill) => {
    const tree = app.render();
    const progress = findNode(tree, node => node.props?.role === "progressbar");
    const fill = findNode(tree, node => node.props?.["data-journey-fill"]);
    assert.ok(Math.abs(progress.props["aria-valuenow"] - expectedPercent) < .001);
    assert.ok(Math.abs(parseFloat(progress.props.children.props.style.width) - expectedPercent) < .001);
    assert.ok(Math.abs(fill.props.style.height - expectedFill) < .001);
    assert.ok(findNode(tree, node => node.props?.["data-journey-bus"]));
    return tree;
  };
  const firstPaint = verify(25, 50);
  const movingParts = tree => [
    findNode(tree, node => node.props?.role === "progressbar").props.children,
    findNode(tree, node => node.props?.["data-journey-fill"]),
    findNode(tree, node => node.props?.["data-journey-bus"]),
  ];
  for (const part of movingParts(firstPaint)) assert.notEqual(part.props["data-animate"], true, "the initial position paints filled, without a transition from zero");
  assert.equal(app.requests.length, 0, "the gauges need no independent timetable response to initialize");
  app.frame();
  for (const part of movingParts(verify(25, 50))) assert.notEqual(part.props["data-animate"], true, "the initial value must have a paint before animation is enabled");
  app.frame();
  for (const part of movingParts(verify(25, 50))) assert.equal(part.props["data-animate"], true);
  const run = app.pollers[0].run();
  app.requests[0].resolve(Response.json(timetable({ stops: stops.slice(2), continuous: true })));
  await run;
  verify(25, 50);
  tracked.lat = 49.015;
  tracked.stopId = "Terminal";
  tracked.upcomingStopVisits = [{ id: "Terminal", sequence: 3 }];
  for (const part of movingParts(verify(75, 250))) assert.equal(part.props["data-animate"], true, "subsequent GPS positions retain smooth movement");
  app.unmount();
});

test("a late first position fills both gauges immediately before enabling later movement", () => {
  const stops = ["Origin", "Next", "Terminal"].map((name, index) => ({ id: name, name, sequence: index + 1,
    scheduledAt: stamp, expectedAt: null, timeKind: "scheduled", cancelled: false }));
  const journey = { networkId: "AXO", vehicleId: "bus-1", journeyId: "course-1", source: "cityway-server-r",
    status: "ready", fullJourney: true, paths: [], stops };
  let position = null, travelled = null;
  const app = harness("VehicleTimeline", "cityway-server-r", { journey, mountTimelineRefs: true, dotCenters: [32, 132, 432],
    distance: () => ({ metersToNext: null, metersByStop: [], timelinePosition: position, totalJourneyMeters: 4000, traveledJourneyMeters: travelled }) });
  const parts = tree => ({
    progress: findNode(tree, node => node.props?.role === "progressbar"),
    fill: findNode(tree, node => node.props?.["data-journey-fill"]),
    bus: findNode(tree, node => node.props?.["data-journey-bus"]),
  });
  let painted = parts(app.render());
  assert.equal(painted.progress.props["aria-valuenow"], undefined);
  assert.equal(painted.fill.props.style.height, 0);
  assert.equal(painted.bus, null);
  assert.equal(app.frames.size, 0, "unknown data cannot arm a transition from zero");
  position = 1.5; travelled = 3000;
  painted = parts(app.render());
  assert.equal(painted.progress.props.children.props.style.width, "75%");
  assert.equal(painted.fill.props.style.height, 250, "the first valid vertical position commits before paint");
  assert.equal(painted.bus.props.style.transform, "translateY(282px)");
  for (const part of [painted.progress.props.children, painted.fill, painted.bus]) assert.notEqual(part.props["data-animate"], true);
  app.frame(); app.render(); app.frame();
  painted = parts(app.render());
  for (const part of [painted.progress.props.children, painted.fill, painted.bus]) assert.equal(part.props["data-animate"], true);
  position = null; travelled = null;
  painted = parts(app.render());
  assert.notEqual(painted.progress.props.children.props["data-animate"], true);
  assert.notEqual(painted.fill.props["data-animate"], true);
  position = 1.5; travelled = 3000;
  painted = parts(app.render());
  assert.equal(painted.progress.props.children.props.style.width, "75%");
  assert.equal(painted.fill.props.style.height, 250);
  for (const part of [painted.progress.props.children, painted.fill, painted.bus]) assert.notEqual(part.props["data-animate"], true, "a recovered position also paints filled after unknown data");
  app.unmount();
});

test("the overview and vertical rail arm motion independently when their first positions arrive separately", () => {
  const stops = ["Origin", "Next", "Terminal"].map((name, index) => ({ id: name, name, sequence: index + 1,
    scheduledAt: stamp, expectedAt: null, timeKind: "scheduled", cancelled: false }));
  const journey = { networkId: "AXO", vehicleId: "bus-1", journeyId: "course-1", source: "cityway-server-r",
    status: "ready", fullJourney: true, paths: [], stops };
  let position = null;
  const app = harness("VehicleTimeline", "cityway-server-r", { journey, mountTimelineRefs: true, dotCenters: [32, 132, 432],
    distance: () => ({ metersToNext: null, metersByStop: [], timelinePosition: position, totalJourneyMeters: 4000, traveledJourneyMeters: 3000 }) });
  app.render(); app.frame(); app.render(); app.frame();
  let tree = app.render();
  assert.equal(findNode(tree, node => node.props?.role === "progressbar").props.children.props["data-animate"], true);
  assert.notEqual(findNode(tree, node => node.props?.["data-journey-fill"]).props["data-animate"], true);
  position = 1.5;
  tree = app.render();
  const fill = findNode(tree, node => node.props?.["data-journey-fill"]);
  assert.equal(fill.props.style.height, 250);
  assert.notEqual(fill.props["data-animate"], true, "overview readiness cannot animate the first vertical fill from zero");
  assert.notEqual(findNode(tree, node => node.props?.["data-journey-bus"]).props["data-animate"], true);
  app.frame(); app.render(); app.frame(); tree = app.render();
  assert.equal(findNode(tree, node => node.props?.["data-journey-fill"]).props["data-animate"], true);
  app.unmount();
});

test("closing the timeline cancels initial animation frames before either paint boundary", () => {
  for (const afterFirstFrame of [false, true]) {
    const stops = ["Origin", "Terminal"].map((name, index) => ({ id: name, name, sequence: index + 1,
      scheduledAt: stamp, expectedAt: null, timeKind: "scheduled", cancelled: false }));
    const journey = { networkId: "AXO", vehicleId: "bus-1", journeyId: "course-1", source: "cityway-server-r",
      status: "ready", fullJourney: true, paths: [], stops };
    const app = harness("VehicleTimeline", "cityway-server-r", { journey, mountTimelineRefs: true, dotCenters: [32, 432],
      distance: () => ({ metersToNext: 100, metersByStop: [], timelinePosition: .5, totalJourneyMeters: 4000, traveledJourneyMeters: 2000 }) });
    app.render();
    if (afterFirstFrame) { app.frame(); app.render(); }
    const pending = [...app.frames.keys()];
    assert.ok(pending.length > 0);
    app.unmount();
    assert.equal(app.frames.size, 0);
    for (const id of pending) assert.ok(app.cancelledFrames.includes(id));
    const stateBefore = [...app.states];
    app.frame();
    assert.deepEqual(app.states, stateBefore, "no animation state update survives unmount");
  }
});

test("the header progress follows journey metres, including unknown GPS and the end of the course", () => {
  const stops = ["Collège Aubrac", "Val d’Halatte 2"].map((name, index) => ({ id: name, name, sequence: index + 1, scheduledAt: stamp, expectedAt: null, timeKind: "scheduled", cancelled: false }));
  const journey = { networkId: "AXO", vehicleId: "bus-1", journeyId: "course-1", source: "cityway-server-r", status: "ready", fullJourney: true, paths: [], stops };
  let travelled = 1000;
  const app = harness("VehicleTimeline", "cityway-server-r", { journey, distance: () => ({ metersToNext: null, metersByStop: [], timelinePosition: null, totalJourneyMeters: 4000, traveledJourneyMeters: travelled }) });
  for (const [metres, expected] of [[1000, 25], [3000, 75], [4200, 100], [null, undefined]]) {
    travelled = metres;
    const tree = app.render();
    const progress = findNode(tree, node => node.props?.role === "progressbar");
    assert.equal(progress.props["aria-valuenow"], expected);
    assert.equal(progress.props.children.props.style.width, `${expected ?? 0}%`);
    assert.match(textContent(tree), /Collège Aubrac/);
    assert.match(textContent(tree), /Val d’Halatte 2/);
  }
  app.unmount();
});

test("at-stop status follows explicit provider updates and labels only the matching stop visit", async () => {
  for (const source of ["cityway-server-r", "gtfs-rt", "siri"]) {
    const stop = timetable().stops[0];
    const tracked = { stopStatus: "at-stop", stopId: "gare", currentStopSequence: 1 };
    const app = harness("VehicleTimeline", source, { vehicle: tracked });
    app.render();
    const run = app.pollers[0].run();
    app.requests.at(-1).resolve(Response.json(timetable({ source, stops: [stop] })));
    await run;
    let tree = app.render();
    assert.match(textContent(findNode(tree, node => node.props?.["data-vehicle-stop-status"])), /À l’arrêt/);
    assert.match(textContent(findNode(tree, node => node.props?.["data-journey-stop"])), /Véhicule à l’arrêt/);
    tracked.stopId = "another-stop";
    tree = app.render();
    assert.doesNotMatch(textContent(findNode(tree, node => node.props?.["data-journey-stop"])), /Véhicule à l’arrêt/);
    for (const status of ["approaching", "in-transit", null, undefined]) {
      tracked.stopStatus = status;
      tree = app.render();
      assert.equal(findNode(tree, node => node.props?.["data-vehicle-stop-status"]), null);
      assert.doesNotMatch(textContent(tree), /Véhicule à l’arrêt/);
    }
    app.unmount();
  }
});

test("observed arrival history keeps the resolved course sequence when Cityway orders differ", async () => {
  const stops = ["Origin", "Next", "Terminal"].map((name, index) => ({ id: name, name, sequence: (index + 1) * 10, scheduledAt: stamp, expectedAt: null, timeKind: "scheduled", cancelled: false }));
  const journey = { networkId: "AXO", vehicleId: "bus-1", journeyId: "course-1", source: "cityway-server-r", status: "ready", fullJourney: true, paths: [], stops };
  const app = harness("VehicleTimeline", "cityway-server-r", { journey });
  app.render();
  const update = async remaining => {
    const run = app.pollers[0].run();
    app.requests.at(-1).resolve(Response.json(timetable({ stops: remaining, continuous: true })));
    await run; app.render(); return app.render();
  };
  await update(stops.slice(1).map(stop => ({ ...stop, sequence: stop.sequence / 10, expectedAt: stamp, timeKind: "realtime" })));
  const tree = await update([{ ...stops[2], sequence: 3, expectedAt: stamp, timeKind: "realtime" }]);
  const next = findNode(tree, node => node.props?.["data-journey-stop"] && textContent(node).includes("Next"));
  assert.match(textContent(next), /Desservi · dernière estimation/);
  assert.equal(findNode(next, node => node.type === "time").props.dateTime, stamp);
  app.unmount();
});

test("the compact header starts with only the ID, then receives fleet details without restarting its subscription", () => {
  const tracked = { displayId: "RCH1932", brand: "Iveco", model: null };
  const app = harness("VehicleTimeline", "cityway-server-r", { vehicle: tracked });
  let tree = app.render();
  const caption = () => textContent(findNode(tree, node => node.props?.["data-vehicle-identity"]));
  assert.equal(caption().trim(), "ID : RCH1932");
  tracked.model = "Urbanway 12";
  tree = app.render();
  assert.match(caption(), /Iveco Urbanway 12/);
  assert.match(caption(), /ID : RCH1932/);
  assert.equal(app.pollers.length, 1, "fleet enrichment must not reconnect the real-time timeline");
  app.unmount();
});

test("traffic warnings keep the official realtime untouched and label road estimates separately", () => {
  const nextStamp = new Date(now + 300_000).toISOString();
  const stops = [
    { id: "live", name: "Arrêt temps réel", sequence: 1, scheduledAt: stamp, expectedAt: nextStamp, timeKind: "realtime", cancelled: false },
    { id: "planned", name: "Arrêt théorique", sequence: 2, scheduledAt: nextStamp, expectedAt: null, timeKind: "scheduled", cancelled: false },
  ];
  const journey = { networkId: "AXO", vehicleId: "bus-1", journeyId: "course-1", source: "cityway-server-r", status: "ready", fullJourney: true, paths: [], stops };
  const traffic = { enabled: true, impacts: [{ title: "Bouchon" }], confirmed: true, delayMinutes: 3, estimates: [nextStamp, nextStamp] };
  const app = harness("VehicleTimeline", "cityway-server-r", { journey, traffic });
  const tree = app.render();
  assert.match(textContent(tree), /Circulation difficile · prévoir du retard/);
  const live = findNode(tree, node => node.props?.["data-journey-stop"] && textContent(node).includes("Arrêt temps réel"));
  const planned = findNode(tree, node => node.props?.["data-journey-stop"] && textContent(node).includes("Arrêt théorique"));
  assert.equal(findNode(live, node => node.type === "time").props.dateTime, nextStamp);
  assert.doesNotMatch(textContent(live), /estimation trafic/);
  assert.match(textContent(planned), /estimation trafic/);
  assert.equal(findNode(planned, node => node.type === "time").props.dateTime, nextStamp);
  app.unmount();
});

test("unavailable and partial traffic analyses remain explicit in the timeline", () => {
  for (const state of [{ unavailable: true }, { limited: true }]) {
    const app = harness("VehicleTimeline", "cityway-server-r", { traffic: { enabled: true, impacts: [], estimates: [], ...state } });
    assert.match(textContent(app.render()), state.limited ? /Analyse partielle/ : /circulation momentanément indisponible/);
    app.unmount();
  }
});


test("the real AXO A course advances both gauges by confirmed stops without choosing a shape",async()=>{
 const sample=JSON.parse(readFileSync("tests/fixtures/axo-stop-progress-samples.json","utf8"))[0];
 const selected={...sample.vehicle,recordedAt:stamp};
 const journey={...sample.journey,stops:sample.journey.stops.map(stop=>({...stop,scheduledAt:stamp,timeKind:"scheduled"}))};
 const options={journey,vehicle:selected,realDistance:true,mountTimelineRefs:true,dotCenters:journey.stops.map((_,i)=>32+i*40)};
 const app=harness("VehicleTimeline","cityway-server-r",options);
 let tree=app.render(),bar=findNode(tree,node=>node.props?.role==="progressbar");
 assert.equal(bar.props["data-progress-mode"],"stops");assert.match(bar.props["aria-valuetext"],/Progression par arrêts/);
 assert.match(textContent(tree),/arrêts passés/);assert.doesNotMatch(bar.props["aria-valuetext"],/km|parcourus/);
 const before=bar.props["aria-valuenow"],fillBefore=findNode(tree,node=>node.props?.["data-journey-fill"]).props.style.height;
 assert.ok(before>0&&before<100);assert.ok(fillBefore>0);
 const live=app.pollers[0].run();
 app.requests.at(-1).resolve(Response.json({...timetable(),networkId:selected.networkId,vehicleId:selected.id,journeyId:selected.journeyId,stops:journey.stops.slice(-1),continuous:true}));
 await live;tree=app.render();
 assert.equal(findNode(tree,node=>node.props?.role==="progressbar").props["aria-valuenow"],before,"an ahead-of-GPS ETA cannot move stop progression");
 options.vehicle={...selected,stopId:selected.upcomingStopVisits[1].id,upcomingStopVisits:selected.upcomingStopVisits.slice(1)};
 tree=app.render();bar=findNode(tree,node=>node.props?.role==="progressbar");
 assert.ok(bar.props["aria-valuenow"]>before);assert.ok(findNode(tree,node=>node.props?.["data-journey-fill"]).props.style.height>fillBefore);
 assert.equal(journey.paths.length,0);assert.equal(app.requests.length,1,"gauge fallback adds no network request");
 app.unmount();
});

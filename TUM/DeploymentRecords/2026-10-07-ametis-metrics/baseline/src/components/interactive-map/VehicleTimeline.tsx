"use client";

import { useCallback, useEffect, useId, useLayoutEffect, useMemo, useRef, useState, type CSSProperties } from "react";
import { ArrowRight, BusFront, Check, Clock3, MapPin, Pause, RefreshCw, Route, TrafficCone, TriangleAlert, X } from "lucide-react";
import type { MapAlertsResponse } from "@/lib/mapAlertTypes";
import type { MapNetwork, MapVehicle, MapVehicleJourneyResponse, MapVehicleStopsResponse } from "@/lib/interactiveMap/types";
import { useVehicleJourney } from "@/hooks/useVehicleJourney";
import { useJourneyTraffic } from "@/hooks/useJourneyTraffic";
import type { JourneyLoader } from "@/lib/interactiveMap/journeyLoader";
import { createObservedTimelineSelector, mergeJourneyTimeline } from "@/lib/interactiveMap/journeyPresentation";
import { createJourneyDistanceSelector, formatJourneyDistance } from "@/lib/interactiveMap/journeyDistance";
import { journeyProgress } from "@/lib/interactiveMap/journeyProgress";
import { linePalette, sourceLabel, vehicleIdentity } from "@/lib/interactiveMap/presentation";
import { createLiveRetryDelay, createNetworkPoller } from "@/lib/interactiveMap/refresh";
import { readVehicleStopUpdates, retainVehicleStopSnapshot } from "@/lib/interactiveMap/liveUpdates";
import { stopTiming, timelineIsFresh, timelineTime, vehicleTimelineKey } from "@/lib/interactiveMap/timelinePresentation";
import { vehicleSymbol } from "./vehicleSymbols";
import { AnimatedDigits } from "./AnimatedDigits";
import styles from "./VehicleTimeline.module.css";

type Props = { vehicle: MapVehicle; network: MapNetwork; now: number; onClose: () => void; onJourneyChange?: (journey: MapVehicleJourneyResponse | null) => void; journeyLoader?: JourneyLoader; trafficEnabled?: boolean; trafficIncidents?: MapAlertsResponse | null };

/** Two corner waves, matching TUM's real-time indicator beside the arrival time. */
function RealtimeIcon() {
  return <svg className={styles.realtimeIcon} width="11" height="11" viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" aria-hidden="true" focusable="false">
    <path className={styles.outerWave} d="M2 2a12 12 0 0 1 12 12" />
    <path className={styles.innerWave} d="M2 7a7 7 0 0 1 7 7" />
  </svg>;
}

/** Paint the first confirmed position immediately; animate only subsequent updates. */
function useProgressMotion(ready: boolean) {
  const [motion, setMotion] = useState({ ready, animate: false });
  if (motion.ready !== ready) setMotion({ ready, animate: false });
  useEffect(() => {
    if (!ready) return;
    let frame = requestAnimationFrame(() => {
      frame = requestAnimationFrame(() => setMotion({ ready: true, animate: true }));
    });
    return () => cancelAnimationFrame(frame);
  }, [ready]);
  return ready && motion.ready === ready && motion.animate;
}

export function VehicleTimeline({ vehicle, network, now, onClose, onJourneyChange, journeyLoader, trafficEnabled = false, trafficIncidents = null }: Props) {
  const [data, setData] = useState<MapVehicleStopsResponse | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [failedLogo, setFailedLogo] = useState<string | null>(null);
  const [currentTime, setCurrentTime] = useState(now);
  const [closing, setClosing] = useState(false);
  const [axis, setAxis] = useState<{ start: number; end: number; bus: number | null } | null>(null);
  const { journey, refresh: refreshJourney } = useVehicleJourney(vehicle, journeyLoader);
  const pollerRef = useRef<ReturnType<typeof createNetworkPoller> | null>(null);
  const snapshotIdentityRef = useRef<string | null>(null);
  const closeRef = useRef<HTMLButtonElement>(null);
  const listRef = useRef<HTMLOListElement>(null);
  const nextRef = useRef<HTMLLIElement>(null);
  const manualScroll = useRef(false);
  const autoScrollAnchor = useRef("");
  const selectDistance = useMemo(() => createJourneyDistanceSelector(), []);
  const headingId = useId();
  const identity = vehicleTimelineKey(vehicle);
  // InteractivePlan keys this panel by the exact vehicle/course/service instance.
  const restoreObservedTimes = useMemo(() => createObservedTimelineSelector(), []);
  const gtfsVersion = vehicle.source === "gtfs-rt" ? journey?.sourceVersion : undefined;
  const gtfsRoute = vehicle.source === "gtfs-rt" ? vehicle.routeId : null;
  const latestRecordedAt = useRef(vehicle.recordedAt);
  useEffect(() => { latestRecordedAt.current = vehicle.recordedAt; }, [vehicle.recordedAt]);
  const commercialLine = vehicle.source === "cityway-server-r" ? vehicle.line : "";
  const palette = linePalette(vehicle.color);
  const fleetIdentity = vehicleIdentity(vehicle);
  const fresh = !error && timelineIsFresh(data, currentTime);
  const course = useMemo(() => mergeJourneyTimeline(journey, data, { source: vehicle.source, currentStopSequence: vehicle.currentStopSequence, stopId: vehicle.stopId, upcomingStopVisits: vehicle.upcomingStopVisits }), [journey, data, vehicle.source, vehicle.currentStopSequence, vehicle.stopId, vehicle.upcomingStopVisits]);
  // The map needs confirmed passages from the live course, not just its static
  // stop list. Ambiguous remaining calls cannot replace the complete itinerary.
  const mapJourney = useMemo(() => journey && course.fullJourney ? { ...journey, stops: course.stops } : journey, [journey, course]);
  const stops = useMemo(() => restoreObservedTimes(course.stops), [course, restoreObservedTimes]);
  const { nextIndex, fullJourney } = course;
  const distance = selectDistance({ vehicle, journey, stops, nextIndex, now: currentTime });
  const traffic = useJourneyTraffic({ enabled: trafficEnabled, journey, vehicle, stops, distance, incidents: trafficIncidents, now: currentTime });
  const remainingDistance = formatJourneyDistance(distance.metersToNext);
  const atStop = vehicle.stopStatus === "at-stop";
  const origin = stops[0];
  const terminal = stops.at(-1);
  const progress = journeyProgress({ vehicle, journey, stops, distance, now: currentTime });
  const busPosition = progress.timelinePosition;
  const busTop = axis?.bus ?? null;
  const trackHeight = axis ? Math.max(0, axis.end - axis.start) : 0;
  const fillHeight = axis && busTop !== null ? Math.max(0, Math.min(trackHeight, busTop - axis.start)) : 0;
  const traveled = fullJourney ? formatJourneyDistance(distance.traveledJourneyMeters) : null;
  const totalDistance = fullJourney ? formatJourneyDistance(distance.totalJourneyMeters) : null;
  const completion = progress.completion ?? 0;
  const stopProgressLabel = progress.mode === "stops" ? `${progress.atStop ? progress.confirmedStops : progress.passedStops} / ${progress.totalStops} arrêts ${progress.atStop ? "atteints" : "passés"}` : null;
  const overviewMotion = useProgressMotion(progress.completion !== null);
  const verticalMotion = useProgressMotion(busTop !== null);
  const nextKey = nextIndex < 0 ? "" : JSON.stringify([identity, stops[nextIndex].id, stops[nextIndex].sequence, nextIndex, fullJourney]);
  const logo = network.logoUrl && network.logoUrl !== failedLogo ? network.logoUrl : null;

  useLayoutEffect(() => {
    const list = listRef.current;
    if (!list?.querySelectorAll) return;
    const measure = () => {
      const dots = [...list.querySelectorAll<HTMLElement>("[data-timeline-dot]")];
      if (!dots.length) { setAxis(null); return; }
      const offset = list.scrollTop - list.getBoundingClientRect().top;
      const center = (dot: HTMLElement) => { const box = dot.getBoundingClientRect(); return box.top + box.height / 2 + offset; };
      const start = center(dots[0]), end = center(dots[dots.length - 1]);
      const before = busPosition === null ? null : dots[Math.floor(busPosition)];
      const after = busPosition === null ? null : dots[Math.ceil(busPosition)];
      const bus = before && after && busPosition !== null ? center(before) + (center(after) - center(before)) * (busPosition % 1) : null;
      setAxis(previous => previous?.start === start && previous.end === end && previous.bus === bus ? previous : { start, end, bus });
    };
    measure();
    const observer = typeof ResizeObserver === "undefined" ? null : new ResizeObserver(measure);
    observer?.observe(list);
    for (const row of list.querySelectorAll<HTMLElement>("li[aria-current], li[data-journey-stop]")) observer?.observe(row);
    return () => observer?.disconnect();
  }, [busPosition, stops]);

  const scrollToNext = useCallback((smooth: boolean) => {
    const list = listRef.current, next = nextRef.current;
    if (!list || !next) return;
    const nextTop = list.scrollTop + next.getBoundingClientRect().top - list.getBoundingClientRect().top;
    const top = Math.min(nextTop - 14, busTop === null ? Infinity : busTop - 35);
    list.scrollTo({ top: Math.max(0, top), behavior: smooth && !window.matchMedia("(prefers-reduced-motion: reduce)").matches ? "smooth" : "instant" });
  }, [busTop]);
  useLayoutEffect(() => {
    const anchor = `${nextKey}:${busTop === null ? "stops" : "bus"}`;
    if (nextKey && !manualScroll.current && autoScrollAnchor.current !== anchor) {
      autoScrollAnchor.current = anchor;
      scrollToNext(false);
    }
  }, [nextKey, busTop, scrollToNext]);
  useEffect(() => { onJourneyChange?.(mapJourney); }, [mapJourney, onJourneyChange]);
  const requestClose = () => {
    if (window.matchMedia("(prefers-reduced-motion: reduce)").matches) onClose();
    else setClosing(true);
  };

  useEffect(() => {
    closeRef.current?.focus({ preventScroll: true });
    const timer = setInterval(() => setCurrentTime(Date.now()), 10_000);
    return () => clearInterval(timer);
  }, []);

  useEffect(() => {
    let mounted = true;
    let hasSnapshot = snapshotIdentityRef.current === identity;
    const [networkId, vehicleId, journeyId, source, serviceDate, tripStartTime] = JSON.parse(identity) as [string, string, string | null, string, string | null, string | null];
    const cityway = source === "cityway-server-r";
    const retry = createLiveRetryDelay();
    const query = new URLSearchParams({ network: networkId, vehicle: vehicleId, source });
    if (journeyId) query.set("journey", journeyId);
    if (source === "gtfs-rt") {
      if (serviceDate) query.set("date", serviceDate);
      if (tripStartTime) query.set("start", tripStartTime);
      if (gtfsRoute) query.set("route", gtfsRoute);
      if (gtfsVersion) query.set("version", gtfsVersion);
    }
    if (cityway) {
      query.set("stream", "1"); query.set("follow", "1");
      if (commercialLine) query.set("line", commercialLine);
    }
    const poller = createNetworkPoller({ intervalMs: 15_000, concurrency: 1, run: async (_id, signal) => {
      if (!hasSnapshot) setLoading(true);
      try {
        if (source === "gtfs-rt" && latestRecordedAt.current) query.set("recorded", latestRecordedAt.current);
        const streamSignal = AbortSignal.any([signal, AbortSignal.timeout(65_000)]);
        const response = await fetch(`/api/plan-interactif/vehicle-stops?${query}`, {
          cache: "no-store", signal: streamSignal, headers: { Accept: cityway ? "application/x-ndjson" : "application/json" },
        });
        const final = await readVehicleStopUpdates(response, { networkId, vehicleId, journeyId, source, serviceDate, tripStartTime, sourceVersion: gtfsVersion }, streamSignal, (next) => {
          if (!mounted || signal.aborted) return;
          hasSnapshot = true;
          snapshotIdentityRef.current = identity;
          setData((previous) => retainVehicleStopSnapshot(previous, next));
          setLoading(false);
          setError(next.status === "unavailable" ? next.message || "Les prochains passages sont momentanément indisponibles. Nouvelle tentative automatique." : "");
          setCurrentTime(Date.now());
        });
        if (final.status === "unavailable") return cityway ? retry.failed() : { delayMs: 15_000 };
        if (cityway && final.status !== "empty" && final.continuous !== true) return retry.failed();
        return retry.success(cityway && final.continuous === true) ?? (cityway ? { delayMs: 15_000 } : undefined);
      } catch {
        if (mounted && !signal.aborted) {
          setError("Les prochains passages sont momentanément indisponibles. Nouvelle tentative automatique.");
          return cityway ? retry.failed() : { delayMs: 15_000 };
        }
      } finally { if (mounted && !signal.aborted) setLoading(false); }
    } });
    pollerRef.current = poller;
    const onVisibility = () => { poller.setPaused(document.hidden); if (!document.hidden) setCurrentTime(Date.now()); };
    onVisibility();
    poller.select([identity]);
    document.addEventListener("visibilitychange", onVisibility);
    return () => { mounted = false; poller.dispose(); pollerRef.current = null; document.removeEventListener("visibilitychange", onVisibility); };
  }, [identity, commercialLine, gtfsVersion, gtfsRoute]);

  return <section className={`${styles.panel} ${closing ? styles.closing : ""}`} aria-labelledby={headingId} style={{ "--line-color": palette.background, "--line-ink": palette.text, "--line-border": palette.border } as CSSProperties} onAnimationEnd={(event) => { if (closing && event.target === event.currentTarget) onClose(); }} onKeyDown={(event) => { if (event.key === "Escape") { event.stopPropagation(); requestClose(); } }}>
    <header className={styles.header}>
      <div className={styles.headerTop}>
        <div className={styles.networkIdentity}>
          <span className={styles.networkLogo} aria-hidden="true">{logo
            // Public network logos are small and already used by the map selector.
            // eslint-disable-next-line @next/next/no-img-element
            ? <img src={logo} alt="" width={28} height={28} onError={() => setFailedLogo(logo)} />
            : <span dangerouslySetInnerHTML={{ __html: vehicleSymbol(vehicle.vehicleType) }} />}</span>
          <span className={styles.network}>{network.name}<small className={styles.vehicleIdentity} data-vehicle-identity>
            {fleetIdentity.model && <span className={styles.vehicleModel}>{fleetIdentity.model}</span>}
            <span className={styles.vehicleReference}>{fleetIdentity.id ? `ID : ${fleetIdentity.id}` : "ID indisponible"}</span>
          </small></span>
        </div>
        <button ref={closeRef} className={styles.close} onClick={requestClose} aria-label="Fermer les prochains arrêts"><X size={18} /></button>
      </div>
      <div className={styles.journey}>
        <span className={styles.routeTile} data-long-code={vehicle.line.length > 3 || undefined} aria-label={`Ligne ${vehicle.line}`}><b>{vehicle.line}</b></span>
        <div className={styles.heading}>
          <span className={styles.direction}>Direction</span>
          <h2 id={headingId}>{vehicle.destination || terminal?.name || "Trajet en cours"}</h2>
          {terminal?.city && <span className={styles.destinationCity}>{terminal.city}</span>}
          {atStop && <span className={styles.stationary} data-vehicle-stop-status="at-stop"><Pause size={11} aria-hidden="true" />À l’arrêt</span>}
        </div>
      </div>
      {fullJourney && origin && terminal && <div className={styles.journeySummary}>
        <div className={styles.endpoints}><span title={origin.name}>{origin.name}</span><ArrowRight size={13} aria-hidden="true" /><span title={terminal.name}>{terminal.name}</span></div>
        <div className={styles.overviewProgress} role="progressbar" data-progress-mode={progress.mode} aria-label="Progression du trajet" aria-valuemin={0} aria-valuemax={100} aria-valuenow={progress.completion ?? undefined} aria-valuetext={stopProgressLabel ? `Progression par arrêts : ${stopProgressLabel}` : traveled && totalDistance ? `${traveled} parcourus sur ${totalDistance}` : "Position du véhicule en cours de réception"}><span data-animate={overviewMotion || undefined} style={{ width: `${completion}%` }} /></div>
        {stopProgressLabel ? <div className={styles.journeyMetrics}><span>Progression par arrêts</span><span>{stopProgressLabel}</span></div> : totalDistance && <div className={styles.journeyMetrics}><span>{traveled ? <><AnimatedDigits value={traveled} /> parcourus</> : "Parcours complet"}</span><span>{totalDistance} au total</span></div>}
      </div>}
      {remainingDistance && nextIndex >= 0 && <div className={styles.distanceSummary}><span><AnimatedDigits value={remainingDistance} /> <small>avant {stops[nextIndex].name}</small></span></div>}
      {traffic.enabled && traffic.impacts.length > 0 && <div className={styles.trafficNotice} data-closure={traffic.closed || undefined} role="status">
        <TriangleAlert size={17} aria-hidden="true" /><div><strong>{traffic.closed ? traffic.confirmed ? "Route fermée sur le parcours" : "Fermeture signalée sur le parcours" : traffic.confirmed ? "Circulation difficile · prévoir du retard" : "Perturbation signalée sur le parcours"}</strong>
          <p>{[...new Set(traffic.impacts.map(impact => impact.title))].slice(0, 3).join(" · ")}{traffic.delayMinutes ? ` · environ ${traffic.delayMinutes} min de ralentissement routier restant` : ""}</p>
          <small>{traffic.confirmed ? "Horaires du réseau prioritaires · Info trafic" : "Sens concerné non confirmé · retard possible"}</small>
        </div></div>}
      {traffic.enabled && !traffic.impacts.length && (traffic.loading || traffic.unavailable || traffic.limited) && <p className={styles.trafficStatus}><TrafficCone size={12} aria-hidden="true" />{traffic.loading ? "Analyse de la circulation…" : traffic.unavailable ? "Analyse de la circulation momentanément indisponible" : "Analyse partielle de la circulation sur ce parcours"}</p>}
    </header>
    <div className={styles.sectionHeading}><span><Route size={14} />{fullJourney ? "Toute la course" : "Arrêts transmis"}<small>{stops.length || ""}</small></span><button disabled={nextIndex < 0} onClick={() => { manualScroll.current = false; scrollToNext(true); }}>Prochain arrêt</button></div>
    {loading && !stops.length && !error ? <div className={styles.skeleton} role="status" aria-label="Chargement des prochains arrêts"><span /><span /><span /><p>Les horaires de cette course arrivent…</p></div>
      : !stops.length ? <div className={styles.empty} role="status"><MapPin size={26} /><strong>{data?.status === "empty" ? "Aucun arrêt transmis" : "Horaires indisponibles"}</strong><p>{error || journey?.message || data?.message || "Le réseau ne transmet pas encore les arrêts de ce véhicule."}</p><button disabled={loading} onClick={() => { pollerRef.current?.refresh(); refreshJourney(); }}><RefreshCw size={13} className={loading ? styles.spin : ""} />Réessayer</button></div>
      : <>
        {(error || data?.message || data && !fresh) && <p className={styles.notice} role="status"><Clock3 size={13} />{error || data?.message || "Derniers horaires reçus. Actualisation en cours…"}</p>}
        {!fullJourney && <p className={styles.partialNotice}>{journey?.message || (journey ? "Les arrêts transmis ne permettent pas de reconstituer toute la course." : "Chargement du parcours complet…")}{journey?.status === "unavailable" && <button onClick={refreshJourney}>Réessayer</button>}</p>}
        {journey?.geometrySource === "directions" && <p className={styles.partialNotice}>Trajet routier estimé</p>}
        {fullJourney && journey?.geometryPending && !journey.detailsPending && journey.geometrySource !== "directions" && <p className={styles.partialNotice}>Le tracé de cette course est en cours d’actualisation.<button onClick={refreshJourney}>Réessayer</button></p>}
        <ol ref={listRef} className={styles.timeline} aria-label="Tous les arrêts de cette course" onPointerDown={() => { manualScroll.current = true; }} onWheel={() => { manualScroll.current = true; }} onTouchStart={() => { manualScroll.current = true; }} onKeyDown={(event) => { if (["ArrowDown", "ArrowUp", "PageDown", "PageUp", "Home", "End"].includes(event.key)) manualScroll.current = true; }} tabIndex={0}>
          <li className={styles.track} role="presentation" aria-hidden="true" style={{ top: axis?.start ?? 0, height: trackHeight }}><span className={styles.trackFill} data-journey-fill data-animate={verticalMotion || undefined} style={{ height: fillHeight }} /></li>
          {busTop !== null && <li className={styles.timelineBus} data-journey-bus data-animate={verticalMotion || undefined} role="presentation" aria-hidden="true" style={{ transform: `translateY(${busTop}px)` }}><span><BusFront size={17} strokeWidth={2.2} /></span></li>}
          {stops.map((stop, index) => {
            const timing = stopTiming(stop, currentTime, fresh && !stop.passed);
            const next = index === nextIndex;
            const stoppedHere = atStop && !stop.passed && (vehicle.source === "gtfs-rt"
              ? vehicle.currentStopSequence != null && stop.sequence === vehicle.currentStopSequence && (!vehicle.stopId || vehicle.stopId === stop.id)
              : vehicle.source === "siri" ? !!vehicle.stopId && vehicle.stopId === stop.id && stops.filter(candidate => candidate.id === stop.id).length === 1
              : next && !!vehicle.stopId && vehicle.stopId === stop.id);
            return <li ref={next ? nextRef : undefined} data-journey-stop key={`${index}:${stop.sequence}:${stop.id}`} className={`${styles.stop} ${next ? styles.nextStop : ""} ${stop.passed ? styles.passed : ""} ${stop.cancelled ? styles.cancelled : ""}`} aria-current={next ? "step" : undefined}>
              <div className={styles.timeColumn}><span className={styles.timeValue} data-punctuality={timing.punctuality ?? undefined}><time dateTime={stop.timeKind === "realtime" || (stop.manualDelayMinutes ?? 0) > 0 ? stop.expectedAt ?? undefined : stop.scheduledAt ?? undefined} aria-label={timing.live ? `Horaire en temps réel : ${timing.time}${timing.delayLabel ? `, ${timing.delayLabel}` : ""}` : undefined}><AnimatedDigits value={timing.time} /></time>{timing.live && <RealtimeIcon />}</span>{timing.scheduledTime && <s aria-label={`Horaire prévu : ${timing.scheduledTime}`}>{timing.scheduledTime}</s>}</div>
              <span className={styles.rail} aria-hidden="true"><span className={styles.dot} data-timeline-dot data-reached={busPosition !== null && index <= busPosition ? "true" : undefined}>{stop.passed ? <Check size={8} strokeWidth={3} /> : index === stops.length - 1 ? <span /> : null}</span></span>
              <div className={styles.stopDetails}>{next && <span className={styles.nextLabel}>{stoppedHere ? "À l’arrêt" : "Prochain arrêt"}</span>}<strong>{stop.name}</strong>{stop.city && <small className={styles.stopCity}>{stop.city}</small>}<span>{stop.passed ? stop.timeKind === "realtime" ? "Desservi · dernière estimation" : "Déjà desservi" : stoppedHere ? "Véhicule à l’arrêt" : <AnimatedDigits value={timing.label} />}{timing.delayLabel && <small className={styles.punctuality} data-punctuality={timing.punctuality ?? undefined}><AnimatedDigits value={timing.delayLabel} /></small>}</span>
                {traffic.enabled && !stop.passed && !stop.cancelled && !(stop.timeKind === "realtime" && stop.expectedAt) && traffic.estimates[index] && <small className={styles.trafficEstimate} title="Estimation routière avec circulation actuelle, hors temps de montée et de descente. L’horaire officiel reste affiché."><TrafficCone size={11} aria-hidden="true" /><span>≈ <AnimatedDigits value={timelineTime(traffic.estimates[index])} /> · estimation trafic</span></small>}
                {index >= nextIndex && nextIndex >= 0 && distance.metersByStop[index] !== null && formatJourneyDistance(distance.metersByStop[index]) && <small className={styles.stopDistance}><AnimatedDigits value={formatJourneyDistance(distance.metersByStop[index])!} /></small>}
                {!!stop.connections?.length && <div className={styles.connections} aria-label={`Correspondances à ${stop.name}`}>{stop.connections.map((connection) => { const badge = linePalette(connection.color); return <span key={connection.id} className={styles.connectionBadge} style={{ backgroundColor: badge.background, color: badge.text }} title={`Correspondance ligne ${connection.shortName}`}>{connection.shortName}</span>; })}</div>}
              </div>
            </li>;
          })}
        </ol>
      </>}
    <footer className={styles.footer}><span><RefreshCw size={12} className={loading ? styles.spin : ""} />{vehicle.source === "cityway-server-r" ? "Actualisation en direct" : "Actualisation auto · 15 s"}</span><span title={sourceLabel[data?.source ?? vehicle.source]}>{data?.recordedAt ? `Reçu à ${timelineTime(data.recordedAt)}` : sourceLabel[vehicle.source]}</span></footer>
  </section>;
}

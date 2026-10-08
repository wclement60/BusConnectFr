// pg_cron: one invocation/minute; grouped provider IO and event-only DB writes.
// Apply 20260925120000_favorite_trip_alerts.sql before deploying this worker.
import { createGTFSNotificationResolver, GTFSNotificationError } from "../_shared/gtfsNotificationContext.ts";
import { externalFavoriteCandidates } from "../_shared/gtfsFavoriteCandidates.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { authorizeFavoriteAlertRequest } from "../_shared/favoriteTripAuthorization.ts";
import { dedupeTokensByUserDevice, fetchDeviceTokensForUsers, sendPushToDevice } from "../_shared/pushDelivery.ts";
import { evaluateFavorite, favoriteEventKey, type FavoriteCandidate, type LiveObservation, type StopPattern } from "../_shared/favoriteTripAlerts.ts";
import { fetchCitywayLineCatalog, citywayCatalogLineId, fetchCitywaySnapshot, fetchCitywaySchedule, resolveCitywayFavorites, citywayScheduleObservations, fetchProvider, parseAdminVehicles, providerEndpoints, type CitywayMapping } from "../_shared/favoriteTripSources.ts";

const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SB_SERVICE_KEY")!);
const proxy = Deno.env.get("PROXY_URL") ?? "https://api-peeb.onrender.com/api";

// Warm-instance caches avoid re-reading static configuration every cron minute.
// No live state in these caches; every tick still verifies provider timestamps.
type Entry<T> = { expires: number; value: T };
// deno-lint-ignore no-explicit-any
const configurations = new Map<string, Entry<any>>();
const patterns = new Map<string, Entry<StopPattern>>();
const citywayRouteLines = new Map<string, Entry<number[]>>();

async function bounded<T, R>(values: T[], operation: (value: T) => Promise<R>, size = 8): Promise<R[]> {
  const result: R[] = [];
  for (let i = 0; i < values.length; i += size) result.push(...await Promise.all(values.slice(i, i + size).map(operation)));
  return result;
}

async function candidates(now: string, managedNetworks: string[]): Promise<FavoriteCandidate[]> {
  const result: FavoriteCandidate[] = [];
  for (let offset = 0;; offset += 500) {
    const { data, error } = await supabase.rpc("favorite_trip_alert_candidates_legacy_v2", { p_excluded_networks: managedNetworks, p_now: now, p_offset: offset, p_limit: 500 });
    if (error) throw new Error(`Candidates: ${error.message}`);
    result.push(...(data ?? []));
    if ((data?.length ?? 0) < 500) return result;
  }
}

async function networkConfiguration(networkIds: string[]): Promise<void> {
  const missing = networkIds.filter((id) => (configurations.get(id)?.expires ?? 0) <= Date.now());
  for (let offset = 0; offset < missing.length; offset += 100) {
    const batch = missing.slice(offset, offset + 100);
    const { data, error } = await supabase.from("networks")
      .select("network_id,has_gtfs_rt_vp_api,has_siri_vm_api,vp_gtfs_rt_url,vp_siri_vm_url,vp_params,vp_requires_api_key,has_gtfs_rt_api,has_siri_api,gtfs_rt_url,gtfs_rt_params,siri_api_url,siri_api_params,requires_api_key,subnetworks")
      .in("network_id", batch);
    if (error) throw new Error(`Network configuration: ${error.message}`);
    for (const row of data ?? []) configurations.set(row.network_id, { value: row, expires: Date.now() + 300_000 });
    for (const id of batch) if (!configurations.has(id)) configurations.set(id, { value: {}, expires: Date.now() + 300_000 });
  }
}

async function tripPatterns(favorites: FavoriteCandidate[]): Promise<void> {
  const groups = new Map<string, Set<string>>();
  for (const favorite of favorites) {
    const key = JSON.stringify([favorite.network_id, favorite.trip_id]);
    if ((patterns.get(key)?.expires ?? 0) > Date.now()) continue;
    const trips = groups.get(favorite.network_id) ?? new Set<string>();
    trips.add(favorite.trip_id); groups.set(favorite.network_id, trips);
  }
  await bounded([...groups], async ([network, trips]) => {
    const ids = [...trips];
    for (let start = 0; start < ids.length; start += 80) {
      const batch = ids.slice(start, start + 80);
      const loaded = new Map(batch.map((id) => [id, [] as StopPattern]));
      // Stop patterns can exceed PostgREST's 1000-row cap, even for 80 trips.
      for (let offset = 0;; offset += 1000) {
        const { data, error } = await supabase.from("stop_times").select("trip_id,stop_id,stop_sequence")
          .eq("network_id", network).in("trip_id", batch).order("trip_id").order("stop_sequence").range(offset, offset + 999);
        if (error) throw new Error(`Stop pattern: ${error.message}`);
        for (const row of data ?? []) loaded.get(row.trip_id)?.push({ stopId: row.stop_id, sequence: Number(row.stop_sequence) });
        if ((data?.length ?? 0) < 1000) break;
      }
      for (const [id, value] of loaded) patterns.set(JSON.stringify([network, id]), { value, expires: Date.now() + 1_800_000 });
    }
  });
  // Bound memory on a long-running isolate with changing daily trip IDs.
  if (patterns.size > 5000) for (const [key, entry] of patterns) if (entry.expires <= Date.now()) patterns.delete(key);
}

async function citywayRouteLineIds(network:string,routes:string[]):Promise<Map<string,number[]>> {
  const missing=[...new Set(routes)].filter(route=>(citywayRouteLines.get(JSON.stringify([network,route]))?.expires??0)<=Date.now());
  for(let start=0;start<missing.length;start+=100) {
    const batch=missing.slice(start,start+100);
    const {data,error}=await supabase.from("cityway_route_map").select("network_id,route_id,cityway_line_id")
      .eq("network_id",network).in("route_id",batch);
    if(error){console.warn(`Cityway route mapping unavailable: ${error.message}`);continue;}
    for(const route of batch) {
      const ids=[...new Set<number>((data??[]).filter(row=>row.network_id===network&&row.route_id===route)
        .map(row=>Number(row.cityway_line_id)).filter(id=>Number.isSafeInteger(id)&&id>0))];
      citywayRouteLines.set(JSON.stringify([network,route]),{expires:Date.now()+300_000,value:ids});
    }
    while(citywayRouteLines.size>5000) citywayRouteLines.delete(citywayRouteLines.keys().next().value!);
  }
  return new Map(routes.map(route=>{
    const cached=citywayRouteLines.get(JSON.stringify([network,route]));
    return [route,cached&&cached.expires>Date.now()?cached.value:[]];
  }));
}

async function citywayObservations(network: string, favorites: FavoriteCandidate[]): Promise<LiveObservation[]> {
  const { data: agencies, error: agencyError } = await supabase.from("agency").select("cityway_base_url,network_type,network_code")
    .eq("network_id", network).limit(1);
  if (agencyError) throw new Error(`Cityway agency: ${agencyError.message}`);
  const base = agencies?.[0]?.cityway_base_url ?? "https://api.oisemob.cityway.fr";
  const dates = [...new Set(favorites.map((f) => f.service_date))];
  const ids = [...new Set(favorites.map((f) => f.trip_id))];
  const mappings: CitywayMapping[] = [];
  for (let start = 0; start < ids.length; start += 100) {
    const { data, error } = await supabase.from("cityway_vj_trip_map")
      .select("trip_id,route_id,service_date,v_journey_id,cityway_line_id")
      .eq("network_id", network).in("service_date", dates).in("trip_id", ids.slice(start,start+100));
    if (error) throw new Error(`Cityway daily mapping: ${error.message}`);
    for (const row of data ?? []) mappings.push({ tripId: row.trip_id, routeId: row.route_id, serviceDate: row.service_date,
      vJourneyId: Number(row.v_journey_id), lineId: Number(row.cityway_line_id) });
  }
  const datedLines=(favorite:FavoriteCandidate)=>mappings.filter(m=>m.tripId===favorite.trip_id&&m.routeId===favorite.route_id&&m.serviceDate===favorite.service_date);
  const lackingLine=favorites.filter(f=>!datedLines(f).some(m=>Number.isSafeInteger(m.lineId)&&m.lineId>0));
  const routeLines=await citywayRouteLineIds(network,lackingLine.map(f=>f.route_id));
  const needsCatalog=lackingLine.filter(f=>(routeLines.get(f.route_id)??[]).length===0);
  const networkCode=Number(agencies?.[0]?.network_code);
  let explicitCitywayBase=false;
  try {
    const configuredBase=new URL(agencies?.[0]?.cityway_base_url??"");
    explicitCitywayBase=configuredBase.protocol==="https:"&&configuredBase.hostname.endsWith(".cityway.fr");
  } catch { /* A numeric network code alone is not a Cityway namespace. */ }
  const canResolveCatalog=mappings.length>0||String(agencies?.[0]?.network_type??"").toLowerCase().includes("cityway")||
    explicitCitywayBase&&Number.isSafeInteger(networkCode)&&networkCode>0;
  const catalog=needsCatalog.length&&canResolveCatalog?await fetchCitywayLineCatalog(base,network,networkCode).catch(error=>{
    console.warn(`Cityway scoped catalog unavailable: ${error.message}`);return [];
  }):[];
  const groups=new Map<string,{lineId:number;day:string;favorites:FavoriteCandidate[];mappings:CitywayMapping[]}>();
  for (const favorite of favorites) {
    const dated=datedLines(favorite);
    let lines=[...new Set(dated.map(m=>m.lineId).filter(id=>Number.isSafeInteger(id)&&id>0))];
    if(!lines.length) lines=routeLines.get(favorite.route_id)??[];
    if(!lines.length) {
      const id=citywayCatalogLineId(catalog,favorite.route_short_name);
      if(id!==null) lines=[id];
    }
    if(lines.length!==1) continue; // conflicting explicit identities cannot be guessed from a name
    const key=JSON.stringify([lines[0],favorite.service_date]);
    const group=groups.get(key)??{lineId:lines[0],day:favorite.service_date,favorites:[],mappings:[]};
    group.favorites.push(favorite);group.mappings.push(...dated.map(m=>({...m,lineId:lines[0]})));groups.set(key,group);
  }
  if(!groups.size) return [];
  const stopIds = [...new Set(favorites.flatMap((f) => [f.departure_stop_id,f.arrival_stop_id].filter((id):id is string=>!!id)))];
  const stops = new Map<string, string>();
  for (let start = 0; start < stopIds.length; start += 100) {
    const { data, error } = await supabase.from("cityway_stop_map").select("stop_id,cityway_stop_id,cityway_logical_id")
      .eq("network_id", network).in("stop_id", stopIds.slice(start,start+100));
    // Exact names + both scheduled clocks can still prove the saved segment
    // when this optional mapping table is absent or temporarily unavailable.
    if (error) console.warn(`Cityway stop mapping unavailable: ${error.message}`);
    for (const row of data ?? []) {
      stops.set(String(row.cityway_stop_id), row.stop_id);
      if (row.cityway_logical_id != null) stops.set(String(row.cityway_logical_id), row.stop_id);
    }
  }
  const resolved=await bounded([...groups.values()],async group=>{
    const fetchedAt=Date.now()/1000;
    const directions=[...new Set(group.favorites.flatMap(f=>f.direction_id==null?[0,1]:[f.direction_id]))];
    const results=await Promise.allSettled(directions.map(direction=>fetchCitywaySchedule(base,group.lineId,direction,group.day)));
    const available=new Set(directions.filter((_,index)=>results[index].status==="fulfilled"));
    const calls=results.flatMap(result=>result.status==="fulfilled"?result.value:[]);
    for (const result of results) if (result.status==="rejected") console.warn(`Cityway schedule unavailable: ${result.reason}`);
    // A missing opposite direction must not disable other lines/dates/senses.
    // Unknown-direction favorites still require all requested directions.
    const eligible=group.favorites.filter(f=>f.direction_id==null?available.size===directions.length:available.has(f.direction_id));
    const validated=resolveCitywayFavorites(eligible,group.mappings,calls,stops,group.lineId);
    return {validated,forecasts:citywayScheduleObservations(validated,fetchedAt)};
  },4);
  const validated=resolved.flatMap(r=>r.validated);
  const forecasts=resolved.flatMap(r=>r.forecasts);
  // A missing SDH snapshot must not discard explicit REST forecasts.
  const positions=validated.length?await fetchCitywaySnapshot(base,validated,stops).catch(error=>{
    console.warn(`Cityway live snapshot unavailable: ${error.message}`);return [];
  }):[];
  return [...forecasts,...positions];
}

type Event = Record<string, unknown> & {
  user_id: string; event_key: string; kind: string; title: string; body: string;
  network_id: string; route_id: string; trip_id: string; departure_stop_id: string; service_date: string; source: string;
  expires_at: number;
};
type ClaimedEvent = Event & { notification_id: string; lease_token: string; badge: number };

export async function deliver(events: Event[], deadline = Date.now()+100_000): Promise<{ claimed: number; sent: number }> {
  let claimed = 0;
  let sent = 0;
  for (let offset = 0; offset < events.length; offset += 24) {
    if (Date.now()+25_000>deadline) break; // untouched events can be evaluated next minute
    const pending = events.slice(offset,offset+24).filter((event) => event.expires_at>Date.now()/1000);
    if (!pending.length) continue;
    const { data, error } = await supabase.rpc("claim_favorite_trip_alerts_v1", { p_events: pending });
    if (error) throw new Error(`Claim: ${error.message}`);
    const batch = (data ?? []) as ClaimedEvent[];
    if (!batch.length) continue;
    claimed += batch.length;
    const users = [...new Set(batch.map((event) => event.user_id))];
    const badges = new Map(users.map((user) => [user,Math.max(...batch.filter((event) => event.user_id===user).map((event) => event.badge))]));
    const tokensByUser = dedupeTokensByUserDevice(await fetchDeviceTokensForUsers(supabase, users));
    const results = await bounded(batch, async (event) => {
      const tokens = tokensByUser.get(event.user_id) ?? [];
      const pushData: Record<string, string> = {
        type: event.kind, network_id: event.network_id, route_id: event.route_id, trip_id: event.trip_id,
        stop_id: event.departure_stop_id, service_date: event.service_date, source: event.source,
        notification_id: event.notification_id, event_key: event.event_key,
        expires_at: String(event.expires_at),
      };
      if (event.eta_minutes != null) pushData.eta_minutes = String(event.eta_minutes);
      if (event.stops_remaining != null) pushData.stops_remaining = String(event.stops_remaining);
      const outcomes = await Promise.allSettled(tokens.map((target) =>
        sendPushToDevice(target.token, target.platform, event.title, event.body, pushData, supabase, badges.get(event.user_id) ?? event.badge)));
      const successes = outcomes.filter((result) => result.status === "fulfilled" && result.value).length;
      sent += successes;
      return { user_id: event.user_id, event_key: event.event_key, lease_token: event.lease_token, delivered: !tokens.length || successes > 0 };
    }, 12);
    const { error: finishError } = await supabase.rpc("finish_favorite_trip_alerts_v1", { p_results: results });
    if (finishError) throw new Error(`Delivery acknowledgement: ${finishError.message}`);
  }
  return { claimed, sent };
}

Deno.serve(async (request) => {
  const rejection = authorizeFavoriteAlertRequest(request, Deno.env.get("TRIP_ALERT_CRON_SECRET"));
  if (rejection) return rejection;
  const errors: string[] = [];
  try {
    const now = new Date();
    const resolver = createGTFSNotificationResolver();
    const { managedNetworkIds } = await resolver.registry();
    const managed = new Set(managedNetworkIds);
    const [legacy, external] = await Promise.all([
      candidates(now.toISOString(), managedNetworkIds), externalFavoriteCandidates(supabase, resolver, now),
    ]);
    const favorites = [...legacy, ...external.favorites];
    for (const [key, value] of external.patterns) patterns.set(key, { value, expires: Date.now() + 60_000 });
    if (!favorites.length) return Response.json({ checked: 0, claimed: 0, sent: 0, provider_fetches: 0 });
    const byNetwork = new Map<string, FavoriteCandidate[]>();
    for (const favorite of favorites) {
      const group = byNetwork.get(favorite.network_id) ?? [];
      group.push(favorite); byNetwork.set(favorite.network_id, group);
    }
    await networkConfiguration([...byNetwork.keys()]);
    const providerRequests = new Map<string, Promise<LiveObservation[]>>();
    const observations = new Map<string, LiveObservation[]>();
    await bounded([...byNetwork], async ([network, group]) => {
      const requests = providerEndpoints(configurations.get(network)?.value ?? {}, proxy).map((endpoint) => {
        if (!providerRequests.has(endpoint.url)) providerRequests.set(endpoint.url, fetchProvider(endpoint).catch((error) => {
          errors.push(`${network}: ${error instanceof Error ? error.message : String(error)}`); return [];
        }));
        return providerRequests.get(endpoint.url)!;
      });
      // Admin GPS is merged even when an operator feed already has other buses.
      requests.push((async () => {
        const routes = [...new Set(group.map((favorite) => favorite.route_id))];
        const rows: LiveObservation[] = [];
        for (let start = 0; start < routes.length; start += 100) for (let offset=0;;offset+=1000) {
          const { data, error } = await supabase.from("admin_trip_live_gps")
            .select("trip_id,route_id,direction_id,cityway_trip_id,service_date,latitude,longitude,is_active,updated_at")
            .eq("network_id", network).eq("is_active", true)
            .gte("updated_at", new Date(now.getTime()-25_000).toISOString())
            .in("service_date", [...new Set(group.map((favorite) => favorite.service_date))])
            .in("route_id", routes.slice(start,start+100)).order("trip_id").range(offset,offset+999);
          if (error) throw new Error(`Admin vehicles: ${error.message}`);
          for (const row of data ?? []) {
            const matches = group.filter((favorite) => favorite.service_date === row.service_date && favorite.route_id === row.route_id &&
              (favorite.trip_id === row.trip_id || (favorite.cityway_vjourney_id != null &&
                (String(favorite.cityway_vjourney_id) === String(row.cityway_trip_id) || String(favorite.cityway_vjourney_id) === row.trip_id))));
            for (const tripId of new Set(matches.map((favorite) => favorite.trip_id))) rows.push(...parseAdminVehicles([{...row,trip_id:tripId}]));
          }
          if ((data?.length ?? 0)<1000) break;
        }
        return rows;
      })().catch((error) => { errors.push(`${network}: ${error.message}`); return []; }));
      if (!managed.has(network)) requests.push(citywayObservations(network, group).catch((error) => { errors.push(`${network}: ${error.message}`); return []; }));
      observations.set(network, (await Promise.all(requests)).flat());
    });
    // Only fetch static patterns when a provider actually supplies stop progress.
    const needingPatterns = favorites.filter((favorite) => (observations.get(favorite.network_id) ?? [])
      .some((o) => o.stopId != null || o.stopSequence != null));
    await tripPatterns(needingPatterns.filter(favorite => !managed.has(favorite.network_id)));
    const events: Event[] = [];
    for (const favorite of favorites) {
      const evaluatedAt=Date.now()/1000;
      const evaluated = evaluateFavorite(favorite, observations.get(favorite.network_id) ?? [],
        patterns.get(JSON.stringify([favorite.network_id,favorite.trip_id]))?.value ?? [], evaluatedAt);
      for (const alert of evaluated) {
        const line = favorite.route_short_name ?? favorite.route_id;
        const stop = favorite.departure_stop_name ?? favorite.departure_stop_id;
        const approaching = alert.kind === "bus_approaching";
        const detail = alert.minutes !== null ? `dans environ ${alert.minutes} min` : `dans ${alert.stops} arrêt${alert.stops === 1 ? "" : "s"}`;
        events.push({
          user_id: favorite.user_id, event_key: await favoriteEventKey(favorite,alert.kind), kind: alert.kind,
          title: approaching ? "Votre bus arrive bientôt" : "Le suivi de votre bus est disponible",
          body: approaching ? `Ligne ${line} · Votre bus arrive ${detail} à « ${stop} ».`
            : `Ligne ${line} · Une position récente est disponible pour votre trajet depuis « ${stop} ».`,
          network_id: favorite.network_id, route_id: favorite.route_id, trip_id: favorite.trip_id,
          departure_stop_id: favorite.departure_stop_id, service_date: favorite.service_date,
          source: alert.source, eta_minutes: alert.minutes, stops_remaining: alert.stops,
          expires_at: Math.floor(evaluatedAt)+120,
        });
      }
    }
    const result = await deliver(events,now.getTime()+110_000);
    if (errors.length) console.warn("Favorite tracking source failures", errors);
    return Response.json({ checked: favorites.length, networks: byNetwork.size, provider_fetches: providerRequests.size, ...result, source_errors: errors });
  } catch (error) {
    console.error("Favorite tracking failed", error);
    return Response.json({ error: error instanceof Error ? error.message : String(error) }, { status: error instanceof GTFSNotificationError ? error.status === 400 ? 400 : 503 : 500 });
  }
});

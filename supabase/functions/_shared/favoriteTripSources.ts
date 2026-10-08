import GtfsRealtimeBindings from "https://esm.sh/gtfs-realtime-bindings@1.1.1";
import { unzipSync } from "https://esm.sh/fflate@0.8.2";
import { epochSeconds, type LiveObservation, type FavoriteCandidate } from "./favoriteTripAlerts.ts";

// All provider IO is bounded and shared by endpoint/network, never by account.
const HTTP_TIMEOUT_MS = 8_000;
const number = (value: unknown): number | null => value == null || value === "" || !Number.isFinite(Number(value)) ? null : Number(value);
const coordinates = (latitude: unknown, longitude: unknown): boolean => {
  const lat=number(latitude),lon=number(longitude);
  return lat!==null && lon!==null && lat>=-90 && lat<=90 && lon>=-180 && lon<=180;
};
// protobufjs puts absent scalar defaults on the prototype. They are NOT data.
const own = (object: Record<string, unknown> | null | undefined, ...keys: string[]): unknown => {
  for (const key of keys) if (object && Object.hasOwn(object,key)) return object[key];
  return undefined;
};

// deno-lint-ignore no-explicit-any
export function parseGTFS(feed: any): LiveObservation[] {
  const observations: LiveObservation[] = [];
  for (const entity of feed.entity ?? feed.Entity ?? []) {
    const vehicle = entity.vehicle;
    const update = entity.tripUpdate ?? entity.trip_update;
    for (const [item, present] of [[vehicle, true], [update, false]] as const) {
      if (!item) continue;
      const trip = item.trip ?? {};
      const tripId = own(trip,"tripId","trip_id");
      if (!tripId) continue;
      const day = own(trip,"startDate","start_date");
      const date = typeof day === "string" && /^\d{8}$/.test(day) ? `${day.slice(0,4)}-${day.slice(4,6)}-${day.slice(6,8)}` : null;
      const relation = own(trip,"scheduleRelationship","schedule_relationship");
      observations.push({
        source: "gtfs", tripId: String(tripId), routeId: String(own(trip,"routeId","route_id") ?? "") || null,
        directionId: number(own(trip,"directionId","direction_id")), serviceDate: date,
        timestamp: epochSeconds(own(item,"timestamp") ?? (!present ? own(feed.header,"timestamp") : null)),
        vehiclePresent: present && coordinates(own(item.position,"latitude"),own(item.position,"longitude")),
        stopId: String(own(item,"stopId","stop_id") ?? "") || null, stopSequence: number(own(item,"currentStopSequence","current_stop_sequence")),
        currentStatus: own(item,"currentStatus","current_status") != null ? String(own(item,"currentStatus","current_status")) : null,
        cancelled: relation === 3 || relation === 7 || relation === "CANCELED" || relation === "DELETED",
        // Only an actual stop-time update can supply an ETA. A schedule alone cannot.
        calls: (item.stopTimeUpdate ?? item.stop_time_update ?? []).map((call: Record<string, any>) => {
          const event = call.departure ?? call.arrival ?? {};
          const relation = own(call,"scheduleRelationship","schedule_relationship");
          return { stopId: String(own(call,"stopId","stop_id") ?? ""), stopSequence: number(own(call,"stopSequence","stop_sequence")),
            expected: epochSeconds(own(event,"time")), delay: number(own(event,"delay")), cancelled: relation === 1 || relation === "SKIPPED" };
        }),
      });
    }
  }
  return observations;
}

function tag(xml: string, name: string): string | null {
  const value = new RegExp(`<(?:[\\w.-]+:)?${name}\\b[^>]*>([^<]*)<\\/(?:[\\w.-]+:)?${name}>`, "i").exec(xml)?.[1];
  return value?.trim().replace(/&amp;/g, "&").replace(/&lt;/g, "<").replace(/&gt;/g, ">") ?? null;
}

function blocks(xml: string, name: string): string[] {
  const regex = new RegExp(`<(?:[\\w.-]+:)?${name}\\b[^>]*>([\\s\\S]*?)<\\/(?:[\\w.-]+:)?${name}>`, "gi");
  return [...xml.matchAll(regex)].map((match) => match[1]);
}

export function parseSIRI(xml: string): LiveObservation[] {
  const output: LiveObservation[] = [];
  for (const [kind, vehiclePresent] of [["VehicleActivity", true], ["EstimatedVehicleJourney", false], ["MonitoredStopVisit", false]] as const) {
    const frames = kind === "EstimatedVehicleJourney" ? blocks(xml,"EstimatedJourneyVersionFrame") : [];
    const scopes = frames.length ? frames : [xml];
    for (const scope of scopes) for (const block of blocks(scope, kind)) {
      const tripId = tag(block, "DatedVehicleJourneyRef") ?? tag(block, "VehicleJourneyRef");
      if (!tripId) continue;
      const callBlocks = [...blocks(block, "EstimatedCall"), ...blocks(block, "MonitoredCall"), ...blocks(block, "OnwardCall")];
      output.push({
        source: "siri", tripId, routeId: tag(block, "LineRef"),
        // SIRI DirectionRef is often a free-form operator label, not GTFS 0/1.
        timestamp: epochSeconds(tag(block, "RecordedAtTime") ?? (!vehiclePresent
          ? tag(scope.split(/<(?:[\w.-]+:)?EstimatedVehicleJourney\b/)[0],"RecordedAtTime") ?? tag(xml, "ResponseTimestamp") : null)),
        vehiclePresent: vehiclePresent && coordinates(tag(block, "Latitude"),tag(block, "Longitude")),
        cancelled: tag(block.split(/<(?:[\w.-]+:)?(?:EstimatedCalls|RecordedCalls|OnwardCalls|MonitoredCall|EstimatedCall|OnwardCall)\b/)[0], "Cancellation") === "true",
        calls: callBlocks.map((call) => ({
          stopId: tag(call, "StopPointRef") ?? "", expected: epochSeconds(tag(call, "ExpectedDepartureTime") ?? tag(call, "ExpectedArrivalTime")),
          cancelled: tag(call, "Cancellation") === "true" || tag(call, "DepartureStatus") === "cancelled",
        })),
      });
    }
  }
  return output;
}

// deno-lint-ignore no-explicit-any
export function parseAdminVehicles(rows: any[]): LiveObservation[] {
  return rows.filter((row) => row.trip_id && row.is_active === true).map((row) => ({
    source: "admin", tripId: String(row.trip_id), routeId: row.route_id,
    directionId: number(row.direction_id), timestamp: epochSeconds(row.updated_at), serviceDate: row.service_date,
    vehiclePresent: coordinates(row.latitude ?? row.lat,row.longitude ?? row.lon),
    stopId: row.stop_id, stopSequence: number(row.stop_sequence), currentStatus: row.current_status,
  }));
}

type ProviderEndpoint = { url: string; type: "gtfs" | "siri" };
// deno-lint-ignore no-explicit-any
export function providerEndpoints(config: any, proxyBase: string): ProviderEndpoint[] {
  const endpoints: ProviderEndpoint[] = [];
  const add = (url: unknown, params: Record<string, unknown> | null, type: "gtfs" | "siri", proxy: boolean, vehicle: boolean) => {
    if (typeof url !== "string" || !url.trim()) return;
    let target: URL;
    try { target = new URL(url); } catch { return; }
    if (target.protocol !== "https:") return;
    for (const [key, value] of Object.entries(params ?? {})) if (value != null) target.searchParams.set(key, String(value));
    let result = target.toString();
    if (proxy) {
      const path = type === "gtfs" ? (vehicle ? "/gtfs-rt/vehicle-positions" : "/gtfs-rt/trip-updates")
        : (vehicle ? "/siri/vehicle-monitoring" : "/siri/stop-monitoring");
      result = `${proxyBase}${path}?url=${encodeURIComponent(result)}`;
    }
    endpoints.push({ url: result, type });
  };
  if (config.has_gtfs_rt_vp_api) add(config.vp_gtfs_rt_url, config.vp_params, "gtfs", config.vp_requires_api_key === true, true);
  if (config.has_siri_vm_api) add(config.vp_siri_vm_url, config.vp_params, "siri", config.vp_requires_api_key === true, true);
  if (config.has_gtfs_rt_api) add(config.gtfs_rt_url, config.gtfs_rt_params, "gtfs", config.requires_api_key === true, false);
  if (config.has_siri_api) add(config.siri_api_url, config.siri_api_params, "siri", config.requires_api_key === true, false);
  for (const subnet of config.subnetworks ?? []) {
    for (const [entry, vehicle] of [[subnet.vehiclePosition, true], [subnet.realtime, false]] as const) {
      if (!entry?.url) continue;
      const type = String(entry.type ?? "").toLowerCase();
      if (type.includes("gtfs")) add(entry.url, entry.params, "gtfs", entry.requiresApiKey === true, vehicle);
      else if (type.includes("siri")) add(entry.url, entry.params, "siri", entry.requiresApiKey === true, vehicle);
    }
  }
  return [...new Map(endpoints.map((entry) => [entry.url, entry])).values()];
}

export async function fetchProvider(endpoint: ProviderEndpoint): Promise<LiveObservation[]> {
  const response = await fetch(endpoint.url, { signal: AbortSignal.timeout(HTTP_TIMEOUT_MS), headers: { accept: "application/json, application/xml, application/x-protobuf" } });
  if (!response.ok) throw new Error(`Realtime HTTP ${response.status}`);
  let bytes = new Uint8Array(await response.arrayBuffer());
  if (endpoint.type === "siri") {
    if (bytes[0] === 0x50 && bytes[1] === 0x4b) {
      let extractedBytes=0;
      const entries = unzipSync(bytes,{filter:(file) => {
        if (!file.name.toLowerCase().endsWith(".xml") || file.originalSize>20*1024*1024) return false;
        extractedBytes+=file.originalSize;
        return extractedBytes<=30*1024*1024;
      }});
      const xmlFiles = Object.entries(entries).filter(([name]) => name.toLowerCase().endsWith(".xml"));
      return xmlFiles.flatMap(([, data]) => parseSIRI(decodeXML(data)));
    }
    return parseSIRI(decodeXML(bytes));
  }
  const text = new TextDecoder().decode(bytes);
  if (text.trimStart().startsWith("{")) return parseGTFS(JSON.parse(text));
  return parseGTFS(GtfsRealtimeBindings.transit_realtime.FeedMessage.decode(bytes));
}

function decodeXML(bytes: Uint8Array): string {
  const prefix = new TextDecoder().decode(bytes.slice(0,200));
  const latin = /encoding\s*=\s*["'](?:iso-8859-1|windows-1252)["']/i.test(prefix);
  return new TextDecoder(latin ? "iso-8859-1" : "utf-8").decode(bytes);
}

export type CitywayCatalogLine = { id: number; number: string; code: string };
// Warm-instance reference data only. Provider forecasts keep separate stamps.
const citywayCatalogCache=new Map<string,{expires:number;value:Record<string,unknown>[]}>();
const citywayCatalogInFlight=new Map<string,Promise<Record<string,unknown>[]>>();
const operatorAliases:Record<string,string>={CAP:"LIBBUS",PAS:"PASSTHELLE",TOC:"COROLIS_URB",TUSSENLIS:"TUS",
  AIREMOB:"CCAC",SABLONSBUS:"SABLONS",MOBI:"CYPRE","01-COROBVS":"COROLIS_INT",COROBVS:"COROLIS_INT"};

async function citywayCatalogRows(base:string,path:string,query?:[string,string]):Promise<Record<string,unknown>[]> {
  const url=new URL(`${base.replace(/\/+$/,"")}${path}`);
  if (url.protocol!=="https:"||!url.hostname.endsWith(".cityway.fr")) return [];
  if(query) url.searchParams.set(...query);
  const key=url.toString(),cached=citywayCatalogCache.get(key);
  if(cached&&cached.expires>Date.now()) return cached.value;
  const pending=citywayCatalogInFlight.get(key);if(pending) return await pending;
  const task=(async()=>{
    const response=await fetch(url,{headers:{Accept:"application/json"},signal:AbortSignal.timeout(HTTP_TIMEOUT_MS)});
    if(!response.ok) throw new Error(`Cityway catalog HTTP ${response.status}`);
    const object=await response.json();
    if(!Array.isArray(object?.Data)) throw new Error("Invalid Cityway catalog");
    const rows=object.Data.filter((v:unknown)=>v!==null&&typeof v==="object") as Record<string,unknown>[];
    citywayCatalogCache.set(key,{expires:Date.now()+300_000,value:rows});
    while(citywayCatalogCache.size>256) citywayCatalogCache.delete(citywayCatalogCache.keys().next().value!);
    return rows;
  })();
  citywayCatalogInFlight.set(key,task);
  try{return await task;}finally{citywayCatalogInFlight.delete(key);}
}

/** Official catalog scoped to an exact operator code and/or configured
 * Cityway network ID. Never fetch an unscoped global line-number catalog.
 */
export async function fetchCitywayLineCatalog(base:string,network:string,networkCode?:number|null):Promise<CitywayCatalogLine[]> {
  const code=network.trim().toUpperCase(),alias=operatorAliases[code];
  let operators:Record<string,unknown>[]=[];
  try{operators=await citywayCatalogRows(base,"/api/transport/v3/operator/GetOperators/json");}
  catch(error){if(!Number.isSafeInteger(networkCode)||Number(networkCode)<=0) throw error;}
  const exact=operators.filter(row=>String(row.Code??"").trim().toUpperCase()===code);
  const matches=exact.length?exact:operators.filter(row=>alias&&String(row.Code??"").trim().toUpperCase()===alias);
  const ids=[...new Set(matches.map(row=>number(row.Id)).filter((id):id is number=>id!==null&&Number.isSafeInteger(id)&&id>0))];
  const queries:[string,string][]=[];
  if(ids.length===1) queries.push(["OperatorIds",String(ids[0])]);
  if(Number.isSafeInteger(networkCode)&&Number(networkCode)>0) queries.push(["NetworkIds",String(networkCode)]);
  if(!queries.length) return [];
  const responses=await Promise.all(queries.map(async query=>({query,rows:await citywayCatalogRows(base,"/api/transport/v3/line/GetLines/json",query)})));
  const lines=new Map<number,CitywayCatalogLine>(),ambiguous=new Set<number>();
  for(const {rows} of responses) for(const row of rows) {
    const id=number(row.Id);
    if(id===null||!Number.isSafeInteger(id)||id<=0||row.IsPublished===false||row.IsDeleted===true||row.IsCancelled===true) continue;
    if(Number.isSafeInteger(networkCode)&&Number(networkCode)>0&&row.NetworkId!=null&&number(row.NetworkId)!==networkCode) continue;
    const value={id,number:String(row.Number??"").trim().toUpperCase(),code:String(row.Code??"").trim().toUpperCase()};
    const previous=lines.get(id);
    if(previous&&(previous.number!==value.number||previous.code!==value.code)) ambiguous.add(id);
    lines.set(id,value);
  }
  return [...lines.values()].filter(line=>!ambiguous.has(line.id));
}

export function citywayCatalogLineId(lines:CitywayCatalogLine[],shortName:string|null|undefined):number|null {
  const name=(shortName??"").trim().toUpperCase();if(!name) return null;
  const matches=[...new Set(lines.filter(line=>line.number===name||line.code===name).map(line=>line.id))];
  return matches.length===1?matches[0]:null;
}

export type CitywayScheduleCall = {
  journeyId: number; directionId: number; order: number; stopId: number; logicalId: number | null;
  code: string; name: string; aimed: number; expected: number | null; cancelled: boolean;
};
export type CitywayBinding = { stopId: string; arrivalStopId: string | null; sequence: number | null; departureOrder: number; arrivalOrder: number | null };
export type CitywayMapping = {
  tripId: string; routeId: string; serviceDate: string; vJourneyId: number; lineId: number;
  schedule?: CitywayScheduleCall[]; bindings?: CitywayBinding[];
};

/** Cityway sometimes supplies .NET epochs or Paris civil times without offset.
 * Respect explicit offsets literally; ambiguous DST folds are not guessed.
 */
export function citywayEpoch(raw: unknown): number | null {
  if (typeof raw !== "string") return epochSeconds(raw);
  const dotnet = /^\/Date\((\d+)(?:[+-]\d{4})?\)\/$/.exec(raw);
  if (dotnet) return Number(dotnet[1]) / 1000;
  const civil = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.\d+)?$/.exec(raw);
  if (!civil) return epochSeconds(raw);
  const [year,month,day,hour,minute,second] = civil.slice(1).map(Number);
  const nominal = Date.UTC(year,month-1,day,hour,minute,second) / 1000;
  const formatter = new Intl.DateTimeFormat("sv-SE", { timeZone: "Europe/Paris", year:"numeric",month:"2-digit",day:"2-digit",hour:"2-digit",minute:"2-digit",second:"2-digit",hourCycle:"h23" });
  const candidates = [nominal-3600,nominal-7200].filter((epoch) =>
    formatter.format(new Date(epoch*1000)).replace(" ","T") === raw.slice(0,19));
  return candidates.length === 1 ? candidates[0] : null;
}
const citywayName = (raw: string) => raw.normalize("NFD").replace(/[\u0300-\u036f]/g, "").trim().replace(/\s+/g," ").toLowerCase();

export function citywayServiceClock(day: string, raw: string | null | undefined): number | null {
  const clock = /^(\d{1,2}):([0-5]\d)(?::([0-5]\d))?$/.exec(raw ?? "");
  if (!clock || Number(clock[1])>71) return null;
  const hour=Number(clock[1]);
  const date=new Date(`${day}T12:00:00Z`); date.setUTCDate(date.getUTCDate()+Math.floor(hour/24));
  return citywayEpoch(`${date.toISOString().slice(0,10)}T${String(hour%24).padStart(2,"0")}:${clock[2]}:${clock[3]??"00"}`);
}

// The complete dated line grid proves course identity and ordering. Its
// realDateTime fields are forecasts; neither dateTime nor GPS imply an ETA.
// deno-lint-ignore no-explicit-any
export function parseCitywaySchedule(payload: any, directionId: number, serviceDate: string): CitywayScheduleCall[] {
  if (!Array.isArray(payload?.stopHours)) throw new Error("Invalid Cityway schedule");
  const first=citywayServiceClock(serviceDate,"00:00:00")!,last=citywayServiceClock(serviceDate,"71:59:59")!;
  const calls=new Map<string,CitywayScheduleCall>();
  for (const [index,row] of payload.stopHours.entries()) for (const hour of row.hours??[]) {
    const stopId=number(row.stop?.id)??number(row.stop?.logicalId);
    const journeyId=number(hour.destination?.vehicleJourneyId);
    const aimed=citywayEpoch(hour.dateTime),expected=citywayEpoch(hour.realDateTime??hour.realDatetime);
    const order=number(row.order)??index+1;
    if (stopId==null || stopId<=0 || journeyId==null || journeyId<=0 || aimed==null || aimed<first || aimed>last) continue;
    const call:CitywayScheduleCall={journeyId,directionId,order,stopId,logicalId:number(row.stop?.logicalId),
      code:String(row.stop?.code??""),name:String(row.stop?.name??""),aimed,
      expected:expected!==null && Math.abs(expected-aimed)<=7200?expected:null,
      cancelled:[hour.isCanceled,hour.isCancelled,hour.cancelled,hour.canceled].some(v=>v===true||v===1||v==="true")};
    const key=`${journeyId}|${order}`,previous=calls.get(key);
    if (previous && JSON.stringify(previous)!==JSON.stringify(call)) throw new Error("Ambiguous Cityway schedule passage");
    calls.set(key,call);
  }
  return [...calls.values()].sort((a,b)=>a.journeyId-b.journeyId||a.order-b.order);
}

function citywayFavoritePassage(calls: CitywayScheduleCall[], id: string, name: string, aimed: number | null,
  stops: Map<string,string>, requireClock=true): CitywayScheduleCall | null {
  if (requireClock&&aimed===null) return null;
  const known=[...stops].filter(([,canonical])=>canonical===id).map(([raw])=>raw);
  const matches=calls.filter(call=>(aimed===null||call.aimed===aimed) && (call.code===id ||
    (known.length ? known.includes(String(call.stopId)) || (call.logicalId!==null && known.includes(String(call.logicalId)))
      : citywayName(name)!=="" && citywayName(call.name)===citywayName(name))));
  return matches.length===1?matches[0]:null;
}

/** Validate saved/daily aliases against the actual pair of published passages.
 * One line/date fetch serves all accounts; ambiguous replacement is suppressed.
 */
export function resolveCitywayFavorites(favorites: FavoriteCandidate[], mappings: CitywayMapping[], calls: CitywayScheduleCall[],
  stops: Map<string,string>, lineId: number): CitywayMapping[] {
  const byJourney=new Map<number,CitywayScheduleCall[]>();
  for (const call of calls) { const list=byJourney.get(call.journeyId)??[];list.push(call);byJourney.set(call.journeyId,list); }
  const result=new Map<string,CitywayMapping>();
  for (const favorite of favorites) {
    const valid: {id:number;binding:CitywayBinding;rows:CitywayScheduleCall[]}[]=[];
    const dated=mappings.filter(m=>m.tripId===favorite.trip_id&&m.routeId===favorite.route_id&&m.serviceDate===favorite.service_date&&m.lineId===lineId);
    const departure=citywayServiceClock(favorite.service_date,favorite.scheduled_departure_time)??epochSeconds(favorite.scheduled_departure_at);
    let arrival=citywayServiceClock(favorite.service_date,favorite.scheduled_arrival_time);
    if (arrival!==null&&departure!==null&&arrival<departure) {
      const day=new Date(`${favorite.service_date}T12:00:00Z`);day.setUTCDate(day.getUTCDate()+1);
      arrival=citywayServiceClock(day.toISOString().slice(0,10),favorite.scheduled_arrival_time);
    }
    const hasArrival=!!favorite.arrival_stop_id&&arrival!==null;
    for (const [id,rows] of byJourney) {
      if (new Set(rows.map(r=>r.directionId)).size!==1 ||
        (favorite.direction_id!==null&&rows[0].directionId!==favorite.direction_id)) continue;
      // Legacy without an arrival clock may retain an exact validated mapping,
      // but cannot discover an alternative course from its departure alone.
      if (!hasArrival&&!dated.some(m=>m.vJourneyId===id)) continue;
      const dep=citywayFavoritePassage(rows,favorite.departure_stop_id,favorite.departure_stop_name??"",departure,stops);
      const arr=favorite.arrival_stop_id?citywayFavoritePassage(rows,favorite.arrival_stop_id,favorite.arrival_stop_name??"",arrival,stops,hasArrival):null;
      if (!dep || !arr || arr.order<=dep.order) continue;
      valid.push({id,rows,binding:{stopId:favorite.departure_stop_id,arrivalStopId:favorite.arrival_stop_id??null,sequence:favorite.departure_sequence,
        departureOrder:dep.order,arrivalOrder:arr?.order??null}});
    }
    // Favor an explicit proven identity, then allow only a unique exact pair.
    const datedValid=valid.filter(v=>dated.some(m=>m.vJourneyId===v.id));
    const savedValid=valid.filter(v=>v.id===favorite.cityway_vjourney_id||String(v.id)===favorite.trip_id);
    const chosen=datedValid.length===1?datedValid[0]:datedValid.length>1?null:
      savedValid.length===1?savedValid[0]:savedValid.length>1?null:valid.length===1?valid[0]:null;
    if (!chosen) continue;
    const key=JSON.stringify([favorite.trip_id,favorite.route_id,favorite.service_date]);
    const existing=result.get(key);
    if (existing && existing.vJourneyId!==chosen.id) { existing.bindings=[]; continue; }
    if (existing?.bindings?.length===0) continue;
    const mapping=existing??{tripId:favorite.trip_id,routeId:favorite.route_id,serviceDate:favorite.service_date,
      vJourneyId:chosen.id,lineId,schedule:chosen.rows,bindings:[]};
    if (!mapping.bindings!.some(b=>JSON.stringify(b)===JSON.stringify(chosen.binding))) mapping.bindings!.push(chosen.binding);
    result.set(key,mapping);
  }
  return [...result.values()].filter(m=>m.bindings!.length>0);
}

export function citywayScheduleObservations(mappings: CitywayMapping[], fetchedAt: number): LiveObservation[] {
  return mappings.map(mapping=>({source:"cityway",tripId:mapping.tripId,routeId:mapping.routeId,
    serviceDate:mapping.serviceDate,timestamp:fetchedAt,vehiclePresent:false,
    calls:(mapping.bindings??[]).map(binding=>{
      const departure=mapping.schedule!.find(c=>c.order===binding.departureOrder)!;
      const arrival=mapping.schedule!.find(c=>c.order===binding.arrivalOrder);
      return {stopId:binding.stopId,arrivalStopId:binding.arrivalStopId,stopSequence:binding.sequence,expected:departure.expected,cancelled:departure.cancelled||arrival?.cancelled===true};
    })}));
}

export async function fetchCitywaySchedule(base: string, lineId: number, directionId: number, serviceDate: string): Promise<CitywayScheduleCall[]> {
  const url=new URL(`${base.replace(/\/+$/,"")}/media/api/v1/fr/Schedules/Line/${lineId}`);
  if (url.protocol!=="https:"||!url.hostname.endsWith(".cityway.fr")) return [];
  for (const [key,value] of Object.entries({realTime:"true",direction:String(directionId+1),nbItems:"200",
    date:`${serviceDate}_00-00`,vehicleJourneyId:"null",userId:"TSI_OISEMOB"})) url.searchParams.set(key,value);
  const response=await fetch(url,{headers:{Accept:"application/json"},cache:"no-store",signal:AbortSignal.timeout(HTTP_TIMEOUT_MS)});
  if (!response.ok) throw new Error(`Cityway schedule HTTP ${response.status}`);
  if (Number(response.headers.get("Age")??0)>120) throw new Error("Stale Cityway schedule response");
  return parseCitywaySchedule(await response.json(),directionId,serviceDate);
}

// deno-lint-ignore no-explicit-any
function citywayLivePassage(call:any, schedule:CitywayScheduleCall[]):CitywayScheduleCall|null {
  const id=number(call.StopPointId),order=number(call.StopPointOrder),aimed=citywayEpoch(call.AimedTime);
  let candidates=schedule.filter(s=>id!==null?(s.stopId===id||s.logicalId===id):citywayName(s.name)===citywayName(String(call.StopPointName??"")));
  if (order!==null) candidates=candidates.filter(s=>s.order===order);
  if (call.AimedTime!=null && aimed===null) return null;
  if (aimed!==null) candidates=candidates.filter(s=>s.aimed===aimed);
  return candidates.length===1?candidates[0]:null;
}
// deno-lint-ignore no-explicit-any
export function parseCityway(payload: any, mapping: CitywayMapping, stops: Map<string, string>, channelLineId?: number): LiveObservation | null {
  if (number(payload.VJourneyId) !== mapping.vJourneyId) return null;
  const line = channelLineId ?? number(payload.LineId);
  if (line != null && line !== mapping.lineId) return null;
  const liveCalls=Array.isArray(payload.StopTimeList)?payload.StopTimeList:[];
  const observation:LiveObservation={
    source: "cityway", tripId: mapping.tripId, routeId: mapping.routeId, serviceDate: mapping.serviceDate,
    timestamp: citywayEpoch(payload.RecordedAtTime), directionId: payload.Direction == null ? null : Number(payload.Direction) - 1,
    vehiclePresent: coordinates(payload.Latitude,payload.Longitude),
    calls: liveCalls.map((call: Record<string, unknown>) => ({
      stopId: stops.get(String(call.StopPointId)) ?? "", expected: call.IsMonitored!==false?citywayEpoch(call.ExpectedTime):null,
      cancelled:call.IsCancelled===true,
    })),
  };
  if (mapping.schedule&&mapping.bindings) {
    observation.calls=mapping.bindings.flatMap(binding=>{
      const rows=liveCalls.filter((call:any)=>citywayLivePassage(call,mapping.schedule!)?.order===binding.departureOrder);
      const cancelledArrival=liveCalls.some((call:any)=>call.IsCancelled===true&&citywayLivePassage(call,mapping.schedule!)?.order===binding.arrivalOrder);
      if (rows.length!==1&&!cancelledArrival) return [];
      const aimed=mapping.schedule!.find(c=>c.order===binding.departureOrder)!.aimed;
      const expected=rows.length===1&&rows[0].IsMonitored!==false?citywayEpoch(rows[0].ExpectedTime):null;
      return [{stopId:binding.stopId,arrivalStopId:binding.arrivalStopId,stopSequence:binding.sequence,
        expected:expected!==null&&Math.abs(expected-aimed)<=7200?expected:null,
        cancelled:rows.some((call:any)=>call.IsCancelled===true)||cancelledArrival}];
    });
    const next=liveCalls.length?citywayLivePassage(liveCalls[0],mapping.schedule):null;
    if (next&&typeof payload.VehicleAtStop==="boolean") {
      const ordered=[...mapping.schedule].sort((a,b)=>a.order-b.order);
      const current=ordered.findIndex(s=>s.order===next.order);
      observation.boardingProgress=mapping.bindings.map(binding=>{
        const departure=ordered.findIndex(s=>s.order===binding.departureOrder),distance=departure-current;
        return {stopId:binding.stopId,arrivalStopId:binding.arrivalStopId,stopSequence:binding.sequence,
          remaining:distance<0?-1:distance+(payload.VehicleAtStop?0:1)};
      });
    }
  }
  return observation;
}

/** One short-lived SignalR subscription for ALL eligible lines on one host.
 * It reuses the operator's existing initial snapshot; no Supabase GPS history.
 */
export async function fetchCitywaySnapshot(base: string, mappings: CitywayMapping[], stops: Map<string, string>): Promise<LiveObservation[]> {
  const host = new URL(base);
  if (host.protocol !== "https:" || !host.hostname.endsWith(".cityway.fr")) return [];
  const cleanBase = base.replace(/\/+$/, "");
  const response = await fetch(`${cleanBase}/sdh/vehicles/negotiate?negotiateVersion=1`, { method: "POST", signal: AbortSignal.timeout(HTTP_TIMEOUT_MS) });
  if (!response.ok) throw new Error(`Cityway negotiation HTTP ${response.status}`);
  const handshake = await response.json();
  const token = handshake.connectionToken ?? handshake.connectionId;
  if (!token) return [];
  const url = new URL(`${cleanBase}/sdh/vehicles`);
  url.protocol = "wss:"; url.searchParams.set("id", token);
  return await new Promise((resolve) => {
    const socket = new WebSocket(url);
    const vehicles = new Map<string, LiveObservation>();
    let buffer = "";
    let joined = false;
    let finished = false;
    const done = () => {
      if (finished) return;
      finished = true; clearTimeout(timeout);
      try { socket.close(); } catch { /* socket may still be connecting */ }
      resolve([...vehicles.values()]);
    };
    const timeout = setTimeout(done, 5_000);
    socket.onopen = () => socket.send(JSON.stringify({ protocol: "json", version: 1 }) + "\u001e");
    socket.onerror = done; socket.onclose = done;
    socket.onmessage = (event) => {
      if (typeof event.data !== "string") return;
      buffer += event.data;
      const messages = buffer.split("\u001e"); buffer = messages.pop() ?? "";
      for (const message of messages) {
        if (!message.trim()) continue;
        try {
          const frame = JSON.parse(message);
          if (!joined && frame.type == null && !frame.error) {
            joined = true;
            let id = 0;
            for (const lineId of new Set(mappings.map((m) => m.lineId))) for (const direction of [1,2]) {
              socket.send(JSON.stringify({ type: 1, invocationId: String(++id), target: "Join", arguments: [`#lineId:${lineId}:${direction}`] }) + "\u001e");
            }
          }
          if (frame.type === 6) { socket.send('{"type":6}\u001e'); continue; }
          if (!["dataReceived", "obsoleteReceived"].includes(frame.target)) continue;
          const payload = typeof frame.arguments?.[1] === "string" ? JSON.parse(frame.arguments[1]) : frame.arguments?.[1];
          if (!payload) continue;
          const channel = /^#lineId:(\d+):[12]$/.exec(String(frame.arguments?.[0] ?? ""));
          const channelLineId = channel ? Number(channel[1]) : undefined;
          for (const mapping of mappings.filter((m) => m.vJourneyId === number(payload.VJourneyId))) {
            const key = `${mapping.tripId}|${payload.VehicleRef ?? mapping.vJourneyId}`;
            if (frame.target === "obsoleteReceived") vehicles.delete(key);
            else {
              const observation = parseCityway(payload, mapping, stops, channelLineId);
              if (observation) vehicles.set(key, observation);
            }
          }
        } catch { /* partial/malformed provider frames never imply availability */ }
      }
    };
  });
}

// Supabase Edge Function : notify-bus-approaching
// Déclenchée par pg_cron toutes les 60 secondes.
// Pour chaque favorite_trip, vérifie si un bus de la ligne est À 1 ARRÊT de
// l'arrêt de départ (l'arrêt précédent dans le motif du trajet) et envoie une
// notification push (1 fois par jour par trajet).
//
// Logique « à N arrêts » (fenêtre adaptative 3 / 2 / 1) :
//   - On récupère le motif d'arrêts ordonné du trajet (RPC get_trip_stop_pattern).
//   - On localise l'arrêt de départ (index N dans le motif).
//   - Si l'arrêt de départ est le 1er du trajet (terminus d'origine) → pas de notif.
//   - Pour chaque bus live de la ligne, on trouve l'arrêt du motif dont il est le
//     plus proche (GPS). S'il est à AU PLUS MAX_STOPS_BEFORE arrêts avant le départ
//     (sans remonter avant le 1er arrêt), on notifie en indiquant le nb d'arrêts.
//   - On choisit le bus le plus imminent (le moins d'arrêts avant).
//   - Dédoublonnage : 1 seule notification par jour et par favori.
//
// Stratégie de récupération des positions :
//   1) Fetch LIVE depuis l'API du réseau (GTFS-RT JSON / protobuf ou SIRI-VM XML),
//      en passant par le proxy si la clé API est requise.
//   2) Fallback : RPC `get_active_vehicles_by_network` (table `vehicle_positions_history`),
//      utile si l'app iOS Admin a enregistré des positions récemment.
//
// Le matching trip_id ⇄ position est tolérant aux préfixes SIRI/GTFS-RT
// (`OPERATOR:Trip:ID:LOC` → `ID`), aligné sur `shortId` côté iOS.
//
// Variables d'environnement à configurer dans Supabase Dashboard → Edge Functions :
//   SUPABASE_URL           — ex: https://feemilcayxlszizvedii.supabase.co
//   SB_SERVICE_KEY         — clé service_role pour bypasser RLS
//   APNS_KEY_ID            — ID de ta clé APNs p8
//   APNS_TEAM_ID           — ton Apple Team ID
//   APNS_PRIVATE_KEY       — contenu du fichier .p8
//   APNS_BUNDLE_ID         — bundle id de l'app
//   PROXY_URL              — (optionnel) base URL du proxy bus-connect.
//                            défaut: https://api-peeb.onrender.com/api

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { resolveNetworkDisplayNamesBatch } from "../_shared/networkDisplayName.ts";
import {
  dedupeTokenTargets,
  sendApnsPush,
  sendFcmPush,
  type DeviceTokenRow,
} from "../_shared/pushDelivery.ts";
// Bindings officiels Google pour GTFS-Realtime (protobuf)
// deno-lint-ignore no-explicit-any
import GtfsRealtimeBindings from "https://esm.sh/gtfs-realtime-bindings@1.1.1";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_KEY = Deno.env.get("SB_SERVICE_KEY")!;
const PROXY_URL = Deno.env.get("PROXY_URL") ?? "https://api-peeb.onrender.com/api";

// Garde-fou : on ne déclenche que si le bus est réellement dans le voisinage
// d'un arrêt du motif (évite les faux positifs quand le motif est très espacé
// ou que le bus est sur l'autre sens de la ligne).
const NEAR_STOP_MAX_M = 1500;

// Fenêtre de déclenchement : on notifie dès que le bus est à AU PLUS N arrêts
// avant l'arrêt de départ (3, 2 ou 1). La fenêtre s'adapte si l'arrêt est en
// début de ligne (on ne remonte jamais avant le 1er arrêt du trajet). Le
// dédoublonnage garantit ensuite UNE seule notification par jour et par favori.
const MAX_STOPS_BEFORE = 3;

// Fraîcheur : on ignore toute position dont l'horodatage est plus vieux que ce
// seuil. Évite de notifier pour un bus « déjà passé depuis longtemps » quand le
// flux AVL renvoie une position figée (bus garé, terminus, données périmées).
// Si le flux ne fournit PAS d'horodatage, la position est traitée comme fraîche.
const MAX_POSITION_AGE_S = 180;

async function sendPush(
  deviceToken: string,
  platform: string,
  title: string,
  body: string,
  data: Record<string, string>,
  supabase: ReturnType<typeof createClient>,
  badge: number = 1
): Promise<{ ok: boolean; error?: string; host?: string }> {
  if (platform === "android") {
    const ok = await sendFcmPush(deviceToken, title, body, data, supabase, badge);
    return { ok, error: ok ? undefined : "FCM delivery failed", host: "fcm" };
  }
  return sendApnsPush(deviceToken, title, body, data, supabase, badge);
}

// ─── Livraison push (sans effet de bord persistant) ──────────────────────────
// IMPORTANT : cette fonction n'insère NI dans user_notifications NI dans
// bus_approach_dedup, et n'incrémente PAS le badge. L'appelant ne « valide »
// (inbox + badge + dédoublonnage) qu'une fois la livraison réussie, afin qu'un
// échec d'envoi ne bloque pas la notification pour le reste de la journée.

async function deliverPush(
  userId: string,
  title: string,
  body: string,
  data: Record<string, string>,
  supabase: ReturnType<typeof createClient>,
  badge: number
): Promise<{ tokens: number; sent: number; errors: string[] }> {
  const { data: tokenRows } = await supabase
    .from("device_tokens")
    .select("token, device_id, updated_at, platform")
    .eq("user_id", userId)
    .in("platform", ["ios", "android"]);

  const tokensToSend = dedupeTokenTargets(
    (tokenRows as DeviceTokenRow[]) ?? []
  );

  const tokens = tokensToSend.length;
  if (tokens === 0) {
    console.log(`   ⚠️  no push device_token for user=${userId}`);
    return { tokens: 0, sent: 0, errors: [] };
  }
  const rawCount = tokenRows?.length ?? 0;
  console.log(
    `   📱 ${tokens} appareil(s) actif(s) pour user=${userId}` +
      (rawCount !== tokens ? ` (${rawCount} lignes brutes dédoublonnées)` : "")
  );

  const results = await Promise.allSettled(
    tokensToSend.map(({ token, platform }) =>
      sendPush(token, platform, title, body, data, supabase, badge)
    )
  );
  let sent = 0;
  const errors: string[] = [];
  for (const r of results) {
    if (r.status === "fulfilled") {
      if (r.value.ok) sent++;
      else if (r.value.error) errors.push(r.value.error);
    } else {
      errors.push(String(r.reason));
    }
  }
  return { tokens, sent, errors };
}

/** Lit le compteur de badge courant (0 si aucune ligne). */
async function readBadgeCount(
  userId: string,
  supabase: ReturnType<typeof createClient>
): Promise<number> {
  const { data } = await supabase
    .from("user_badge")
    .select("count")
    .eq("user_id", userId)
    .maybeSingle();
  return ((data as { count: number | null } | null)?.count) ?? 0;
}

// ─── Distance Haversine (mètres) ─────────────────────────────────────────────

function haversine(lat1: number, lon1: number, lat2: number, lon2: number): number {
  const R = 6371000; // rayon de la Terre en mètres
  const toRad = (deg: number) => (deg * Math.PI) / 180;
  const dLat = toRad(lat2 - lat1);
  const dLon = toRad(lon2 - lon1);
  const a =
    Math.sin(dLat / 2) ** 2 +
    Math.cos(toRad(lat1)) * Math.cos(toRad(lat2)) * Math.sin(dLon / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(a));
}

// ─── Normalisation trip_id (aligné `shortId` côté iOS) ───────────────────────
// SIRI FR : `OPERATOR:ObjectType:ID:LOC` (4+ segments) → on garde l'avant-dernier (`ID`).
// GTFS-RT : `agency:tripId` (2 segments) → on garde le dernier.
// Sinon : la valeur telle quelle (trimmée).

function normalizeId(value: string | null | undefined): string | null {
  if (!value) return null;
  const trimmed = String(value).trim();
  if (!trimmed) return null;
  const parts = trimmed.split(":");
  if (parts.length >= 4) {
    const candidate = parts[parts.length - 2];
    if (candidate) return candidate;
  }
  return parts[parts.length - 1] || trimmed;
}

// Deux trip_id désignent-ils la même course ? Compare en brut ET via la forme
// normalisée (les flux préfixent parfois l'agence : `agency:tripId`).
function tripMatches(liveTripId: string | null | undefined, favTripId: string | null | undefined): boolean {
  if (!liveTripId || !favTripId) return false;
  const a = String(liveTripId).trim();
  const b = String(favTripId).trim();
  if (a === b) return true;
  const na = normalizeId(a);
  const nb = normalizeId(b);
  return na != null && nb != null && na === nb;
}

// ─── Index des positions par variantes de trip_id ────────────────────────────

type VehiclePosition = {
  tripId: string;
  routeId: string | null;
  lat: number;
  lon: number;
  // Arrêt courant/suivant déclaré par le flux temps réel (AVL opérateur).
  // Bien plus fiable que la proximité GPS pour situer le bus dans le tracé.
  stopId: string | null;
  stopSequence: number | null;
  currentStatus: string | null;
  directionId: number | null;
  // Horodatage de la position (epoch secondes) tel que déclaré par le flux.
  // null = non fourni → traité comme « frais » (on ne peut pas en juger).
  timestamp: number | null;
};

interface PositionIndex {
  all: VehiclePosition[];
  byRouteId: Map<string, VehiclePosition[]>;
}

function indexPositions(positions: VehiclePosition[]): PositionIndex {
  const byRouteId = new Map<string, VehiclePosition[]>();
  for (const p of positions) {
    if (!p.routeId) continue;
    const key = p.routeId;
    const norm = normalizeId(p.routeId);
    const keys = norm && norm !== key ? [key, norm] : [key];
    for (const k of keys) {
      const arr = byRouteId.get(k) ?? [];
      arr.push(p);
      byRouteId.set(k, arr);
    }
  }
  return { all: positions, byRouteId };
}

/** Liste les bus live de la ligne du favori (match route_id + normalisation SIRI). */
function vehiclesOnRoute(index: PositionIndex, favRouteId: string | null): VehiclePosition[] {
  if (!favRouteId) return [];
  const norm = normalizeId(favRouteId) ?? favRouteId;
  return index.byRouteId.get(favRouteId) ?? index.byRouteId.get(norm) ?? [];
}

// ─── Motif d'arrêts d'un trajet ──────────────────────────────────────────────

type PatternStop = {
  stopId: string;
  seq: number;
  lat: number;
  lon: number;
  name: string | null;
};

/**
 * Indice de l'arrêt du motif le plus proche d'une position GPS.
 * Retourne -1 si le motif est vide ou sans coordonnées exploitables.
 */
function nearestStopIndex(
  pattern: PatternStop[],
  lat: number,
  lon: number
): { index: number; distance: number } {
  let bestIdx = -1;
  let bestDist = Number.POSITIVE_INFINITY;
  for (let i = 0; i < pattern.length; i++) {
    const s = pattern[i];
    if (!Number.isFinite(s.lat) || !Number.isFinite(s.lon)) continue;
    const d = haversine(lat, lon, s.lat, s.lon);
    if (d < bestDist) {
      bestDist = d;
      bestIdx = i;
    }
  }
  return { index: bestIdx, distance: bestDist };
}

/**
 * Récupère le motif d'arrêts ordonné d'un trajet via RPC get_trip_stop_pattern.
 * Mémoïsé par (network|route|direction|departure) pour éviter les appels répétés.
 */
async function fetchTripPattern(
  supabase: ReturnType<typeof createClient>,
  cache: Map<string, PatternStop[]>,
  networkId: string,
  tripId: string,
  routeId: string | null,
  directionId: number | null,
  departureStopId: string
): Promise<PatternStop[]> {
  const cacheKey = `${networkId}|${routeId ?? ""}|${directionId ?? ""}|${departureStopId}`;
  const cached = cache.get(cacheKey);
  if (cached) return cached;

  const { data, error } = await supabase.rpc("get_trip_stop_pattern", {
    p_network_id: networkId,
    p_trip_id: tripId,
    p_route_id: routeId,
    p_direction_id: directionId,
    p_departure_stop_id: departureStopId,
  });
  if (error) {
    console.error(`get_trip_stop_pattern(${networkId}, ${tripId}) error: ${error.message}`);
    cache.set(cacheKey, []);
    return [];
  }
  const rows = (data as Array<{
    stop_id: string;
    stop_sequence: number;
    stop_lat: number | null;
    stop_lon: number | null;
    stop_name: string | null;
  }>) ?? [];
  const pattern: PatternStop[] = rows.map((r) => ({
    stopId: r.stop_id,
    seq: r.stop_sequence,
    lat: typeof r.stop_lat === "number" ? r.stop_lat : NaN,
    lon: typeof r.stop_lon === "number" ? r.stop_lon : NaN,
    name: r.stop_name ?? null,
  }));
  cache.set(cacheKey, pattern);
  return pattern;
}

// ─── Fetch des positions véhicules en LIVE ───────────────────────────────────

interface NetworkRealtimeConfig {
  network_id: string;
  has_gtfs_rt_vp_api: boolean | null;
  has_siri_vm_api: boolean | null;
  vp_gtfs_rt_url: string | null;
  vp_siri_vm_url: string | null;
  vp_params: Record<string, unknown> | null;
  vp_requires_api_key: boolean | null;
}

async function fetchNetworkConfig(
  supabase: ReturnType<typeof createClient>,
  networkId: string
): Promise<NetworkRealtimeConfig | null> {
  const { data, error } = await supabase
    .from("networks")
    .select(
      "network_id, has_gtfs_rt_vp_api, has_siri_vm_api, vp_gtfs_rt_url, vp_siri_vm_url, vp_params, vp_requires_api_key"
    )
    .eq("network_id", networkId)
    .single();
  if (error) {
    console.error(`fetchNetworkConfig(${networkId}) error: ${error.message}`);
    return null;
  }
  return data as NetworkRealtimeConfig;
}

const PROXY_DOMAINS = [
  "ara-api.enroute.mobi",
  "pysae.com",
  "bustohm.fr",
  "bibus.fr",
  "bus-tracker.fr",
  "keolis.com",
  "transdev.com",
  "ratp.fr",
  "star.fr",
  "tisseo.fr",
  "sncf.com",
  "ilevia.fr",
];

function needsProxy(url: string): boolean {
  try {
    const host = new URL(url).host.toLowerCase();
    return PROXY_DOMAINS.some((d) => host.includes(d));
  } catch {
    return false;
  }
}

function buildUrl(baseUrl: string, params: Record<string, unknown> | null): string {
  const usp = new URLSearchParams();
  for (const [k, v] of Object.entries(params ?? {})) {
    if (v != null) usp.set(k, String(v));
  }
  const sep = baseUrl.includes("?") ? "&" : "?";
  const qs = usp.toString();
  return qs ? `${baseUrl}${sep}${qs}` : baseUrl;
}

function buildProxiedUrl(directUrl: string, proxyPath: string, useProxy: boolean): string {
  if (!useProxy || !needsProxy(directUrl)) return directUrl;
  const proxyBase = `${PROXY_URL}${proxyPath}`;
  return `${proxyBase}?url=${encodeURIComponent(directUrl)}`;
}

// ── GTFS-RT JSON ────────────────────────────────────────────────────────────

// deno-lint-ignore no-explicit-any
function parseGtfsRtJson(json: any): VehiclePosition[] {
  const entities = json?.entity ?? json?.Entity ?? [];
  const out: VehiclePosition[] = [];
  // deno-lint-ignore no-explicit-any
  for (const entity of entities as any[]) {
    const vp = entity?.vehicle ?? entity?.Vehicle;
    if (!vp) continue;
    const tripIdRaw =
      vp.trip?.trip_id ?? vp.trip?.tripId ?? vp.Trip?.TripId ?? vp.Trip?.tripId;
    const routeIdRaw =
      vp.trip?.route_id ?? vp.trip?.routeId ?? vp.Trip?.RouteId ?? vp.Trip?.routeId;
    const dirRaw =
      vp.trip?.direction_id ?? vp.trip?.directionId ?? vp.Trip?.DirectionId ?? vp.Trip?.directionId;
    const stopIdRaw = vp.stop_id ?? vp.stopId ?? vp.StopId;
    const seqRaw = vp.current_stop_sequence ?? vp.currentStopSequence ?? vp.CurrentStopSequence;
    const statusRaw = vp.current_status ?? vp.currentStatus ?? vp.CurrentStatus;
    const lat = vp.position?.latitude ?? vp.Position?.Latitude;
    const lon = vp.position?.longitude ?? vp.Position?.Longitude;
    const tsRaw = vp.timestamp ?? vp.Timestamp;
    if (!tripIdRaw) continue;
    out.push({
      tripId: String(tripIdRaw),
      routeId: routeIdRaw ? String(routeIdRaw) : null,
      lat: typeof lat === "number" ? lat : NaN,
      lon: typeof lon === "number" ? lon : NaN,
      stopId: stopIdRaw != null ? String(stopIdRaw) : null,
      stopSequence: typeof seqRaw === "number" ? seqRaw : (seqRaw != null ? Number(seqRaw) : null),
      currentStatus: statusRaw != null ? String(statusRaw) : null,
      directionId: typeof dirRaw === "number" ? dirRaw : (dirRaw != null ? Number(dirRaw) : null),
      timestamp: tsRaw != null && Number.isFinite(Number(tsRaw)) ? Number(tsRaw) : null,
    });
  }
  return out;
}

// ── GTFS-RT protobuf ────────────────────────────────────────────────────────

function parseGtfsRtProtobuf(buffer: Uint8Array): VehiclePosition[] {
  try {
    // deno-lint-ignore no-explicit-any
    const feed = (GtfsRealtimeBindings as any).transit_realtime.FeedMessage.decode(buffer);
    const out: VehiclePosition[] = [];
    for (const entity of feed.entity ?? []) {
      const vp = entity.vehicle;
      if (!vp) continue;
      const tripId = vp.trip?.tripId;
      const routeId = vp.trip?.routeId;
      const dir = vp.trip?.directionId;
      const lat = vp.position?.latitude;
      const lon = vp.position?.longitude;
      if (!tripId) continue;
      // current_status (enum) : 0=INCOMING_AT, 1=STOPPED_AT, 2=IN_TRANSIT_TO
      const statusMap: Record<number, string> = {
        0: "INCOMING_AT",
        1: "STOPPED_AT",
        2: "IN_TRANSIT_TO",
      };
      // timestamp est un Long protobuf (epoch secondes) → conversion sûre.
      const tsNum = vp.timestamp != null ? Number(vp.timestamp.toString?.() ?? vp.timestamp) : NaN;
      out.push({
        tripId: String(tripId),
        routeId: routeId ? String(routeId) : null,
        lat: typeof lat === "number" ? lat : NaN,
        lon: typeof lon === "number" ? lon : NaN,
        stopId: vp.stopId != null ? String(vp.stopId) : null,
        stopSequence: typeof vp.currentStopSequence === "number" ? vp.currentStopSequence : null,
        currentStatus:
          typeof vp.currentStatus === "number" ? (statusMap[vp.currentStatus] ?? String(vp.currentStatus)) : null,
        directionId: typeof dir === "number" ? dir : null,
        timestamp: Number.isFinite(tsNum) && tsNum > 0 ? tsNum : null,
      });
    }
    return out;
  } catch (e) {
    console.error(`GTFS-RT protobuf parse error: ${e}`);
    return [];
  }
}

// ── SIRI-VM XML ─────────────────────────────────────────────────────────────
// Parse léger basé sur regex — suffisant pour extraire VehicleActivity
// (DatedVehicleJourneyRef, Latitude, Longitude) sans dépendance XML.

function parseSiriVm(xml: string): VehiclePosition[] {
  const out: VehiclePosition[] = [];
  const blockRe = /<VehicleActivity\b[^>]*>([\s\S]*?)<\/VehicleActivity>/g;
  let match: RegExpExecArray | null;
  while ((match = blockRe.exec(xml)) !== null) {
    const block = match[1];
    const tripRef = extractTag(block, "DatedVehicleJourneyRef") ?? extractTag(block, "FramedVehicleJourneyRef");
    const lineRef = extractTag(block, "LineRef");
    const latStr = extractTag(block, "Latitude");
    const lonStr = extractTag(block, "Longitude");
    if (!tripRef || !latStr || !lonStr) continue;
    const lat = Number(latStr);
    const lon = Number(lonStr);
    if (!Number.isFinite(lat) || !Number.isFinite(lon)) continue;
    // SIRI-VM expose souvent l'arrêt courant via MonitoredCall/StopPointRef.
    const stopRef =
      extractTag(block, "StopPointRef") ?? extractTag(block, "VehicleAtStopRef") ?? null;
    const dirRef = extractTag(block, "DirectionRef");
    // RecordedAtTime : horodatage ISO de la position.
    const recordedAt = extractTag(block, "RecordedAtTime");
    let ts: number | null = null;
    if (recordedAt) {
      const ms = Date.parse(recordedAt.trim());
      if (Number.isFinite(ms)) ts = Math.floor(ms / 1000);
    }
    out.push({
      tripId: tripRef.trim(),
      routeId: lineRef ? lineRef.trim() : null,
      lat,
      lon,
      stopId: stopRef ? stopRef.trim() : null,
      stopSequence: null,
      currentStatus: null,
      directionId: dirRef && /^\d+$/.test(dirRef.trim()) ? Number(dirRef.trim()) : null,
      timestamp: ts,
    });
  }
  return out;
}

function extractTag(xml: string, tag: string): string | null {
  const re = new RegExp(`<${tag}\\b[^>]*>([\\s\\S]*?)</${tag}>`);
  const m = re.exec(xml);
  return m ? m[1].trim() : null;
}

// ── Dispatcher : tente GTFS-RT VP puis SIRI-VM selon la config ──────────────

async function fetchLivePositions(
  config: NetworkRealtimeConfig
): Promise<VehiclePosition[]> {
  const useProxy = config.vp_requires_api_key === true;

  if (config.has_gtfs_rt_vp_api && config.vp_gtfs_rt_url) {
    const directUrl = buildUrl(config.vp_gtfs_rt_url, config.vp_params);
    const url = buildProxiedUrl(directUrl, "/gtfs-rt/vehicle-positions", useProxy);
    const positions = await fetchGtfsRt(url, config.network_id);
    if (positions.length > 0) return positions;
  }

  if (config.has_siri_vm_api && config.vp_siri_vm_url) {
    const directUrl = buildUrl(config.vp_siri_vm_url, config.vp_params);
    const url = buildProxiedUrl(directUrl, "/siri/vehicle-monitoring", useProxy);
    const positions = await fetchSiriVm(url, config.network_id);
    if (positions.length > 0) return positions;
  }

  return [];
}

async function fetchGtfsRt(url: string, networkId: string): Promise<VehiclePosition[]> {
  try {
    const res = await fetch(url, {
      headers: { accept: "application/json, application/x-protobuf, application/octet-stream" },
    });
    if (!res.ok) {
      console.error(`[${networkId}] GTFS-RT VP HTTP ${res.status}`);
      return [];
    }
    const contentType = res.headers.get("content-type") ?? "";
    const buffer = new Uint8Array(await res.arrayBuffer());

    if (contentType.includes("json")) {
      try {
        return parseGtfsRtJson(JSON.parse(new TextDecoder().decode(buffer)));
      } catch (_) {
        // pas du JSON valide, fallback protobuf
      }
    }
    return parseGtfsRtProtobuf(buffer);
  } catch (e) {
    console.error(`[${networkId}] GTFS-RT VP fetch error: ${e}`);
    return [];
  }
}

async function fetchSiriVm(url: string, networkId: string): Promise<VehiclePosition[]> {
  try {
    const res = await fetch(url, {
      headers: { accept: "application/xml, text/xml, application/json" },
    });
    if (!res.ok) {
      console.error(`[${networkId}] SIRI-VM HTTP ${res.status}`);
      return [];
    }
    const xml = await res.text();
    return parseSiriVm(xml);
  } catch (e) {
    console.error(`[${networkId}] SIRI-VM fetch error: ${e}`);
    return [];
  }
}

// ─── Fallback : positions enregistrées en base ───────────────────────────────

async function fetchPositionsFromDb(
  supabase: ReturnType<typeof createClient>,
  networkId: string
): Promise<VehiclePosition[]> {
  const { data: rows, error } = await supabase.rpc("get_active_vehicles_by_network", {
    p_network_id: networkId,
    p_minutes_ago: 5,
  });
  if (error) {
    console.error(`[${networkId}] get_active_vehicles_by_network error: ${error.message}`);
    return [];
  }
  const list = (rows as Array<{
    trip_id?: string | null;
    route_id?: string | null;
    direction_id?: number | null;
    stop_id?: string | null;
    stop_sequence?: number | null;
    current_status?: string | null;
    latitude?: number | null;
    longitude?: number | null;
    lat?: number | null;
    lon?: number | null;
  }>) ?? [];
  const out: VehiclePosition[] = [];
  for (const r of list) {
    const tripId = r.trip_id;
    const lat = r.latitude ?? r.lat;
    const lon = r.longitude ?? r.lon;
    if (!tripId) continue;
    out.push({
      tripId,
      routeId: r.route_id ?? null,
      lat: typeof lat === "number" ? lat : NaN,
      lon: typeof lon === "number" ? lon : NaN,
      stopId: r.stop_id ?? null,
      stopSequence: typeof r.stop_sequence === "number" ? r.stop_sequence : null,
      currentStatus: r.current_status ?? null,
      directionId: typeof r.direction_id === "number" ? r.direction_id : null,
      // La RPC borne déjà à 5 min ; pas d'horodatage par ligne → traité frais.
      timestamp: null,
    });
  }
  return out;
}

async function usersWithBusApproachingEnabled(
  supabase: ReturnType<typeof createClient>,
  userIds: string[]
): Promise<Set<string>> {
  const enabled = new Set<string>();
  if (userIds.length === 0) return enabled;
  const CHUNK = 200;
  for (let i = 0; i < userIds.length; i += CHUNK) {
    const chunk = userIds.slice(i, i + CHUNK);
    const { data: rows } = await supabase
      .from("user_preferences")
      .select("user_id, notify_bus_approaching")
      .in("user_id", chunk);
    for (const row of rows ?? []) {
      if (row.notify_bus_approaching === true) enabled.add(row.user_id as string);
    }
  }
  return enabled;
}

async function usersWithActiveConnectPlus(
  supabase: ReturnType<typeof createClient>,
  userIds: string[]
): Promise<Set<string>> {
  const eligible = new Set<string>();
  if (userIds.length === 0) return eligible;
  const CHUNK = 200;
  const nowMs = Date.now();
  for (let i = 0; i < userIds.length; i += CHUNK) {
    const chunk = userIds.slice(i, i + CHUNK);
    const { data: rows } = await supabase
      .from("users")
      .select("id, connect_plus_expires_at")
      .in("id", chunk);
    for (const row of rows ?? []) {
      const exp = row.connect_plus_expires_at as string | null;
      if (exp && Date.parse(exp) > nowMs) eligible.add(row.id as string);
    }
  }
  return eligible;
}

// ─── Handler principal ────────────────────────────────────────────────────────

Deno.serve(async (req) => {
  try {
    return await handle(req);
  } catch (e) {
    console.error("FATAL", e);
    return new Response(
      JSON.stringify({ error: String(e), stack: e instanceof Error ? e.stack : null }),
      { status: 500, headers: { "Content-Type": "application/json" } }
    );
  }
});

async function handle(req?: Request): Promise<Response> {
  const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_KEY);
  const startedAt = Date.now();

  // Mode debug : ?user_id=XXX → ne traite QUE ce user et inclut détails par favori
  const debugUserId = req ? new URL(req.url).searchParams.get("user_id") : null;

  // Mode test livraison : ?user_id=XXX&test_push=1 → envoie un push immédiat à
  // tous les tokens du user et renvoie la réponse APNs exacte par token.
  const testPush = req ? new URL(req.url).searchParams.get("test_push") : null;
  if (debugUserId && testPush) {
    const { data: tokenRows } = await supabase
      .from("device_tokens")
      .select("token, device_id, platform")
      .eq("user_id", debugUserId)
      .in("platform", ["ios", "android"]);

    const results: Array<Record<string, unknown>> = [];
    for (const row of (tokenRows as Array<{ token: string; device_id: string | null; platform?: string | null }>) ?? []) {
      const r = await sendPush(
        row.token,
        row.platform ?? "ios",
        "Test de notification",
        "Ceci est un test de livraison push (notify-bus-approaching).",
        { type: "test" },
        supabase,
        1
      );
      results.push({
        token_prefix: row.token.slice(0, 12),
        token_len: row.token.length,
        device_id: row.device_id,
        ok: r.ok,
        host: r.host ?? null,
        error: r.error ?? null,
      });
    }
    return new Response(
      JSON.stringify({ test_push: true, user_id: debugUserId, results }, null, 2),
      { status: 200, headers: { "Content-Type": "application/json" } }
    );
  }

  // 1. Récupère TOUS les favorite_trips (filtrés au user si debug).
  //    IMPORTANT : PostgREST plafonne à 1000 lignes par requête. La table peut
  //    en contenir bien plus (tous users confondus) → on PAGINE par lots de 1000
  //    pour ne JAMAIS laisser de favoris non vérifiés (sinon certains trajets ne
  //    se déclenchent jamais selon leur position dans la table).
  type FavRow = {
    user_id: string;
    network_id: string;
    trip_id: string;
    route_id: string | null;
    route_short_name: string | null;
    departure_stop_id: string;
    departure_stop_name: string | null;
    direction_id: number | null;
  };
  const favs: FavRow[] = [];
  const PAGE = 1000;
  for (let from = 0; ; from += PAGE) {
    let favQuery = supabase
      .from("favorite_trips")
      .select("user_id, network_id, trip_id, route_id, route_short_name, departure_stop_id, departure_stop_name, direction_id")
      .order("created_at", { ascending: true })
      .range(from, from + PAGE - 1);
    if (debugUserId) favQuery = favQuery.eq("user_id", debugUserId);
    const { data: page, error: favsErr } = await favQuery;
    if (favsErr) {
      console.error(`fetchFavorites error: ${favsErr.message}`);
      return new Response("DB error", { status: 500 });
    }
    const rows = (page as FavRow[]) ?? [];
    favs.push(...rows);
    if (rows.length < PAGE) break;
  }
  console.log(`📋 favoris récupérés: ${favs.length}`);
  if (!favs || favs.length === 0) {
    return new Response(JSON.stringify({ checked: 0, notified: 0 }), { status: 200 });
  }

  const favUserIds = [...new Set(favs.map((f) => f.user_id))];
  const [approachingEnabled, connectPlusEligible] = await Promise.all([
    usersWithBusApproachingEnabled(supabase, favUserIds),
    usersWithActiveConnectPlus(supabase, favUserIds),
  ]);

  // 2. Nom d'affichage de chaque réseau (ex. « TIC Urbain »).
  const networkIds = [...new Set(favs.map((f) => f.network_id))];
  const networkNames = await resolveNetworkDisplayNamesBatch(supabase, networkIds);

  // 3. Pour chaque network, fetch positions LIVE puis fallback DB.
  const positionsByNetwork = new Map<string, PositionIndex>();
  const networkDebug: Array<{
    network_id: string;
    positions: number;
    source: string;
    sample_routes: string[];
    config_ok: boolean;
  }> = [];
  // Fetch parallèle par réseau : le coût dominant est l'appel aux flux externes.
  // En séquentiel, ~25 réseaux × 1-3s dépassait le timeout. En parallèle, on
  // reste bien sous la limite même avec tous les favoris (1900+).
  await Promise.all(
    networkIds.map(async (nid) => {
      let positions: VehiclePosition[] = [];
      const config = await fetchNetworkConfig(supabase, nid);
      if (config) {
        positions = await fetchLivePositions(config);
      }
      let source = "live";
      if (positions.length === 0) {
        positions = await fetchPositionsFromDb(supabase, nid);
        source = positions.length === 0 ? "empty" : "db";
      }
      const index = indexPositions(positions);
      positionsByNetwork.set(nid, index);
      const sample = [...index.byRouteId.keys()].slice(0, 8);
      networkDebug.push({
        network_id: nid,
        positions: positions.length,
        source,
        sample_routes: sample,
        config_ok: config !== null,
      });
      console.log(
        `[${nid}] positions=${positions.length} source=${source} config_ok=${config !== null} (sample routes: ${sample.join(", ") || "none"})`
      );
    })
  );

  // 4. Pour chaque favori : un bus de la ligne est-il « à 1 arrêt » de l'arrêt
  //    de départ, c.-à-d. son arrêt le plus proche (GPS) est l'arrêt précédent
  //    (stop_sequence N-1) dans le motif du trajet ?
  //    - Si l'arrêt de départ est le 1er du motif → pas de notif.
  //    - On matche les bus par route_id (pas trip_id : le trip_id GTFS encode le
  //      service/horaire et change selon l'heure et le jour).
  // Détecte par réseau si le flux temps réel expose des trip_id exploitables,
  // c.-à-d. des identifiants qui existent dans la table statique `trips`. Si oui
  // → matching STRICT par course (notif liée au trip_id du favori) ; sinon →
  // repli route. Signal STABLE (basé sur le format des id, pas sur l'horaire) :
  // on échantillonne les trip_id du flux et on regarde s'ils existent dans
  // `trips` (en brut ET en forme normalisée, car certains flux préfixent).
  const networkSupportsTrip = new Map<string, boolean>();
  await Promise.all(
    [...positionsByNetwork.entries()].map(async ([nid, index]) => {
      const raw = [...new Set(index.all.map((v) => v.tripId).filter(Boolean))];
      if (raw.length === 0) {
        networkSupportsTrip.set(nid, false);
        return;
      }
      const candidates = [...new Set(
        raw.flatMap((t) => {
          const n = normalizeId(t);
          return n && n !== t ? [t, n] : [t];
        })
      )].slice(0, 40);
      const { data: tripRows } = await supabase
        .from("trips")
        .select("trip_id")
        .eq("network_id", nid)
        .in("trip_id", candidates)
        .limit(1);
      networkSupportsTrip.set(nid, (tripRows?.length ?? 0) > 0);
    })
  );

  const today = new Date().toISOString().slice(0, 10);
  let notified = 0;
  const favDebug: Array<Record<string, unknown>> = [];
  const patternCache = new Map<string, PatternStop[]>();

  for (const fav of favs) {
    if (!connectPlusEligible.has(fav.user_id)) {
      if (debugUserId) {
        favDebug.push({
          network_id: fav.network_id,
          route_id: fav.route_id,
          departure_stop_id: fav.departure_stop_id,
          reason: "connect_plus_required",
        });
      }
      continue;
    }
    if (!approachingEnabled.has(fav.user_id)) {
      if (debugUserId) {
        favDebug.push({
          network_id: fav.network_id,
          route_id: fav.route_id,
          departure_stop_id: fav.departure_stop_id,
          reason: "notification_pref_disabled",
        });
      }
      continue;
    }

    const index = positionsByNetwork.get(fav.network_id);
    if (!index || index.all.length === 0) {
      if (debugUserId) {
        favDebug.push({
          network_id: fav.network_id,
          route_id: fav.route_id,
          departure_stop_id: fav.departure_stop_id,
          reason: index ? "no_positions_in_network" : "network_not_loaded",
        });
      }
      continue;
    }

    // Bus de la ligne actuellement en circulation
    const allRouteVehicles = vehiclesOnRoute(index, fav.route_id ?? null);
    if (allRouteVehicles.length === 0) {
      if (debugUserId) {
        const allRoutes = [...index.byRouteId.keys()];
        favDebug.push({
          network_id: fav.network_id,
          route_id: fav.route_id,
          departure_stop_id: fav.departure_stop_id,
          reason: "no_vehicle_on_route",
          available_routes_in_feed: allRoutes.slice(0, 15),
          total_routes_in_feed: allRoutes.length,
        });
      }
      continue;
    }

    // MATCHING PAR COURSE (trip_id) : l'utilisateur ajoute une COURSE précise
    // (un trip_id via l'horaire) → il veut notifier pour CETTE course.
    //   • Si le réseau EXPOSE les trip_id des favoris (cf. networkSupportsTrip),
    //     on matche STRICTEMENT : seuls les bus dont le trip_id == celui du favori
    //     comptent. Chaque course a donc sa propre notif, à son heure ; deux
    //     courses d'une même ligne au même arrêt ne se déclenchent pas ensemble.
    //     Si la course n'est pas en circulation → pas de notif (trip_not_running).
    //   • Sinon (flux sans trip_id exploitable) → repli sur tous les bus de la
    //     ligne, pour ne pas priver l'utilisateur de notification.
    const supportsTrip = networkSupportsTrip.get(fav.network_id) === true;
    const exactTripVehicles = allRouteVehicles.filter((v) => tripMatches(v.tripId, fav.trip_id));
    const matchedByTrip = supportsTrip;
    const vehicles = supportsTrip ? exactTripVehicles : allRouteVehicles;
    if (supportsTrip && exactTripVehicles.length === 0) {
      if (debugUserId) {
        favDebug.push({
          network_id: fav.network_id,
          route_id: fav.route_id,
          departure_stop_id: fav.departure_stop_id,
          reason: "trip_not_running",
          fav_trip_id: fav.trip_id,
        });
      }
      continue;
    }

    // Motif d'arrêts du trajet (pour situer l'arrêt précédent)
    const pattern = await fetchTripPattern(
      supabase,
      patternCache,
      fav.network_id,
      fav.trip_id,
      fav.route_id ?? null,
      typeof fav.direction_id === "number" ? fav.direction_id : null,
      fav.departure_stop_id
    );
    const departureIdx = pattern.findIndex((s) => s.stopId === fav.departure_stop_id);
    if (departureIdx < 0) {
      if (debugUserId) {
        favDebug.push({
          network_id: fav.network_id,
          route_id: fav.route_id,
          departure_stop_id: fav.departure_stop_id,
          reason: pattern.length === 0 ? "no_pattern" : "departure_not_in_pattern",
        });
      }
      continue;
    }

    // L'arrêt de départ est le 1er du trajet (terminus d'origine) → pas de notif.
    if (departureIdx === 0) {
      if (debugUserId) {
        favDebug.push({
          network_id: fav.network_id,
          route_id: fav.route_id,
          departure_stop_id: fav.departure_stop_id,
          reason: "departure_is_first_stop",
        });
      }
      continue;
    }

    // Fenêtre adaptative : au plus MAX_STOPS_BEFORE arrêts avant le départ,
    // sans jamais remonter avant le 1er arrêt du trajet.
    const maxBefore = Math.min(MAX_STOPS_BEFORE, departureIdx);

    // Index du tracé par stop_id (1re occurrence) pour situer le bus via l'arrêt
    // courant déclaré par le flux temps réel (méthode privilégiée).
    const patternIdxByStop = new Map<string, number>();
    pattern.forEach((s, i) => {
      if (!patternIdxByStop.has(s.stopId)) patternIdxByStop.set(s.stopId, i);
    });

    // Pour chaque bus de la ligne, on situe sa position dans le tracé :
    //   1) via son stop_id courant (flux RT) → fiable, indépendant du GPS ;
    //   2) sinon, repli sur l'arrêt GPS le plus proche (avec garde-fou distance).
    // On retient le bus le plus IMMINENT (le moins d'arrêts avant le départ).
    let matchVehicle: VehiclePosition | null = null;
    let matchStopsBefore = Number.POSITIVE_INFINITY;
    let matchMethod = "";
    let matchDist = Number.POSITIVE_INFINITY;
    let closestIdx = -1;
    let closestStopsBefore: number | null = null;
    const nowSec = Math.floor(Date.now() / 1000);
    let staleCount = 0;
    for (const v of vehicles) {
      // Filtre fraîcheur : on ignore une position trop vieille (bus « déjà passé
      // depuis longtemps » / AVL figé). On ne juge que si le flux fournit un
      // horodatage ; sinon la position est considérée fraîche.
      if (v.timestamp != null && nowSec - v.timestamp > MAX_POSITION_AGE_S) {
        staleCount++;
        continue;
      }

      // Filtre sens : si le flux ET le favori donnent une direction, on exige
      // l'égalité (évite de compter un bus du sens opposé).
      if (
        v.directionId != null &&
        typeof fav.direction_id === "number" &&
        v.directionId !== fav.direction_id
      ) {
        continue;
      }

      let idx = -1;
      let method = "";
      let dist = Number.POSITIVE_INFINITY;

      if (v.stopId && patternIdxByStop.has(v.stopId)) {
        idx = patternIdxByStop.get(v.stopId)!;
        method = "stop_id";
        // distance informative (si coords dispo)
        const ps = pattern[idx];
        if (Number.isFinite(v.lat) && Number.isFinite(v.lon)) {
          dist = haversine(v.lat, v.lon, ps.lat, ps.lon);
        }
      } else if (Number.isFinite(v.lat) && Number.isFinite(v.lon)) {
        const nearest = nearestStopIndex(pattern, v.lat, v.lon);
        if (nearest.index >= 0 && nearest.distance <= NEAR_STOP_MAX_M) {
          idx = nearest.index;
          method = "gps";
          dist = nearest.distance;
        }
      }
      if (idx < 0) continue;

      const stopsBefore = departureIdx - idx;
      // Trace du bus le plus proche (pour debug, même hors fenêtre).
      if (closestStopsBefore === null || Math.abs(stopsBefore) < Math.abs(closestStopsBefore)) {
        closestStopsBefore = stopsBefore;
        closestIdx = idx;
      }

      if (stopsBefore < 1 || stopsBefore > maxBefore) continue;

      if (
        stopsBefore < matchStopsBefore ||
        (stopsBefore === matchStopsBefore && dist < matchDist)
      ) {
        matchVehicle = v;
        matchStopsBefore = stopsBefore;
        matchMethod = method;
        matchDist = dist;
      }
    }

    if (!matchVehicle) {
      if (debugUserId) {
        favDebug.push({
          network_id: fav.network_id,
          route_id: fav.route_id,
          departure_stop_id: fav.departure_stop_id,
          reason: "no_bus_in_window",
          departure_stop_sequence: pattern[departureIdx].seq,
          max_stops_before: maxBefore,
          closest_bus_stops_before: closestStopsBefore,
          closest_bus_stop_index: closestIdx,
          vehicles_on_route: vehicles.length,
          stale_positions_ignored: staleCount,
        });
      }
      continue;
    }

    // Arrêt où se trouve actuellement le bus (point de départ du décompte).
    const busAtStop = pattern[departureIdx - matchStopsBefore];

    console.log(
      `🚌 [${fav.network_id}] route=${fav.route_id} stop=${fav.departure_stop_id} À ${matchStopsBefore} ARRÊT(S) ` +
      `(bus@${busAtStop.stopId} via=${matchMethod}) bus_trip=${matchVehicle.tripId} user=${fav.user_id}`
    );

    // 5. Dédoublonnage adaptatif :
    //    • Mode strict (réseau trip-aware) → clé = trip_id du favori : 1 notif/jour
    //      PAR COURSE. Deux courses d'une même ligne au même arrêt notifient
    //      chacune à SON heure (matching strict → jamais en même temps).
    //    • Mode repli (flux sans trip_id) → clé = route:sens : on regroupe les
    //      doublons (mêmes ligne+arrêt+sens) en UNE notif au lieu d'en envoyer
    //      plusieurs identiques.
    //    departure_stop_id est déjà une colonne de la clé.
    //    On VÉRIFIE d'abord (SELECT) sans réserver : la ligne de dédoublonnage
    //    n'est écrite qu'APRÈS une livraison réussie (cf. plus bas), afin qu'un
    //    échec d'envoi ne bloque pas la notification le reste de la journée.
    const dedupTripId = supportsTrip
      ? fav.trip_id
      : `${fav.route_id ?? "?"}:dir${fav.direction_id ?? "?"}`;
    const { data: existingDedup } = await supabase
      .from("bus_approach_dedup")
      .select("id")
      .eq("user_id", fav.user_id)
      .eq("trip_id", dedupTripId)
      .eq("departure_stop_id", fav.departure_stop_id)
      .eq("notified_date", today)
      .maybeSingle();

    if (existingDedup) {
      if (debugUserId) {
        favDebug.push({
          network_id: fav.network_id,
          route_id: fav.route_id,
          departure_stop_id: fav.departure_stop_id,
          reason: "already_notified_today",
        });
      }
      continue;
    }

    const lineName = fav.route_short_name ?? fav.route_id ?? "?";
    const networkName = networkNames.get(fav.network_id) ?? fav.network_id;
    const stopName = fav.departure_stop_name ?? fav.departure_stop_id;
    const arretLabel = matchStopsBefore === 1 ? "1 arrêt" : `${matchStopsBefore} arrêts`;
    const title = "Votre bus arrive bientôt !";
    const body = `Un bus de la ligne ${lineName} du réseau ${networkName} est à ${arretLabel} de votre départ de votre arrêt « ${stopName} ».`;
    const pushData = {
      type: "bus_approaching",
      network_id: fav.network_id,
      route_id: fav.route_id ?? "",
      trip_id: fav.trip_id,
      stop_id: fav.departure_stop_id,
    };

    // Tente l'envoi AVANT de valider quoi que ce soit.
    const currentBadge = await readBadgeCount(fav.user_id, supabase);
    const { tokens, sent, errors } = await deliverPush(
      fav.user_id,
      title,
      body,
      pushData,
      supabase,
      currentBadge + 1
    );

    // On ne valide (inbox + badge + dédoublonnage) que si :
    //   - aucun appareil iOS (rien à livrer aujourd'hui → on enregistre 1x pour
    //     l'inbox in-app et on évite de re-traiter en boucle), OU
    //   - au moins un push a été livré.
    // Sinon (appareils présents mais tous les envois ont échoué) → on NE valide
    // PAS : la notification sera retentée à la minute suivante.
    const shouldCommit = tokens === 0 || sent > 0;
    if (!shouldCommit) {
      console.log(
        `   ↳ échec livraison (tokens=${tokens} sent=0) → retry prochain tick user=${fav.user_id}`
      );
      if (debugUserId) {
        favDebug.push({
          network_id: fav.network_id,
          route_id: fav.route_id,
          departure_stop_id: fav.departure_stop_id,
          reason: "delivery_failed_will_retry",
          tokens,
          apns_sent: sent,
          apns_errors: errors.slice(0, 3),
        });
      }
      continue;
    }

    // Validation : inbox + badge + dédoublonnage.
    await supabase.from("user_notifications").insert({
      user_id: fav.user_id,
      title,
      body,
      type: pushData.type,
      network_id: pushData.network_id,
      route_id: pushData.route_id,
      trip_id: pushData.trip_id,
      is_read: false,
    });
    await supabase.rpc("increment_user_badge", { p_user_id: fav.user_id });
    await supabase.from("bus_approach_dedup").insert({
      user_id: fav.user_id,
      network_id: fav.network_id,
      trip_id: dedupTripId,
      departure_stop_id: fav.departure_stop_id,
      notified_date: today,
    });

    console.log(
      `   ↳ APNs sent=${sent}/${tokens} user=${fav.user_id} route=${fav.route_id} stop=${fav.departure_stop_id}`
    );
    if (debugUserId) {
      favDebug.push({
        network_id: fav.network_id,
        route_id: fav.route_id,
        departure_stop_id: fav.departure_stop_id,
        reason: "notified",
        matched_by_trip: matchedByTrip,
        stops_before: matchStopsBefore,
        method: matchMethod,
        bus_at_stop_id: busAtStop.stopId,
        bus_at_stop_name: busAtStop.name,
        bus_current_status: matchVehicle.currentStatus,
        bus_at_stop_distance_m: Number.isFinite(matchDist) ? Math.round(matchDist) : null,
        bus_position_age_s:
          matchVehicle.timestamp != null
            ? Math.max(0, Math.floor(Date.now() / 1000) - matchVehicle.timestamp)
            : null,
        bus_trip: matchVehicle.tripId,
        tokens,
        apns_sent: sent,
      });
    }
    notified++;
  }

  const elapsedMs = Date.now() - startedAt;
  console.log(`✅ checked=${favs.length} networks=${networkIds.length} notified=${notified} (${elapsedMs}ms)`);

  return new Response(
    JSON.stringify({
      checked: favs.length,
      networks: networkIds.length,
      notified,
      networks_debug: networkDebug,
      favorites_debug: debugUserId ? favDebug : undefined,
    }),
    { status: 200, headers: { "Content-Type": "application/json" } }
  );
}

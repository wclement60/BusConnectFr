// Supabase Edge Function : notify-network-banner-alert
// Déclenchée par un trigger SQL sur INSERT / UPDATE de `alert_reseau`
// quand une alerte bandeau est publiée (etat = 1).
//
// Notifie tous les utilisateurs qui ont le réseau en favori (`favorite_networks`).
//
// Variables d'environnement (identiques à notify-trip-cancellation) :
//   SUPABASE_URL, SB_SERVICE_KEY, APNS_KEY_ID, APNS_TEAM_ID,
//   APNS_PRIVATE_KEY, APNS_BUNDLE_ID
// Optionnel — reformulation IA gratuite via Google Gemini (fallback auto si absent) :
//   GEMINI_API_KEY   → https://aistudio.google.com/apikey

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { encode as base64url } from "https://deno.land/std@0.177.0/encoding/base64url.ts";
import {
  normalizedNetworkId,
  resolveNetworkDisplayName,
} from "../_shared/networkDisplayName.ts";
import {
  dedupeTokensByUserDevice,
  sendFcmPush,
  type DeviceTokenRow,
} from "../_shared/pushDelivery.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_KEY = Deno.env.get("SB_SERVICE_KEY")!;
const APNS_KEY_ID = Deno.env.get("APNS_KEY_ID")!;
const APNS_TEAM_ID = Deno.env.get("APNS_TEAM_ID")!;
const APNS_PRIVATE_KEY = Deno.env.get("APNS_PRIVATE_KEY")!;
const APNS_BUNDLE_ID = Deno.env.get("APNS_BUNDLE_ID")!;
const GEMINI_API_KEY = Deno.env.get("GEMINI_API_KEY") ?? "";
const GEMINI_MODELS = [
  "gemini-flash-lite-latest",
  "gemini-2.5-flash-lite",
];
const GEMINI_TIMEOUT_MS = 2500;
const APNS_HOSTS_ORDERED = [
  "https://api.push.apple.com",
  "https://api.sandbox.push.apple.com",
];

const USER_ID_CHUNK = 80;
const TOKEN_USER_CHUNK = 40;
const INBOX_BATCH = 200;
const NOTIF_TITLE_MAX = 60;
const NOTIF_BODY_MAX = 75;

type NotificationCopy = { title: string; body: string; source: "gemini" | "summary" | "original" };

const NOTIFICATION_TOPICS = [
  "GRÈVE",
  "TRAVAUX",
  "PERTURBATION",
  "LIGNE SUPPRIMÉE",
  "ARRÊT MODIFIÉ",
  "ÉVÉNEMENT",
  "INFORMATION",
] as const;

type NotificationTopic = (typeof NOTIFICATION_TOPICS)[number];

const GEMINI_SUMMARIZE_INSTRUCTION = `Tu reformules une alerte transport pour une notification push iOS.
Réponds UNIQUEMENT en JSON valide: {"topic":"...","body":"..."}.

topic — choisis EXACTEMENT une valeur parmi:
- GRÈVE : grève, mouvement social, préavis de grève des agents UNIQUEMENT
- TRAVAUX : travaux, voirie, chantier, coupure de route pour travaux
- PERTURBATION : retards, incident technique, panne, trafic perturbé sans cause sociale
- LIGNE SUPPRIMÉE : une LIGNE entière disparaît, est supprimée, ne circule plus (pas un arrêt)
- ARRÊT MODIFIÉ : UN ARRÊT n'est plus desservi, déviation, itinéraire modifié — JAMAIS pour une ligne entière
- ÉVÉNEMENT : événement sportif, course, marathon, festival, fête, concert, marché, cérémonie
- INFORMATION : info générale sans perturbation claire

Règles topic (critiques):
- Ne JAMAIS mettre ARRÊT MODIFIÉ pour « suppression de la ligne », « ligne supprimée », « fin de ligne »
- Ne JAMAIS mettre GRÈVE pour un événement sportif, festival, travaux, accident ou intempéries
- "manifestation" = GRÈVE seulement si manifestation sociale / syndicale explicite, pas événement sportif
- Si plusieurs causes, privilégie la cause principale (ex. événement sportif → ÉVÉNEMENT même s'il y a des retards)
- Ignore un titre admin trompeur si le message dit autre chose

body — une phrase ultra-courte, max 75 caractères (espaces inclus):
- Ne pas répéter le nom du réseau (déjà dans le titre push)
- Une seule info clé : arrêts concernés OU lignes + date si indispensable
- Garder les noms de lignes exacts (A, B, C1, Aire'Bus…)
- Ne pas inventer grève, travaux ou cause absente du texte source
- Ton direct, sans guillemets ni emoji

Exemples:
{"topic":"LIGNE SUPPRIMÉE","body":"Ligne Aire'Bus supprimée au 1er octobre 2026"}
{"topic":"ARRÊT MODIFIÉ","body":"Arrêt Saultemont non desservi dès le 1er septembre, ligne C"}
{"topic":"ÉVÉNEMENT","body":"Événement sportif Creil, arrêts Gambetta-Carnot non desservis, lignes A B C1 C2 D"}
{"topic":"TRAVAUX","body":"Collège Aubrac fermé dès juillet, lignes A1 A2 C"}
{"topic":"GRÈVE","body":"Grève mardi, lignes A B perturbées"}`;

function normalizeSpaces(value: string): string {
  return value.replace(/\s+/g, " ").trim();
}

function clampText(value: string, max: number): string {
  const trimmed = normalizeSpaces(value);
  if (trimmed.length <= max) return trimmed;
  const slice = trimmed.slice(0, max - 1);
  const lastSpace = slice.lastIndexOf(" ");
  const cut = lastSpace > max * 0.55 ? slice.slice(0, lastSpace) : slice;
  return `${cut.trim()}…`;
}

function stripLeadingDatePrefix(value: string): string {
  return normalizeSpaces(
    value
      .replace(/^(Du|Le|À partir du|Des le|Dès le)\s+[\d./\s\-–—au]+(?:\s*[-–—:]\s*)?/i, "")
      .replace(/^\([^)]{1,80}\)\s*/, "")
      .replace(/^[\-–—:\s]+/, "")
  );
}

function formatNotificationTitle(networkDisplayName: string, topicLabel: string): string {
  const net = clampText(networkDisplayName, NOTIF_TITLE_MAX - topicLabel.length - 3);
  return `${net} - ${topicLabel}`;
}

function isSocialStrikeContext(lower: string): boolean {
  if (/mouvement social|pr[ée]avis de gr[èe]ve|gr[èe]ve(?:\s|$|[,.)])/i.test(lower)) return true;
  // Manifestation = grève seulement si contexte social, pas sportif/culturel
  if (/manifestation/.test(lower)) {
    if (/sportiv|course|marathon|festival|concert|f[êe]te|c[ée]r[ée]monie|d[ée]fil[ée]/.test(lower)) {
      return false;
    }
    return /syndic|social|gr[èe]ve|revendic/.test(lower) || !/sportiv|[ée]v[ée]nement/.test(lower);
  }
  return false;
}

function detectTopicLabel(alertName: string, alertMessage: string): NotificationTopic {
  const lower = normalizeSpaces(`${alertName} ${alertMessage}`).toLowerCase();

  if (
    /[ée]v[ée]nement sportif|course(?:\s|$)|marathon|semi[- ]marathon|triathlon|cyclisme|football|rugby|comp[ée]tition sportive|match(?:\s|$)/.test(
      lower
    ) ||
    (/[ée]v[ée]nement|festival|concert|f[êe]te foraine|march[ée]|c[ée]r[ée]monie/.test(lower) &&
      !isSocialStrikeContext(lower))
  ) {
    return "ÉVÉNEMENT";
  }
  if (isSocialStrikeContext(lower)) return "GRÈVE";
  if (/travaux|voirie|chantier|assainissement|r[ée]fection/.test(lower)) return "TRAVAUX";
  if (
    /suppression d[ée]finitive|ligne\s+\S[\s\S]{0,40}(?:supprim|ne circule plus|n['’]existe plus)|supprim(?:e|er|ée|ées)?(?:\s+d[ée]finitivement)?\s+(?:de\s+)?(?:la\s+)?ligne/.test(
      lower
    )
  ) {
    return "LIGNE SUPPRIMÉE";
  }
  if (
    /arr[êe]t.+(?:non desservi|pas desservi|plus desservi)|non desservi|pas desservi|plus desservi|deviation|d[ée]vi(?:ation|e)|itin[ée]raire modifi/.test(
      lower
    )
  ) {
    return "ARRÊT MODIFIÉ";
  }
  if (/retard|perturb|interromp|incident|panne|ralenti/.test(lower)) return "PERTURBATION";
  return "INFORMATION";
}

function normalizeTopicLabel(value: unknown): NotificationTopic | null {
  if (typeof value !== "string") return null;
  const normalized = normalizeSpaces(value).toUpperCase();
  const match = NOTIFICATION_TOPICS.find((topic) => topic === normalized);
  return match ?? null;
}

function finalizeNotificationCopy(
  networkName: string,
  alertName: string,
  alertMessage: string,
  body: string,
  source: NotificationCopy["source"],
  topicOverride?: NotificationTopic
): NotificationCopy {
  const topic = topicOverride ?? detectTopicLabel(alertName, alertMessage);
  return {
    title: formatNotificationTitle(networkName, topic),
    body: clampText(body, NOTIF_BODY_MAX),
    source,
  };
}

function extractLines(...texts: string[]): string | null {
  for (const text of texts) {
    const match = text.match(
      /\blignes?\s+([A-Z0-9][A-Za-z0-9\s, et\-–]+?)(?=\s*[.:;–—\-]|$|\s+(?:ne|sera|sont|est|sur|en raison))/i
    );
    if (!match?.[1]) continue;
    const lines = match[1]
      .replace(/\s+(et|ou)\s+/gi, ", ")
      .replace(/\s*,\s*/g, ", ")
      .replace(/\s+/g, " ")
      .trim();
    if (lines.length > 0) return clampText(lines, 32);
  }
  return null;
}

function extractStopName(...texts: string[]): string | null {
  for (const text of texts) {
    const match = text.match(
      /arr[êe]t\s+([A-ZÉÈÀÊËÎÏÔÙÜÇ0-9][A-Za-zÉÈÀêëîïôùüç0-9\s'\-–]+?)(?=\s+ne\s+|\s+n['']|\s*,|\s*\.|\s+sera|\s+est|\s+plus)/i
    );
    if (match?.[1]) return normalizeSpaces(match[1]);
  }
  return null;
}

function extractWhen(text: string): string | null {
  const paren = text.match(/\(([^)]+)\)/)?.[1]?.trim();
  if (paren && /(partir|dès|jusqu|janv|févr|mars|avr|mai|juin|juil|août|sept|oct|nov|déc|\d)/i.test(paren)) {
    return paren.replace(/^à partir de\s+/i, "Dès ");
  }
  const inline = text.match(/(?:à partir de|dès le|jusqu'au|du)\s+([^.,;]+)/i)?.[1]?.trim();
  return inline ? clampText(inline, 28) : null;
}

function summarizeNotificationCopy(
  networkName: string,
  alertName: string,
  alertMessage: string
): NotificationCopy {
  const rawMessage = alertMessage.length > 0 ? alertMessage : alertName;
  const combined = normalizeSpaces(`${alertName}. ${rawMessage}`);
  const lower = combined.toLowerCase();

  const lines = extractLines(alertName, rawMessage);
  const stopName = extractStopName(rawMessage, alertName);
  const when = extractWhen(alertName) ?? extractWhen(rawMessage);
  const whenShort = when ? ` ${when.toLowerCase()}` : "";

  let body: string;
  if (detectTopicLabel(alertName, alertMessage) === "LIGNE SUPPRIMÉE") {
    const lineLabel = lines || extractLines(alertName, rawMessage) || "la ligne";
    const dateBit = whenShort || "";
    body = `Ligne ${lineLabel} supprimée${dateBit}`;
  } else if (stopName && /non desservi|plus desservi/.test(lower)) {
    body = `${stopName} fermé${whenShort}`;
    if (lines) {
      const withLines = `${body}, lignes ${lines}`;
      body = withLines.length <= NOTIF_BODY_MAX ? withLines : body;
    }
  } else if (/travaux|voirie|chantier/.test(lower)) {
    if (stopName) {
      body = `${stopName} fermé${whenShort}`;
      if (lines) {
        const withLines = `${body}, lignes ${lines}`;
        body = withLines.length <= NOTIF_BODY_MAX ? withLines : body;
      }
    } else {
      body = lines
        ? `Travaux lignes ${lines}${whenShort}`
        : `Travaux en cours${whenShort}`;
    }
  } else if (/[ée]v[ée]nement sportif|course|marathon|festival|concert/.test(lower)) {
    body = lines
      ? `Événement, lignes ${lines} perturbées${whenShort}`
      : clampText(stripLeadingDatePrefix(rawMessage), NOTIF_BODY_MAX);
  } else if (/retard|perturb|incident/.test(lower)) {
    body = lines
      ? `Perturbation lignes ${lines}${whenShort}`
      : `Perturbation en cours${whenShort}`;
  } else {
    body = clampText(stripLeadingDatePrefix(rawMessage), NOTIF_BODY_MAX);
  }

  body = clampText(body, NOTIF_BODY_MAX);
  return finalizeNotificationCopy(networkName, alertName, alertMessage, body, "summary");
}

async function geminiNotificationCopy(
  networkName: string,
  alertName: string,
  alertMessage: string
): Promise<NotificationCopy | null> {
  if (!GEMINI_API_KEY) return null;

  const prompt =
    `${GEMINI_SUMMARIZE_INSTRUCTION}\n\nRéseau: ${networkName}\nTitre admin: ${alertName}\nMessage: ${alertMessage || alertName}`;

  for (const model of GEMINI_MODELS) {
    const url =
      `https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent?key=${GEMINI_API_KEY}`;

    try {
      const res = await fetch(url, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          contents: [{ parts: [{ text: prompt }] }],
          generationConfig: {
            temperature: 0.1,
            maxOutputTokens: 120,
            responseMimeType: "application/json",
          },
        }),
        signal: AbortSignal.timeout(GEMINI_TIMEOUT_MS),
      });

      if (!res.ok) {
        const err = await res.text();
        console.warn(`Gemini [${model}] failed:`, err.slice(0, 200));
        continue;
      }

      const data = await res.json();
      const rawText = data?.candidates?.[0]?.content?.parts?.[0]?.text;
      if (!rawText) continue;

      const parsed = JSON.parse(rawText) as { topic?: string; body?: string };
      if (!parsed.body) continue;

      const body = normalizeSpaces(parsed.body);
      if (body.length > NOTIF_BODY_MAX) {
        console.warn(`Gemini [${model}] body too long (${body.length}), skipping`);
        continue;
      }

      const localTopic = detectTopicLabel(alertName, alertMessage);
      let topic = normalizeTopicLabel(parsed.topic) ?? localTopic;
      if (topic === "GRÈVE" && localTopic !== "GRÈVE") topic = localTopic;
      if (topic === "ARRÊT MODIFIÉ" && localTopic === "LIGNE SUPPRIMÉE") {
        topic = "LIGNE SUPPRIMÉE";
      }

      console.log(`✨ Gemini reformulation via ${model} (${topic})`);
      return finalizeNotificationCopy(
        networkName,
        alertName,
        alertMessage,
        body,
        "gemini",
        topic
      );
    } catch (error) {
      console.warn(`Gemini [${model}] error:`, error);
    }
  }

  return null;
}

async function buildNotificationCopy(
  networkName: string,
  alertName: string,
  alertMessage: string
): Promise<NotificationCopy> {
  const fallback = summarizeNotificationCopy(networkName, alertName, alertMessage);
  const geminiCopy = await geminiNotificationCopy(networkName, alertName, alertMessage);
  if (geminiCopy) return geminiCopy;
  return fallback;
}

function chunk<T>(items: T[], size: number): T[][] {
  const out: T[][] = [];
  for (let i = 0; i < items.length; i += size) {
    out.push(items.slice(i, i + size));
  }
  return out;
}

/** PostgREST plafonne à 1000 lignes par défaut — pagination obligatoire pour les gros réseaux (ex. 60OM). */
const PAGE_SIZE = 1000;

async function fetchAllUserIds(
  supabase: ReturnType<typeof createClient>,
  table: "favorite_networks" | "favorite_lines",
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  applyFilter: (query: any) => any
): Promise<string[]> {
  const userIds = new Set<string>();
  let offset = 0;
  while (true) {
    const base = supabase.from(table).select("user_id").range(offset, offset + PAGE_SIZE - 1);
    const { data, error } = await applyFilter(base);
    if (error) {
      console.error(`${table} paginated fetch error:`, error.message);
      break;
    }
    const rows = data ?? [];
    for (const row of rows) {
      if (row.user_id) userIds.add(row.user_id as string);
    }
    if (rows.length < PAGE_SIZE) break;
    offset += PAGE_SIZE;
  }
  return [...userIds];
}

/** Utilisateurs ayant le réseau en favori (match exact ou normalisé, insensible à la casse). */
async function fetchFavoriteNetworkUserIds(
  supabase: ReturnType<typeof createClient>,
  networkId: string
): Promise<string[]> {
  const canonical = normalizedNetworkId(networkId);
  const userIds = new Set<string>();

  const queries = [
    (q: ReturnType<typeof supabase.from>) => q.eq("network_id", networkId.trim()),
    (q: ReturnType<typeof supabase.from>) => q.eq("network_id", canonical),
    (q: ReturnType<typeof supabase.from>) => q.ilike("network_id", canonical),
    (q: ReturnType<typeof supabase.from>) => q.ilike("network_id", `${canonical}:%`),
  ];

  const pages = await Promise.all(
    queries.map((apply) => fetchAllUserIds(supabase, "favorite_networks", apply))
  );
  for (const page of pages) {
    for (const id of page) userIds.add(id);
  }

  return [...userIds];
}

/** Utilisateurs ayant au moins une ligne favorite sur ce réseau (même logique de match). */
async function fetchFavoriteLineUserIdsForNetwork(
  supabase: ReturnType<typeof createClient>,
  networkId: string
): Promise<string[]> {
  const canonical = normalizedNetworkId(networkId);
  const userIds = new Set<string>();

  const queries = [
    (q: ReturnType<typeof supabase.from>) => q.eq("network_id", networkId.trim()),
    (q: ReturnType<typeof supabase.from>) => q.eq("network_id", canonical),
    (q: ReturnType<typeof supabase.from>) => q.ilike("network_id", canonical),
    (q: ReturnType<typeof supabase.from>) => q.ilike("network_id", `${canonical}:%`),
  ];

  const pages = await Promise.all(
    queries.map((apply) => fetchAllUserIds(supabase, "favorite_lines", apply))
  );
  for (const page of pages) {
    for (const id of page) userIds.add(id);
  }

  return [...userIds];
}

/** Réseau favori OU au moins une ligne favorite sur ce réseau. */
async function fetchUsersForNetworkAlert(
  supabase: ReturnType<typeof createClient>,
  networkId: string
): Promise<{ userIds: string[]; fromNetworks: number; fromLines: number }> {
  const [networkUsers, lineUsers] = await Promise.all([
    fetchFavoriteNetworkUserIds(supabase, networkId),
    fetchFavoriteLineUserIdsForNetwork(supabase, networkId),
  ]);
  const networkSet = new Set(networkUsers);
  const lineOnly = lineUsers.filter((id) => !networkSet.has(id));
  const userIds = [...new Set([...networkUsers, ...lineUsers])];
  return {
    userIds,
    fromNetworks: networkUsers.length,
    fromLines: lineOnly.length,
  };
}

async function fetchPushTokensForUsers(
  supabase: ReturnType<typeof createClient>,
  userIds: string[]
): Promise<DeviceTokenRow[]> {
  const rows: DeviceTokenRow[] = [];
  for (const ids of chunk(userIds, USER_ID_CHUNK)) {
    const { data, error } = await supabase
      .from("device_tokens")
      .select("token, user_id, device_id, updated_at, platform")
      .in("user_id", ids)
      .in("platform", ["ios", "android"]);
    if (error) {
      console.error("device_tokens fetch error:", error.message);
      continue;
    }
    if (data) rows.push(...(data as DeviceTokenRow[]));
  }
  return rows;
}

type NotificationPrefColumn =
  | "notify_trip_delay"
  | "notify_bus_approaching"
  | "notify_network_alerts";

async function filterUsersByNotificationPref(
  supabase: ReturnType<typeof createClient>,
  userIds: string[],
  column: NotificationPrefColumn
): Promise<string[]> {
  if (userIds.length === 0) return [];
  const disabled = new Set<string>();
  for (const ids of chunk(userIds, USER_ID_CHUNK)) {
    const { data: rows, error } = await supabase
      .from("user_preferences")
      .select(`user_id, ${column}`)
      .in("user_id", ids);
    if (error) {
      console.error(`user_preferences.${column} fetch error:`, error.message);
      continue;
    }
    for (const row of rows ?? []) {
      if (row[column] === false) disabled.add(row.user_id as string);
    }
  }
  return userIds.filter((id) => !disabled.has(id));
}

async function storeInboxNotifications(
  supabase: ReturnType<typeof createClient>,
  userIds: string[],
  alertId: number,
  networkId: string,
  title: string,
  body: string
): Promise<number> {
  let stored = 0;
  const now = new Date().toISOString();
  const rows = userIds.map((userId) => ({
    user_id: userId,
    title,
    body,
    type: "network_banner_alert",
    network_id: networkId,
    banner_alert_id: alertId,
    is_read: false,
    created_at: now,
  }));

  for (const batch of chunk(rows, INBOX_BATCH)) {
    const { error } = await supabase.from("user_notifications").upsert(batch, {
      onConflict: "user_id,banner_alert_id",
      ignoreDuplicates: false,
    });
    if (error) {
      console.error("user_notifications upsert error:", error.message);
    } else {
      stored += batch.length;
    }
  }
  return stored;
}

// ─── JWT APNs ────────────────────────────────────────────────────────────────

let memoryJwt: { jwt: string; windowStart: number } | null = null;

async function getApnsJwt(supabase: ReturnType<typeof createClient>): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  const windowStart = Math.floor(now / (20 * 60)) * (20 * 60);

  if (memoryJwt && memoryJwt.windowStart === windowStart) {
    return memoryJwt.jwt;
  }

  const { data: row } = await supabase
    .from("apns_jwt_cache")
    .select("jwt, window_start")
    .eq("id", 1)
    .single();

  if (row && row.window_start === windowStart && row.jwt) {
    memoryJwt = { jwt: row.jwt, windowStart };
    return row.jwt;
  }

  const iat = windowStart;
  const header = { alg: "ES256", kid: APNS_KEY_ID };
  const payload = { iss: APNS_TEAM_ID, iat };

  const enc = new TextEncoder();
  const toSign =
    base64url(enc.encode(JSON.stringify(header))) +
    "." +
    base64url(enc.encode(JSON.stringify(payload)));

  const pemBody = APNS_PRIVATE_KEY.replace(/-----[^-]+-----/g, "").replace(/\s/g, "");
  const keyData = Uint8Array.from(atob(pemBody), (c) => c.charCodeAt(0));
  const cryptoKey = await crypto.subtle.importKey(
    "pkcs8",
    keyData.buffer,
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"]
  );
  const sig = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    cryptoKey,
    enc.encode(toSign)
  );
  const token = toSign + "." + base64url(new Uint8Array(sig));

  await supabase
    .from("apns_jwt_cache")
    .upsert({ id: 1, jwt: token, window_start: windowStart });

  memoryJwt = { jwt: token, windowStart };
  return token;
}

// ─── Envoi APNs ──────────────────────────────────────────────────────────────

async function sendPush(
  deviceToken: string,
  platform: string,
  title: string,
  body: string,
  data: Record<string, string>,
  supabase: ReturnType<typeof createClient>,
  badge: number = 1
): Promise<boolean> {
  if (platform === "android") {
    return sendFcmPush(deviceToken, title, body, data, supabase, badge);
  }

  const jwt = await getApnsJwt(supabase);

  const payload = {
    aps: {
      alert: { title, body },
      sound: "default",
      badge,
      "mutable-content": 1,
    },
    ...data,
  };

  let tokenIsInvalid = false;

  for (const host of APNS_HOSTS_ORDERED) {
    const url = `${host}/3/device/${deviceToken}`;
    for (let attempt = 1; attempt <= 3; attempt++) {
      try {
        const res = await fetch(url, {
          method: "POST",
          headers: {
            authorization: `bearer ${jwt}`,
            "apns-topic": APNS_BUNDLE_ID,
            "apns-push-type": "alert",
            "apns-priority": "10",
            "apns-collapse-id": `${data.alert_id || "banner"}-${data.sent_at || "now"}`,
            "content-type": "application/json",
          },
          body: JSON.stringify(payload),
        });
        if (res.ok) return true;
        const err = await res.text();
        if (err.includes("BadDeviceToken") || err.includes("Unregistered")) {
          tokenIsInvalid = true;
          break;
        }
        if (res.status === 429 || res.status >= 500) {
          await new Promise((r) => setTimeout(r, 250 * attempt));
          continue;
        }
        console.error(`APNs [${host}] error for token ${deviceToken.slice(0, 8)}…: ${err}`);
        return false;
      } catch (e) {
        console.error(`APNs [${host}] fetch error: ${e}`);
        await new Promise((r) => setTimeout(r, 200 * attempt));
      }
    }
  }

  if (tokenIsInvalid) {
    await supabase.from("device_tokens").delete().eq("token", deviceToken);
    console.log(`🗑️ Token invalide supprimé: ${deviceToken.slice(0, 8)}…`);
  }

  return false;
}

async function fetchTokenRowsForUsers(
  supabase: ReturnType<typeof createClient>,
  userIds: string[]
): Promise<DeviceTokenRow[]> {
  if (userIds.length === 0) return [];
  if (userIds.length > TOKEN_USER_CHUNK) {
    const parts = await Promise.all(
      chunk(userIds, TOKEN_USER_CHUNK).map((ids) =>
        fetchTokenRowsForUsers(supabase, ids)
      )
    );
    return parts.flat();
  }

  const rows: DeviceTokenRow[] = [];
  let offset = 0;
  while (true) {
    const { data, error } = await supabase
      .from("device_tokens")
      .select("token, user_id, device_id, updated_at, platform")
      .in("user_id", userIds)
      .in("platform", ["ios", "android"])
      .range(offset, offset + 999);
    if (error) {
      if (userIds.length > 10) {
        const mid = Math.ceil(userIds.length / 2);
        console.warn(
          `device_tokens split ${userIds.length} → ${mid}+${userIds.length - mid}: ${error.message}`
        );
        const [a, b] = await Promise.all([
          fetchTokenRowsForUsers(supabase, userIds.slice(0, mid)),
          fetchTokenRowsForUsers(supabase, userIds.slice(mid)),
        ]);
        return [...a, ...b];
      }
      console.error("device_tokens fetch error:", error.message, "users", userIds.length);
      break;
    }
    const page = (data as DeviceTokenRow[]) || [];
    rows.push(...page);
    if (page.length < 1000) break;
    offset += 1000;
  }
  return rows;
}

/** Envoie à tous les destinataires, paquet par paquet, sans s'arrêter au premier. */
async function sendPushesAsSoonAsPossible(
  supabase: ReturnType<typeof createClient>,
  userIds: string[],
  title: string,
  body: string,
  pushData: Record<string, string>
): Promise<{ sent: number; usersWithTokens: number; chunks: number }> {
  const PUSH_BATCH = 40;
  let sent = 0;
  let usersWithTokens = 0;
  const groups = chunk(userIds, TOKEN_USER_CHUNK);
  try {
    await getApnsJwt(supabase);
  } catch (e) {
    console.error("APNs JWT warmup error:", e);
  }

  for (let i = 0; i < groups.length; i++) {
    const ids = groups[i]!;
    const tokenRows = await fetchTokenRowsForUsers(supabase, ids);
    const tokensByUser = dedupeTokensByUserDevice(tokenRows);
    usersWithTokens += tokensByUser.size;
    console.log(
      `📤 chunk ${i + 1}/${groups.length}: ${ids.length} users, ${tokensByUser.size} with tokens`
    );
    if (tokensByUser.size === 0) continue;

    for (const batch of chunk([...tokensByUser.entries()], PUSH_BATCH)) {
      const results = await Promise.allSettled(
        batch.map(async ([userId, tokens]) => {
          void supabase.rpc("increment_user_badge", { p_user_id: userId });
          const sends = await Promise.allSettled(
            tokens.map(({ token, platform }) =>
              sendPush(token, platform, title, body, pushData, supabase, 1)
            )
          );
          return sends.filter((r) => r.status === "fulfilled" && r.value).length;
        })
      );
      sent += results.reduce(
        (acc, r) => acc + (r.status === "fulfilled" ? (r.value as number) : 0),
        0
      );
    }
  }

  console.log(`📤 done: sent=${sent} usersWithTokens=${usersWithTokens}/${userIds.length}`);
  return { sent, usersWithTokens, chunks: groups.length };
}

// ─── Handler principal ────────────────────────────────────────────────────────

Deno.serve(async (req) => {
  if (req.method !== "POST") {
    return new Response("Method Not Allowed", { status: 405 });
  }

  const { type, record, old_record, only_user_id } = await req.json();
  if (!record) {
    return new Response("No record", { status: 200 });
  }

  const etat = Number(record.etat ?? 0);
  if (etat !== 1) {
    return new Response("Not active", { status: 200 });
  }
  const now = Date.now();
  if (record.enabled === false) {
    return new Response("Disabled", { status: 200 });
  }
  if (record.starts_at && new Date(record.starts_at).getTime() > now) {
    return new Response("Scheduled, not started", { status: 200 });
  }
  if (record.expires_at && new Date(record.expires_at).getTime() <= now) {
    return new Response("Expired", { status: 200 });
  }

  // Notifier uniquement à la publication (INSERT actif ou réactivation 0 → 1)
  if (type === "UPDATE") {
    const oldEtat = Number(old_record?.etat ?? 0);
    if (oldEtat === 1) {
      return new Response("Already active, no publish event", { status: 200 });
    }
  } else if (type !== "INSERT") {
    return new Response("Ignored", { status: 200 });
  }

  const alertId = Number(record.id);
  const networkId: string = record.network_id;
  const alertName: string = (record.nom ?? "Alerte réseau").trim();
  const alertMessage: string = (record.message ?? "").trim();

  console.log(`📥 Alerte réseau webhook: id=${alertId}, network=${networkId}, type=${type}`);

  if (!alertId || !networkId) {
    return new Response("Missing fields", { status: 400 });
  }

  const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_KEY);

  // Ciblage + nom du réseau en parallèle (ne pas attendre Gemini).
  const [usersResult, networkDisplayName] = await Promise.all([
    fetchUsersForNetworkAlert(supabase, networkId),
    resolveNetworkDisplayName(supabase, networkId),
  ]);
  const { userIds, fromNetworks, fromLines } = usersResult;

  if (userIds.length === 0) {
    console.log(`ℹ️ No recipients for network=${networkId} (canonical=${normalizedNetworkId(networkId)})`);
    return new Response("No matching favorites", { status: 200 });
  }
  console.log(
    `👥 Found ${userIds.length} recipient(s) for ${networkId} (${fromNetworks} réseau, ${fromLines} ligne seule)`
  );

  const eligibleUserIds = await filterUsersByNotificationPref(
    supabase,
    userIds,
    "notify_network_alerts"
  );

  let targetedUserIds = eligibleUserIds;
  const onlyUserId =
    typeof only_user_id === "string" ? only_user_id.trim() : "";
  if (onlyUserId) {
    targetedUserIds = eligibleUserIds.filter((id) => id === onlyUserId);
    if (targetedUserIds.length === 0) {
      console.log(`ℹ️ only_user_id ${onlyUserId} not eligible for this network`);
      return new Response("User not eligible", { status: 200 });
    }
  }

  if (targetedUserIds.length === 0) {
    console.log(`ℹ️ All ${userIds.length} user(s) opted out of network alerts`);
    return new Response("No eligible users", { status: 200 });
  }
  console.log(`👥 ${targetedUserIds.length}/${userIds.length} user(s) eligible for network alert`);

  const notifCopy = await buildNotificationCopy(networkDisplayName, alertName, alertMessage);
  const title = notifCopy.title;
  const body = notifCopy.body;
  console.log(`📝 Notif alerte ${alertId} (${notifCopy.source}): ${title}`);

  const pushData = {
    type: "network_banner_alert",
    network_id: networkId,
    alert_id: String(alertId),
    sent_at: String(Date.now()),
  };

  // Inbox + premier jet APNs en parallèle : le push ne attend plus l'inbox.
  const inboxPromise = storeInboxNotifications(
    supabase,
    targetedUserIds,
    alertId,
    normalizedNetworkId(networkId),
    title,
    body
  );

  const pushResult = await sendPushesAsSoonAsPossible(
    supabase,
    targetedUserIds,
    title,
    body,
    pushData
  );
  const inboxStored = await inboxPromise;
  console.log(`💾 Inbox stored for ${inboxStored}/${targetedUserIds.length} user(s)`);
  console.log(
    `✅ Alerte réseau ${alertId} : ${pushResult.sent} push(s) / ${pushResult.usersWithTokens} appareils / ${targetedUserIds.length} destinataires (inbox ${inboxStored})`
  );

  return new Response(JSON.stringify({
    sent: pushResult.sent,
    usersWithTokens: pushResult.usersWithTokens,
    chunks: pushResult.chunks,
    users: targetedUserIds.length,
    inbox: inboxStored,
    summary: notifCopy.source,
    title,
    body,
  }), {
    status: 200,
    headers: { "Content-Type": "application/json" },
  });
});

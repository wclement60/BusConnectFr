// Supabase Edge Function : notify-line-disruptions
// Poll Oise Mob + Amétis (Instant System) + Ilévia (MEL GeoServer) + IDFM.
// Pour chaque nouvelle perturbation, notifie les users qui ont une ligne
// concernée en favori.
//
// Déclenchée par pg_cron toutes les 30 s (voir migration 20260726_…_30s).
// Premier passage par source = seed (pas de push), ensuite push seulement
// pour les nouvelles alertes.
//
// Env : SUPABASE_URL, SB_SERVICE_KEY, APNS_*, FCM_SERVICE_ACCOUNT_JSON (opt.)

import { createGTFSNotificationResolver, type GTFSNotificationResolver } from "../_shared/gtfsNotificationContext.ts";
import { loadIDFMTrafficAlerts } from "../_shared/idfmTrafficAlerts.ts";
import { publishedDisruptionRoutes } from "../_shared/gtfsDisruptionRoutes.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { resolveNetworkDisplayName } from "../_shared/networkDisplayName.ts";
import {
  dedupeTokensByUserDevice,
  fetchDeviceTokensForUsers,
  isValidIosApnsToken,
  sendApnsPush,
  sendFcmPush,
} from "../_shared/pushDelivery.ts";
import { geminiReformulateLineDisruption } from "../_shared/geminiLineDisruption.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_KEY = Deno.env.get("SB_SERVICE_KEY")!;

const OISEMOB_URL =
  "https://api.oisemob.cityway.fr/disrupt/api/v1/fr/disruptions?IncludeIncomings=true";
const AMETIS_URL =
  "https://prod.instant-system.com/InstantCore/v3/networks/80/lines/disruptions";
const ILEVIA_URL =
  "https://data.lillemetropole.fr/geoserver/ogc/features/v1/collections/dsp_ilevia:perturbations/items?f=application%2Fjson&limit=500";

const USER_CHUNK = 200;
const INBOX_BATCH = 200;
const PUSH_BODY_MAX = 280;
const INBOX_BODY_MAX = 900;

type Source = "oisemob" | "ametis" | "ilevia" | "idfm";

type NormalizedDisruption = {
  source: Source;
  externalId: string;
  title: string;
  message: string;
  typeLabel: string;
  citywayNetworkId: number | null;
  tumNetworkHint: string | null;
  lineNumbers: string[];
  start: string;
  end: string;
};

// ─── Utils ───────────────────────────────────────────────────────────────────

function stripHTML(html: string): string {
  return html
    .replace(/<br\s*\/?>/gi, "\n")
    .replace(/<\/p>/gi, "\n")
    .replace(/<[^>]+>/g, "")
    .replace(/&nbsp;/g, " ")
    .replace(/&amp;/g, "&")
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/[▶►➢➔→]/g, ". ")
    .replace(/\s+/g, " ")
    .trim();
}

function truncate(text: string, max: number): string {
  const t = text.trim();
  if (t.length <= max) return t;
  return `${t.slice(0, max - 1).trimEnd()}…`;
}

function ensureSentenceEnd(text: string): string {
  const t = text.trim();
  if (!t) return t;
  if (/[.!?…]$/.test(t)) return t;
  return `${t}.`;
}

/** Coupe uniquement entre phrases complètes (pas au milieu d'une phrase). */
function truncateToSentences(text: string, max: number): string {
  const t = text.replace(/\s+/g, " ").trim();
  if (t.length <= max) return ensureSentenceEnd(t);

  const sentences =
    t.match(/[^.!?]+[.!?]+(?:\s+|$)|[^.!?]+$/g)?.map((s) => s.trim()) ?? [t];
  let out = "";
  for (const sentence of sentences) {
    const next = out ? `${out} ${sentence}` : sentence;
    if (next.length <= max) {
      out = next;
      continue;
    }
    break;
  }
  if (out) return ensureSentenceEnd(out);

  // Une seule phrase trop longue : coupe à la dernière virgule / espace, avec …
  const slice = t.slice(0, max - 1);
  const cut = Math.max(slice.lastIndexOf(", "), slice.lastIndexOf(" "));
  if (cut > max * 0.55) return `${slice.slice(0, cut).trimEnd()}…`;
  return truncate(t, max);
}

/** Remet une prose lisible (casse, ponctuation, en-têtes redondants). */
function normalizeDisruptionProse(text: string): string {
  let t = text.replace(/\s+/g, " ").trim();

  // Mots tout en majuscules → casse normale (garde les sigles courts ≤ 4)
  t = t.replace(/\b([A-ZÀÂÄÉÈÊËÎÏÔÖÙÛÜÇ]{3,})\b/g, (w) => {
    if (w.length <= 4) return w; // TOHM, LEBUS, etc.
    return w.charAt(0) + w.slice(1).toLowerCase();
  });

  // En-têtes type "TOHM Lignes A1, A2 et C Travaux"
  t = t.replace(
    /^(?:[A-Z]{2,12}\s+)?Lignes?\s+[A-Za-z0-9_,\s]+(?:et\s+[A-Za-z0-9_]+)?\s+/i,
    ""
  );
  t = t.replace(/^(?:Travaux|Déviation|Information|Perturbation)\s+/i, "");

  // Nouveaux blocs de sens (évite "maintenant,. n'achetez")
  const breakBefore = (re: RegExp) => {
    t = t.replace(re, (all, lead: string, word: string) => {
      if (/[,.!?]$/.test(lead)) return `${lead} ${word}`;
      return `${lead}. ${word}`;
    });
  };
  breakBefore(/([^.!?])\s+((?:Du|Le)\s+\d{1,2}\/)/g);
  breakBefore(/([^,.!?])\s+(En raison\b)/gi);
  breakBefore(/([^,.!?])\s+(À partir\b)/gi);
  breakBefore(/([^,.!?])\s+(Dès maintenant\b)/gi);
  breakBefore(/([^,.!?])\s+(Plus besoin\b)/gi);
  breakBefore(/([^,.!?])\s+(N['’]achetez\b)/gi);
  breakBefore(/([^,.!?])\s+((?:É|E)coulez\b)/gi);
  t = t
    .replace(/,\s*\./g, ".")
    .replace(/\.\s*\./g, ".")
    .replace(/^\.\s*/, "")
    .replace(/\s+/g, " ")
    .trim();

  // "06/07 au 28/08/2026" → "Du 06/07 au 28/08/2026"
  t = t.replace(/^(\d{1,2}\/\d{1,2}(?:\/\d{2,4})?\s+au\s+)/i, "Du $1");

  // Suites inutiles / renvois externes → remplacés plus bas par Bus Connect
  t = t
    .replace(/\bPour visualiser le plan.*$/i, "")
    .replace(/\bVous en trouverez les détails.*$/i, "")
    .replace(/\bCliquez ici.*$/i, "")
    .replace(/\bMerci de votre compréhension\.?$/i, "")
    .replace(/\s+/g, " ")
    .trim();

  return t;
}

/** Une seule CTA Bus Connect à la place des sites / tél. / « Infos : … ». */
const BUS_CONNECT_INFO_CTA = "+ d'informations via l'application Bus Connect.";

function stripExternalInfoCtas(text: string): string {
  return text
    .replace(/\s+/g, " ")
    .trim()
    .replace(
      /\b(?:Vous\s+pouvez\s+)?consulter\s+(?:la\s+)?fiche\s+horaire\b[^.]*(?:\.|$)/gi,
      ""
    )
    .replace(/\bsur\s+le\s+site\s+Internet\b[^.]*(?:\.|$)/gi, "")
    .replace(/\bsur\s+(?:notre\s+)?site\s+(?:internet|web)\b[^.]*(?:\.|$)/gi, "")
    .replace(/\brendez[\s-]?vous\s+sur\s+(?:le\s+)?site\b[^.]*(?:\.|$)/gi, "")
    .replace(/\bplus\s+d['’]infos?\s+sur\s+(?:le\s+)?site\b[^.]*(?:\.|$)/gi, "")
    .replace(/\b(?:voir|voir\s+aussi|retrouvez)\s+(?:sur\s+)?(?:le\s+)?site\b[^.]*(?:\.|$)/gi, "")
    .replace(/\bInfos?\s+sur\b[^.]*(?:\.|$)/gi, "")
    .replace(/\btéléchargez?\s+l['’]application\b[^.]*(?:\.|$)/gi, "")
    .replace(/\bdisponible\s+sur\s+(?:l['’])?app\s*store\b[^.]*(?:\.|$)/gi, "")
    // Toute URL concurrente / externe (www.xxx.fr, https://…)
    .replace(/\b(?:https?:\/\/)?(?:www\.)?[a-z0-9-]+(?:\.[a-z0-9-]+)+(?:\/\S*)?/gi, "")
    // « Infos : 09… » / contactez le réseau au …
    .replace(/\bInfos?\s*:\s*0[\d\s.]{8,}\.?/gi, "")
    .replace(
      /\b(?:contactez|appelez|renseignements(?:\s+au)?)\b[^.]{0,80}(?:\.|$)/gi,
      ""
    )
    .replace(/\b(?:au\s+)?0\s*[1-9](?:[\s.]?\d){8}\b\.?/gi, "")
    .replace(/\bplus\s+d['’]infos?(?:\s+sur|\s*:)?[^.]*(?:\.|$)/gi, "")
    .replace(/\bpour\s+plus\s+d['’]informations?\b[^.]*(?:\.|$)/gi, "")
    .replace(/\+?\s*d['’]informations?\s+via\s+l['’]application\s+Bus\s*Connect\.?/gi, "")
    .replace(/\s+/g, " ")
    .replace(/\s+([,.])/g, "$1")
    .replace(/\.\s*\./g, ".")
    .replace(/^\s*[.,;:\-–—]\s*/g, "")
    .replace(/\s*[.,;:\-–—]\s*$/g, "")
    .trim();
}

function withBusConnectInfoCta(text: string): string {
  let t = stripExternalInfoCtas(text);
  if (!t) return BUS_CONNECT_INFO_CTA;
  t = ensureSentenceEnd(t);
  if (/bus\s*connect/i.test(t)) return t;
  return `${t} ${BUS_CONNECT_INFO_CTA}`.replace(/\s+/g, " ").trim();
}

type DayMonth = { day: number; month: number; year: number };

function pad2(n: number): string {
  return String(n).padStart(2, "0");
}

function parseIsoDayMonth(iso: string): DayMonth | null {
  if (!iso) return null;
  // Jour calendaire de la chaîne API (évite les décalages UTC).
  const m = iso.match(/^(\d{4})-(\d{2})-(\d{2})/);
  if (m) {
    return { year: Number(m[1]), month: Number(m[2]), day: Number(m[3]) };
  }
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return null;
  return { year: d.getFullYear(), month: d.getMonth() + 1, day: d.getDate() };
}

/** Format JJ/MM ou JJ/MM/AAAA. */
function formatSlashDate(d: DayMonth, withYear = true): string {
  const dm = `${pad2(d.day)}/${pad2(d.month)}`;
  return withYear ? `${dm}/${d.year}` : dm;
}

/** Plage : "Du 06/07 au 28/08/2026" si même année, sinon les deux années. */
function formatDateRange(start: DayMonth, end: DayMonth): string {
  if (start.year === end.year) {
    return `Du ${formatSlashDate(start, false)} au ${formatSlashDate(end, true)}`;
  }
  return `Du ${formatSlashDate(start, true)} au ${formatSlashDate(end, true)}`;
}

function parseSlashDateToken(
  dayStr: string,
  monthStr: string,
  yearStr: string | undefined,
  fallbackYear: number
): DayMonth {
  const day = Number(dayStr);
  const month = Number(monthStr);
  let year = yearStr ? Number(yearStr) : fallbackYear;
  if (year < 100) year += 2000;
  return { day, month, year };
}

const WEEKDAY_FR =
  "(?:lundi|mardi|mercredi|jeudi|vendredi|samedi|dimanche)";

/** Même année dans une plage déjà écrite → enlève l'année du début. */
function collapseSameYearRanges(text: string): string {
  return text.replace(
    new RegExp(
      `\\b([Dd]u)\\s+(?:${WEEKDAY_FR}\\s+)?(\\d{1,2})\\/(\\d{1,2})\\/(\\d{4})\\s+au\\s+(?:${WEEKDAY_FR}\\s+)?(\\d{1,2})\\/(\\d{1,2})\\/(\\d{4})\\b`,
      "gi"
    ),
    (
      _all,
      du: string,
      d1: string,
      m1: string,
      y1: string,
      d2: string,
      m2: string,
      y2: string
    ) => {
      const start = parseSlashDateToken(d1, m1, y1, Number(y1));
      const end = parseSlashDateToken(d2, m2, y2, Number(y2));
      const ranged = formatDateRange(start, end);
      // Conserve la casse de "Du"/"du"
      return du[0] === "d" ? ranged.replace(/^Du/, "du") : ranged;
    }
  );
}

/** "le 26/07" ou "le 26 juillet" → "le 26/07/2026" */
function reformatDatesInText(text: string, fallbackYear: number): string {
  const months: Record<string, number> = {
    janvier: 1,
    février: 2,
    fevrier: 2,
    mars: 3,
    avril: 4,
    mai: 5,
    juin: 6,
    juillet: 7,
    août: 8,
    aout: 8,
    septembre: 9,
    octobre: 10,
    novembre: 11,
    décembre: 12,
    decembre: 12,
  };

  let out = text.replace(
    /\ble\s+(\d{1,2})\/(\d{1,2})(?:\/(\d{2,4}))?\b/gi,
    (_all, dayStr: string, monthStr: string, yearStr?: string) => {
      return `le ${formatSlashDate(
        parseSlashDateToken(dayStr, monthStr, yearStr, fallbackYear),
        true
      )}`;
    }
  );

  out = out.replace(
    /\b(?:le\s+)?(1er|\d{1,2})\s+(janvier|février|fevrier|mars|avril|mai|juin|juillet|août|aout|septembre|octobre|novembre|décembre|decembre)(?:\s+(\d{4}))?\b/gi,
    (all, dayStr: string, monthName: string, yearStr?: string) => {
      const day = dayStr.toLowerCase() === "1er" ? 1 : Number(dayStr);
      const month = months[monthName.toLowerCase()] ?? 1;
      const year = yearStr ? Number(yearStr) : fallbackYear;
      const slash = formatSlashDate({ day, month, year }, true);
      // Garde "le" seulement s'il était déjà là (évite "lundi le 22/07/2026")
      return /^\s*le\s+/i.test(all) ? `le ${slash}` : slash;
    }
  );

  // Plages "du JJ/MM/AAAA au JJ/MM/AAAA" → année une seule fois si identique
  out = collapseSameYearRanges(out);

  // "jusqu'au 14 août" / "jusqu'au 14/08" → "jusqu'au 14/08/2026"
  out = out.replace(
    /\bjusqu['’]au\s+(\d{1,2})\/(\d{1,2})(?:\/(\d{2,4}))?\b/gi,
    (_all, dayStr: string, monthStr: string, yearStr?: string) =>
      `jusqu'au ${formatSlashDate(
        parseSlashDateToken(dayStr, monthStr, yearStr, fallbackYear),
        true
      )}`
  );
  out = out.replace(
    /\bjusqu['’]au\s+(1er|\d{1,2})\s+(janvier|février|fevrier|mars|avril|mai|juin|juillet|août|aout|septembre|octobre|novembre|décembre|decembre)(?:\s+(\d{4}))?\b/gi,
    (_all, dayStr: string, monthName: string, yearStr?: string) => {
      const day = dayStr.toLowerCase() === "1er" ? 1 : Number(dayStr);
      const month = months[monthName.toLowerCase()] ?? 1;
      const year = yearStr ? Number(yearStr) : fallbackYear;
      return `jusqu'au ${formatSlashDate({ day, month, year }, true)}`;
    }
  );

  return out;
}

/**
 * Corrige le bug fréquent « jusqu'au 14 août » → « Du 14 août » (Gemini).
 * Si la source n'a que jusqu'au X et le texte commence par Du X, on remet jusqu'au.
 */
function fixUntilDateMistranslation(source: string, reformulated: string): string {
  const src = source.toLowerCase();
  const hasUntil = /jusqu['’]au\s+\d/i.test(src);
  const hasFromRange = /\bdu\s+\d{1,2}\b[^.]{0,20}\bau\s+\d/i.test(src);
  if (!hasUntil || hasFromRange) return reformulated;

  // Extrait une date "jusqu'au …" de la source (slash ou mois nommé)
  const untilSlash = src.match(
    /jusqu['’]au\s+(\d{1,2})\/(\d{1,2})(?:\/(\d{2,4}))?/i
  );
  const months: Record<string, number> = {
    janvier: 1, février: 2, fevrier: 2, mars: 3, avril: 4, mai: 5, juin: 6,
    juillet: 7, août: 8, aout: 8, septembre: 9, octobre: 10, novembre: 11,
    décembre: 12, decembre: 12,
  };
  const untilNamed = src.match(
    /jusqu['’]au\s+(1er|\d{1,2})\s+(janvier|février|fevrier|mars|avril|mai|juin|juillet|août|aout|septembre|octobre|novembre|décembre|decembre)/i
  );

  let day: number | null = null;
  let month: number | null = null;
  if (untilSlash) {
    day = Number(untilSlash[1]);
    month = Number(untilSlash[2]);
  } else if (untilNamed) {
    day = untilNamed[1].toLowerCase() === "1er" ? 1 : Number(untilNamed[1]);
    month = months[untilNamed[2].toLowerCase()] ?? null;
  }
  if (day == null || month == null) return reformulated;

  // Si le reformulé commence par "Du <même jour/mois>" sans vraie plage → corriger
  const bogus = reformulated.match(
    /^\s*Du\s+(\d{1,2})(?:\/(\d{1,2})(?:\/\d{2,4})?|\s+(janvier|février|fevrier|mars|avril|mai|juin|juillet|août|aout|septembre|octobre|novembre|décembre|decembre))\b(?!\s+au\b)/i
  );
  if (!bogus) return reformulated;

  let bDay = Number(bogus[1]);
  let bMonth: number | null = bogus[2] ? Number(bogus[2]) : null;
  if (!bMonth && bogus[3]) bMonth = months[bogus[3].toLowerCase()] ?? null;
  if (bDay !== day || bMonth !== month) return reformulated;

  const year = new Date().getFullYear();
  const untilLabel = `jusqu'au ${formatSlashDate({ day, month, year }, true)}`;
  // Enlève le "Du …" initial et place jusqu'au en fin de phrase utile
  let rest = reformulated.replace(bogus[0], "").replace(/^[\s,.:;–—-]+/, "").trim();
  if (!rest) return ensureSentenceEnd(`Perturbation ${untilLabel}`);
  // Si "jusqu'au" n'est pas déjà dans le reste, l'ajouter
  if (!/jusqu['’]au\b/i.test(rest)) {
    rest = ensureSentenceEnd(rest).replace(/\.$/, "");
    return `${rest} ${untilLabel}.`;
  }
  return ensureSentenceEnd(rest);
}

function textAlreadyHasSlashDate(text: string): boolean {
  return /\b\d{1,2}\/\d{1,2}(?:\/\d{2,4})?\b/.test(text);
}

/** Préfixe date depuis start/end API, si le texte n'en a pas déjà. */
function smartDatePrefix(start: string, end: string): string | null {
  const s = parseIsoDayMonth(start);
  if (!s) return null;
  const e = parseIsoDayMonth(end);
  if (
    e &&
    (e.day !== s.day || e.month !== s.month || e.year !== s.year)
  ) {
    return formatDateRange(s, e);
  }
  return `Le ${formatSlashDate(s, true)}`;
}

/** Reformate les pavés Oise Mob / Amétis / Ilévia en phrases complètes. */
function simplifyDisruptionDetail(
  title: string,
  message: string,
  yearHint = new Date().getFullYear()
): string {
  let text = (message || title || "").replace(/\s+/g, " ").trim();
  const head = title.replace(/\s+/g, " ").trim();
  let keptTitle = "";

  if (head && text.toLowerCase().startsWith(head.toLowerCase())) {
    const after = text.slice(head.length);
    // Titre tronqué au milieu d'un mot (ex. "...convoi ex" + "ceptionnel") → ne pas retirer
    const stripsMidWord = after.length > 0 && /^[a-zàâäéèêëïîôöùûüç]/i.test(after);
    if (!stripsMidWord) {
      text = after.replace(/^[\s.·\-:▶►]+/, "");
      // Garde un vrai titre court, pas un en-tête "Réseau - Ligne X - le JJ/MM"
      if (
        !isGenericAmetisTitle(head) &&
        head.length <= 70 &&
        !/\bLigne\s+/i.test(head) &&
        !/\s[-–—]\s*le\s+\d{1,2}\//i.test(head) &&
        /[.!?…)]$/.test(head)
      ) {
        keptTitle = head;
      }
    }
  }
  if (!text) text = head;

  // Puces / " : " avant une nouvelle idée → vraie ponctuation
  text = text
    .replace(/[▶►➢➔→]/g, ". ")
    .replace(/\s*:\s*\.\s*/g, ". ")
    .replace(/\s+:\s+(?=[A-ZÀÂÄÉÈÊËÎÏÔÖÙÛÜÇ])/g, ". ")
    // "fin de service - en raison" → virgule (tiret maladroit Ilévia)
    .replace(/\s+[-–—]\s+(?=[a-zàâäéèêëîïôöùûüç])/gu, ", ")
    .replace(/\s+[-–—]\s+(?=[A-ZÀÂÄÉÈÊËÎÏÔÖÙÛÜÇ])/gu, ". ")
    .replace(/\s*[-–—]\s*\./g, ".")
    .replace(/\.\s*\./g, ".")
    .replace(/\s+/g, " ")
    .trim();

  text = reformatDatesInText(text, yearHint);
  if (keptTitle) keptTitle = reformatDatesInText(keptTitle, yearHint);

  // Préfixes réseau / ligne redondants avec le titre de notif
  text = text
    .replace(
      /^(?:[^-–—.]{1,60}\s*[-–—]\s*)?Ligne\s+[A-Za-z0-9_-]+\s*[-–—:]?\s*/i,
      ""
    )
    .replace(/^Due to\s+/i, "")
    .replace(/\s+/g, " ")
    .trim();

  text = normalizeDisruptionProse(text);

  // Listes de numéros de courses → formulation courte
  text = text
    .replace(
      /,?\s*les courses?\s+[\d]+(?:\s*[-–,]\s*[\d]+)+\s*ne seront pas réalisées/gi,
      ", plusieurs courses ne seront pas réalisées"
    )
    .replace(
      /,?\s*les courses?\s+[\d]+(?:\s*[-–,]\s*[\d]+)+/gi,
      ", plusieurs courses concernées"
    )
    .replace(
      /\b(?:courses?|trips?)\s+[\d]+(?:\s*[-–,]\s*[\d]+)+/gi,
      "plusieurs courses"
    )
    .replace(/\s+/g, " ")
    .trim();

  // Jusqu'à 3 phrases ; si la 1ʳᵉ est juste le contexte date, garder aussi la suite utile
  const parts = text
    .split(/(?<=[.!?])\s+/)
    .map((p) => p.trim())
    .filter(Boolean);
  let body = parts.slice(0, 3).join(" ").trim();
  if (!body) body = text;
  body = body.replace(/^(une|un|des)\s+/i, "");
  if (body) body = body.charAt(0).toUpperCase() + body.slice(1);

  body = body
    .replace(/\bPLUS\b/g, "plus")
    .replace(/\bAUCUN\b/g, "aucun")
    .replace(/\bVOS\b/g, "vos")
    .replace(/\bD['’]A[Bb]onnement\b/g, "d'abonnement")
    .replace(/\bEcoulez\b/g, "Écoulez")
    .replace(/\bAbsence conducteur\b/g, "absence conducteur")
    // Fautes OCR / SMS fréquentes
    .replace(/\bVoyeur\b/gi, "voyageur")
    .replace(/\bPrevoir\b/gi, "prévoir")
    .replace(/\bA Prevoir\b/gi, "à prévoir")
    .replace(/\bEt A\b/g, "et à")
    .replace(/\s+,\s+/g, ", ")
    .replace(/\s+\./g, ".")
    .replace(/\.\s*\./g, ".")
    .replace(/\s+/g, " ")
    .trim();
  body = body.charAt(0).toUpperCase() + body.slice(1);

  if (
    keptTitle &&
    body &&
    !body.toLowerCase().includes(keptTitle.toLowerCase())
  ) {
    body = `${ensureSentenceEnd(keptTitle)} ${body}`;
  }

  return ensureSentenceEnd(body || keptTitle || "Nouvelle alerte trafic");
}

/** Libellé titre : toutes les lignes API (ex. "1, 2, 3, 4" → "Lignes 1, 2, 3, 4"). */
function formatLineNumbersLabel(lineNumbers: string[], maxShow = 8): string {
  const lines = lineNumbers.map((l) => l.trim()).filter(Boolean);
  if (lines.length === 0) return "Ligne";
  if (lines.length === 1) {
    const one = lines[0];
    if (/^lignes?\b/i.test(one)) {
      return one.replace(/^ligne\b/i, "Ligne").replace(/^lignes\b/i, "Lignes");
    }
    return `Ligne ${one}`;
  }
  const shown = lines.slice(0, maxShow);
  const extra = lines.length - shown.length;
  const list = shown.join(", ") + (extra > 0 ? `… (+${extra})` : "");
  return `Lignes ${list}`;
}

function formatLineTitleLabel(lineLabel: string): string {
  return formatLineNumbersLabel(
    lineLabel.split(",").map((s) => s.trim()).filter(Boolean)
  );
}

async function buildDisruptionCopy(
  networkName: string,
  lineLabel: string,
  disruption: Pick<NormalizedDisruption, "title" | "message" | "start" | "end">
): Promise<{ title: string; pushBody: string; inboxBody: string; copySource: string }> {
  const title = `${networkName} · ${formatLineTitleLabel(lineLabel)}`;
  const yearHint =
    parseIsoDayMonth(disruption.start)?.year ?? new Date().getFullYear();
  let detail = simplifyDisruptionDetail(
    disruption.title,
    disruption.message,
    yearHint
  );

  // Si le texte n'a pas déjà une date JJ/MM(/AAAA), on l'ajoute depuis l'API.
  if (!textAlreadyHasSlashDate(detail)) {
    const prefix = smartDatePrefix(disruption.start, disruption.end);
    if (prefix) {
      const rest = detail.charAt(0).toUpperCase() + detail.slice(1);
      detail = ensureSentenceEnd(`${prefix}. ${rest}`);
    }
  }

  let copySource = "local";
  const geminiBody = await geminiReformulateLineDisruption({
    networkName,
    lineLabel,
    title: disruption.title,
    message: disruption.message || detail,
    maxChars: INBOX_BODY_MAX,
  });
  if (geminiBody) {
    detail = ensureSentenceEnd(
      fixUntilDateMistranslation(disruption.message || disruption.title, geminiBody)
    );
    copySource = "gemini";
  } else {
    detail = fixUntilDateMistranslation(disruption.message || disruption.title, detail);
  }

  // Push = résumé court (écran verrouillé) ; inbox = texte complet
  detail = stripExternalInfoCtas(detail);
  const pushCore = truncateToSentences(
    detail,
    Math.max(120, PUSH_BODY_MAX - BUS_CONNECT_INFO_CTA.length - 1)
  );
  const inboxCore = truncateToSentences(
    detail,
    Math.max(120, INBOX_BODY_MAX - BUS_CONNECT_INFO_CTA.length - 1)
  );

  return {
    title,
    pushBody: withBusConnectInfoCta(pushCore),
    inboxBody: withBusConnectInfoCta(inboxCore),
    copySource,
  };
}

function normalizeLineKey(raw: string): string {
  return raw.trim().toUpperCase();
}

function lineKeysMatch(a: string, b: string): boolean {
  const x = normalizeLineKey(a);
  const y = normalizeLineKey(b);
  if (!x || !y) return false;
  if (x === y) return true;
  if ((x === "M1" && y === "NAM1") || (x === "NAM1" && y === "M1")) return true;
  if ((x === "M1" && y === "ME1") || (x === "ME1" && y === "M1")) return true;
  if ((x === "M2" && y === "ME2") || (x === "ME2" && y === "M2")) return true;
  if ((x === "TRAM" && y === "71") || (x === "71" && y === "TRAM")) return true;
  return false;
}

function chunk<T>(arr: T[], size: number): T[][] {
  const out: T[][] = [];
  for (let i = 0; i < arr.length; i += size) out.push(arr.slice(i, i + size));
  return out;
}

// ─── Fetch APIs ──────────────────────────────────────────────────────────────

async function fetchOiseMob(): Promise<NormalizedDisruption[]> {
  const res = await fetch(OISEMOB_URL, {
    headers: { Accept: "application/json", "User-Agent": "BusConnect/notify-line-disruptions" },
  });
  if (!res.ok) throw new Error(`Oise Mob HTTP ${res.status}`);
  const json = await res.json();
  const items = (json?.data ?? []) as Array<Record<string, unknown>>;
  const out: NormalizedDisruption[] = [];

  for (const d of items) {
    if (d.isPublished === false) continue;
    const id = String(d.id ?? "");
    if (!id) continue;
    const lines = (d.affectedLines as Array<Record<string, unknown>> | undefined) ?? [];
    const nums = new Set<string>();
    let citywayNetworkId: number | null = null;
    for (const line of lines) {
      // Cityway : `number` = numéro public (606), `code` = id interne (55) —
      // on n'affiche / ne matche que le numéro public.
      const n = String(line.number ?? "").trim();
      const c = String(line.code ?? "").trim();
      if (n) nums.add(n);
      else if (c) nums.add(c);
      if (citywayNetworkId == null && typeof line.networkId === "number") {
        citywayNetworkId = line.networkId;
      }
    }
    out.push({
      source: "oisemob",
      externalId: id,
      title: String(d.title ?? "Info trafic"),
      message: stripHTML(String(d.description ?? "")),
      typeLabel: String(d.type ?? "Information"),
      citywayNetworkId,
      tumNetworkHint: null,
      lineNumbers: [...nums],
      start: String(d.effectiveStartDate ?? ""),
      end: String(d.effectiveEndDate ?? ""),
    });
  }
  return out;
}

function isGenericAmetisTitle(title: string): boolean {
  const t = title.trim().toLowerCase();
  return (
    !t ||
    t === "disturbances on the line" ||
    t === "info trafic" ||
    t === "information"
  );
}

async function fetchAmetis(): Promise<NormalizedDisruption[]> {
  const res = await fetch(AMETIS_URL, {
    headers: {
      Accept: "application/json",
      "Accept-Language": "fr-FR,fr;q=0.9",
      "User-Agent": "BusConnect/notify-line-disruptions",
    },
  });
  if (!res.ok) throw new Error(`Amétis HTTP ${res.status}`);
  const json = await res.json();
  const items = (json?.disruptions ?? []) as Array<Record<string, unknown>>;

  // Complète les lignes depuis lines[].currentDisruptions (parfois plus fiable).
  const linesByDisruption = new Map<string, Set<string>>();
  for (const line of (json?.lines ?? []) as Array<Record<string, unknown>>) {
    const sName = String(line.sName ?? "").trim();
    const disruptions =
      (line.currentDisruptions as Array<Record<string, unknown>> | undefined) ?? [];
    for (const d of disruptions) {
      const id = String(d.id ?? "");
      if (!id || !sName) continue;
      if (!linesByDisruption.has(id)) linesByDisruption.set(id, new Set());
      linesByDisruption.get(id)!.add(sName);
    }
  }

  const out: NormalizedDisruption[] = [];

  for (const d of items) {
    const id = String(d.id ?? "");
    if (!id) continue;
    const lines = (d.lines as Array<Record<string, unknown>> | undefined) ?? [];
    const nums = new Set<string>(linesByDisruption.get(id) ?? []);
    for (const line of lines) {
      const n = String(line.sName ?? "").trim();
      if (n) nums.add(n);
    }
    const rawMsg =
      String(d.message ?? "") ||
      ((d.messages as Array<{ text?: string }> | undefined)?.[0]?.text) ||
      "";
    const message = stripHTML(rawMsg);
    let title = String(d.title ?? "").trim();
    // Titre générique anglais → première phrase du message FR
    if (isGenericAmetisTitle(title) && message) {
      title = message.split(/(?<=[.!?])\s+/)[0]?.trim() || message;
      title = title.replace(/\.$/, "");
    }
    if (!title) title = "Info trafic";

    const lower = `${title} ${message}`.toLowerCase();
    let typeLabel = "Information";
    if (lower.includes("travaux")) typeLabel = "Travaux";
    else if (lower.includes("déviation") || lower.includes("deviation")) typeLabel = "Déviation";
    else if (lower.includes("arrêt") || lower.includes("non desserv")) typeLabel = "Arrêt non desservi";

    out.push({
      source: "ametis",
      externalId: id,
      title,
      message,
      typeLabel,
      citywayNetworkId: 80,
      tumNetworkHint: "KEOL",
      lineNumbers: [...nums],
      start: String(d.startValidity ?? ""),
      end: String(d.endValidity ?? ""),
    });
  }
  return out;
}

async function fetchIlevia(): Promise<NormalizedDisruption[]> {
  const res = await fetch(ILEVIA_URL, {
    headers: {
      Accept: "application/geo+json, application/json",
      "User-Agent": "BusConnect/notify-line-disruptions",
    },
  });
  if (!res.ok) throw new Error(`Ilévia HTTP ${res.status}`);
  const json = await res.json();
  const features = (json?.features ?? []) as Array<{
    properties?: Record<string, unknown>;
  }>;

  type Acc = {
    typeLabel: string;
    message: string;
    start: string;
    end: string;
    lines: Set<string>;
  };
  // Clé = contenu (lignes + message) : l'API Ilévia republie souvent
  // les mêmes alertes avec un nouvel UUID → sinon flood de notifs.
  const byContent = new Map<string, Acc>();

  for (const feat of features) {
    const p = feat.properties ?? {};
    const rawId = String(p.identifiant_perturbation ?? "").trim();
    if (!rawId) continue;
    const cible = String(p.cible ?? "");
    const lineMatches = [...cible.matchAll(/LineRef::([^:]+)/gi)].map((m) => {
      const code = m[1].trim();
      return code === "71" ? "TRAM" : code;
    });
    const message = stripHTML(String(p.message ?? ""));
    if (!message && lineMatches.length === 0) continue;
    const typeRaw = String(p.type_perturbation ?? "Information");
    const lower = `${typeRaw} ${message}`.toLowerCase();
    let typeLabel = typeRaw || "Information";
    if (lower.includes("travaux")) typeLabel = "Travaux";
    else if (lower.includes("déviation") || lower.includes("deviation")) {
      typeLabel = "Déviation";
    } else if (lower.includes("non desserv") || lower.includes("arrêt")) {
      typeLabel = "Arrêt non desservi";
    }

    const contentKey = ileviaContentKey(lineMatches, message);
    const existing = byContent.get(contentKey);
    if (!existing) {
      byContent.set(contentKey, {
        typeLabel,
        message,
        start: String(p.date_modification ?? ""),
        end: String(p.heure_fin_prevue ?? ""),
        lines: new Set(lineMatches.filter(Boolean)),
      });
    } else {
      for (const l of lineMatches) if (l) existing.lines.add(l);
      if (message.length > existing.message.length) existing.message = message;
    }
  }

  const out: NormalizedDisruption[] = [];
  for (const [contentKey, item] of byContent) {
    const lines = [...item.lines];
    // Titre court stable (pas un tronçon à 90 car. qui casse le message ensuite)
    const title = item.typeLabel || "Info trafic Ilévia";
    out.push({
      source: "ilevia",
      externalId: contentKey,
      title,
      message: item.message,
      typeLabel: item.typeLabel,
      citywayNetworkId: null,
      tumNetworkHint: "ILE",
      lineNumbers: lines,
      start: item.start,
      end: item.end,
    });
  }
  return out;
}

/** Empreinte stable du contenu Ilévia (indépendante de l'UUID API). */
function ileviaContentKey(lines: string[], message: string): string {
  const lineKey = [...new Set(lines.map((l) => l.trim().toUpperCase()).filter(Boolean))]
    .sort()
    .join(",");
  const norm = message
    .toLowerCase()
    .replace(/[▶►➢➔→]/g, " ")
    .replace(/[^\p{L}\p{N}\s']/gu, " ")
    .replace(/\s+/g, " ")
    .trim()
    .slice(0, 800);
  const raw = `${lineKey}|${norm}`;
  // FNV-1a 64-bit → hex (suffisant pour dédup, pas crypto)
  let h = 0xcbf29ce484222325n;
  for (let i = 0; i < raw.length; i++) {
    h ^= BigInt(raw.charCodeAt(i));
    h = (h * 0x100000001b3n) & 0xffffffffffffffffn;
  }
  return `c${h.toString(16).padStart(16, "0")}`;
}

// ─── Mapping réseau / lignes ─────────────────────────────────────────────────

async function loadCitywayNetworkMap(
  supabase: ReturnType<typeof createClient>
): Promise<Map<number, string>> {
  const map = new Map<number, string>();
  const { data, error } = await supabase
    .from("agency")
    .select("network_id, network_code")
    .not("network_code", "is", null);
  if (error) {
    console.error("agency network_code fetch:", error.message);
    return map;
  }
  for (const row of data ?? []) {
    const code = Number(row.network_code);
    const nid = String(row.network_id ?? "").trim();
    if (Number.isFinite(code) && nid) map.set(code, nid);
  }
  return map;
}

async function resolveAmetisNetworkId(
  supabase: ReturnType<typeof createClient>
): Promise<string | null> {
  for (const id of ["KEOL", "keol", "ami-amiens"]) {
    const { data } = await supabase
      .from("networks")
      .select("network_id")
      .eq("network_id", id)
      .limit(1);
    if (data?.[0]?.network_id) return String(data[0].network_id);
  }
  return null;
}

async function resolveIleviaNetworkId(
  supabase: ReturnType<typeof createClient>
): Promise<string | null> {
  for (const id of ["ILE", "ile", "ilevia", "ILEVIA"]) {
    const { data } = await supabase
      .from("networks")
      .select("network_id")
      .eq("network_id", id)
      .limit(1);
    if (data?.[0]?.network_id) return String(data[0].network_id);
  }
  return null;
}

async function loadRoutesForNetwork(
  supabase: ReturnType<typeof createClient>,
  networkId: string,
  gtfs: GTFSNotificationResolver
): Promise<Array<{ routeId: string; shortName: string }>> {
  const published = await publishedDisruptionRoutes(gtfs, networkId);
  if (published !== null) return published;
  const { data, error } = await supabase
    .from("routes")
    .select("route_id, route_short_name")
    .eq("network_id", networkId);
  if (error) {
    console.error(`routes fetch ${networkId}:`, error.message);
    return [];
  }
  return (data ?? [])
    .map((r) => ({
      routeId: String(r.route_id ?? ""),
      shortName: String(r.route_short_name ?? "").trim(),
    }))
    .filter((r) => r.routeId && r.shortName);
}

function matchRouteIds(
  apiLineNumbers: string[],
  routes: Array<{ routeId: string; shortName: string }>
): string[] {
  const matched = new Set<string>();
  for (const route of routes) {
    for (const api of apiLineNumbers) {
      if (lineKeysMatch(api, route.shortName)) matched.add(route.routeId);
    }
  }
  return [...matched];
}

async function fetchFavoriteUsersForRoutes(
  supabase: ReturnType<typeof createClient>,
  networkId: string,
  routeIds: string[],
  strict = false
): Promise<Map<string, string>> {
  // userId → first matching routeId
  const userRoute = new Map<string, string>();
  if (routeIds.length === 0) return userRoute;

  for (const routeIdsChunk of chunk(routeIds, 50)) {
    const PAGE = 1000;
    let offset = 0;
    while (true) {
      const { data, error } = await supabase
        .from("favorite_lines")
        .select("user_id, line_id")
        .eq("network_id", networkId)
        .in("line_id", routeIdsChunk)
        .range(offset, offset + PAGE - 1);
      if (error) {
        console.error("favorite_lines fetch:", error.message);
        if (strict) throw new Error("Favorite line lookup unavailable");
        break;
      }
      for (const row of data ?? []) {
        const uid = String(row.user_id ?? "");
        const lid = String(row.line_id ?? "");
        if (uid && lid && !userRoute.has(uid)) userRoute.set(uid, lid);
      }
      if (!data || data.length < PAGE) break;
      offset += PAGE;
    }
  }
  return userRoute;
}

async function filterUsersByNotificationPref(
  supabase: ReturnType<typeof createClient>,
  userIds: string[],
  strict = false
): Promise<string[]> {
  if (userIds.length === 0) return [];
  const disabled = new Set<string>();
  for (const ids of chunk(userIds, USER_CHUNK)) {
    const { data, error } = await supabase
      .from("user_preferences")
      .select("user_id, notify_network_alerts")
      .in("user_id", ids);
    if (error && strict) throw new Error("Notification preferences unavailable");
    for (const row of data ?? []) {
      if (row.notify_network_alerts === false) disabled.add(String(row.user_id));
    }
  }
  return userIds.filter((id) => !disabled.has(id));
}

// ─── Seen / seed ─────────────────────────────────────────────────────────────

async function isSourceSeeded(
  supabase: ReturnType<typeof createClient>,
  source: Source
): Promise<boolean> {
  const { count, error } = await supabase
    .from("seen_traffic_disruptions")
    .select("id", { count: "exact", head: true })
    .eq("source", source);
  if (error) {
    console.error("seen count error:", error.message);
    return true; // prudent : ne pas spammer
  }
  return (count ?? 0) > 0;
}

async function fetchSeenIds(
  supabase: ReturnType<typeof createClient>,
  source: Source,
  strict = false
): Promise<Set<string>> {
  const ids = new Set<string>();
  const PAGE = 1000;
  let offset = 0;
  while (true) {
    const { data, error } = await supabase
      .from("seen_traffic_disruptions")
      .select("external_id")
      .eq("source", source)
      .order("id")
      .range(offset, offset + PAGE - 1);
    if (error) {
      console.error("seen fetch:", error.message);
      if (strict) throw new Error("Traffic notification history unavailable");
      break;
    }
    for (const row of data ?? []) {
      if (row.external_id) ids.add(String(row.external_id));
    }
    if (!data || data.length < PAGE) break;
    offset += PAGE;
  }
  return ids;
}

async function markSeen(
  supabase: ReturnType<typeof createClient>,
  disruption: NormalizedDisruption,
  networkId: string | null,
  notified: boolean
): Promise<void> {
  const { error } = await supabase.from("seen_traffic_disruptions").upsert(
    {
      source: disruption.source,
      external_id: disruption.externalId,
      network_id: networkId,
      title: disruption.title,
      line_numbers: disruption.lineNumbers,
      notified_at: notified ? new Date().toISOString() : null,
    },
    { onConflict: "source,external_id", ignoreDuplicates: true }
  );
  if (error) {
    console.error("seen upsert:", error.message);
    if (disruption.source === "idfm") throw new Error("Traffic notification history write failed");
  }
}

// ─── Push ────────────────────────────────────────────────────────────────────

type PushSendResult = { ok: boolean; host?: string; error?: string };

async function sendPush(
  deviceToken: string,
  platform: string,
  title: string,
  body: string,
  data: Record<string, string>,
  supabase: ReturnType<typeof createClient>,
  badge: number
): Promise<PushSendResult> {
  if (platform === "android") {
    const ok = await sendFcmPush(deviceToken, title, body, data, supabase, badge);
    return { ok, host: "fcm", error: ok ? undefined : "fcm_failed" };
  }
  return sendApnsPush(deviceToken, title, body, data, supabase, badge);
}

async function notifyUsers(
  supabase: ReturnType<typeof createClient>,
  userRoute: Map<string, string>,
  networkId: string,
  disruption: NormalizedDisruption,
  lineLabel: string
): Promise<number> {
  const userIds = [...userRoute.keys()];
  const isIDFM = disruption.source === "idfm";
  let eligible = await filterUsersByNotificationPref(supabase, userIds, isIDFM);
  if (eligible.length === 0) return 0;

  const networkName = await resolveNetworkDisplayName(supabase, networkId);
  // Keep the provider's precise scope/dates for IDFM; no AI call per alert.
  const originalBody = [disruption.title, disruption.message].filter(Boolean).join(" — ");
  const { title, pushBody, inboxBody } = isIDFM ? {
    title: truncate(`${networkName} · Ligne${disruption.lineNumbers.length > 1 ? "s" : ""} ${lineLabel}`, 120),
    pushBody: truncate(originalBody, PUSH_BODY_MAX),
    inboxBody: truncate(originalBody, 16_000),
  } : await buildDisruptionCopy(networkName, lineLabel, disruption);

  const inboxRows = eligible.map((userId) => ({
    user_id: userId,
    title,
    body: inboxBody,
    type: "line_disruption",
    network_id: networkId,
    route_id: userRoute.get(userId) ?? null,
    external_disruption_id: `${disruption.source}:${disruption.externalId}`,
    is_read: false,
  }));

  const inserted = new Map<string, { id: string; created_at: string }>();
  let inboxFailed = false;
  for (const batch of chunk(inboxRows, INBOX_BATCH)) {
    const query = supabase.from("user_notifications").upsert(batch, {
      onConflict: "user_id,external_disruption_id",
      ignoreDuplicates: isIDFM,
    });
    const { data, error } = isIDFM ? await query.select("id,user_id,created_at") : await query;
    if (error) {
      console.error("inbox upsert:", error.message);
      inboxFailed = true;
    } else if (isIDFM) {
      if (!Array.isArray(data)) throw new Error("Inserted notification identities unavailable");
      for (const row of data) inserted.set(row.user_id, { id: String(row.id), created_at: row.created_at });
    }
  }
  // The UNIQUE inbox key arbitrates concurrent cron runs. Existing rows keep
  // their read state and are never pushed a second time on a retry.
  if (isIDFM) eligible = eligible.filter(id => inserted.has(id));
  if (eligible.length === 0) {
    if (isIDFM && inboxFailed) throw new Error("Traffic inbox persistence failed");
    return 0;
  }

  const tokenRows = (await fetchDeviceTokensForUsers(supabase, eligible)).filter((r) => {
    const platform = (r.platform ?? "ios").toLowerCase();
    if (platform === "ios") return isValidIosApnsToken(r.token);
    return Boolean(r.token);
  });
  if (tokenRows.length === 0) {
    if (isIDFM && inboxFailed) throw new Error("Traffic inbox persistence failed");
    return 0;
  }

  // Tous les appareils du user (iOS + Android), comme trip-delay / banner —
  // pas seulement le dernier token (sinon iPhone raté si Android plus récent).
  const tokensByUser = dedupeTokensByUserDevice(tokenRows);
  const results = await Promise.allSettled(
    [...tokensByUser.entries()].map(async ([userId, tokens]) => {
      const routeId = userRoute.get(userId) ?? "";
      const pushData: Record<string, string> = {
        type: "line_disruption",
        network_id: networkId,
        route_id: routeId,
        disruption_id: disruption.externalId,
        source: disruption.source,
        ...(inserted.has(userId) ? { notification_id: inserted.get(userId)!.id,
          sent_at: inserted.get(userId)!.created_at } : {}),
      };
      const { data: newCount } = await supabase.rpc("increment_user_badge", {
        p_user_id: userId,
      });
      const badge = (newCount as number | null) ?? 1;
      const sends = await Promise.allSettled(
        tokens.map(({ token, platform }) =>
          sendPush(token, platform, title, pushBody, pushData, supabase, badge)
        )
      );
      return sends.filter(
        (r) => r.status === "fulfilled" && (r.value as PushSendResult).ok
      ).length;
    })
  );

  if (isIDFM && inboxFailed) throw new Error("Traffic inbox persistence failed");
  return results.reduce(
    (acc, r) => acc + (r.status === "fulfilled" ? (r.value as number) : 0),
    0
  );
}

// ─── Process one source ──────────────────────────────────────────────────────

async function processSource(
  supabase: ReturnType<typeof createClient>,
  source: Source,
  disruptions: NormalizedDisruption[],
  citywayMap: Map<number, string>,
  networkHints: { ametis: string | null; ilevia: string | null },
  gtfs: GTFSNotificationResolver
): Promise<{ newCount: number; notified: number; seeded: boolean }> {
  const seeded = await isSourceSeeded(supabase, source);
  const seen = await fetchSeenIds(supabase, source);
  let newCount = 0;
  let notified = 0;

  // Cache routes par network_id
  const routesCache = new Map<string, Array<{ routeId: string; shortName: string }>>();

  for (const d of disruptions) {
    if (seen.has(d.externalId)) continue;
    newCount++;

    let networkId: string | null = d.tumNetworkHint;
    if (!networkId && source === "ametis") networkId = networkHints.ametis;
    if (!networkId && source === "ilevia") networkId = networkHints.ilevia;
    if (!networkId && d.citywayNetworkId != null) {
      networkId = citywayMap.get(d.citywayNetworkId) ?? null;
    }

    if (!seeded) {
      // Premier run : on enregistre sans push
      await markSeen(supabase, d, networkId, false);
      continue;
    }

    if (!networkId || d.lineNumbers.length === 0) {
      await markSeen(supabase, d, networkId, false);
      continue;
    }

    if (!routesCache.has(networkId)) {
      routesCache.set(networkId, await loadRoutesForNetwork(supabase, networkId, gtfs));
    }
    const routeIds = matchRouteIds(d.lineNumbers, routesCache.get(networkId) ?? []);
    if (routeIds.length === 0) {
      await markSeen(supabase, d, networkId, false);
      continue;
    }

    const userRoute = await fetchFavoriteUsersForRoutes(supabase, networkId, routeIds);
    let didNotify = false;
    if (userRoute.size > 0) {
      const lineLabel = d.lineNumbers.join(", ");
      const sent = await notifyUsers(supabase, userRoute, networkId, d, lineLabel);
      notified += sent;
      didNotify = sent > 0 || userRoute.size > 0;
      console.log(
        `📣 [${source}] ${d.title.slice(0, 50)} → ${userRoute.size} user(s), ${sent} push`
      );
    }

    await markSeen(supabase, d, networkId, didNotify);
  }

  return { newCount, notified, seeded };
}

// IDFM uses exact route identities, never public line-number matching.
async function processIDFMSource(supabase: ReturnType<typeof createClient>, gtfs: GTFSNotificationResolver) {
  const routes = await publishedDisruptionRoutes(gtfs, "IDFM");
  if (routes === null) throw new Error("IDFM published catalogue unavailable");
  const snapshot = await loadIDFMTrafficAlerts(routes);
  const fresh = () => {
    if (Date.parse(snapshot.expiresAt) <= Date.now()) throw new Error("IDFM traffic snapshot expired");
  };
  fresh();
  const { data: marker, error: markerError } = await supabase.from("seen_traffic_disruptions")
    .select("id").eq("source", "idfm_seed").eq("external_id", "v1").maybeSingle();
  if (markerError) throw new Error("IDFM traffic initialization unavailable");
  if (!marker) {
    // Only the first successful run uploads the whole seed to the database.
    // The RPC serializes concurrent first runs and commits the seed atomically.
    const { data: seeded, error } = await supabase.rpc("seed_idfm_traffic_notifications", { p_alerts: snapshot.seedAlerts });
    if (error || typeof seeded !== "boolean") throw new Error("IDFM traffic initialization unavailable");
    if (!seeded) return { newCount: 0, notified: 0, seeded: false, observed: snapshot.disruptions.length };
  }
  const seen = await fetchSeenIds(supabase, "idfm", true);
  let newCount = 0, notified = 0;
  // Bound each invocation. Remaining new alerts stay unseen for the next cron.
  for (const item of snapshot.disruptions.filter(d => !seen.has(d.externalId)).slice(0, 25)) {
    fresh();
    const disruption: NormalizedDisruption = { ...item, source: "idfm", citywayNetworkId: null, tumNetworkHint: "IDFM" };
    const users = await fetchFavoriteUsersForRoutes(supabase, "IDFM", item.routeIds, true);
    fresh();
    const sent = users.size ? await notifyUsers(supabase, users, "IDFM", disruption, item.lineNumbers.join(", ")) : 0;
    await markSeen(supabase, disruption, "IDFM", users.size > 0);
    notified += sent;
    newCount++;
  }
  return { newCount, notified, seeded: true, observed: snapshot.disruptions.length };
}

async function processAuthorizedIDFMSource(req: Request, supabase: ReturnType<typeof createClient>, gtfs: GTFSNotificationResolver) {
  const secret = req.headers.get("x-idfm-traffic-secret");
  if (!secret || secret.length > 128) return { newCount: 0, notified: 0, skipped: "unauthorized" };
  const { data, error } = await supabase.rpc("idfm_traffic_invocation_allowed", { p_secret: secret });
  if (error) throw new Error("IDFM traffic invocation validation unavailable");
  if (data !== true) return { newCount: 0, notified: 0, skipped: "unauthorized" };
  return processIDFMSource(supabase, gtfs);
}

// ─── Handler ─────────────────────────────────────────────────────────────────

Deno.serve(async (req) => {
  if (req.method !== "POST" && req.method !== "GET") {
    return new Response("Method Not Allowed", { status: 405 });
  }

  const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_KEY);
  const gtfs = createGTFSNotificationResolver();
  const url = new URL(req.url);
  const debugUserId = url.searchParams.get("user_id");
  const testPush = url.searchParams.get("test_push");
  const replay = url.searchParams.get("replay");

  // Mode replay : ?user_id=XXX&replay=1&external_id=...&source=oisemob
  // Renvoie UNE vraie perturbation (contenu API) uniquement à ce user.
  if (debugUserId && replay) {
    try {
      const externalId = url.searchParams.get("external_id");
      const source = (url.searchParams.get("source") ?? "oisemob") as Source;
      if (!["oisemob", "ametis", "ilevia"].includes(source)) {
        return new Response(JSON.stringify({ error: "unsupported_replay_source" }), { status: 400 });
      }
      if (!externalId) {
        return new Response(JSON.stringify({ error: "external_id required" }), {
          status: 400,
          headers: { "Content-Type": "application/json" },
        });
      }

      const [oise, ametis, ilevia, citywayMap, ametisNetworkId, ileviaNetworkId] =
        await Promise.all([
          fetchOiseMob(),
          fetchAmetis(),
          fetchIlevia(),
          loadCitywayNetworkMap(supabase),
          resolveAmetisNetworkId(supabase),
          resolveIleviaNetworkId(supabase),
        ]);
      const pool =
        source === "ametis" ? ametis : source === "ilevia" ? ilevia : oise;
      const disruption = pool.find((d) => d.externalId === externalId);
      if (!disruption) {
        return new Response(JSON.stringify({ error: "disruption not found in API" }), {
          status: 404,
          headers: { "Content-Type": "application/json" },
        });
      }

      let networkId: string | null = disruption.tumNetworkHint;
      if (!networkId && source === "ametis") networkId = ametisNetworkId;
      if (!networkId && source === "ilevia") networkId = ileviaNetworkId;
      if (!networkId && disruption.citywayNetworkId != null) {
        networkId = citywayMap.get(disruption.citywayNetworkId) ?? null;
      }
      if (!networkId) {
        return new Response(JSON.stringify({ error: "network_id unresolved", disruption }), {
          status: 422,
          headers: { "Content-Type": "application/json" },
        });
      }

      const routes = await loadRoutesForNetwork(supabase, networkId, gtfs);
      const routeIds = matchRouteIds(disruption.lineNumbers, routes);
      const { data: fav } = await supabase
        .from("favorite_lines")
        .select("line_id")
        .eq("user_id", debugUserId)
        .eq("network_id", networkId)
        .in("line_id", routeIds.length ? routeIds : disruption.lineNumbers)
        .limit(1)
        .maybeSingle();
      const routeId =
        (fav?.line_id as string | undefined) ??
        routeIds[0] ??
        disruption.lineNumbers[0] ??
        "";
      // Titre = toutes les lignes de l'API (override possible via ?line=).
      const requestedLine = url.searchParams.get("line");
      const lineLabel = requestedLine || disruption.lineNumbers.join(", ");
      // Même diffusion que la prod ; all_devices=0 isole explicitement un test.
      const allDevices = url.searchParams.get("all_devices") !== "0";

      const networkName = await resolveNetworkDisplayName(supabase, networkId);
      const { title, pushBody, inboxBody, copySource } = await buildDisruptionCopy(
        networkName,
        lineLabel,
        disruption
      );
      const inboxId = `${source}:${disruption.externalId}`;

      await supabase.from("user_notifications").upsert(
        {
          user_id: debugUserId,
          title,
          body: inboxBody,
          type: "line_disruption",
          network_id: networkId,
          route_id: routeId,
          external_disruption_id: inboxId,
          is_read: false,
        },
        { onConflict: "user_id,external_disruption_id", ignoreDuplicates: false }
      );

      const tokenRows = await fetchDeviceTokensForUsers(supabase, [debugUserId]);
      tokenRows.sort((a, b) => Date.parse(b.updated_at ?? "") - Date.parse(a.updated_at ?? ""));

      let targets = tokenRows
        .map((r) => ({ ...r, user_id: debugUserId }))
        .filter((r) => {
          const platform = (r.platform ?? "ios").toLowerCase();
          if (platform === "ios") return isValidIosApnsToken(r.token);
          return Boolean(r.token);
        });
      if (!allDevices && targets.length > 0) {
        targets = [targets[0]];
      } else {
        const deduped = dedupeTokensByUserDevice(targets);
        targets = (deduped.get(debugUserId) ?? []).map((t) => ({
          token: t.token,
          platform: t.platform,
          user_id: debugUserId,
        }));
      }

      const { data: newCount } = await supabase.rpc("increment_user_badge", {
        p_user_id: debugUserId,
      });
      const badge = (newCount as number | null) ?? 1;
      // ID unique pour le replay → pas d'écrasement APNs de l'ancienne notif
      const replayStamp = String(Date.now()).slice(-8);
      const pushData = {
        type: "line_disruption",
        network_id: networkId,
        route_id: routeId,
        disruption_id: `${disruption.externalId}-r${replayStamp}`,
        source,
      };

      const results = await Promise.all(targets.map(async (row) => {
        const platform = row.platform ?? "ios";
        let r: PushSendResult;
        try {
          r = await sendPush(
            row.token,
            platform,
            title,
            pushBody,
            pushData,
            supabase,
            badge
          );
        } catch (error) {
          r = { ok: false, error: String(error) };
        }
        return {
          token_prefix: row.token.slice(0, 12),
          platform,
          ok: r.ok,
          host: r.host ?? null,
          error: r.error ?? null,
        };
      }));

      return new Response(
        JSON.stringify(
          {
            replay: true,
            user_id: debugUserId,
            source,
            external_id: externalId,
            network_id: networkId,
            line: lineLabel,
            route_id: routeId,
            title,
            body: pushBody,
            copy_source: copySource,
            all_devices: allDevices,
            results,
          },
          null,
          2
        ),
        { status: 200, headers: { "Content-Type": "application/json" } }
      );
    } catch (e) {
      return new Response(JSON.stringify({ error: String(e) }), {
        status: 500,
        headers: { "Content-Type": "application/json" },
      });
    }
  }

  // Mode test : ?user_id=XXX&test_push=1&network_id=LEBUS&line=2
  // Envoie une fausse alerte trafic (même format que la prod) + entrée inbox.
  if (debugUserId && testPush) {
    try {
      const networkId = url.searchParams.get("network_id") ?? "LEBUS";
      const lineLabel = url.searchParams.get("line") ?? "2";
      const { data: favExact } = await supabase
        .from("favorite_lines")
        .select("line_id")
        .eq("user_id", debugUserId)
        .eq("network_id", networkId)
        .eq("line_id", lineLabel)
        .limit(1)
        .maybeSingle();
      const { data: favAny } = favExact
        ? { data: favExact }
        : await supabase
            .from("favorite_lines")
            .select("line_id")
            .eq("user_id", debugUserId)
            .eq("network_id", networkId)
            .limit(1)
            .maybeSingle();
      const routeId = (favAny?.line_id as string | undefined) ?? lineLabel;
      const networkName = await resolveNetworkDisplayName(supabase, networkId);
      const title = `${networkName} · ${formatLineTitleLabel(lineLabel)}`;
      const body = truncate(
        "Travaux centre-ville, déviation vers Hôtel de Ville, retards possibles",
        PUSH_BODY_MAX
      );
      const disruptionId = `test-${Date.now()}`;

      await supabase.from("user_notifications").upsert(
        {
          user_id: debugUserId,
          title,
          body,
          type: "line_disruption",
          network_id: networkId,
          route_id: routeId,
          external_disruption_id: `test:${disruptionId}`,
          is_read: false,
        },
        { onConflict: "user_id,external_disruption_id", ignoreDuplicates: true }
      );

      const tokenRows = await fetchDeviceTokensForUsers(supabase, [debugUserId]);

      const isValidIosToken = isValidIosApnsToken;
      const targets = tokenRows.filter((r) => {
        const platform = r.platform ?? "ios";
        if (platform === "ios") return isValidIosToken(r.token);
        return Boolean(r.token);
      });
      // Même sélection multi-appareil que les alertes réelles.
      const tokens = dedupeTokensByUserDevice(
        targets.map((row) => ({ ...row, user_id: debugUserId }))
      ).get(debugUserId) ?? [];

      const { data: newCount } = await supabase.rpc("increment_user_badge", {
        p_user_id: debugUserId,
      });
      const badge = (newCount as number | null) ?? 1;
      const pushData = {
        type: "line_disruption",
        network_id: networkId,
        route_id: routeId,
        disruption_id: disruptionId,
        source: "test",
      };

      const results = await Promise.all(tokens.map(async (row) => {
        const platform = row.platform ?? "ios";
        let r: PushSendResult;
        try {
          r = await sendPush(
            row.token,
            platform,
            title,
            body,
            pushData,
            supabase,
            badge
          );
        } catch (error) {
          r = { ok: false, error: String(error) };
        }
        return {
          token_prefix: row.token.slice(0, 12),
          token_len: row.token.length,
          platform,
          ok: r.ok,
          host: r.host ?? null,
          error: r.error ?? null,
        };
      }));

      return new Response(
        JSON.stringify(
          {
            test_push: true,
            user_id: debugUserId,
            network_id: networkId,
            line: lineLabel,
            route_id: routeId,
            title,
            body,
            results,
          },
          null,
          2
        ),
        { status: 200, headers: { "Content-Type": "application/json" } }
      );
    } catch (e) {
      return new Response(JSON.stringify({ error: String(e) }), {
        status: 500,
        headers: { "Content-Type": "application/json" },
      });
    }
  }

  // Start IDFM independently of the other providers' network calls.
  const idfmPending = processAuthorizedIDFMSource(req, supabase, gtfs).catch(error => {
    console.error("IDFM traffic notifications failed:", error instanceof Error ? error.message : "unavailable");
    return { newCount: 0, notified: 0, error: "idfm_unavailable" };
  });
  try {
    const [oise, ametis, ilevia, citywayMap, ametisNetworkId, ileviaNetworkId] =
      await Promise.all([
        fetchOiseMob().catch((e) => {
          console.error("Oise Mob fetch failed:", e);
          return [] as NormalizedDisruption[];
        }),
        fetchAmetis().catch((e) => {
          console.error("Amétis fetch failed:", e);
          return [] as NormalizedDisruption[];
        }),
        fetchIlevia().catch((e) => {
          console.error("Ilévia fetch failed:", e);
          return [] as NormalizedDisruption[];
        }),
        loadCitywayNetworkMap(supabase),
        resolveAmetisNetworkId(supabase),
        resolveIleviaNetworkId(supabase),
      ]);

    const hints = { ametis: ametisNetworkId, ilevia: ileviaNetworkId };
    console.log(
      `📦 Oise Mob=${oise.length}, Amétis=${ametis.length}, Ilévia=${ilevia.length}, cityway nets=${citywayMap.size}, KEOL=${ametisNetworkId}, ILE=${ileviaNetworkId}`
    );

    // Provider failures remain isolated. IDFM failures are visible to cron and
    // never turn into an empty successful seed or a fallback to legacy SQL.
    const [oiseResult, ametisResult, ileviaResult, idfmResult] = await Promise.all([
      processSource(supabase, "oisemob", oise, citywayMap, hints, gtfs),
      processSource(supabase, "ametis", ametis, citywayMap, hints, gtfs),
      processSource(supabase, "ilevia", ilevia, citywayMap, hints, gtfs),
      idfmPending,
    ]);

    const summary = {
      oisemob: oiseResult,
      ametis: ametisResult,
      ilevia: ileviaResult,
      idfm: idfmResult,
      totals: {
        new: oiseResult.newCount + ametisResult.newCount + ileviaResult.newCount + idfmResult.newCount,
        notified:
          oiseResult.notified + ametisResult.notified + ileviaResult.notified + idfmResult.notified,
      },
    };
    console.log("✅ notify-line-disruptions", JSON.stringify(summary));

    return new Response(JSON.stringify(summary), {
      status: "error" in idfmResult ? 503 : 200,
      headers: { "Content-Type": "application/json" },
    });
  } catch (e) {
    console.error("fatal:", e);
    await idfmPending;
    return new Response(JSON.stringify({ error: String(e) }), {
      status: 500,
      headers: { "Content-Type": "application/json" },
    });
  }
});

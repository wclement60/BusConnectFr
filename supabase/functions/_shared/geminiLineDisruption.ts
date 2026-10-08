// Reformulation gratuite des alertes lignes via Google Gemini (AI Studio).
// Fallback = null → l'appelant garde sa reformulation locale.

const GEMINI_API_KEY = Deno.env.get("GEMINI_API_KEY") ?? "";
const GEMINI_MODELS = [
  "gemini-2.5-flash-lite",
  "gemini-flash-lite-latest",
  "gemini-2.5-flash",
  "gemini-3.1-flash-lite",
];

const INSTRUCTION = `Tu reformules une alerte trafic transport pour une notification push iOS en français correct.

Réponds UNIQUEMENT en JSON valide: {"body":"..."}.

Règles body (critiques):
- Français correct, orthographe soignée (corrige les fautes OCR/SMS : voyeur→voyageur, prevoir→prévoir, etc.)
- Phrases complètes, ponctuation normale, pas de TOUT EN MAJUSCULES
- Garde les dates, horaires, noms d'arrêts et de lignes EXACTS du texte source
- DATES (critique) : respecte le sens exact
  • « jusqu'au 14 août » → « jusqu'au 14/08/2026 » (JAMAIS « Du 14 août » ni « Du 14/08 »)
  • « du 20/07 au 07/08 » → « Du 20/07 au 07/08/2026 »
  • « le 27/07 » → « Le 27/07/2026 »
  • Ne transforme JAMAIS « jusqu'au » en « Du »
- Ne pas inventer de cause, durée, date de début ou arrêt absent du texte
- Ne pas répéter le nom du réseau (déjà dans le titre)
- Max 240 caractères, espaces inclus
- Ton direct, sans emoji ni guillemets autour du JSON
- INTERDIT : numéros de téléphone, sites web (oise-mobilite.fr, ilevia.fr, ametis.fr, ou tout autre site), « Infos : … », « contactez … », « consultez la fiche horaire », « sur le site internet »
- N'ajoute PAS de phrase Bus Connect (elle sera ajoutée automatiquement après)
- Si le texte source est déjà clair et court, reformule légèrement pour lisser la casse/fautes

Exemples:
{"body":"Le 27/07/2026 vers 16h12, incident voyageur direction Gare. Retard d'environ 10 min à prévoir sur la ligne 2."}
{"body":"Du 20/07 au 07/08/2026, arrêt Bas de Tuf non desservi (travaux rue Robert-Schuman). Retards possibles."}
{"body":"Travaux : les arrêts Bannière du roi, Barbillon, Vermandois et rue de l'Aisne ne sont pas desservis jusqu'au 14/08/2026."}`;

function normalizeSpaces(value: string): string {
  return value.replace(/\s+/g, " ").trim();
}

export async function geminiReformulateLineDisruption(params: {
  networkName: string;
  lineLabel: string;
  title: string;
  message: string;
  maxChars?: number;
}): Promise<string | null> {
  if (!GEMINI_API_KEY) return null;

  const maxChars = params.maxChars ?? 280;
  const source = normalizeSpaces(params.message || params.title);
  if (!source) return null;

  const prompt =
    `${INSTRUCTION}\n\nRéseau: ${params.networkName}\nLigne(s): ${params.lineLabel}\nTitre: ${params.title}\nMessage: ${source}`;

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
            maxOutputTokens: 220,
            responseMimeType: "application/json",
          },
        }),
        signal: AbortSignal.timeout(9000),
      });
      if (!res.ok) {
        const err = await res.text();
        console.warn(`Gemini line [${model}] failed:`, err.slice(0, 200));
        continue;
      }
      const data = await res.json();
      const rawText = data?.candidates?.[0]?.content?.parts?.[0]?.text;
      if (!rawText) continue;

      const parsed = JSON.parse(rawText) as { body?: string };
      const body = normalizeSpaces(parsed.body ?? "");
      if (body.length < 12) continue;
      if (body.length > maxChars + 40) {
        console.warn(`Gemini line [${model}] body too long (${body.length})`);
        continue;
      }
      console.log(`✨ Gemini line reformulation via ${model}`);
      return body.length > maxChars ? body.slice(0, maxChars - 1).trimEnd() + "…" : body;
    } catch (error) {
      console.warn(`Gemini line [${model}] error:`, error);
    }
  }
  return null;
}

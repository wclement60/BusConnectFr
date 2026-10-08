import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

/** Retire le suffixe `:agence` (aligné sur SupabaseService.normalizedNetworkId côté app). */
export function normalizedNetworkId(raw: string): string {
  const trimmed = raw.trim();
  const idx = trimmed.indexOf(":");
  return idx >= 0 ? trimmed.slice(0, idx) : trimmed;
}

function shortNetworkLabel(networkName: string): string {
  const main = networkName.split(" - ")[0]?.split(" – ")[0]?.trim() ?? networkName;
  return main.length > 24 ? `${main.slice(0, 23)}…` : main;
}

/** Ex. « TIC » + « Urbain » → « TIC Urbain » (comme les cartes réseau de l'app). */
export function formatNetworkDisplayName(
  networkName: string,
  networkType?: string | null
): string {
  const base = shortNetworkLabel(networkName);
  const type = networkType?.trim();
  if (!type) return base;
  if (base.toLowerCase().includes(type.toLowerCase())) return base;
  return `${base} ${type}`;
}

/** Nom affiché d'un réseau (networks.network_name + agency.network_type). */
export async function resolveNetworkDisplayName(
  supabase: ReturnType<typeof createClient>,
  networkId: string
): Promise<string> {
  const ids = [...new Set([networkId.trim(), normalizedNetworkId(networkId)])];

  let networkName: string | null = null;
  for (const id of ids) {
    const { data } = await supabase
      .from("networks")
      .select("network_name")
      .eq("network_id", id)
      .limit(1);
    const name = data?.[0]?.network_name;
    if (typeof name === "string" && name.trim()) {
      networkName = name.trim();
      break;
    }
  }

  let networkType: string | null = null;
  for (const id of ids) {
    const { data } = await supabase
      .from("agency")
      .select("network_type")
      .eq("network_id", id)
      .limit(1);
    const type = data?.[0]?.network_type;
    if (typeof type === "string" && type.trim()) {
      networkType = type.trim();
      break;
    }
  }

  return formatNetworkDisplayName(networkName ?? networkId, networkType);
}

/** Batch pour notify-bus-approaching (plusieurs réseaux en une passe). */
export async function resolveNetworkDisplayNamesBatch(
  supabase: ReturnType<typeof createClient>,
  networkIds: string[]
): Promise<Map<string, string>> {
  const unique = [...new Set(networkIds.filter(Boolean))];
  const result = new Map<string, string>();
  if (unique.length === 0) return result;

  const CHUNK = 200;
  const nameById = new Map<string, string>();

  for (let i = 0; i < unique.length; i += CHUNK) {
    const chunk = unique.slice(i, i + CHUNK);
    const { data: nets } = await supabase
      .from("networks")
      .select("network_id, network_name")
      .in("network_id", chunk);
    for (const n of nets ?? []) {
      const row = n as { network_id: string; network_name: string | null };
      if (row.network_id && row.network_name) {
        nameById.set(row.network_id, row.network_name);
      }
    }
  }

  const typeById = new Map<string, string>();
  for (let i = 0; i < unique.length; i += CHUNK) {
    const chunk = unique.slice(i, i + CHUNK);
    const { data: agencies } = await supabase
      .from("agency")
      .select("network_id, network_type")
      .in("network_id", chunk);
    for (const a of agencies ?? []) {
      const row = a as { network_id: string; network_type: string | null };
      if (row.network_id && row.network_type?.trim()) {
        typeById.set(row.network_id, row.network_type.trim());
      }
    }
  }

  for (const nid of unique) {
    result.set(nid, formatNetworkDisplayName(nameById.get(nid) ?? nid, typeById.get(nid)));
  }
  return result;
}

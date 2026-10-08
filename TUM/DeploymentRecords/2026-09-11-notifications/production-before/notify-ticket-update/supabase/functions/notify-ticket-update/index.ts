// Supabase Edge Function : notify-ticket-update
// Déclenchée par des Database Webhooks :
//   1. INSERT sur `ticket_messages`  → admin répond → notifie l'utilisateur ;
//                                      utilisateur répond (après un admin) → notifie les admins
//   2. UPDATE sur `support_tickets`  → notifie quand le statut passe à resolved/closed
//   3. INSERT sur `support_tickets`  → notifie les admins (accès support / administration)
//
// Variables d'environnement (identiques à notify-trip-cancellation) :
//   SUPABASE_URL, SB_SERVICE_KEY, APNS_KEY_ID, APNS_TEAM_ID,
//   APNS_PRIVATE_KEY, APNS_BUNDLE_ID

import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import {
  dedupeTokenTargets,
  sendPushToDevice,
  type DeviceTokenRow,
} from "../_shared/pushDelivery.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SUPABASE_SERVICE_KEY = Deno.env.get("SB_SERVICE_KEY")!;

async function sendPush(
  deviceToken: string,
  platform: string,
  title: string,
  body: string,
  data: Record<string, string>,
  supabase: ReturnType<typeof createClient>,
  badge = 1
): Promise<boolean> {
  return sendPushToDevice(deviceToken, platform, title, body, data, supabase, badge);
}

// ─── Envoi à un utilisateur (récupère ses tokens + badge) ────────────────────

async function notifyUser(
  userId: string,
  title: string,
  body: string,
  data: Record<string, string>,
  supabase: ReturnType<typeof createClient>
) {
  // 1. Sauvegarde dans user_notifications (source de vérité pour l'inbox in-app)
  await supabase.from("user_notifications").insert({
    user_id: userId,
    title,
    body,
    type: data.type ?? null,
    network_id: data.network_id ?? null,
    route_id: data.route_id ?? null,
    trip_id: data.trip_id ?? null,
    ticket_id: data.ticket_id ?? null,
    ticket_number: data.ticket_number ?? null,
    is_read: false,
  });

  // 2. Récupère les tokens APNs (dédoublonnés par appareil)
  const { data: tokenRows } = await supabase
    .from("device_tokens")
    .select("token, device_id, updated_at, platform")
    .eq("user_id", userId)
    .in("platform", ["ios", "android"]);

  const tokens = dedupeTokenTargets((tokenRows as DeviceTokenRow[]) ?? []);
  if (tokens.length === 0) {
    console.log(`No device tokens for user ${userId}`);
    return 0;
  }

  // 3. Incrémente le badge par user (1 ligne dans user_badge)
  const { data: newCount } = await supabase.rpc("increment_user_badge", { p_user_id: userId });
  const badge: number = (newCount as number | null) ?? 1;

  const results = await Promise.allSettled(
    tokens.map(({ token, platform }) =>
      sendPush(token, platform, title, body, data, supabase, badge)
    )
  );

  return results.filter((r) => r.status === "fulfilled" && r.value).length;
}

// ─── Admins pouvant gérer les tickets support ─────────────────────────────────

async function fetchSupportAdminUserIds(
  supabase: ReturnType<typeof createClient>,
  excludeUserId?: string
): Promise<string[]> {
  const ids = new Set<string>();

  const { data: permRows } = await supabase
    .from("user_permissions_view")
    .select("user_id, permission_code")
    .in("permission_code", ["admin.support.view", "admin.all"]);

  for (const row of permRows ?? []) {
    const uid = (row as { user_id?: string }).user_id;
    if (uid && uid !== excludeUserId) ids.add(uid);
  }

  const { data: modtoolsUsers } = await supabase
    .from("users")
    .select("id")
    .eq("modtools", 1);

  for (const row of modtoolsUsers ?? []) {
    const uid = (row as { id?: string }).id;
    if (uid && uid !== excludeUserId) ids.add(uid);
  }

  const { data: adminRoles } = await supabase
    .from("user_roles")
    .select("id")
    .in("name", ["super_admin", "admin"]);

  const adminRoleIds = (adminRoles ?? []).map((r: { id: string }) => r.id);
  if (adminRoleIds.length > 0) {
    const { data: roleAssignments } = await supabase
      .from("user_role_assignments")
      .select("user_id, role_id")
      .in("role_id", adminRoleIds);

    for (const row of roleAssignments ?? []) {
      const uid = (row as { user_id?: string }).user_id;
      if (uid && uid !== excludeUserId) ids.add(uid);
    }
  }

  return [...ids];
}

function categoryLabel(category: string): string {
  const labels: Record<string, string> = {
    retard_avance: "Retard / Avance",
    information: "Information",
    partenariat: "Partenariat",
    technique: "Technique",
  };
  return labels[category] ?? category;
}

function priorityLabel(priority: string): string {
  const labels: Record<string, string> = {
    low: "Basse",
    medium: "Moyenne",
    high: "Haute",
    urgent: "Urgente",
  };
  return labels[priority] ?? priority;
}

function displayName(user: {
  first_name?: string | null;
  last_name?: string | null;
  email?: string | null;
} | null): string {
  if (!user) return "Un utilisateur";
  if (user.first_name) {
    return `${user.first_name}${user.last_name ? " " + user.last_name : ""}`;
  }
  if (user.email) return user.email.split("@")[0];
  return "Un utilisateur";
}

function excerptMessage(message: string, maxLen = 120): string {
  const trimmed = message.replace(/\s+/g, " ").trim();
  if (trimmed.length <= maxLen) return trimmed;
  return trimmed.slice(0, maxLen - 1) + "…";
}

// ─── Handler principal ────────────────────────────────────────────────────────

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response("Method Not Allowed", { status: 405 });

  const { type, table, record, old_record } = await req.json();
  if (!record) return new Response("No record", { status: 200 });

  const supabase = createClient(SUPABASE_URL, SUPABASE_SERVICE_KEY);

  // ── CAS 1 : Nouveau message sur un ticket ───────────────────────────────────
  if (table === "ticket_messages" && type === "INSERT") {
    if (record.is_internal_note) {
      return new Response("Internal note", { status: 200 });
    }

    const ticketId: number = record.ticket_id;
    const messageId: number = record.id;

    const { data: ticket } = await supabase
      .from("support_tickets")
      .select("user_id, ticket_number, subject, category, priority")
      .eq("id", ticketId)
      .single();

    if (!ticket) return new Response("Ticket not found", { status: 200 });

    // 1a. Message admin → notifier le propriétaire du ticket
    if (record.is_admin) {
      if (ticket.user_id === record.user_id) {
        return new Response("Same user, skipped", { status: 200 });
      }

      const { data: adminUser } = await supabase
        .from("users")
        .select("first_name, last_name, email")
        .eq("id", record.user_id)
        .single();

      const adminName = displayName(adminUser);
      const title = `Réponse à votre ticket ${ticket.ticket_number}`;
      const body = `${adminName} a répondu à votre ticket. Une réponse est en attente.`;

      const sent = await notifyUser(ticket.user_id, title, body, {
        type: "ticket_reply",
        ticket_id: String(ticketId),
        ticket_number: ticket.ticket_number,
      }, supabase);

      console.log(`✅ ${sent} notification(s) user pour réponse admin ${ticket.ticket_number}`);
      return new Response(JSON.stringify({ sent }), { status: 200 });
    }

    // 1b. Message utilisateur → notifier les admins s'il répond après un admin
    if (ticket.user_id !== record.user_id) {
      return new Response("Not ticket owner", { status: 200 });
    }

    const { data: priorAdminMsgs } = await supabase
      .from("ticket_messages")
      .select("id")
      .eq("ticket_id", ticketId)
      .eq("is_admin", true)
      .eq("is_internal_note", false)
      .lt("id", messageId)
      .limit(1);

    if (!priorAdminMsgs || priorAdminMsgs.length === 0) {
      return new Response("No prior admin reply", { status: 200 });
    }

    const adminIds = await fetchSupportAdminUserIds(supabase, record.user_id);
    if (adminIds.length === 0) {
      return new Response("No support admins", { status: 200 });
    }

    const { data: author } = await supabase
      .from("users")
      .select("first_name, last_name, email")
      .eq("id", record.user_id)
      .single();

    const authorName = displayName(author);
    const preview = excerptMessage(String(record.message ?? ""));
    const title = `Réponse sur le ticket ${ticket.ticket_number}`;
    const body =
      `${authorName} a répondu sur le ticket.\n` +
      `${categoryLabel(ticket.category)} · ${priorityLabel(ticket.priority)}\n` +
      (preview ? `« ${preview} »` : `« ${ticket.subject} »`);

    const pushData = {
      type: "ticket_admin_reply",
      ticket_id: String(ticketId),
      ticket_number: ticket.ticket_number,
    };

    const results = await Promise.allSettled(
      adminIds.map((adminId) => notifyUser(adminId, title, body, pushData, supabase))
    );

    const sent = results.reduce((sum, r) => sum + (r.status === "fulfilled" ? r.value : 0), 0);
    console.log(`✅ ${sent} notification(s) admin pour réponse user ${ticket.ticket_number}`);
    return new Response(JSON.stringify({ sent, admins: adminIds.length }), { status: 200 });
  }

  // ── CAS 2 : Ticket résolu ou fermé ──────────────────────────────────────────
  if (table === "support_tickets" && type === "UPDATE") {
    const newStatus: string = record.status;
    const oldStatus: string = old_record?.status ?? "";

    // Déclencher uniquement quand le statut CHANGE vers resolved ou closed
    if (newStatus === oldStatus) return new Response("Status unchanged", { status: 200 });
    if (newStatus !== "resolved" && newStatus !== "closed") {
      return new Response("Not a resolution event", { status: 200 });
    }

    const ticketNumber: string = record.ticket_number;
    const userId: string = record.user_id;

    const title = newStatus === "resolved"
      ? `Ticket ${ticketNumber} résolu ✓`
      : `Ticket ${ticketNumber} fermé`;

    const body = newStatus === "resolved"
      ? `Votre ticket ${ticketNumber} est désormais résolu. Merci de nous avoir contactés !`
      : `Votre ticket ${ticketNumber} a été clôturé.`;

    const sent = await notifyUser(userId, title, body, {
      type: "ticket_resolved",
      ticket_id: String(record.id),
      ticket_number: ticketNumber,
      status: newStatus,
    }, supabase);

    console.log(`✅ ${sent} notification(s) envoyée(s) pour résolution ticket ${ticketNumber}`);
    return new Response(JSON.stringify({ sent }), { status: 200 });
  }

  // ── CAS 3 : Nouveau ticket créé par un utilisateur → notifier les admins ─────
  if (table === "support_tickets" && type === "INSERT") {
    const ticketId: number = record.id;
    const ticketNumber: string = record.ticket_number ?? `#${ticketId}`;
    const subject: string = record.subject ?? "Sans objet";
    const category: string = record.category ?? "information";
    const priority: string = record.priority ?? "medium";
    const creatorId: string = record.user_id;

    const adminIds = await fetchSupportAdminUserIds(supabase, creatorId);
    if (adminIds.length === 0) {
      return new Response("No support admins", { status: 200 });
    }

    const { data: creator } = await supabase
      .from("users")
      .select("first_name, last_name, email")
      .eq("id", creatorId)
      .single();

    const creatorName = displayName(creator);

    const title = `Nouveau ticket ${ticketNumber}`;
    const body =
      `${creatorName} a ouvert un ticket.\n` +
      `${categoryLabel(category)} · ${priorityLabel(priority)}\n` +
      `« ${subject} »`;

    const pushData = {
      type: "ticket_admin_new",
      ticket_id: String(ticketId),
      ticket_number: ticketNumber,
    };

    const results = await Promise.allSettled(
      adminIds.map((adminId) => notifyUser(adminId, title, body, pushData, supabase))
    );

    const sent = results.reduce((sum, r) => sum + (r.status === "fulfilled" ? r.value : 0), 0);
    console.log(`✅ ${sent} notification(s) admin pour nouveau ticket ${ticketNumber}`);
    return new Response(JSON.stringify({ sent, admins: adminIds.length }), { status: 200 });
  }

  return new Response("Event ignored", { status: 200 });
});

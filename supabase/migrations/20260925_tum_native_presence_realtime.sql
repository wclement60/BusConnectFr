-- Apply after admin_team_access.sql and native_app_presence.sql.
-- TUM live events are relayed by the server to this PRIVATE Broadcast topic.
-- The server authenticates the member and supplies the identity; clients never
-- publish directly. This does not enable Postgres Changes or add tracking writes.
-- Realtime already enables RLS and supplies table grants on realtime.messages.
begin;

drop policy if exists tum_presence_live_admin_read on realtime.messages;
create policy tum_presence_live_admin_read on realtime.messages
for select to authenticated
using (
  realtime.messages.topic = 'tum-presence-live-v1'
  and (select realtime.topic()) = 'tum-presence-live-v1'
  and realtime.messages.extension = 'broadcast'
  and (select auth.uid()) is not null
  and coalesce(public.user_has_permission((select auth.uid()), 'admin.presence.view'), false)
);

-- Permissive policies are ORed together. Restrictive guards are necessary even
-- if another feature previously allowed all authenticated clients to subscribe.
-- Check both the authorization topic and the actual row: an unrelated/missing
-- topic context must not expose this topic's rows through a broad read policy.
drop policy if exists tum_presence_live_read_guard on realtime.messages;
create policy tum_presence_live_read_guard on realtime.messages
as restrictive for select to anon, authenticated
using (
  (
    realtime.messages.topic is distinct from 'tum-presence-live-v1'
    and (select realtime.topic()) is distinct from 'tum-presence-live-v1'
  )
  or (
    current_user = 'authenticated'
    and realtime.messages.topic = 'tum-presence-live-v1'
    and (select realtime.topic()) = 'tum-presence-live-v1'
    and realtime.messages.extension = 'broadcast'
    and (select auth.uid()) is not null
    and coalesce(public.user_has_permission((select auth.uid()), 'admin.presence.view'), false)
  )
);

-- Includes administrators: only the server's service-role relay may publish.
-- BYPASSRLS keeps that relay working without a client-accessible INSERT policy.
drop policy if exists tum_presence_live_publish_guard on realtime.messages;
create policy tum_presence_live_publish_guard on realtime.messages
as restrictive for insert to anon, authenticated
with check (
  realtime.messages.topic is distinct from 'tum-presence-live-v1'
  and (select realtime.topic()) is distinct from 'tum-presence-live-v1'
);

-- Do not change the project's public-channel setting: other realtime features
-- keep their configuration. Relay and admin must both use private=true; public
-- channels with the same name cannot receive these private broadcasts.
-- Realtime caches authorization until join/JWT refresh. The official admin UI
-- independently rechecks permissions through its 60s snapshot and closes the
-- channel on denial or when its 75s local authorization lease expires.
commit;

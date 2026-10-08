-- TUM native presence. Apply after admin_team_access.sql, before releasing the
-- corresponding iOS client / web admin. Safe to reapply; existing sessions stay.
-- Reuses the native_app_tracking schema from the original iOS migration.
-- One current row per member: with multiple devices, the last reporting device
-- wins. Foreground heartbeats are sent every 90 s; presence expires after 180 s.
-- Reads never prune, archive, or record metrics. There is no new cron / Realtime
-- subscription. Only session closure/restart archives, keeping 20 logs/member.
begin;

create table if not exists public.native_app_tracking (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users(id) on delete cascade,
  guest_token text,
  is_guest boolean not null default false,
  platform text not null check (platform in ('ios', 'android')),
  status text not null default 'online' check (status in ('online', 'away', 'offline')),
  current_screen text,
  app_version text,
  os_version text,
  last_ping_at timestamptz not null default now(),
  session_started_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint native_app_tracking_identity_chk check (
    (user_id is not null and is_guest = false) or
    (guest_token is not null and is_guest = true)
  )
);
create unique index if not exists idx_native_app_tracking_user
  on public.native_app_tracking(user_id) where user_id is not null and is_guest = false;
create unique index if not exists idx_native_app_tracking_guest
  on public.native_app_tracking(guest_token) where guest_token is not null;
create index if not exists idx_native_presence_ios_seen
  on public.native_app_tracking(last_ping_at desc, id)
  where platform = 'ios' and is_guest = false and user_id is not null;

create table if not exists public.native_app_tracking_log (
  id uuid primary key default gen_random_uuid(),
  tracking_id uuid,
  user_id uuid,
  guest_token text,
  is_guest boolean not null default false,
  platform text not null check (platform in ('ios', 'android')),
  email text,
  first_name text,
  last_name text,
  avatar_url text,
  current_screen text,
  app_version text,
  session_started_at timestamptz not null,
  session_ended_at timestamptz not null default now(),
  last_ping_at timestamptz,
  session_duration interval,
  created_at timestamptz not null default now()
);
create index if not exists idx_native_presence_member_history
  on public.native_app_tracking_log(user_id, session_ended_at desc, id desc)
  where is_guest = false;
create index if not exists idx_native_presence_archived_session
  on public.native_app_tracking_log(tracking_id, session_started_at);

create table if not exists public.native_app_tracking_hourly (
  hour_bucket timestamptz primary key,
  ios_count integer not null default 0,
  android_count integer not null default 0,
  active_count integer not null default 0,
  peak_count integer not null default 0,
  recorded_at timestamptz not null default now()
);

insert into public.permissions(code, name, description, category) values
  ('admin.presence.view', 'Voir les utilisateurs en ligne',
   'Présence iOS et dernières connexions des membres.', 'Administration')
on conflict (code) do nothing;
insert into public.role_permissions(role_id, permission_id)
select r.id, p.id from public.user_roles r cross join public.permissions p
where r.name in ('admin', 'super_admin') and p.code = 'admin.presence.view'
on conflict do nothing;

alter table public.native_app_tracking enable row level security;
alter table public.native_app_tracking_log enable row level security;
alter table public.native_app_tracking_hourly enable row level security;
-- Remove the legacy policy that allowed anybody to write guest rows.
drop policy if exists "Native tracking self upsert" on public.native_app_tracking;
drop policy if exists "Admins read native tracking" on public.native_app_tracking;
drop policy if exists "Admins read native tracking log" on public.native_app_tracking_log;
drop policy if exists "Admins read native tracking hourly" on public.native_app_tracking_hourly;
revoke all on public.native_app_tracking, public.native_app_tracking_log,
  public.native_app_tracking_hourly from public, anon, authenticated;

-- Internal only. Row locking + checking the saved session makes repeated or
-- simultaneous disconnects idempotent, including sessions made by older apps.
create or replace function public.tum_native_presence_archive(
  p_tracking_id uuid, p_ended_at timestamptz
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_row public.native_app_tracking%rowtype;
  v_end timestamptz;
begin
  select * into v_row from public.native_app_tracking
  where id = p_tracking_id and user_id is not null and is_guest = false for update;
  if not found then return; end if;
  if v_row.status = 'offline' and exists (
    select 1 from public.native_app_tracking_log l
    where l.tracking_id = v_row.id and l.session_started_at = v_row.session_started_at
  ) then return; end if;
  -- Some old clients set offline through a ping without making an archive.
  -- Preserve that completed session on restart too, using its saved end time.
  v_end := greatest(v_row.session_started_at,
    case when v_row.status = 'offline' then v_row.updated_at
      else coalesce(p_ended_at, v_row.last_ping_at) end);
  insert into public.native_app_tracking_log (
    tracking_id, user_id, guest_token, is_guest, platform,
    email, first_name, last_name, current_screen, app_version,
    session_started_at, session_ended_at, last_ping_at, session_duration
  )
  select v_row.id, v_row.user_id, null, false, v_row.platform,
    u.email, u.first_name, u.last_name, v_row.current_screen, v_row.app_version,
    v_row.session_started_at, v_end, v_row.last_ping_at, v_end - v_row.session_started_at
  from public.users u where u.id = v_row.user_id
    and not exists (
      select 1 from public.native_app_tracking_log l
      where l.tracking_id = v_row.id and l.session_started_at = v_row.session_started_at
    );
  update public.native_app_tracking set status = 'offline', updated_at = v_end
  where id = v_row.id;
  -- Cleanup happens on writes only; idle/offline members retain their latest
  -- current row. Existing larger histories shrink on their next session close.
  delete from public.native_app_tracking_log l
  where l.user_id = v_row.user_id and l.is_guest = false and l.id not in (
    select recent.id from public.native_app_tracking_log recent
    where recent.user_id = v_row.user_id and recent.is_guest = false
    order by recent.session_ended_at desc, recent.id desc limit 20
  );
end;
$$;

create or replace function public.tum_native_track_ping(
  p_user_id uuid default null, p_guest_token text default null,
  p_platform text default 'ios', p_status text default 'online',
  p_screen text default null, p_app_version text default null,
  p_os_version text default null
)
returns void language plpgsql security definer set search_path = '' as $$
declare
  v_row public.native_app_tracking%rowtype;
  v_now timestamptz := now();
  v_platform text := lower(coalesce(nullif(btrim(p_platform), ''), 'ios'));
  v_status text := lower(coalesce(nullif(btrim(p_status), ''), 'online'));
begin
  -- Legacy guest calls are harmless no-ops. A caller can never supply another
  -- member's identity, including when using an anonymous Supabase key.
  if p_user_id is null then return; end if;
  if auth.uid() is null or auth.uid() <> p_user_id then
    raise exception 'Identité de présence non autorisée.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.users where id = p_user_id) then return; end if;
  if v_platform not in ('ios', 'android') then v_platform := 'ios'; end if;
  if v_status not in ('online', 'away', 'offline') then v_status := 'online'; end if;

  -- Serializes the first insert too, when there is no row to lock yet.
  perform pg_advisory_xact_lock(hashtextextended('tum-native:' || p_user_id::text, 0));
  select * into v_row from public.native_app_tracking
  where user_id = p_user_id and is_guest = false for update;
  if v_status <> 'online' then
    if found then
      perform public.tum_native_presence_archive(v_row.id,
        case when v_row.last_ping_at <= v_now - interval '180 seconds'
          then v_row.last_ping_at else v_now end);
    end if;
    return;
  end if;
  if not found then
    insert into public.native_app_tracking (
      user_id, is_guest, platform, status, current_screen, app_version, os_version,
      last_ping_at, session_started_at, updated_at
    ) values (
      p_user_id, false, v_platform, 'online', left(p_screen, 240),
      left(p_app_version, 40), left(p_os_version, 80), v_now, v_now, v_now
    );
    return;
  end if;
  if v_row.status <> 'online' or v_row.last_ping_at <= v_now - interval '180 seconds' then
    perform public.tum_native_presence_archive(v_row.id, v_row.last_ping_at);
    update public.native_app_tracking set session_started_at = v_now,
      current_screen = left(p_screen, 240), app_version = left(p_app_version, 40),
      os_version = left(p_os_version, 80)
    where id = v_row.id;
  end if;
  update public.native_app_tracking set
    platform = v_platform, status = 'online',
    current_screen = coalesce(left(p_screen, 240), current_screen),
    app_version = coalesce(left(p_app_version, 40), app_version),
    os_version = coalesce(left(p_os_version, 80), os_version),
    last_ping_at = v_now, updated_at = v_now
  where id = v_row.id;
end;
$$;

create or replace function public.tum_native_track_disconnect(
  p_user_id uuid default null, p_guest_token text default null
)
returns void language plpgsql security definer set search_path = '' as $$
declare v_row public.native_app_tracking%rowtype;
begin
  if p_user_id is null then return; end if;
  if auth.uid() is null or auth.uid() <> p_user_id then
    raise exception 'Identité de présence non autorisée.' using errcode = '42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('tum-native:' || p_user_id::text, 0));
  select * into v_row from public.native_app_tracking
  where user_id = p_user_id and is_guest = false for update;
  if found then
    perform public.tum_native_presence_archive(v_row.id,
      case when v_row.last_ping_at <= now() - interval '180 seconds'
        then v_row.last_ping_at else now() end);
  end if;
end;
$$;

create or replace function public.tum_native_presence_assert_admin()
returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not coalesce(public.user_has_permission(auth.uid(), 'admin.presence.view'), false) then
    raise exception 'Accès à la présence non autorisé.' using errcode = '42501';
  end if;
end;
$$;

create or replace function public.tum_native_presence_snapshot(
  p_mode text default 'online', p_user_id uuid default null,
  p_offset integer default 0, p_limit integer default 50, p_search text default ''
)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_mode text := lower(coalesce(nullif(btrim(p_mode), ''), 'online'));
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 100);
  v_offset integer := least(greatest(coalesce(p_offset, 0), 0), 100000);
  v_search text := lower(left(btrim(coalesce(p_search, '')), 200));
  v_now timestamptz := now();
  v_today timestamptz := date_trunc('day', now() at time zone 'Europe/Paris') at time zone 'Europe/Paris';
  v_result jsonb;
begin
  perform public.tum_native_presence_assert_admin();
  if v_mode not in ('online', 'recent', 'history') or
    (v_mode = 'history' and p_user_id is null) or
    (v_mode <> 'history' and p_user_id is not null) then
    raise exception 'Filtre de présence invalide.' using errcode = '22023';
  end if;
  with online_members as materialized (
    select t.user_id, t.last_ping_at from public.native_app_tracking t
    join public.users u on u.id = t.user_id
    where t.is_guest = false and t.platform = 'ios' and t.status = 'online'
      and t.user_id is not null and t.last_ping_at > v_now - interval '180 seconds'
  ), current_members as (
    select t.*, u.first_name, u.last_name, u.email,
      (t.status = 'online' and t.last_ping_at > v_now - interval '180 seconds') as is_online
    from public.native_app_tracking t join public.users u on u.id = t.user_id
    where t.is_guest = false and t.platform = 'ios'
      and (v_mode <> 'online' or (t.status = 'online' and t.last_ping_at > v_now - interval '180 seconds'))
      and (v_mode <> 'history' or t.user_id = p_user_id)
  ), history as (
    select l.* from public.native_app_tracking_log l
    join public.users u on u.id = l.user_id
    where v_mode = 'history' and l.user_id = p_user_id
      and l.is_guest = false and l.platform = 'ios'
    order by l.session_ended_at desc, l.id desc limit 20
  ), source as (
    select t.id, t.user_id, t.first_name, t.last_name, t.email,
      t.current_screen, t.last_ping_at, t.session_started_at,
      case when t.is_online then null::timestamptz
        when t.status = 'offline' then t.updated_at else t.last_ping_at end as disconnected_at,
      t.platform, case when t.is_online then 'online' else 'offline' end as status, t.app_version
    from current_members t
    where (v_mode <> 'history' or not exists (
        select 1 from history h where h.tracking_id = t.id and h.session_started_at = t.session_started_at
      ))
    union all
    select l.id, l.user_id, l.first_name, l.last_name, l.email,
      l.current_screen, coalesce(l.last_ping_at, l.session_ended_at), l.session_started_at,
      l.session_ended_at, l.platform, 'offline', l.app_version
    from history l
  ), matching as (
    select * from source
    where v_search = '' or strpos(lower(concat_ws(' ', first_name, last_name, email, current_screen)), v_search) > 0
    order by last_ping_at desc, id desc offset v_offset limit v_limit + 1
  ), page as (
    select * from matching order by last_ping_at desc, id desc limit v_limit
  )
  select jsonb_build_object(
    'fetchedAt', v_now, 'onlineWindowSeconds', 180, 'heartbeatSeconds', 90,
    -- Count using timestamp indexes without materializing all members' profile
    -- data. Member history only joins its selected profile; live rows only join
    -- recently active profiles. Counters remain global when filters are applied.
    'onlineCount', (select count(*) from online_members),
    -- Small global membership baseline for deduplicating live device events,
    -- independent of the displayed page/filter. No names or history here.
    'onlineMembers', coalesce((select jsonb_agg(jsonb_build_object(
      'userId', user_id, 'lastSeen', last_ping_at
    )) from online_members), '[]'::jsonb),
    'seenTodayCount', (select count(*) from public.native_app_tracking t
      join public.users u on u.id = t.user_id
      where t.is_guest = false and t.platform = 'ios' and t.user_id is not null
        and t.last_ping_at >= v_today),
    'hasMore', (select count(*) > v_limit from matching),
    'rows', coalesce((select jsonb_agg(jsonb_build_object(
      'id', id, 'userId', user_id, 'firstName', first_name, 'lastName', last_name,
      'email', email, 'currentPage', current_screen, 'lastSeen', last_ping_at,
      'connectedAt', session_started_at, 'disconnectedAt', disconnected_at,
      'platform', platform, 'status', status, 'appVersion', app_version
    ) order by last_ping_at desc, id desc) from page), '[]'::jsonb)
  ) into v_result;
  return v_result;
end;
$$;

-- Older native admin versions keep their RPC signatures, with the same new
-- permission boundary. Their reads no longer invoke pruning or metric writes.
create or replace function public.tum_native_track_list_active(
  p_limit integer default 100, p_offset integer default 0, p_platform text default null
)
returns table (
  presence_id uuid, user_id uuid, session_id text, is_anonymous boolean,
  email text, first_name text, last_name text, avatar_url text, status text,
  last_seen timestamptz, connected_at timestamptz, current_page text,
  device_type text, client_platform text, session_duration interval, is_active boolean,
  default_network_id text, default_network_name text, disconnected_at timestamptz
)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.tum_native_presence_assert_admin();
  return query select t.id, t.user_id, null::text, false,
    u.email::text, u.first_name::text, u.last_name::text, u.avatar_url::text, 'online'::text,
    t.last_ping_at, t.session_started_at, t.current_screen, t.platform, t.platform,
    now() - t.session_started_at, true, null::text, null::text, null::timestamptz
  from public.native_app_tracking t join public.users u on u.id = t.user_id
  where t.is_guest = false and t.status = 'online'
    and t.last_ping_at > now() - interval '180 seconds'
    and (nullif(btrim(p_platform), '') is null or t.platform = lower(btrim(p_platform)))
  order by t.last_ping_at desc, t.id desc
  offset least(greatest(coalesce(p_offset, 0), 0), 100000)
  limit least(greatest(coalesce(p_limit, 100), 1), 100);
end;
$$;

create or replace function public.tum_native_track_stats()
returns table (total_online integer, total_away integer, total_active integer, ios_count integer, android_count integer)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.tum_native_presence_assert_admin();
  return query select count(*)::integer, 0, count(*)::integer,
    count(*) filter (where t.platform = 'ios')::integer,
    count(*) filter (where t.platform = 'android')::integer
  from public.native_app_tracking t join public.users u on u.id = t.user_id
  where t.is_guest = false and t.status = 'online'
    and t.last_ping_at > now() - interval '180 seconds';
end;
$$;

create or replace function public.tum_native_track_log_by_day(
  p_date date default null, p_limit integer default 100, p_offset integer default 0
)
returns table (
  presence_id uuid, user_id uuid, session_id text, is_anonymous boolean,
  email text, first_name text, last_name text, avatar_url text, status text,
  last_seen timestamptz, connected_at timestamptz, current_page text,
  device_type text, client_platform text, session_duration interval, is_active boolean,
  default_network_id text, default_network_name text, disconnected_at timestamptz
)
language plpgsql stable security definer set search_path = '' as $$
declare v_date date := coalesce(p_date, (now() at time zone 'Europe/Paris')::date);
begin
  perform public.tum_native_presence_assert_admin();
  return query select l.id, l.user_id, null::text, false,
    l.email, l.first_name, l.last_name, l.avatar_url, 'offline'::text,
    l.last_ping_at, l.session_started_at, l.current_screen, l.platform, l.platform,
    l.session_duration, false, null::text, null::text, l.session_ended_at
  from public.native_app_tracking_log l join public.users u on u.id = l.user_id
  where l.is_guest = false
    and l.session_started_at >= v_date::timestamp at time zone 'Europe/Paris'
    and l.session_started_at < (v_date + 1)::timestamp at time zone 'Europe/Paris'
  order by l.session_started_at desc, l.id desc
  offset least(greatest(coalesce(p_offset, 0), 0), 100000)
  limit least(greatest(coalesce(p_limit, 100), 1), 100);
end;
$$;

create or replace function public.tum_native_track_chart_24h()
returns table (hour_label text, online_count integer, active_count integer, peak_count integer)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform public.tum_native_presence_assert_admin();
  -- Retained for old native clients; only a pre-existing scheduled metrics job
  -- can populate this legacy chart. The new admin page does not request it.
  return query select to_char(h.hour_slot at time zone 'Europe/Paris', 'HH24:00'),
    coalesce(m.ios_count + m.android_count, 0), coalesce(m.active_count, 0), coalesce(m.peak_count, 0)
  from generate_series(date_trunc('hour', now() - interval '23 hours'),
    date_trunc('hour', now()), interval '1 hour') h(hour_slot)
  left join public.native_app_tracking_hourly m on m.hour_bucket = h.hour_slot
  order by h.hour_slot;
end;
$$;

-- Maintenance entry points survive old installations, but only trusted service
-- jobs can call them. The new presence feature does not schedule these jobs.
create or replace function public.tum_native_track_prune_stale()
returns integer language plpgsql security definer set search_path = '' as $$
declare v_row public.native_app_tracking%rowtype; v_count integer := 0;
begin
  for v_row in select * from public.native_app_tracking
    where is_guest = false and user_id is not null and status <> 'offline'
      and last_ping_at <= now() - interval '180 seconds' for update skip locked
  loop
    perform public.tum_native_presence_archive(v_row.id, v_row.last_ping_at);
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;

create or replace function public.tum_native_track_snapshot_hourly()
returns void language plpgsql security definer set search_path = '' as $$
begin
  insert into public.native_app_tracking_hourly(hour_bucket, ios_count, android_count, active_count, peak_count, recorded_at)
  select date_trunc('hour', now()), count(*) filter (where t.platform = 'ios')::integer,
    count(*) filter (where t.platform = 'android')::integer, count(*)::integer, count(*)::integer, now()
  from public.native_app_tracking t join public.users u on u.id = t.user_id
  where t.is_guest = false and t.status = 'online' and t.last_ping_at > now() - interval '180 seconds'
  on conflict (hour_bucket) do update set ios_count = excluded.ios_count,
    android_count = excluded.android_count, active_count = excluded.active_count,
    peak_count = greatest(public.native_app_tracking_hourly.peak_count, excluded.peak_count), recorded_at = now();
end;
$$;

revoke all on function public.tum_native_presence_archive(uuid, timestamptz),
  public.tum_native_presence_assert_admin(),
  public.tum_native_track_ping(uuid, text, text, text, text, text, text),
  public.tum_native_track_disconnect(uuid, text),
  public.tum_native_presence_snapshot(text, uuid, integer, integer, text),
  public.tum_native_track_list_active(integer, integer, text),
  public.tum_native_track_stats(), public.tum_native_track_log_by_day(date, integer, integer),
  public.tum_native_track_chart_24h(), public.tum_native_track_prune_stale(),
  public.tum_native_track_snapshot_hourly() from public, anon, authenticated;
grant execute on function public.tum_native_track_ping(uuid, text, text, text, text, text, text),
  public.tum_native_track_disconnect(uuid, text) to authenticated, anon;
grant execute on function public.tum_native_presence_snapshot(text, uuid, integer, integer, text),
  public.tum_native_track_list_active(integer, integer, text), public.tum_native_track_stats(),
  public.tum_native_track_log_by_day(date, integer, integer), public.tum_native_track_chart_24h()
  to authenticated;
grant execute on function public.tum_native_track_prune_stale(), public.tum_native_track_snapshot_hourly() to service_role;

commit;

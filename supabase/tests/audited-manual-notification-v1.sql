CREATE OR REPLACE FUNCTION public.normalize_manual_notification_audience(p_audience jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare item jsonb; line jsonb; network_key text; normalized jsonb := '[]'; lines jsonb; seen text[] := '{}'; line_count integer := 0;
begin
  if p_audience is null or jsonb_typeof(p_audience) <> 'object'
     or (p_audience - 'mode' - 'networks') <> '{}'::jsonb
     or coalesce(p_audience->>'mode', '') not in ('all', 'selected')
     or jsonb_typeof(p_audience->'networks') is distinct from 'array' then
    raise exception 'Audience invalide.' using errcode = '22023';
  end if;
  if p_audience->>'mode' = 'all' then
    if jsonb_array_length(p_audience->'networks') <> 0 then
      raise exception 'Le mode tous ne doit contenir aucun filtre.' using errcode = '22023';
    end if;
    return jsonb_build_object('mode', 'all', 'networks', '[]'::jsonb);
  end if;
  if jsonb_array_length(p_audience->'networks') not between 1 and 100 then
    raise exception 'Sélectionnez entre 1 et 100 réseaux.' using errcode = '22023';
  end if;
  for item in select value from jsonb_array_elements(p_audience->'networks') loop
    if jsonb_typeof(item) <> 'object' or (item - 'networkId' - 'lineIds') <> '{}'::jsonb
       or jsonb_typeof(item->'networkId') is distinct from 'string'
       or char_length(btrim(item->>'networkId')) not between 1 and 160
       or jsonb_typeof(item->'lineIds') is distinct from 'array' then
      raise exception 'Sélection de réseau invalide.' using errcode = '22023';
    end if;
    network_key := lower(btrim(split_part(item->>'networkId', ':', 1)));
    if network_key = '' or network_key = any(seen) then
      raise exception 'Un réseau ne peut être sélectionné qu’une fois.' using errcode = '22023';
    end if;
    if not exists(select 1 from public.networks n where lower(btrim(split_part(n.network_id, ':', 1))) = network_key) then
      raise exception 'Réseau inconnu.' using errcode = '22023';
    end if;
    seen := array_append(seen, network_key);
    line_count := line_count + jsonb_array_length(item->'lineIds');
    if line_count > 500 then raise exception 'Maximum 500 lignes.' using errcode = '22023'; end if;
    for line in select value from jsonb_array_elements(item->'lineIds') loop
      if jsonb_typeof(line) <> 'string' or char_length(btrim(line #>> '{}')) not between 1 and 200 then
        raise exception 'Ligne invalide.' using errcode = '22023';
      end if;
      if not exists(select 1 from public.routes r where r.route_id = btrim(line #>> '{}')
        and lower(btrim(split_part(r.network_id, ':', 1))) = network_key) then
        raise exception 'Ligne inconnue sur ce réseau.' using errcode = '22023';
      end if;
    end loop;
    select coalesce(jsonb_agg(v order by v), '[]'::jsonb) into lines
      from (select distinct btrim(value #>> '{}') v from jsonb_array_elements(item->'lineIds')) deduped;
    normalized := normalized || jsonb_build_array(jsonb_build_object('networkId', network_key, 'lineIds', lines));
  end loop;
  select jsonb_agg(value order by value->>'networkId') into normalized from jsonb_array_elements(normalized);
  return jsonb_build_object('mode', 'selected', 'networks', normalized);
end;
$function$;

CREATE OR REPLACE FUNCTION public.manual_notification_targets(p_audience jsonb)
 RETURNS TABLE(user_id uuid, token text, platform text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  with current_device as (
    select d.user_id, d.token, d.platform, d.updated_at, d.id,
      row_number() over (partition by coalesce(nullif(d.device_id, ''), d.platform || ':' || d.token)
        order by d.updated_at desc nulls last, d.id desc) as device_rank
    from public.device_tokens d where d.platform in ('ios', 'android') and nullif(btrim(d.token), '') is not null
  ), current_token as (
    select d.*, row_number() over (partition by d.platform, d.token order by d.updated_at desc nulls last, d.id desc) as token_rank
    from current_device d where d.device_rank = 1
  )
  select d.user_id, d.token, d.platform from current_token d
  where d.token_rank = 1 and d.user_id is not null
    -- Match the traffic-alert preference exposed by the mobile app and website.
    -- The legacy notification_enabled field is not maintained by these clients.
    and not exists (select 1 from public.user_preferences p where p.user_id = d.user_id
      and p.notify_network_alerts = false)
    and (p_audience->>'mode' = 'all' or exists (
      select 1 from jsonb_array_elements(p_audience->'networks') selected
      where (jsonb_array_length(selected->'lineIds') = 0 and exists (
        select 1 from public.favorite_networks f where f.user_id = d.user_id
          and lower(btrim(split_part(f.network_id, ':', 1))) = selected->>'networkId'
      )) or exists (
        select 1 from public.favorite_lines f where f.user_id = d.user_id
          and lower(btrim(split_part(f.network_id, ':', 1))) = selected->>'networkId'
          and (jsonb_array_length(selected->'lineIds') = 0 or selected->'lineIds' ? f.line_id)
      )
    ));
$function$;

CREATE OR REPLACE FUNCTION public.preview_manual_notification_audience(p_audience jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare normalized jsonb; result jsonb;
begin
  if not coalesce(public.user_has_permission(auth.uid(), 'admin.notifications.manage'), false) then
    raise exception 'Accès refusé.' using errcode = '42501';
  end if;
  normalized := public.normalize_manual_notification_audience(p_audience);
  select jsonb_build_object('users', count(distinct t.user_id), 'devices', count(*),
    'ios', count(*) filter(where t.platform = 'ios'), 'android', count(*) filter(where t.platform = 'android'))
  into result from public.manual_notification_targets(normalized) t;
  return result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.enqueue_manual_notification_campaign(p_campaign_id uuid, p_created_by uuid, p_title text, p_body text, p_audience jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET statement_timeout TO '30s'
AS $function$
declare normalized jsonb; existing public.manual_notification_campaigns; result jsonb;
  network_context text; route_context text; published_at timestamptz := now();
begin
  if p_created_by is null or not coalesce(public.user_has_permission(p_created_by, 'admin.notifications.manage'), false) then
    raise exception 'Accès refusé.' using errcode = '42501';
  end if;
  if p_campaign_id is null or p_title is null or p_body is null
    or char_length(btrim(p_title)) not between 1 and 100 or char_length(btrim(p_body)) not between 1 and 1000 then
    raise exception 'Titre ou message invalide.' using errcode = '22023';
  end if;
  normalized := public.normalize_manual_notification_audience(p_audience);
  perform pg_advisory_xact_lock(hashtextextended(p_campaign_id::text, 0));
  select * into existing from public.manual_notification_campaigns where id = p_campaign_id;
  if found then
    if existing.created_by is distinct from p_created_by or existing.title <> btrim(p_title)
      or existing.body <> btrim(p_body) or existing.audience <> normalized then
      raise exception 'Cet identifiant est déjà utilisé pour un autre envoi.' using errcode = '22023';
    end if;
    return to_jsonb(existing);
  end if;
  insert into public.manual_notification_campaigns(id, created_by, title, body, audience)
  values(p_campaign_id, p_created_by, btrim(p_title), btrim(p_body), normalized);
  if normalized->>'mode' = 'selected' and jsonb_array_length(normalized->'networks') = 1 then
    -- Preserve the catalog's case for existing clients, while matching canonically.
    select n.network_id into network_context from public.networks n
      where lower(btrim(split_part(n.network_id, ':', 1))) = normalized->'networks'->0->>'networkId'
      order by length(n.network_id), n.network_id limit 1;
    if jsonb_array_length(normalized->'networks'->0->'lineIds') = 1 then
      route_context := normalized->'networks'->0->'lineIds'->>0;
    end if;
  end if;
  with targets as materialized (select * from public.manual_notification_targets(normalized)),
  inbox as (
    insert into public.user_notifications(user_id, title, body, type, network_id, route_id, is_read, created_at, event_key)
    select distinct t.user_id, btrim(p_title), btrim(p_body), 'network_banner_alert', network_context, route_context, false, published_at, 'manual:' || p_campaign_id::text
    from targets t returning id, user_id, created_at
  ), badges as (
    -- Keep badge writes schema-qualified: the legacy increment_user_badge
    -- helper relies on a search_path that this secured function does not expose.
    insert into public.user_badge as b (user_id, count)
    select i.user_id, 1 from inbox i order by i.user_id
    on conflict (user_id) do update set count = b.count + 1
    returning b.user_id, b.count as badge
  )
  insert into public.manual_notification_deliveries(campaign_id, user_id, notification_id, notification_created_at, token, platform, badge)
  select p_campaign_id, t.user_id, i.id, i.created_at, t.token, t.platform, b.badge
    from targets t join inbox i on i.user_id = t.user_id join badges b on b.user_id = t.user_id;
  update public.manual_notification_campaigns c set
    recipient_count = totals.users, device_count = totals.devices, ios_count = totals.ios, android_count = totals.android
  from (select count(distinct user_id)::integer users, count(*)::integer devices,
    count(*) filter(where platform='ios')::integer ios, count(*) filter(where platform='android')::integer android
    from public.manual_notification_deliveries where campaign_id=p_campaign_id) totals
  where c.id=p_campaign_id returning to_jsonb(c) into result;
  if (result->>'device_count')::integer = 0 then
    raise exception 'Aucun appareil joignable pour cette sélection.' using errcode = '22023';
  end if;
  return result;
end;
$function$;

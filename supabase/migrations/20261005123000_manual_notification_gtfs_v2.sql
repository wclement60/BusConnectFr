-- New admin-server RPCs for exact GTFS identity. Existing queued campaigns,
-- account preferences, inbox rows and legacy RPCs remain intact.
-- The trusted server verifies external route IDs against a pinned API snapshot.
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='30s';
DO $guard$ DECLARE actual text; BEGIN
  SELECT pg_get_functiondef('public.manual_notification_targets(jsonb)'::regprocedure) INTO actual;
  IF md5(replace(actual, 'CASE WHEN selected->>''identityMode'' = ''exact'' THEN f.network_id = selected->>''networkId'' ELSE lower(btrim(split_part(f.network_id, '':'', 1))) = selected->>''networkId'' END', 'lower(btrim(split_part(f.network_id, '':'', 1))) = selected->>''networkId''')) <> 'b6994c4737ef510566f86c9a7d307412' THEN
    RAISE EXCEPTION 'Manual notification targeting changed since the audited baseline';
  END IF;
END $guard$;
CREATE OR REPLACE FUNCTION public.normalize_manual_notification_audience_v2(p_audience jsonb, p_external_network_ids text[] DEFAULT '{}'::text[])
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE item jsonb; line jsonb; network_key text; normalized jsonb := '[]'; lines jsonb; seen text[] := '{}'; line_count integer := 0;
BEGIN
  IF p_audience IS NULL OR jsonb_typeof(p_audience) <> 'object'
     OR (p_audience - 'mode' - 'networks') <> '{}'::jsonb
     OR coalesce(p_audience->>'mode', '') NOT IN ('all', 'selected')
     OR jsonb_typeof(p_audience->'networks') IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Audience invalide.' USING errcode = '22023';
  END IF;
  IF p_external_network_ids IS NULL OR cardinality(p_external_network_ids) > 100
     OR coalesce(array_ndims(p_external_network_ids), 1) <> 1
     OR EXISTS(SELECT 1 FROM unnest(p_external_network_ids) n WHERE n IS NULL OR n = ''
       OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(p_audience->'networks') candidate WHERE candidate->>'networkId' = n)) THEN
    RAISE EXCEPTION 'Provenance des réseaux invalide.' USING errcode = '22023';
  END IF;
  IF p_audience->>'mode' = 'all' THEN
    IF jsonb_array_length(p_audience->'networks') <> 0 OR cardinality(p_external_network_ids) <> 0 THEN
      RAISE EXCEPTION 'Le mode tous ne doit contenir aucun filtre.' USING errcode = '22023';
    END IF;
    RETURN jsonb_build_object('mode', 'all', 'networks', '[]'::jsonb);
  END IF;
  IF jsonb_array_length(p_audience->'networks') NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'Sélectionnez entre 1 et 100 réseaux.' USING errcode = '22023';
  END IF;
  FOR item IN SELECT value FROM jsonb_array_elements(p_audience->'networks') LOOP
    IF jsonb_typeof(item) <> 'object' OR (item - 'networkId' - 'lineIds') <> '{}'::jsonb
       OR jsonb_typeof(item->'networkId') IS DISTINCT FROM 'string'
       OR char_length(item->>'networkId') NOT BETWEEN 1 AND 160
       OR (item->>'networkId') ~ '[[:cntrl:]]'
       OR jsonb_typeof(item->'lineIds') IS DISTINCT FROM 'array' THEN
      RAISE EXCEPTION 'Sélection de réseau invalide.' USING errcode = '22023';
    END IF;
    network_key := item->>'networkId';
    IF network_key = ANY(seen) THEN
      RAISE EXCEPTION 'Un réseau ne peut être sélectionné qu’une fois.' USING errcode = '22023';
    END IF;
    IF NOT EXISTS(SELECT 1 FROM public.networks n WHERE n.network_id = network_key) THEN
      RAISE EXCEPTION 'Réseau inconnu.' USING errcode = '22023';
    END IF;
    seen := array_append(seen, network_key);
    line_count := line_count + jsonb_array_length(item->'lineIds');
    IF line_count > 500 THEN RAISE EXCEPTION 'Maximum 500 lignes.' USING errcode = '22023'; END IF;
    FOR line IN SELECT value FROM jsonb_array_elements(item->'lineIds') LOOP
      IF jsonb_typeof(line) <> 'string' OR char_length(line #>> '{}') NOT BETWEEN 1 AND 200
         OR (line #>> '{}') ~ '[[:cntrl:]]' THEN
        RAISE EXCEPTION 'Ligne invalide.' USING errcode = '22023';
      END IF;
      -- This list comes only from the authenticated server after a pinned API
      -- catalogue check. Browser roles cannot invoke these v2 helper/RPCs.
      IF NOT network_key = ANY(p_external_network_ids)
         AND NOT EXISTS(SELECT 1 FROM public.routes r WHERE r.route_id = line #>> '{}' AND r.network_id = network_key) THEN
        RAISE EXCEPTION 'Ligne inconnue sur ce réseau.' USING errcode = '22023';
      END IF;
    END LOOP;
    SELECT coalesce(jsonb_agg(v ORDER BY v), '[]'::jsonb) INTO lines
      FROM (SELECT DISTINCT value #>> '{}' v FROM jsonb_array_elements(item->'lineIds')) deduped;
    normalized := normalized || jsonb_build_array(jsonb_build_object('networkId', network_key, 'lineIds', lines, 'identityMode', 'exact'));
  END LOOP;
  SELECT jsonb_agg(value ORDER BY value->>'networkId') INTO normalized FROM jsonb_array_elements(normalized);
  RETURN jsonb_build_object('mode', 'selected', 'networks', normalized);
END;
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
          and CASE WHEN selected->>'identityMode' = 'exact' THEN f.network_id = selected->>'networkId' ELSE lower(btrim(split_part(f.network_id, ':', 1))) = selected->>'networkId' END
      )) or exists (
        select 1 from public.favorite_lines f where f.user_id = d.user_id
          and CASE WHEN selected->>'identityMode' = 'exact' THEN f.network_id = selected->>'networkId' ELSE lower(btrim(split_part(f.network_id, ':', 1))) = selected->>'networkId' END
          and (jsonb_array_length(selected->'lineIds') = 0 or selected->'lineIds' ? f.line_id)
      )
    ));
$function$;

CREATE OR REPLACE FUNCTION public.preview_manual_notification_audience_v2(p_audience jsonb, p_actor_user_id uuid, p_external_network_ids text[] DEFAULT '{}'::text[])
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE normalized jsonb; result jsonb;
BEGIN
  IF p_actor_user_id IS NULL OR NOT coalesce(public.user_has_permission(p_actor_user_id, 'admin.notifications.manage'), false) THEN
    RAISE EXCEPTION 'Accès refusé.' USING errcode = '42501';
  END IF;
  normalized := public.normalize_manual_notification_audience_v2(p_audience, p_external_network_ids);
  SELECT jsonb_build_object('users', count(DISTINCT t.user_id), 'devices', count(*),
    'ios', count(*) FILTER(WHERE t.platform = 'ios'), 'android', count(*) FILTER(WHERE t.platform = 'android'))
  INTO result FROM public.manual_notification_targets(normalized) t;
  RETURN result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.enqueue_manual_notification_campaign_v2(p_campaign_id uuid, p_created_by uuid, p_title text, p_body text, p_audience jsonb, p_external_network_ids text[] DEFAULT '{}'::text[])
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
  normalized := public.normalize_manual_notification_audience_v2(p_audience, p_external_network_ids);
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
    network_context := normalized->'networks'->0->>'networkId';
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

REVOKE ALL ON FUNCTION public.normalize_manual_notification_audience_v2(jsonb,text[]) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.normalize_manual_notification_audience_v2(jsonb,text[]) TO service_role;
REVOKE ALL ON FUNCTION public.preview_manual_notification_audience_v2(jsonb,uuid,text[]) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.preview_manual_notification_audience_v2(jsonb,uuid,text[]) TO service_role;
REVOKE ALL ON FUNCTION public.enqueue_manual_notification_campaign_v2(uuid,uuid,text,text,jsonb,text[]) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.enqueue_manual_notification_campaign_v2(uuid,uuid,text,text,jsonb,text[]) TO service_role;
COMMIT;

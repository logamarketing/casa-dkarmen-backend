-- Lead source + AI traffic (2026-12-09) — where Casa D'Karmen's website
-- visitors and website orders come from, and which AI bots read the brand site.
-- Applied via `supabase db query --linked` (this file is the schema of record;
-- the project does not use `db push`). CREATE ONLY: nothing that exists is
-- altered, dropped or re-granted. No foreign key to ordenes_agente_voz (one
-- would add triggers to that table).
-- Rollback: scripts/rollback_20261209060000_karmen_lead_source_traffic.sql
--
--   karmen_page_visits    one row per page view from a real browser on the
--                         brand site ('web') or the order site ('order').
--                         No IP, no user agent, no cookie, no id of any kind.
--   karmen_lead_sources   per WEBSITE ORDER (its idempotency_key): how that
--                         browser first reached Casa D'Karmen, plus the
--                         optional "¿Cómo nos conociste?" answer. No name,
--                         phone, address, note or free text.
--   karmen_ai_bot_visits  a real page (in the brand site's sitemap, HTTP 200)
--                         read by a known AI / search bot, and whether its
--                         address is in the bot owner's published ranges.
--                         NEVER the address.
--   karmen_ai_bot_junk    per day and claimed bot: how many bot requests asked
--                         for something that is not a page (/.env ...). A
--                         count only, never the path.
--
-- SECURITY. RLS on with NO policy on all four; every table privilege revoked
-- from PUBLIC / anon / authenticated, and service_role keeps SELECT only. The
-- ONLY write path is the five karmen_track_* functions below: SECURITY DEFINER
-- (owner postgres), search_path '', field caps + global rate caps, EXECUTE
-- granted to service_role ONLY. Their one caller is the karmen-track edge
-- function (casa-dkarmen-menu-app), which validates and rate-limits first.
-- scripts/test_karmen_track_permissions.sql enumerates them by name and fails
-- if any other SECURITY DEFINER function becomes executable by anon.
--
-- `env` on every table: 'prod' only for the exact production hosts; anything
-- else (Netlify drafts, previews) is 'preview'. The report views are prod-only.

-- ----------------------------------------------------------------- tables --
create table public.karmen_page_visits (
  id             bigint generated always as identity primary key,
  created_at     timestamptz not null default now(),
  env            text not null check (env in ('prod', 'preview')),
  site           text not null check (site in ('web', 'order')),
  path           text not null check (path ~ '^/[a-z0-9/_-]{0,199}$'),
  referrer_host  text check (referrer_host ~ '^[a-z0-9.-]{1,253}$'),
  source_class   text not null check (source_class in ('google', 'google_maps', 'ai', 'facebook_instagram',
                                                       'whatsapp', 'internal', 'other', 'direct')),
  utm_source     text check (char_length(utm_source) <= 100),
  utm_medium     text check (char_length(utm_medium) <= 100),
  utm_campaign   text check (char_length(utm_campaign) <= 100),
  is_ai_referral boolean not null
);
create index karmen_page_visits_created_at on public.karmen_page_visits (created_at);

create table public.karmen_lead_sources (
  id                 bigint generated always as identity primary key,
  created_at         timestamptz not null default now(),
  idempotency_key    text not null unique check (idempotency_key ~ '^[A-Za-z0-9-]{8,64}$'),
  -- null until lead_source arrives (heard_about may create the row first).
  first_touch_source text check (first_touch_source in ('google', 'google_maps', 'ai', 'facebook_instagram',
                                                       'whatsapp', 'internal', 'other', 'direct')),
  referrer_host      text check (referrer_host ~ '^[a-z0-9.-]{1,253}$'),
  utm_source         text check (char_length(utm_source) <= 100),
  utm_medium         text check (char_length(utm_medium) <= 100),
  utm_campaign       text check (char_length(utm_campaign) <= 100),
  landing_site       text check (landing_site in ('web', 'order')),
  landing_path       text check (landing_path ~ '^/[a-z0-9/_-]{0,199}$'),
  first_touch_at     timestamptz,
  is_ai_referral     boolean,
  heard_about        text check (heard_about in ('google', 'google_maps', 'ai', 'facebook_instagram',
                                                 'whatsapp', 'recomendacion', 'otro')),
  heard_about_label  text check (char_length(heard_about_label) <= 40)
);

create table public.karmen_ai_bot_visits (
  id         bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  env        text not null check (env in ('prod', 'preview')),
  bot        text not null check (bot in ('ChatGPT-User', 'OAI-SearchBot', 'GPTBot', 'PerplexityBot',
                                          'Perplexity-User', 'ClaudeBot', 'Claude-User', 'Claude-SearchBot',
                                          'Bingbot', 'Googlebot')),
  bot_family text not null check (bot_family in ('ai', 'search')),
  path       text not null check (path ~ '^/[a-z0-9/_-]{0,199}$'),
  -- true/false = the address is / is not in the owner's published list;
  -- null = the list could not be read at that moment.
  verified   boolean
);
create index karmen_ai_bot_visits_created_at on public.karmen_ai_bot_visits (created_at);

create table public.karmen_ai_bot_junk (
  day   date not null,
  env   text not null check (env in ('prod', 'preview')),
  bot   text not null check (bot in ('ChatGPT-User', 'OAI-SearchBot', 'GPTBot', 'PerplexityBot',
                                     'Perplexity-User', 'ClaudeBot', 'Claude-User', 'Claude-SearchBot',
                                     'Bingbot', 'Googlebot')),
  count integer not null check (count >= 0),
  primary key (day, env, bot)
);

alter table public.karmen_page_visits enable row level security;
alter table public.karmen_lead_sources enable row level security;
alter table public.karmen_ai_bot_visits enable row level security;
alter table public.karmen_ai_bot_junk enable row level security;

revoke all on table public.karmen_page_visits, public.karmen_lead_sources,
                    public.karmen_ai_bot_visits, public.karmen_ai_bot_junk
  from public, anon, authenticated;
revoke insert, update, delete, truncate, references, trigger
  on table public.karmen_page_visits, public.karmen_lead_sources,
           public.karmen_ai_bot_visits, public.karmen_ai_bot_junk
  from service_role;

-- ---------------------------------------------------------------- writers --
-- Every writer returns a short code instead of raising, so the edge function
-- can tell "retry later" (not_found) from "stop" (duplicate / invalid):
--   ok | invalid | not_found | duplicate | rate_limited

-- One page view. Caps: 120 rows a minute, 20,000 a day (whole table).
create function public.karmen_track_visit(p jsonb) returns text
language plpgsql security definer set search_path = ''
as $$
declare
  v_source text := p ->> 'source_class';
  v_ref text := lower(p ->> 'referrer_host');
  v_tag text;
  v_utm text[] := array[null, null, null];
  i int := 0;
begin
  if jsonb_typeof(p) is distinct from 'object'
     or coalesce(p ->> 'env', '') not in ('prod', 'preview')
     or coalesce(p ->> 'site', '') not in ('web', 'order')
     or coalesce(p ->> 'path', '') !~ '^/[a-z0-9/_-]{0,199}$'
     or coalesce(v_source, '') not in ('google', 'google_maps', 'ai', 'facebook_instagram',
                                       'whatsapp', 'internal', 'other', 'direct') then
    return 'invalid';
  end if;
  if v_ref is not null and v_ref !~ '^[a-z0-9.-]{1,253}$' then
    v_ref := null;
  end if;
  foreach v_tag in array array[p ->> 'utm_source', p ->> 'utm_medium', p ->> 'utm_campaign'] loop
    i := i + 1;
    v_tag := btrim(v_tag);
    v_utm[i] := case when v_tag ~ '^[A-Za-z0-9._~ +-]{1,100}$' then v_tag end;
  end loop;
  if (select count(*) from public.karmen_page_visits where created_at > now() - interval '1 minute') >= 120
     or (select count(*) from public.karmen_page_visits where created_at > now() - interval '1 day') >= 20000 then
    return 'rate_limited';
  end if;
  insert into public.karmen_page_visits (env, site, path, referrer_host, source_class,
                                         utm_source, utm_medium, utm_campaign, is_ai_referral)
  values (p ->> 'env', p ->> 'site', p ->> 'path', v_ref, v_source,
          v_utm[1], v_utm[2], v_utm[3], v_source = 'ai');
  return 'ok';
end;
$$;

-- A website order's first touch, ONCE per order. Accepted only for an
-- idempotency_key that belongs to an ordenes_agente_voz row with
-- proveniencia 'Sitio Web' saved in the last 15 minutes. Cap: 30 a minute.
create function public.karmen_track_lead_source(p_key text, p jsonb) returns text
language plpgsql security definer set search_path = ''
as $$
declare
  v_source text := p ->> 'source';
  v_ref text := lower(p ->> 'referrer_host');
  v_landing_site text := p ->> 'landing_site';
  v_landing_path text := p ->> 'landing_path';
  v_at timestamptz;
  v_tag text;
  v_utm text[] := array[null, null, null];
  i int := 0;
  v_existing public.karmen_lead_sources%rowtype;
begin
  if coalesce(p_key, '') !~ '^[A-Za-z0-9-]{8,64}$' or jsonb_typeof(p) is distinct from 'object'
     or coalesce(v_source, '') not in ('google', 'google_maps', 'ai', 'facebook_instagram',
                                       'whatsapp', 'internal', 'other', 'direct') then
    return 'invalid';
  end if;
  if not exists (select 1 from public.ordenes_agente_voz o
                  where o.idempotency_key = p_key and o.proveniencia = 'Sitio Web'
                    and o.fecha > now() - interval '15 minutes' and o.fecha <= now() + interval '1 minute') then
    return 'not_found';
  end if;
  select * into v_existing from public.karmen_lead_sources where idempotency_key = p_key;
  if found and v_existing.first_touch_source is not null then
    return 'duplicate';
  end if;
  if (select count(*) from public.karmen_lead_sources where created_at > now() - interval '1 minute') >= 30 then
    return 'rate_limited';
  end if;
  if v_ref is not null and v_ref !~ '^[a-z0-9.-]{1,253}$' then
    v_ref := null;
  end if;
  if coalesce(v_landing_site, '') not in ('web', 'order') then
    v_landing_site := null;
  end if;
  if coalesce(v_landing_path, '') !~ '^/[a-z0-9/_-]{0,199}$' then
    v_landing_path := null;
  end if;
  foreach v_tag in array array[p ->> 'utm_source', p ->> 'utm_medium', p ->> 'utm_campaign'] loop
    i := i + 1;
    v_tag := btrim(v_tag);
    v_utm[i] := case when v_tag ~ '^[A-Za-z0-9._~ +-]{1,100}$' then v_tag end;
  end loop;
  begin
    v_at := (p ->> 'first_touch_at')::timestamptz;
  exception when others then
    v_at := null;
  end;
  if v_at > now() + interval '1 day' or v_at < now() - interval '2 years' then
    v_at := null;
  end if;
  insert into public.karmen_lead_sources as l (idempotency_key, first_touch_source, referrer_host, utm_source,
                                               utm_medium, utm_campaign, landing_site, landing_path,
                                               first_touch_at, is_ai_referral)
  values (p_key, v_source, v_ref, v_utm[1], v_utm[2], v_utm[3], v_landing_site, v_landing_path, v_at,
          v_source = 'ai')
  on conflict (idempotency_key) do update
    set first_touch_source = excluded.first_touch_source, referrer_host = excluded.referrer_host,
        utm_source = excluded.utm_source, utm_medium = excluded.utm_medium, utm_campaign = excluded.utm_campaign,
        landing_site = excluded.landing_site, landing_path = excluded.landing_path,
        first_touch_at = excluded.first_touch_at, is_ai_referral = excluded.is_ai_referral
    where l.first_touch_source is null;
  return case when found then 'ok' else 'duplicate' end;
end;
$$;

-- "¿Cómo nos conociste?" — one tap, ONCE per order, same 15-minute rule. The
-- label is decided HERE from the code; the browser never sends text.
create function public.karmen_track_heard_about(p_key text, p_answer text) returns text
language plpgsql security definer set search_path = ''
as $$
declare
  v_label text := case p_answer
    when 'google' then 'Google'
    when 'google_maps' then 'Google Maps'
    when 'ai' then 'ChatGPT u otra IA'
    when 'facebook_instagram' then 'Facebook / Instagram'
    when 'whatsapp' then 'WhatsApp'
    when 'recomendacion' then 'Recomendación'
    when 'otro' then 'Otro'
  end;
begin
  if coalesce(p_key, '') !~ '^[A-Za-z0-9-]{8,64}$' or v_label is null then
    return 'invalid';
  end if;
  if not exists (select 1 from public.ordenes_agente_voz o
                  where o.idempotency_key = p_key and o.proveniencia = 'Sitio Web'
                    and o.fecha > now() - interval '15 minutes' and o.fecha <= now() + interval '1 minute') then
    return 'not_found';
  end if;
  if exists (select 1 from public.karmen_lead_sources where idempotency_key = p_key and heard_about is not null) then
    return 'duplicate';
  end if;
  if (select count(*) from public.karmen_lead_sources where created_at > now() - interval '1 minute') >= 30 then
    return 'rate_limited';
  end if;
  insert into public.karmen_lead_sources as l (idempotency_key, heard_about, heard_about_label)
  values (p_key, p_answer, v_label)
  on conflict (idempotency_key) do update
    set heard_about = excluded.heard_about, heard_about_label = excluded.heard_about_label
    where l.heard_about is null;
  return case when found then 'ok' else 'duplicate' end;
end;
$$;

-- One real page read by a known bot. The edge function already checked the
-- sitemap + HTTP 200; the path rule here still refuses anything with a dot
-- (/.env, /wp-config.php), so junk cannot land here even on a direct call.
-- Cap: 120 rows a minute.
create function public.karmen_track_bot(p_bot text, p_path text, p_env text, p_verified boolean) returns text
language plpgsql security definer set search_path = ''
as $$
begin
  if coalesce(p_env, '') not in ('prod', 'preview') or coalesce(p_path, '') !~ '^/[a-z0-9/_-]{0,199}$'
     or coalesce(p_bot, '') not in ('ChatGPT-User', 'OAI-SearchBot', 'GPTBot', 'PerplexityBot', 'Perplexity-User',
                                    'ClaudeBot', 'Claude-User', 'Claude-SearchBot', 'Bingbot', 'Googlebot') then
    return 'invalid';
  end if;
  if (select count(*) from public.karmen_ai_bot_visits where created_at > now() - interval '1 minute') >= 120 then
    return 'rate_limited';
  end if;
  insert into public.karmen_ai_bot_visits (env, bot, bot_family, path, verified)
  values (p_env, p_bot, case when p_bot in ('Bingbot', 'Googlebot') then 'search' else 'ai' end, p_path, p_verified);
  return 'ok';
end;
$$;

-- A bot request for something that is not a page: +1 on today's count
-- (Guasave's day). At most 1,000,000 a day per bot and env.
create function public.karmen_track_bot_junk(p_bot text, p_env text) returns text
language plpgsql security definer set search_path = ''
as $$
begin
  if coalesce(p_env, '') not in ('prod', 'preview')
     or coalesce(p_bot, '') not in ('ChatGPT-User', 'OAI-SearchBot', 'GPTBot', 'PerplexityBot', 'Perplexity-User',
                                    'ClaudeBot', 'Claude-User', 'Claude-SearchBot', 'Bingbot', 'Googlebot') then
    return 'invalid';
  end if;
  insert into public.karmen_ai_bot_junk as j (day, env, bot, count)
  values ((now() at time zone 'America/Mazatlan')::date, p_env, p_bot, 1)
  on conflict (day, env, bot) do update set count = j.count + 1 where j.count < 1000000;
  return 'ok';
end;
$$;

-- ------------------------------------------------------------------ grants --
revoke execute on function public.karmen_track_visit(jsonb), public.karmen_track_lead_source(text, jsonb),
  public.karmen_track_heard_about(text, text), public.karmen_track_bot(text, text, text, boolean),
  public.karmen_track_bot_junk(text, text)
  from public, anon, authenticated;
grant execute on function public.karmen_track_visit(jsonb), public.karmen_track_lead_source(text, jsonb),
  public.karmen_track_heard_about(text, text), public.karmen_track_bot(text, text, text, boolean),
  public.karmen_track_bot_junk(text, text)
  to service_role;

-- ------------------------------------------------------------ report views --
-- Production only, Guasave's day. security_invoker: they read with the
-- caller's rights, so anon / authenticated see nothing (and are revoked too).
create view public.karmen_report_visits with (security_invoker = true) as
  select (created_at at time zone 'America/Mazatlan')::date as day, site, path, source_class,
         referrer_host, utm_source, utm_medium, utm_campaign, is_ai_referral
    from public.karmen_page_visits where env = 'prod';

create view public.karmen_report_bot_reads with (security_invoker = true) as
  select (created_at at time zone 'America/Mazatlan')::date as day, bot, bot_family, path, verified
    from public.karmen_ai_bot_visits where env = 'prod';

-- Every website order with its first touch and answer (or none). Order id and
-- day only — never a name, phone, address, note or amount.
create view public.karmen_report_orders with (security_invoker = true) as
  select o.id as order_id, (o.fecha at time zone 'America/Mazatlan')::date as day,
         coalesce(l.first_touch_source, 'sin dato') as first_touch_source, l.is_ai_referral,
         l.landing_site, l.landing_path, l.heard_about, l.heard_about_label
    from public.ordenes_agente_voz o
    left join public.karmen_lead_sources l on l.idempotency_key = o.idempotency_key
   where o.proveniencia = 'Sitio Web';

revoke all on table public.karmen_report_visits, public.karmen_report_bot_reads, public.karmen_report_orders
  from public, anon, authenticated;

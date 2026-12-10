-- Permissions test for the lead-source / AI-traffic engine (20261209060000).
-- Run: supabase db query --linked -f scripts/test_karmen_track_permissions.sql
-- Raises (and prints why) on ANY failure; on success returns one row per
-- SECURITY DEFINER function in public with who may execute it.
--
-- KNOWN_ANON lists the definers that were ALREADY anon-executable before this
-- engine existed (baseline read 2026-12-09, STEP 0). They are not this
-- engine's to change. Any other definer that becomes anon-executable fails.
do $$
declare
  known_anon text[] := array['karmen_dia_cerrado(date)', 'karmen_proxima_apertura(date)',
                             'trg_karmen_promo_en_menu()', 'trg_karmen_promo_cambio()',
                             'trg_karmen_reabrir_siembra()'];
  ours text[] := array['karmen_track_visit(jsonb)', 'karmen_track_lead_source(text,jsonb)',
                       'karmen_track_heard_about(text,text)', 'karmen_track_bot(text,text,text,boolean)',
                       'karmen_track_bot_junk(text,text)'];
  tabs text[] := array['karmen_page_visits', 'karmen_lead_sources', 'karmen_ai_bot_visits', 'karmen_ai_bot_junk',
                       'karmen_report_visits', 'karmen_report_bot_reads', 'karmen_report_orders'];
  problems text[] := '{}';
  r record;
  t text;
  priv text;
begin
  -- 1. Our five exist, are SECURITY DEFINER with search_path '', and only service_role may run them.
  foreach t in array ours loop
    select p.oid, p.prosecdef, p.proconfig into r
      from pg_proc p where p.oid = to_regprocedure('public.' || t);
    if r.oid is null then problems := problems || ('missing ' || t); continue; end if;
    if not r.prosecdef then problems := problems || (t || ' is not SECURITY DEFINER'); end if;
    if r.proconfig is null or not ('search_path=""' = any(r.proconfig)) then
      problems := problems || (t || ' search_path not empty'); end if;
    if has_function_privilege('anon', r.oid, 'EXECUTE') then problems := problems || ('anon can run ' || t); end if;
    if has_function_privilege('authenticated', r.oid, 'EXECUTE') then problems := problems || ('authenticated can run ' || t); end if;
    if exists (select 1 from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
                where p.oid = r.oid and a.grantee = 0 and a.privilege_type = 'EXECUTE') then
      problems := problems || ('PUBLIC can run ' || t); end if;
    if not has_function_privilege('service_role', r.oid, 'EXECUTE') then problems := problems || ('service_role cannot run ' || t); end if;
  end loop;
  -- 2. No other definer in public is anon-executable beyond the frozen baseline.
  for r in select p.oid::regprocedure::text as sig, replace(p.oid::regprocedure::text, 'public.', '') as short
             from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.prosecdef
              and (has_function_privilege('anon', p.oid, 'EXECUTE') or has_function_privilege('authenticated', p.oid, 'EXECUTE')) loop
    if not (replace(r.short, ' ', '') = any(known_anon)) then
      problems := problems || ('unexpected anon/authenticated-executable definer: ' || r.sig);
    end if;
  end loop;
  -- 3. Order RPCs stay closed to anon/authenticated: every api_insert_orden*
  --    plus the api_insert_comida / api_insert_desayuno wrappers (definer or
  --    invoker). api_insert_orden(jsonb) was the last open one, closed by
  --    20261210020000. The owner (postgres) and service_role must keep EXECUTE:
  --    the WhatsApp bot calls the wrappers as postgres.
  for r in select p.oid::regprocedure::text as sig, p.oid from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public'
              and (p.proname like 'api\_insert\_orden%' or p.proname in ('api_insert_comida', 'api_insert_desayuno')) loop
    if has_function_privilege('anon', r.oid, 'EXECUTE') or has_function_privilege('authenticated', r.oid, 'EXECUTE') then
      problems := problems || ('order RPC open: ' || r.sig);
    end if;
    if not has_function_privilege('postgres', r.oid, 'EXECUTE') or not has_function_privilege('service_role', r.oid, 'EXECUTE') then
      problems := problems || ('order RPC lost postgres/service_role EXECUTE: ' || r.sig);
    end if;
  end loop;
  -- 4. Tables: RLS on, zero policies; tables + views: no privilege at all for anon / authenticated.
  foreach t in array tabs loop
    if to_regclass('public.' || t) is null then problems := problems || ('missing ' || t); continue; end if;
    if t like 'karmen\_report\_%' = false then
      if not (select relrowsecurity from pg_class where oid = ('public.' || t)::regclass) then
        problems := problems || ('RLS off on ' || t); end if;
      if exists (select 1 from pg_policy where polrelid = ('public.' || t)::regclass) then
        problems := problems || ('policy exists on ' || t); end if;
      if has_table_privilege('service_role', 'public.' || t, 'INSERT') or has_table_privilege('service_role', 'public.' || t, 'DELETE') then
        problems := problems || ('service_role can write ' || t || ' directly'); end if;
    end if;
    foreach priv in array array['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE'] loop
      if has_table_privilege('anon', 'public.' || t, priv) then problems := problems || ('anon ' || priv || ' on ' || t); end if;
      if has_table_privilege('authenticated', 'public.' || t, priv) then problems := problems || ('authenticated ' || priv || ' on ' || t); end if;
    end loop;
  end loop;
  if array_length(problems, 1) > 0 then
    raise exception 'PERMISSIONS TEST FAILED: %', array_to_string(problems, ' | ');
  end if;
  raise notice 'PERMISSIONS TEST PASSED';
end
$$;
select p.oid::regprocedure::text as definer,
       has_function_privilege('anon', p.oid, 'EXECUTE') as anon,
       has_function_privilege('authenticated', p.oid, 'EXECUTE') as authenticated,
       has_function_privilege('service_role', p.oid, 'EXECUTE') as service_role
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.prosecdef
 order by 1;

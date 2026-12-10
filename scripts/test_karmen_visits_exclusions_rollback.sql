-- Test for 20261210010000_karmen_page_visits_exclusions (run AFTER it is applied):
--   supabase db query --linked -f scripts/test_karmen_visits_exclusions_rollback.sql
-- Everything happens inside ONE DO block that always ends by raising an
-- exception, so every row it writes is rolled back. Success is the error text
-- "ROLLED BACK - ALL PASS"; any other error names the check that failed.
-- Rows it writes (all rolled back): 5 prod page visits on path
-- /zz-test-exclusions, 1 fake 'Sitio Web' order id -990101 (negative id, no
-- sequence use) and its lead source. STEP 0 proved no trigger on
-- ordenes_agente_voz calls out (pg_net / http / n8n).
do $test$
declare
  n int;
  t numeric;
  r text;
begin
  -- 1. the columns, as specified
  select count(*) into n from information_schema.columns
   where table_schema = 'public' and table_name = 'karmen_page_visits'
     and ((column_name = 'excluded_reason' and data_type = 'text' and is_nullable = 'YES' and column_default is null)
       or (column_name = 'manual_flag' and data_type = 'boolean' and is_nullable = 'NO' and column_default = 'false'));
  if n <> 2 then raise exception 'FAIL 1: columns excluded_reason/manual_flag not as specified (% of 2)', n; end if;

  -- 2. security unchanged: RLS on, no policy, no anon/authenticated access,
  --    service_role cannot flag (UPDATE), views still security_invoker
  select count(*) into n from pg_class c join pg_namespace s on s.oid = c.relnamespace
   where s.nspname = 'public' and c.relname in ('karmen_page_visits','karmen_lead_sources','karmen_ai_bot_visits','karmen_ai_bot_junk')
     and c.relrowsecurity;
  if n <> 4 then raise exception 'FAIL 2a: RLS not on for all 4 tables (%)', n; end if;
  select count(*) into n from pg_policies where schemaname = 'public' and tablename like 'karmen\_%' and tablename in
    ('karmen_page_visits','karmen_lead_sources','karmen_ai_bot_visits','karmen_ai_bot_junk');
  if n <> 0 then raise exception 'FAIL 2b: % policies on karmen_ tables', n; end if;
  if has_table_privilege('anon', 'public.karmen_page_visits', 'SELECT,INSERT,UPDATE,DELETE')
     or has_table_privilege('authenticated', 'public.karmen_page_visits', 'SELECT,INSERT,UPDATE,DELETE')
     or has_table_privilege('anon', 'public.karmen_report_visits', 'SELECT')
     or has_table_privilege('authenticated', 'public.karmen_report_visits', 'SELECT')
     or has_table_privilege('anon', 'public.karmen_report_orders', 'SELECT')
     or has_table_privilege('authenticated', 'public.karmen_report_orders', 'SELECT') then
    raise exception 'FAIL 2c: anon/authenticated can reach a karmen_ table or view';
  end if;
  if has_table_privilege('service_role', 'public.karmen_page_visits', 'UPDATE')
     or has_column_privilege('service_role', 'public.karmen_page_visits', 'manual_flag', 'UPDATE') then
    raise exception 'FAIL 2d: service_role could flag rows';
  end if;
  select count(*) into n from pg_class c join pg_namespace s on s.oid = c.relnamespace
   where s.nspname = 'public' and c.relname in ('karmen_report_visits','karmen_report_orders','karmen_report_bot_reads')
     and 'security_invoker=true' = any (coalesce(c.reloptions, '{}'));
  if n <> 3 then raise exception 'FAIL 2e: report views lost security_invoker (% of 3)', n; end if;

  -- 3. flagged rows are ignored by the report view, never deleted
  insert into public.karmen_page_visits (env, site, path, source_class, is_ai_referral)
  values ('prod', 'web', '/zz-test-exclusions', 'google', false);                      -- counted
  insert into public.karmen_page_visits (env, site, path, source_class, is_ai_referral, excluded_reason)
  values ('prod', 'web', '/zz-test-exclusions', 'direct', false, 'automated_burst');  -- excluded by reason
  insert into public.karmen_page_visits (env, site, path, source_class, is_ai_referral, manual_flag)
  values ('prod', 'web', '/zz-test-exclusions', 'direct', false, true);               -- excluded by flag
  insert into public.karmen_page_visits (env, site, path, source_class, is_ai_referral, excluded_reason, manual_flag)
  values ('prod', 'web', '/zz-test-exclusions', 'direct', false, 'manual_flag', true); -- both
  select count(*) into n from public.karmen_report_visits where path = '/zz-test-exclusions';
  if n <> 1 then raise exception 'FAIL 3a: report view shows % rows, expected 1 (flagged rows must be ignored)', n; end if;
  select count(*) into n from public.karmen_page_visits where path = '/zz-test-exclusions';
  if n <> 4 then raise exception 'FAIL 3b: table holds % rows, expected 4 (nothing deleted)', n; end if;
  -- un-flagging puts a row back
  update public.karmen_page_visits set manual_flag = false where path = '/zz-test-exclusions' and manual_flag and excluded_reason is null;
  select count(*) into n from public.karmen_report_visits where path = '/zz-test-exclusions';
  if n <> 2 then raise exception 'FAIL 3c: un-flagged row did not come back (% rows)', n; end if;
  begin
    insert into public.karmen_page_visits (env, site, path, source_class, is_ai_referral, excluded_reason)
    values ('prod', 'web', '/zz-test-exclusions', 'direct', false, 'Juan Pérez 687…');
    raise exception 'FAIL 3d: free text accepted in excluded_reason';
  exception when check_violation then null;
  end;

  -- 4. the writer is unchanged: a new visit lands counted (reason null, flag false)
  r := public.karmen_track_visit('{"env":"prod","site":"web","path":"/zz-test-exclusions","source_class":"ai"}'::jsonb);
  if r <> 'ok' then raise exception 'FAIL 4a: karmen_track_visit answered %', r; end if;
  select count(*) into n from public.karmen_page_visits
   where path = '/zz-test-exclusions' and source_class = 'ai' and excluded_reason is null and not manual_flag;
  if n <> 1 then raise exception 'FAIL 4b: new visit not stored as counted'; end if;
  select count(*) into n from public.karmen_report_visits where path = '/zz-test-exclusions';
  if n <> 3 then raise exception 'FAIL 4c: report view shows % rows, expected 3', n; end if;

  -- 5. karmen_report_orders carries the order total (and nothing personal)
  insert into public.ordenes_agente_voz (id, fecha, proveniencia, idempotency_key, metodo_de_pago, modalidad, recoger, precio_total)
  overriding system value
  values (-990101, now(), 'Sitio Web', 'zztest-excl-0001', 'efectivo', 'recoger', true, 123.50);
  insert into public.karmen_lead_sources (idempotency_key, first_touch_source, landing_site, landing_path, is_ai_referral)
  values ('zztest-excl-0001', 'ai', 'web', '/', true);
  select total, first_touch_source into t, r from public.karmen_report_orders where order_id = -990101;
  if t is distinct from 123.50 or r <> 'ai' then raise exception 'FAIL 5a: report_orders total=% source=%', t, r; end if;
  select count(*) into n from information_schema.columns
   where table_schema = 'public' and table_name = 'karmen_report_orders'
     and column_name in ('cliente_nombre','telefono','direccion','notas');
  if n <> 0 then raise exception 'FAIL 5b: report_orders exposes personal columns'; end if;

  raise exception 'ROLLED BACK - ALL PASS (columns, security unchanged, flagged rows ignored and kept, writer unchanged, order totals)';
end
$test$;

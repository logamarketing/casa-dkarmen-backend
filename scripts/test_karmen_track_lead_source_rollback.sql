-- Order-link test for karmen_track_lead_source / karmen_track_heard_about
-- (migration 20261209060000). Run:
--   supabase db query --linked -f scripts/test_karmen_track_lead_source_rollback.sql
--
-- EVERYTHING here happens inside ONE DO block that always ends in RAISE
-- EXCEPTION, so Postgres rolls the whole block back: the fake orders, the
-- lead-source rows and the karmen_ai_bot_junk upsert never exist outside it.
-- The fake orders use OVERRIDING SYSTEM VALUE with negative ids, so not even
-- the ordenes_agente_voz id sequence moves. Allowed only because none of the
-- table's triggers (trg_karmen_modalidad, trg_pago_estricto,
-- trg_prevent_back_to_back_dupes_voz) calls out — STEP 0, 2026-12-09.
--
-- Outcome: the error text starts with "ROLLED BACK - ALL PASS" or
-- "ROLLED BACK - FAIL" followed by every check.
do $$
declare
  k_fresh  constant text := 'zztest-fresh-0001';
  k_fresh2 constant text := 'zztest-fresh-0002';
  k_old    constant text := 'zztest-old-0001';
  k_voice  constant text := 'zztest-voice-0001';
  ft constant jsonb := '{"source":"ai","referrer_host":"chatgpt.com","utm_source":"chatgpt.com",
                         "landing_site":"web","landing_path":"/menu","first_touch_at":"2026-12-09T12:00:00Z"}';
  results text[] := '{}';
  ok boolean := true;
  got text;
  row_ft text;
  row_ha text;
  procedure_check text;
begin
  insert into public.ordenes_agente_voz (id, fecha, proveniencia, idempotency_key, metodo_de_pago, modalidad, recoger)
  overriding system value values
    (-990001, now(),                        'Sitio Web',     k_fresh,  'efectivo', 'recoger', true),
    (-990002, now(),                        'Sitio Web',     k_fresh2, 'efectivo', 'recoger', true),
    (-990003, now() - interval '16 minutes', 'Sitio Web',    k_old,    'efectivo', 'recoger', true),
    (-990004, now(),                        'Agente de Voz', k_voice,  'efectivo', 'recoger', true);

  -- name, actual, expected
  for procedure_check, got in
    select * from (values
      ('lead_source fresh Sitio Web key',        public.karmen_track_lead_source(k_fresh, ft)),
      ('lead_source same key again (duplicate)', public.karmen_track_lead_source(k_fresh, ft)),
      ('lead_source unknown key',                public.karmen_track_lead_source('zztest-nope-0001', ft)),
      ('lead_source key 16 min old',             public.karmen_track_lead_source(k_old, ft)),
      ('lead_source voice-agent key',            public.karmen_track_lead_source(k_voice, ft)),
      ('lead_source malformed key',              public.karmen_track_lead_source('bad key!', ft)),
      ('lead_source bad source',                 public.karmen_track_lead_source(k_fresh2, '{"source":"evil"}')),
      ('heard_about fills once',                 public.karmen_track_heard_about(k_fresh, 'ai')),
      ('heard_about second time (duplicate)',    public.karmen_track_heard_about(k_fresh, 'google')),
      ('heard_about bad answer',                 public.karmen_track_heard_about(k_fresh2, 'free text')),
      ('heard_about old key',                    public.karmen_track_heard_about(k_old, 'google')),
      ('heard_about BEFORE lead_source',         public.karmen_track_heard_about(k_fresh2, 'recomendacion')),
      ('lead_source after heard_about',          public.karmen_track_lead_source(k_fresh2, '{"source":"direct"}')),
      ('lead_source after that (duplicate)',     public.karmen_track_lead_source(k_fresh2, '{"source":"google"}')),
      ('visit ok',                               public.karmen_track_visit('{"env":"preview","site":"web","path":"/menu","source_class":"google","referrer_host":"www.google.com"}')),
      ('visit junk path',                        public.karmen_track_visit('{"env":"preview","site":"web","path":"/.env","source_class":"direct"}')),
      ('bot read sitemap path',                  public.karmen_track_bot('ChatGPT-User', '/menu', 'preview', false)),
      ('bot read junk path',                     public.karmen_track_bot('ChatGPT-User', '/.env', 'preview', false)),
      ('bot unknown name',                       public.karmen_track_bot('EvilBot', '/menu', 'preview', false)),
      ('bot junk count',                         public.karmen_track_bot_junk('ChatGPT-User', 'preview'))
    ) v(n, r)
  loop
    results := results || (procedure_check || '=' || got);
  end loop;

  -- expected, in the same order
  if results is distinct from array[
      'lead_source fresh Sitio Web key=ok',
      'lead_source same key again (duplicate)=duplicate',
      'lead_source unknown key=not_found',
      'lead_source key 16 min old=not_found',
      'lead_source voice-agent key=not_found',
      'lead_source malformed key=invalid',
      'lead_source bad source=invalid',
      'heard_about fills once=ok',
      'heard_about second time (duplicate)=duplicate',
      'heard_about bad answer=invalid',
      'heard_about old key=not_found',
      'heard_about BEFORE lead_source=ok',
      'lead_source after heard_about=ok',
      'lead_source after that (duplicate)=duplicate',
      'visit ok=ok',
      'visit junk path=invalid',
      'bot read sitemap path=ok',
      'bot read junk path=invalid',
      'bot unknown name=invalid',
      'bot junk count=ok'] then
    ok := false;
  end if;

  -- The stored rows hold exactly what was accepted first.
  select first_touch_source || '/' || coalesce(heard_about, '-') || '/' || coalesce(heard_about_label, '-')
    into row_ft from public.karmen_lead_sources where idempotency_key = k_fresh;
  select first_touch_source || '/' || coalesce(heard_about, '-') || '/' || coalesce(heard_about_label, '-')
    into row_ha from public.karmen_lead_sources where idempotency_key = k_fresh2;
  results := results || ('row fresh=' || coalesce(row_ft, 'null')) || ('row fresh2=' || coalesce(row_ha, 'null'));
  if row_ft is distinct from 'ai/ai/ChatGPT u otra IA' or row_ha is distinct from 'direct/recomendacion/Recomendación' then
    ok := false;
  end if;
  if (select count(*) from public.karmen_lead_sources where idempotency_key in (k_old, k_voice)) <> 0 then
    ok := false;
    results := results || 'rows for refused keys exist'::text;
  end if;

  raise exception '% %', case when ok then 'ROLLED BACK - ALL PASS:' else 'ROLLED BACK - FAIL:' end,
    array_to_string(results, ' ; ');
end
$$;

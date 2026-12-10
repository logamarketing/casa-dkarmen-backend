-- Rollback of supabase/migrations/20261210010000_karmen_page_visits_exclusions.sql
-- Puts the two report views back exactly as 20261209060000 created them, then
-- drops the two columns. Any flags set in them are lost (the rows themselves
-- are untouched and count again). Revert traffic-report.mjs first (it reads
-- excluded_reason / manual_flag / total).
begin;
set local lock_timeout = '5s';

drop view if exists public.karmen_report_visits;
create view public.karmen_report_visits with (security_invoker = true) as
  select (created_at at time zone 'America/Mazatlan')::date as day, site, path, source_class,
         referrer_host, utm_source, utm_medium, utm_campaign, is_ai_referral
    from public.karmen_page_visits where env = 'prod';

-- `total` was appended, so this view must be dropped (not replaced) to remove it.
drop view if exists public.karmen_report_orders;
create view public.karmen_report_orders with (security_invoker = true) as
  select o.id as order_id, (o.fecha at time zone 'America/Mazatlan')::date as day,
         coalesce(l.first_touch_source, 'sin dato') as first_touch_source, l.is_ai_referral,
         l.landing_site, l.landing_path, l.heard_about, l.heard_about_label
    from public.ordenes_agente_voz o
    left join public.karmen_lead_sources l on l.idempotency_key = o.idempotency_key
   where o.proveniencia = 'Sitio Web';

revoke all on table public.karmen_report_visits, public.karmen_report_orders
  from public, anon, authenticated;

alter table public.karmen_page_visits
  drop column if exists manual_flag,
  drop column if exists excluded_reason;
commit;

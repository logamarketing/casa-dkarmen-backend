-- Exclude without deleting (2026-12-09) — ADDITIVE ONLY, on top of
-- 20261209060000_karmen_lead_source_traffic.sql. Applied via
-- `supabase db query --linked` (this file is the schema of record).
-- Rollback: scripts/rollback_20261210010000_karmen_page_visits_exclusions.sql
--
-- Two new columns on karmen_page_visits, both empty by default:
--   excluded_reason  text, null = counted. A short reason ('automated_burst',
--                    'prueba', ...) takes the row out of every report.
--   manual_flag      boolean, false = counted. true takes the row out of every
--                    report (Edgar's call, row by row or by time window).
-- Nothing is ever deleted: a flagged row stays, and un-flagging it puts it back.
-- Nothing sets either column automatically. Only the database owner can set
-- them (service_role keeps SELECT only; anon/authenticated have nothing), e.g.
--   update public.karmen_page_visits set manual_flag = true, excluded_reason = 'manual_flag'
--    where env = 'prod' and created_at between '…+00' and '…+00';
--
-- Report views: karmen_report_visits now ignores flagged rows, and
-- karmen_report_orders gains `total` (the order's precio_total; an amount, no
-- name/phone/address) for the monthly report. Both are replaced with the same
-- columns in the same order (total is appended), security_invoker kept, and
-- the original revokes repeated. RLS, policies (none), the karmen_track_*
-- writers and every grant are unchanged.

set lock_timeout = '5s'; -- never queue behind live traffic: fail and retry instead

alter table public.karmen_page_visits
  add column excluded_reason text null
    constraint karmen_page_visits_excluded_reason_chk
    check (excluded_reason is null or excluded_reason ~ '^[a-z0-9_-]{1,40}$'),
  add column manual_flag boolean not null default false;

create or replace view public.karmen_report_visits with (security_invoker = true) as
  select (created_at at time zone 'America/Mazatlan')::date as day, site, path, source_class,
         referrer_host, utm_source, utm_medium, utm_campaign, is_ai_referral
    from public.karmen_page_visits
   where env = 'prod' and excluded_reason is null and not manual_flag;

-- Every website order with its first touch and answer (or none). Order id,
-- day and total only — never a name, phone, address or note.
create or replace view public.karmen_report_orders with (security_invoker = true) as
  select o.id as order_id, (o.fecha at time zone 'America/Mazatlan')::date as day,
         coalesce(l.first_touch_source, 'sin dato') as first_touch_source, l.is_ai_referral,
         l.landing_site, l.landing_path, l.heard_about, l.heard_about_label,
         o.precio_total as total
    from public.ordenes_agente_voz o
    left join public.karmen_lead_sources l on l.idempotency_key = o.idempotency_key
   where o.proveniencia = 'Sitio Web';

revoke all on table public.karmen_report_visits, public.karmen_report_orders
  from public, anon, authenticated;

reset lock_timeout;

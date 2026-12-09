-- Rollback of supabase/migrations/20261209060000_karmen_lead_source_traffic.sql
-- Turn the writers off FIRST so nothing fails noisily in between (all of them
-- are fire-and-forget and fail open, so this order is tidy, not required):
--   1. Brand site: revert the tracking PR (or delete the Netlify env var
--      KARMEN_TRACK_SECRET and redeploy) — the bot log then only passes through.
--   2. Order site: revert the tracking PR.
--   3. `supabase functions delete karmen-track --project-ref edcjcehfedwxxucktxoj`
-- Then run this file. It drops ONLY the objects the migration created; no
-- existing table, function or grant is touched. The data in them is lost.
drop view if exists public.karmen_report_orders;
drop view if exists public.karmen_report_bot_reads;
drop view if exists public.karmen_report_visits;
drop function if exists public.karmen_track_bot_junk(text, text);
drop function if exists public.karmen_track_bot(text, text, text, boolean);
drop function if exists public.karmen_track_heard_about(text, text);
drop function if exists public.karmen_track_lead_source(text, jsonb);
drop function if exists public.karmen_track_visit(jsonb);
drop table if exists public.karmen_ai_bot_junk;
drop table if exists public.karmen_ai_bot_visits;
drop table if exists public.karmen_lead_sources;
drop table if exists public.karmen_page_visits;

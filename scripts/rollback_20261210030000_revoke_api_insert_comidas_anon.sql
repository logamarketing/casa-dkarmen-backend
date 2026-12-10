-- Rollback of supabase/migrations/20261210030000_revoke_api_insert_comidas_anon.sql
-- Restores the exact ACL from before (2026-12-09):
--   {=X/postgres, postgres=X/postgres, anon=X/postgres, authenticated=X/postgres, service_role=X/postgres}
-- (postgres and service_role were never touched.) Only run this if a caller
-- that uses the anon or authenticated role turns out to need it.
grant execute on function public.api_insert_comidas(jsonb) to public, anon, authenticated;

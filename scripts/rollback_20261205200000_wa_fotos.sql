-- Rollback of supabase/migrations/20261205200000_wa_fotos.sql
-- FIRST restore the n8n workflow "Karmen Comidas v2 — EN VIVO" (ATjDych7EdozDPEp)
-- to version 283dc0ed-e1ca-4080-8272-3df3aba0c169 and publish it; otherwise the
-- photo branch would hit missing tables (its errors are caught, but the log is lost).
drop table if exists public.wa_fotos_alertas;
drop table if exists public.wa_fotos_enviadas;

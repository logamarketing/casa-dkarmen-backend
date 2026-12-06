-- Rollback of supabase/migrations/20261205200000_wa_fotos.sql
-- FIRST restore the n8n workflow "Karmen Comidas v2 — EN VIVO" (ATjDych7EdozDPEp)
-- to version 283dc0ed-e1ca-4080-8272-3df3aba0c169 and publish it.
-- REQUIRED since n8n version e71484bd (2026-12-05 21:20): "Cargar Datos" reads
-- wa_fotos_enviadas on EVERY message, so dropping these tables while that
-- version (or any later one) is live makes every WhatsApp message fail.
drop table if exists public.wa_fotos_alertas;
drop table if exists public.wa_fotos_enviadas;

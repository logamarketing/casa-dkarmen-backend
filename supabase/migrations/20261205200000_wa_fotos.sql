-- WhatsApp dish photos — the record of every dish photo the WhatsApp bot
-- (n8n "Karmen Comidas v2 — EN VIVO", branch "Elegir Fotos") tried to send.
-- Applied 2026-12-05 via `supabase db query --linked` (this file is the schema
-- of record; the project does not use `db push`). Rollback:
-- scripts/rollback_20261205200000_wa_fotos.sql (restore the n8n workflow first).
--
-- Why a table: the rule "never the same photo twice to the same phone on the
-- same day" needs a memory, and nothing else records a sent photo. chat_context
-- must NOT be used for it: the bot reads Karmen's last message there ("sí, de
-- esas" and crossed-message detection), so a photo row would change replies.
--
-- The bot reserves a photo by INSERT ... ON CONFLICT DO NOTHING on the partial
-- unique index below, so the duplicate check holds even when two messages are
-- handled at the same moment. A failed photo ('fallo') leaves the index and can
-- be tried again later the same day. "fecha" is the America/Mazatlan date.
--
-- wa_fotos_alertas: one row per day on which a Telegram alert about a failed
-- photo went out — the primary key is what makes it "at most one alert a day".
--
-- Access model — same as dias_cerrados / promociones: RLS enabled with NO
-- policies and anon/authenticated privileges revoked. n8n connects as the
-- owner role (bypasses RLS); nothing public can read or write these rows
-- (they hold customer phone numbers).

create table public.wa_fotos_enviadas (
  id          bigint generated always as identity primary key,
  telefono    text        not null,
  fecha       date        not null,
  foto        text        not null,   -- menu_catalog.photo_path (the WebP); the bot sends platos/wa/<name>.jpg
  platillo    text        not null,   -- the caption: the dish name exactly as on the menu
  motivo      text        not null check (motivo in ('pregunta', 'pedido')),
  estado      text        not null default 'pendiente' check (estado in ('pendiente', 'enviada', 'fallo')),
  wamid       text,                   -- WhatsApp message id when sent
  error       text,
  creado_en   timestamptz not null default now(),
  cambiado_en timestamptz
);

comment on table public.wa_fotos_enviadas is
  'Dish photos the WhatsApp bot sent or tried to send. One photo per phone per Mazatlan day (failed ones excluded). Written only by n8n.';

create unique index wa_fotos_enviadas_una_al_dia
  on public.wa_fotos_enviadas (telefono, fecha, foto)
  where estado <> 'fallo';

create table public.wa_fotos_alertas (
  fecha     date primary key,
  detalle   text,
  creado_en timestamptz not null default now()
);

comment on table public.wa_fotos_alertas is
  'One row per Mazatlan day on which a "photo failed" Telegram alert went out (at most one a day).';

alter table public.wa_fotos_enviadas enable row level security;
alter table public.wa_fotos_alertas enable row level security;
revoke all on table public.wa_fotos_enviadas from anon, authenticated;
revoke all on table public.wa_fotos_alertas from anon, authenticated;

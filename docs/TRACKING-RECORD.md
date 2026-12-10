# TRACKING RECORD — what Casa D'Karmen's traffic numbers count, and what they leave out

The source for the caveats in every monthly report (`npm run traffic-report -- --month YYYY-MM`,
LoGa's client-visibility-research-report). If this file and the code disagree, the code wins and
this file is wrong: fix it.

All times are America/Mazatlan (Guasave) unless marked UTC. Only `env = 'prod'` rows are reported.

## 1. Dates that change what a number means

| What | When | Effect on the numbers |
|---|---|---|
| Tables + `karmen-track` edge function created | 2026-12-09 05:57 (migration) / 06:01 (function v1) | nothing counted yet: no page called it |
| **Counting + order sources live** (brand site PR #8, order site PR #1) | **2026-12-09 16:59:50** brand / **17:00:09** order (Netlify publish; first prod row 17:00:15) | first production rows. Every web order **before** this has `first_touch_source = 'sin dato'` |
| First full day counted | **2026-12-10** (`TRACKING_FIRST_DAY` in the report) | the funnel and "pedidos por cada 100 vistas" start here (launch day's orders all came before the launch: the kitchen closes at 16:50) |
| **Exclude columns** (migration 20261210010000: `excluded_reason`, `manual_flag`; report views skip flagged rows) | **2026-12-09 17:09:46** | nothing changes until Edgar flags a row |
| **Engaged views only** (brand PR #9, order PR #2) | **2026-12-09 17:35:14** brand / **17:35:29** order; first full day **2026-12-10** (`ENGAGED_FIRST_DAY`) | a page left within 3 s without a touch stops counting: only 2026-12-09 17:00–17:35 counted every page load; every full day is engaged-only. That is the rule, not a drop in visitors |

## 2. What each table counts

### `karmen_page_visits` — one row per counted page view (never a person)

Columns: time, `env` (prod/preview), `site` (`web` = casadkarmen.com, `order` = menudeldia),
`path`, `source_class`, referrer **host** only, `utm_source/medium/campaign`, `is_ai_referral`,
`excluded_reason`, `manual_flag`. **No IP, user agent, cookie, device detail or any id.**

A row is written only when ALL of these hold:

1. **A real browser, not automation.** Skipped: `navigator.webdriver`; Lighthouse/PageSpeed (no
   "Not A Brand" entry in the browser brands); a user agent matching
   `bot|crawl|spider|slurp|headless|lighthouse|pagespeed|preview|inspection|phantomjs|puppeteer|playwright|selenium`;
   a 0-size window; localhost.
2. **A real page.** Brand site: only pages that load `site.js` (the sitemap's pages; unknown paths
   get Netlify's plain 404, which counts nothing). Order site: only `/` (every other path shows the
   same app and is not counted).
3. **Engaged (from `ENGAGED_FIRST_DAY`; MASB's rule, masbconstruction.com PR #120):** the page was
   **visible 3 s in total**, or the visitor **tapped, pressed a key, used the wheel or scrolled
   more than 50 px** (real input only; scripted events don't count). Background-tab and prerender
   time doesn't count. A page left before that is never counted. *Before* that date: every page
   load counted once the browser was idle after load.
4. **Under the per-tab burst cap** (from `ENGAGED_FIRST_DAY`): at most 6 counted views per 20 s per
   tab; a 7th stops counting for that tab's session.
5. **Under the server caps:** per caller 30/min (edge function, in memory, never stored);
   all callers 120/min and 20,000/day (database function). Over a cap = not counted.

`source_class` (first match wins): `ai` (chatgpt.com, chat.openai.com, perplexity.ai, claude.ai,
gemini.google.com, copilot.microsoft.com, or `utm_source=chatgpt.com`), `google_maps`
(maps.google.*, google.*/maps, g.page, maps.app.goo.gl), `google` (google.* search, Google app),
`facebook_instagram`, `whatsapp` (wa.me, *.whatsapp.com, l.wl.co), a known `utm_source`, `internal`
(from casadkarmen.com itself, page to page), `other` (any other site), `direct` (no referrer, no utm).

**Caveats to state in a report:**
- Page views, not people: one person reading 4 pages = 4 rows.
- `direct` is not only "typed the address": many apps (WhatsApp, Instagram, Messenger in-app
  browsers, some email apps) send **no referrer**, so their visits land in `direct` unless the link
  carries a `utm_source`. WhatsApp and Facebook counts are therefore a **floor**.
- ChatGPT/AI is counted only when the AI's link sends a referrer or `utm_source=chatgpt.com`; an AI
  answer that made someone **type** the address shows as `direct`.
- `internal` = moving page to page inside casadkarmen.com; the report shows it apart from arrivals.
- Visitors who block JavaScript or the Supabase domain are not counted at all.

### `karmen_lead_sources` — one row per website order that a browser credited

`idempotency_key` (the order's), first-touch source/referrer host/utm/landing page/time,
`is_ai_referral`, optional `heard_about` + its label. **No name, phone, address, note or free text.**

- **First touch = the first visit from this browser** (stored on the phone in `localStorage`, key
  `karmen_ft`; first touch wins and is never overwritten). The brand site hands it to the order site
  in the link at the moment of the click. Another phone, another browser, private mode or cleared
  storage = a new first touch.
- Written only **after "¡Pedido enviado!"**, only for a `'Sitio Web'` order saved in
  `ordenes_agente_voz` in the last 15 minutes, once per order. The browser tries at 1.5 s and again
  ~3/10/30/60 s later; if the phone closes the page first, the order stays **`sin dato`**.
- `heard_about`: the optional "¿Cómo nos conociste?" chip, once per order, never required.

### `karmen_ai_bot_visits` — a known bot read a real page of casadkarmen.com

Brand site only (the order site has no bot log). Netlify edge function `karmen-bot-log`. Bots:
ChatGPT-User, OAI-SearchBot, GPTBot, Perplexity-User, PerplexityBot, Claude-User, Claude-SearchBot,
ClaudeBot (`ai`); Bingbot, Googlebot (`search`). A read is counted only for a **sitemap path that
answered 200 HTML**. `verified` = the caller's address is in the bot owner's published list
(true/false; null = the list couldn't be read). **The address is never stored.** Anything can claim
to be ChatGPT: read `verified = false` as "possibly an impostor".

### `karmen_ai_bot_junk` — per day and claimed bot: requests for non-pages

`/.env`, `/wp-admin`, … from something claiming to be a known bot. A count only, never the path.

## 3. Report views (what the monthly report reads)

| View | Rows | Leaves out |
|---|---|---|
| `karmen_report_visits` | prod page views, day in Mazatlán | preview rows; **rows with `excluded_reason` set or `manual_flag = true`** (from migration 20261210010000) |
| `karmen_report_bot_reads` | prod bot reads | preview rows |
| `karmen_report_orders` | **every** `'Sitio Web'` order, with its first touch (or `sin dato`), answer and `total` | voice/WhatsApp orders; no personal columns |

All are `security_invoker`; nobody but the database owner and `service_role` (SELECT) can read them.

## 4. Excluding rows (never deleting)

Nothing excludes a row automatically. The report's section 8 (**burst check**) only lists
suspicious stretches: minutes with 8+ views, the same page 3+ times ≤3 s apart, 3+ views in one
second, 8+ direct views in a row ≤10 s apart (UTC and Mazatlán). **Excluding is Edgar's call**, by
time window, with a short reason (`^[a-z0-9_-]{1,40}$`), run as the database owner:

```sql
update public.karmen_page_visits
   set manual_flag = true, excluded_reason = 'manual_flag'      -- or e.g. 'automated_burst'
 where env = 'prod' and created_at between '2026-12-10 02:00:00+00' and '2026-12-10 02:00:20+00';
```

Un-flag the same way (`manual_flag = false, excluded_reason = null`): the rows count again. Record
every flag here:

| Flagged on | Window (UTC) | Rows | Reason | Approved by |
|---|---|---|---|---|
| — | — | — | — | — |

## 5. Test rows

Previews write `env = 'preview'` rows (never reported). Live proofs write a few `prod` rows that are
deleted the same day and counted in the session notes. Fake orders in tests exist only inside
transactions that roll back (negative ids, `zztest-…` keys).

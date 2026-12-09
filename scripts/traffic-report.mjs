// Monthly lead-source + AI traffic report for Casa D'Karmen. PRODUCTION rows
// only (env = 'prod'); calendar months and days in America/Mazatlan (Guasave).
//   npm run traffic-report                       -> this month, so far
//   npm run traffic-report -- --month 2026-12    -> that calendar month
// What every number means, and what it leaves out: docs/TRACKING-RECORD.md.
// Reads through the linked Supabase CLI (`supabase db query --linked`, run from
// this repo), so no key is needed here. READ-ONLY: SELECTs only. The burst
// check only lists suspicious minutes; it never flags or changes a row.
// Developer flags: --print-sql prints the query; --from-json <file> renders a
// saved `supabase db query` answer instead of querying (used to test the
// report inside a rolled-back transaction).
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

// Dates the report has to state as caveats (docs/TRACKING-RECORD.md).
// Both went live AFTER the kitchen closed (16:50), so the day after is the
// first day fully under each rule; orders on earlier days have no source.
const TRACKING_FIRST_DAY = '2026-12-10'; // counting + order sources live 2026-12-09 evening
const ENGAGED_FIRST_DAY = null; // 'YYYY-MM-DD' — first full day of "engaged views only", set when published

// Burst check thresholds (report only). MASB's real busiest minute was 7 views;
// its crawlers did 25 and 34 per minute, ~1 every 2 s, all direct.
const BUSY_MINUTE = 8; // views in one minute
const SAME_PAGE_GAP_S = 3; // the same page again within this many seconds …
const SAME_PAGE_RUN = 3; // … this many times in a row
const SAME_SECOND = 3; // views in one second
const DIRECT_GAP_S = 10; // consecutive direct views at most this far apart …
const DIRECT_RUN = 8; // … this many in a row

const args = process.argv.slice(2);
const mi = args.indexOf('--month');
const asked = mi >= 0 ? args[mi + 1] : args.find((a) => /^\d{4}-\d{2}$/.test(a));
if (asked !== undefined && !/^\d{4}-(0[1-9]|1[0-2])$/.test(asked)) {
  console.error('Uso: npm run traffic-report -- --month YYYY-MM');
  process.exit(2);
}
const now = new Date(new Date().toLocaleString('en-US', { timeZone: 'America/Mazatlan' }));
const month = asked ?? `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}`;
const from = `${month}-01`;

const TS = (col) => `to_char(${col} at time zone 'UTC', 'YYYY-MM-DD HH24:MI:SS') || ' UTC / ' || to_char(${col} at time zone 'America/Mazatlan', 'YYYY-MM-DD HH24:MI:SS') || ' Mazatlán'`;

// One query; every row is (s = section, a..d = labels, n = number).
const SQL = `
with m as (select '${from}'::date as d0, ('${from}'::date + interval '1 month')::date as d1),
-- counted views (report view: prod, flagged rows left out)
v as (select r.* from public.karmen_report_visits r, m where r.day >= m.d0 and r.day < m.d1),
-- raw prod rows of the month, for the excluded count and the burst check
raw as (select p.id, p.created_at, p.site, p.path, p.source_class, p.excluded_reason, p.manual_flag
          from public.karmen_page_visits p, m
         where p.env = 'prod' and (p.created_at at time zone 'America/Mazatlan')::date >= m.d0
           and (p.created_at at time zone 'America/Mazatlan')::date < m.d1),
counted as (select * from raw where excluded_reason is null and not manual_flag),
o as (select r.* from public.karmen_report_orders r, m where r.day >= m.d0 and r.day < m.d1),
b as (select r.* from public.karmen_report_bot_reads r, m where r.day >= m.d0 and r.day < m.d1),
-- same page again and again, a few seconds apart (gaps-and-islands per page)
sp as (select *, case when created_at - lag(created_at) over w <= interval '${SAME_PAGE_GAP_S} seconds' then 0 else 1 end as brk
         from counted window w as (partition by site, path order by created_at)),
spg as (select *, sum(brk) over (partition by site, path order by created_at) as g from sp),
-- runs of direct views a few seconds apart, any page
dr as (select *, case when source_class = 'direct' and lag(source_class) over w = 'direct'
                       and created_at - lag(created_at) over w <= interval '${DIRECT_GAP_S} seconds' then 0 else 1 end as brk
         from counted window w as (order by created_at)),
drg as (select *, sum(brk) over (order by created_at) as g from dr)
select 'week' s, source_class a, to_char(date_trunc('week', day), 'YYYY-MM-DD') b, null c, null d, count(*)::numeric n from v group by 2, 3
union all select 'site', site, null, null, null, count(*) from v group by 2
union all select 'page', site, path, null, null, count(*) from v group by 2, 3
union all select 'ai_page', site, path, coalesce(referrer_host, 'etiqueta utm'), null, count(*) from v where is_ai_referral group by 2, 3, 4
union all select 'excluded', coalesce(excluded_reason, case when manual_flag then 'manual_flag' end), null, null, null, count(*)
            from raw where excluded_reason is not null or manual_flag group by 2
union all select 'bot', bot, bot_family, coalesce(verified::text, 'sin lista'), null, count(*) from b group by 2, 3, 4
union all select 'bot_junk', j.bot, null, null, null, sum(j.count) from public.karmen_ai_bot_junk j, m
            where j.env = 'prod' and j.day >= m.d0 and j.day < m.d1 group by 2
union all select 'orders', first_touch_source, null, null, null, count(*) from o group by 2
union all select 'orders_total', first_touch_source, null, null, null, coalesce(sum(total), 0) from o group by 2
union all select 'orders_pre', null, null, null, null, count(*) from o where day < '${TRACKING_FIRST_DAY}'
union all select 'orders_tracked', null, null, null, null, count(*) from o where day >= '${TRACKING_FIRST_DAY}'
union all select 'order_site_tracked', null, null, null, null, count(*) from v where site = 'order' and day >= '${TRACKING_FIRST_DAY}'
union all select 'heard', coalesce(heard_about_label, 'sin respuesta'), null, null, null, count(*) from o group by 2
union all select 'first_row', ${TS('min(created_at)')}, null, null, null, count(*) from counted
union all select 'busiest_min', x.mm, null, null, null, x.n from (
            select ${TS("date_trunc('minute', created_at)")} mm, count(*)::numeric n from counted group by date_trunc('minute', created_at)
             order by n desc, 1 limit 1) x
union all select 'burst_minute', x.mm, x.src, null, null, x.n from (
            select ${TS("date_trunc('minute', created_at)")} mm, string_agg(distinct source_class, ', ') src, count(*)::numeric n
              from counted group by date_trunc('minute', created_at) having count(*) >= ${BUSY_MINUTE}) x
union all select 'burst_second', x.ss, x.pages, null, null, x.n from (
            select ${TS("date_trunc('second', created_at)")} ss, string_agg(distinct site || ' ' || path, ', ') pages, count(*)::numeric n
              from counted group by date_trunc('second', created_at) having count(*) >= ${SAME_SECOND}) x
union all select 'burst_same_page', x.t0, x.t1, x.pg, null, x.n from (
            select ${TS('min(created_at)')} t0, ${TS('max(created_at)')} t1, min(site || ' ' || path) pg, count(*)::numeric n
              from spg group by site, path, g having count(*) >= ${SAME_PAGE_RUN}) x
union all select 'burst_direct', x.t0, x.t1, x.pages, null, x.n from (
            select ${TS('min(created_at)')} t0, ${TS('max(created_at)')} t1, count(distinct site || path)::text || ' páginas distintas' pages, count(*)::numeric n
              from drg where source_class = 'direct' group by g having count(*) >= ${DIRECT_RUN}) x
`;

if (args.includes('--print-sql')) {
  console.log(SQL);
  process.exit(0);
}
// The query's answer: a saved one (--from-json), or a fresh read. Only the
// management API's flaky login (HTTP 502) is retried.
function query() {
  const ji = args.indexOf('--from-json');
  if (ji >= 0) return readFileSync(args[ji + 1], 'utf8');
  const dir = mkdtempSync(join(tmpdir(), 'karmen-report-'));
  let last;
  try {
    writeFileSync(join(dir, 'q.sql'), SQL);
    for (let i = 0; i < 5; i++) {
      try {
        return execFileSync('supabase', ['db', 'query', '--linked', '-f', join(dir, 'q.sql')], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
      } catch (e) {
        last = e;
        if (!String(e.stderr).includes('502')) break;
      }
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
  console.error('No se pudo leer la base de datos (supabase db query --linked):', String(last?.stderr || last).slice(0, 400));
  process.exit(1);
}
const out = query();
const rows = JSON.parse(out.slice(out.indexOf('{'), out.lastIndexOf('}') + 1)).rows.map((r) => ({ ...r, n: Number(r.n) }));
const of = (s) => rows.filter((r) => r.s === s).sort((x, y) => y.n - x.n);
const sum = (list) => list.reduce((t, r) => t + r.n, 0);

const NAMES = {
  google: 'Google (búsqueda)', google_maps: 'Google Maps', ai: 'ChatGPT u otra IA', facebook_instagram: 'Facebook / Instagram',
  whatsapp: 'WhatsApp', other: 'Otro sitio', direct: 'Directo (dirección escrita, favorito o app)',
  internal: 'Desde nuestro propio sitio (página a página)', 'sin dato': 'Sin dato (pedido sin fuente guardada)',
};
const SITES = { web: 'casadkarmen.com', order: 'menudeldia' };
const money = (n) => `$${n.toLocaleString('es-MX', { minimumFractionDigits: 0, maximumFractionDigits: 2 })}`;
const pct = (n, of100) => (of100 ? ` (${Math.round((100 * n) / of100)}%)` : '');
const line = (label, n, of100) => `  ${String(n).padStart(6)}  ${label}${pct(n, of100)}`;
const h = (t) => console.log(`\n${t}\n${'-'.repeat(t.length)}`);
const none = (list, text) => { if (!list.length) console.log(`  (${text})`); };

// Weeks start on Monday and are clipped to the month.
const monthEnd = new Date(Date.UTC(+month.slice(0, 4), +month.slice(5, 7), 0)).toISOString().slice(0, 10);
const weekLabel = (start) => {
  const s = start < from ? from : start;
  const e0 = new Date(`${start}T00:00:00Z`);
  e0.setUTCDate(e0.getUTCDate() + 6);
  const e = e0.toISOString().slice(0, 10) > monthEnd ? monthEnd : e0.toISOString().slice(0, 10);
  return `${s.slice(8)}–${e.slice(8)}`;
};

console.log(`Casa D'Karmen — de dónde vienen las visitas y los pedidos — ${month}`);
console.log('Solo producción, hora de Guasave (America/Mazatlan). Sin cookies y sin datos personales:');
console.log('cada fila es una página vista, nunca una persona. Detalle y advertencias: docs/TRACKING-RECORD.md.');
const caveats = [];
if (month <= TRACKING_FIRST_DAY.slice(0, 7)) caveats.push(`el conteo empezó la noche del día anterior al ${TRACKING_FIRST_DAY}; antes no hay visitas ni fuente de pedidos`);
if (ENGAGED_FIRST_DAY && month <= ENGAGED_FIRST_DAY.slice(0, 7)) caveats.push(`desde el ${ENGAGED_FIRST_DAY} solo cuentan las vistas con interacción (3 s visibles o un toque); antes contaba toda carga de página, así que antes de esa fecha los números son algo más altos`);
if (!ENGAGED_FIRST_DAY) caveats.push('todavía cuenta toda carga de página (la regla de "solo vistas con interacción" no está publicada)');
for (const c of caveats) console.log(`  · Ojo: ${c}.`);

const weeks = of('week');
const total = sum(weeks);
const ext = weeks.filter((r) => r.a !== 'internal');
const extTotal = sum(ext);
h('1. Páginas vistas por fuente, por semana');
if (!total) console.log('  (todavía no hay visitas este mes)');
else {
  const wk = [...new Set(weeks.map((r) => r.b))].sort();
  const srcs = [...new Set(weeks.map((r) => r.a))].sort((x, y) => (x === 'internal') - (y === 'internal') ||
    sum(weeks.filter((r) => r.a === y)) - sum(weeks.filter((r) => r.a === x)));
  console.log(`  ${'fuente'.padEnd(52)}${wk.map((w) => weekLabel(w).padStart(8)).join('')}   total`);
  for (const s of srcs) {
    const cells = wk.map((w) => String(sum(weeks.filter((r) => r.a === s && r.b === w))).padStart(8)).join('');
    const t = sum(weeks.filter((r) => r.a === s));
    console.log(`  ${(NAMES[s] ?? s).slice(0, 51).padEnd(52)}${cells}  ${String(t).padStart(6)}${s === 'internal' ? '' : pct(t, extTotal)}`);
  }
  console.log(`  Llegadas de fuera: ${extTotal}. Total con navegación interna: ${total}.`);
  for (const r of of('site')) console.log(line(`en ${SITES[r.a]}`, r.n));
}
const excl = of('excluded');
console.log(`  Excluidas (se guardan, no se cuentan): ${sum(excl)}${excl.length ? ` — ${excl.map((r) => `${r.a} ${r.n}`).join(', ')}` : ''}.`);

h('2. Las 10 páginas más vistas');
for (const r of of('page').slice(0, 10)) console.log(line(`${SITES[r.a]} ${r.b}`, r.n));
none(of('page'), 'ninguna');

h('3. Llegadas desde ChatGPT u otra IA, por página');
for (const r of of('ai_page')) console.log(line(`${SITES[r.a]} ${r.b}  ← ${r.c}`, r.n));
none(of('ai_page'), 'ninguna este mes');

h('4. Bots de IA y buscadores que leyeron casadkarmen.com');
const bots = of('bot');
const junk = of('bot_junk');
for (const name of [...new Set([...bots.map((r) => r.a), ...junk.map((r) => r.a)])]) {
  const fam = bots.find((r) => r.a === name)?.b;
  const k = (v) => sum(bots.filter((r) => r.a === name && r.c === v));
  const j = sum(junk.filter((r) => r.a === name));
  console.log(`  ${name}${fam ? ` (${fam === 'ai' ? 'IA' : 'buscador'})` : ''}: ${k('true')} verificadas, ${k('false')} no verificadas (podrían ser impostores), ${k('sin lista')} sin lista para verificar, ${j} basura ignorada`);
}
none([...bots, ...junk], 'ninguna lectura este mes');
console.log('  "Basura" = un supuesto bot pidiendo algo que no es una página (/.env, /wp-admin…); solo se cuenta.');

h('5. Pedidos del sitio web, por cómo nos encontraron la primera vez');
const ord = of('orders');
const ordN = sum(ord);
const totals = of('orders_total');
for (const r of ord) console.log(`${line(NAMES[r.a] ?? r.a, r.n, ordN)}   ${money(totals.find((t) => t.a === r.a)?.n ?? 0)}`);
if (ordN) console.log(`  Total: ${ordN} pedidos web, ${money(sum(totals))}. (Solo conteos y montos: ningún nombre, teléfono ni domicilio.)`);
const pre = of('orders_pre')[0]?.n ?? 0;
if (pre) console.log(`  ${pre} de ellos son de antes del ${TRACKING_FIRST_DAY}, cuando todavía no se guardaba la fuente: por eso "sin dato".`);
none(ord, 'no hubo pedidos web este mes');

h('6. "¿Cómo nos conociste?" (respuesta opcional después del pedido)');
for (const r of of('heard')) console.log(line(r.a, r.n, ordN));
none(of('heard'), 'sin pedidos web');

h('7. Embudo: visitas → pedidos web');
const orderSite = of('site').find((r) => r.a === 'order')?.n ?? 0;
const orderSiteT = of('order_site_tracked')[0]?.n ?? 0;
const ordT = of('orders_tracked')[0]?.n ?? 0;
console.log(`  ${extTotal} llegadas de fuera (${total} páginas vistas en total) → ${orderSite} vistas del sitio de pedidos → ${ordN} pedidos web.`);
console.log(`  Desde el ${TRACKING_FIRST_DAY} (días con conteo completo): ${orderSiteT} vistas del sitio de pedidos → ${ordT} pedidos web` +
  (orderSiteT ? ` = ${Math.round((100 * ordT) / orderSiteT)} pedidos por cada 100 vistas del sitio de pedidos.` : '.'));
console.log('  Son páginas vistas, no personas: una persona puede ver varias. Pedidos web = todos los de "Sitio Web".');

h('8. Revisión de ráfagas (solo aviso: no cambia nada; marcar filas lo decide Edgar)');
const first = of('first_row')[0];
const busiest = of('busiest_min')[0];
if (first?.n) console.log(`  Minuto más ocupado del mes: ${busiest.a} — ${busiest.n} vistas.`);
const sect = (s, title, fmt) => {
  const list = of(s);
  console.log(`  ${title}: ${list.length ? '' : 'ninguno'}`);
  for (const r of list.slice(0, 15)) console.log(`    ${fmt(r)}`);
  if (list.length > 15) console.log(`    … y ${list.length - 15} más`);
};
sect('burst_minute', `Minutos con ${BUSY_MINUTE}+ vistas`, (r) => `${r.a} — ${r.n} vistas (${r.b})`);
sect('burst_same_page', `La misma página ${SAME_PAGE_RUN}+ veces seguidas, cada ≤${SAME_PAGE_GAP_S} s`, (r) => `${r.c}: ${r.n} veces, ${r.a} → ${r.b}`);
sect('burst_second', `Segundos con ${SAME_SECOND}+ vistas`, (r) => `${r.a} — ${r.n} vistas (${r.b})`);
sect('burst_direct', `Rachas de ${DIRECT_RUN}+ vistas "directo" seguidas, cada ≤${DIRECT_GAP_S} s`, (r) => `${r.a} → ${r.b}: ${r.n} vistas, ${r.c}`);
console.log('  Para excluir una ráfaga (solo con el OK de Edgar), ver docs/TRACKING-RECORD.md § Excluir filas.');
console.log('');

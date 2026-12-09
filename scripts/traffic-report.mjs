// Monthly lead-source + AI traffic report (2026-12-09). PRODUCTION rows only
// (the karmen_report_* views filter env = 'prod'); days are Guasave's.
//   npm run traffic-report              -> this month
//   npm run traffic-report -- 2026-11   -> that month
// Reads through the linked Supabase CLI (`supabase db query --linked`, run
// from this repo), so no key is needed here. Read-only: SELECTs on views/tables.
import { execFileSync } from 'node:child_process';
import { mkdtempSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const arg = process.argv[2];
const now = new Date(new Date().toLocaleString('en-US', { timeZone: 'America/Mazatlan' }));
const month = arg && /^\d{4}-\d{2}$/.test(arg) ? arg : `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}`;
const from = `${month}-01`;

const SQL = `
with m as (select '${from}'::date as d0, ('${from}'::date + interval '1 month')::date as d1)
select 'visits_source' s, source_class a, null b, null c, count(*)::int n from karmen_report_visits, m where day >= d0 and day < d1 and source_class <> 'internal' group by 2
union all select 'visits_internal', site, null, null, count(*)::int from karmen_report_visits, m where day >= d0 and day < d1 and source_class = 'internal' group by 2
union all select 'visits_site', site, null, null, count(*)::int from karmen_report_visits, m where day >= d0 and day < d1 group by 2
union all select 'visits_day', day::text, null, null, count(*)::int from karmen_report_visits, m where day >= d0 and day < d1 group by 2
union all select 'visits_page', site, path, null, count(*)::int from karmen_report_visits, m where day >= d0 and day < d1 group by 2, 3
union all select 'ai_page', site, path, referrer_host, count(*)::int from karmen_report_visits, m where day >= d0 and day < d1 and is_ai_referral group by 2, 3, 4
union all select 'bot_reads', bot, bot_family, coalesce(verified::text, 'sin lista'), count(*)::int from karmen_report_bot_reads, m where day >= d0 and day < d1 group by 2, 3, 4
union all select 'bot_pages', bot, path, null, count(*)::int from karmen_report_bot_reads, m where day >= d0 and day < d1 group by 2, 3
union all select 'bot_junk', bot, null, null, sum(count)::int from karmen_ai_bot_junk, m where env = 'prod' and day >= d0 and day < d1 group by 2
union all select 'orders_source', first_touch_source, null, null, count(*)::int from karmen_report_orders, m where day >= d0 and day < d1 group by 2
union all select 'heard_about', coalesce(heard_about_label, 'sin respuesta'), null, null, count(*)::int from karmen_report_orders, m where day >= d0 and day < d1 group by 2
`;

const dir = mkdtempSync(join(tmpdir(), 'karmen-report-'));
let out;
try {
  writeFileSync(join(dir, 'q.sql'), SQL);
  let last;
  for (let i = 0; i < 5; i++) {
    try {
      out = execFileSync('supabase', ['db', 'query', '--linked', '-f', join(dir, 'q.sql')], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
      break;
    } catch (e) {
      last = e;
      if (!String(e.stderr).includes('502')) break; // only the management API's flaky login is retried
    }
  }
  if (!out) {
    console.error('No se pudo leer la base de datos (supabase db query --linked):', String(last?.stderr || last).slice(0, 300));
    process.exit(1);
  }
} finally {
  rmSync(dir, { recursive: true, force: true });
}
const rows = JSON.parse(out.slice(out.indexOf('{'), out.lastIndexOf('}') + 1)).rows;
const of = (s) => rows.filter((r) => r.s === s).sort((x, y) => y.n - x.n);
const total = (s) => of(s).reduce((t, r) => t + r.n, 0);

const NAMES = {
  google: 'Google (búsqueda)', google_maps: 'Google Maps', ai: 'ChatGPT u otra IA', facebook_instagram: 'Facebook / Instagram',
  whatsapp: 'WhatsApp', other: 'Otro sitio', direct: 'Directo (escribió la dirección, un favorito o una app sin datos)',
  internal: 'Desde nuestro propio sitio', 'sin dato': 'Sin dato (pedido sin fuente guardada)',
};
const SITES = { web: 'casadkarmen.com', order: 'menudeldia (pedidos)' };
const line = (label, n, of100) => `  ${String(n).padStart(6)}  ${label}${of100 ? `  (${Math.round((100 * n) / of100)}%)` : ''}`;
const h = (t) => console.log(`\n${t}\n${'-'.repeat(t.length)}`);

console.log(`Casa D'Karmen — de dónde vienen las visitas y los pedidos — ${month} (solo producción, hora de Guasave)`);
console.log('Sin cookies y sin datos personales: cada fila es una página vista, nunca una persona.');

h('1. Páginas vistas, por de dónde llegaron');
const ext = total('visits_source');
for (const r of of('visits_source')) console.log(line(NAMES[r.a] ?? r.a, r.n, ext));
for (const r of of('visits_internal')) console.log(line(`(además, ${r.n === 1 ? 'una página' : 'páginas'} abiertas desde nuestro propio sitio en ${SITES[r.a]})`, r.n));
for (const r of of('visits_site')) console.log(line(`total en ${SITES[r.a]}`, r.n));
if (!ext && !total('visits_internal')) console.log('  (todavía no hay visitas este mes)');

h('2. Páginas vistas por día');
for (const r of of('visits_day').sort((x, y) => x.a.localeCompare(y.a))) console.log(line(r.a, r.n));

h('3. Páginas más vistas');
for (const r of of('visits_page').slice(0, 15)) console.log(line(`${SITES[r.a]} ${r.b}`, r.n));

h('4. Llegadas desde ChatGPT u otra IA, por página');
for (const r of of('ai_page')) console.log(line(`${SITES[r.a]} ${r.b}  ← ${r.c ?? 'etiqueta utm'}`, r.n));
if (!of('ai_page').length) console.log('  (ninguna este mes)');

h('5. Bots de IA y buscadores que leyeron casadkarmen.com');
for (const r of of('bot_reads')) console.log(line(`${r.a} (${r.b === 'ai' ? 'IA' : 'buscador'}) — ${r.c === 'true' ? 'verificado' : r.c === 'false' ? 'NO verificado (podría ser un impostor)' : 'sin lista para verificar'}`, r.n));
if (!of('bot_reads').length) console.log('  (ninguna lectura este mes)');
console.log('  Páginas que más leyeron:');
for (const r of of('bot_pages').slice(0, 10)) console.log(line(`${r.a} → ${r.b}`, r.n));
const junk = total('bot_junk');
if (junk) console.log(`  Basura ignorada (bots falsos pidiendo /.env, /wp-admin…): ${junk} (${of('bot_junk').map((r) => `${r.a} ${r.n}`).join(', ')})`);

h('6. Pedidos del sitio web, por cómo nos encontraron la primera vez');
const ord = total('orders_source');
for (const r of of('orders_source')) console.log(line(NAMES[r.a] ?? r.a, r.n, ord));
if (!ord) console.log('  (no hubo pedidos web este mes)');

h('7. "¿Cómo nos conociste?" (respuesta opcional después del pedido)');
for (const r of of('heard_about')) console.log(line(r.a, r.n, ord));
console.log('');

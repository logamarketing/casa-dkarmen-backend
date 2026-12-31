// deno test supabase/functions/karmen-gateway/cash_test.ts
// Not imported by index.ts, so it is never part of the deployed bundle.
import { assert, assertEquals, assertStrictEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { cashPayment, notasConPago, notifyBody } from "./cash.ts";

// Same normalization validateOrderFields applies to the raw body (index.ts: cash_amount / notes).
function fromBody(body: { metodo_de_pago: string; cash_amount?: unknown; notes?: string }, total: number) {
  const cash_amount = body.cash_amount == null ? "" : String(body.cash_amount).trim();
  const notes = typeof body.notes === "string" ? body.notes.trim() : "";
  const pago = cashPayment(body.metodo_de_pago, cash_amount, total);
  const orderPayload = { cliente_nombre: "Prueba", precio_total: total, notas: notasConPago(notes, pago), metodo_de_pago: body.metodo_de_pago };
  return { orderPayload, notify: notifyBody(orderPayload, pago) };
}

const cases: { name: string; body: { metodo_de_pago: string; cash_amount?: unknown; notes?: string }; total: number; notas: string; cash_amount: string | null }[] = [
  { name: 'Karen "500"/140', body: { metodo_de_pago: "cash", cash_amount: "500", notes: "" }, total: 140, notas: "Paga con $500 — cambio $360", cash_amount: "500" },
  { name: 'Jennifer "200"/150', body: { metodo_de_pago: "cash", cash_amount: "200", notes: "" }, total: 150, notas: "Paga con $200 — cambio $50", cash_amount: "200" },
  { name: 'Joel "200"/140', body: { metodo_de_pago: "cash", cash_amount: "200", notes: "" }, total: 140, notas: "Paga con $200 — cambio $60", cash_amount: "200" },
  { name: '"140"/140 exact', body: { metodo_de_pago: "cash", cash_amount: "140", notes: "" }, total: 140, notas: "Paga con $140", cash_amount: "140" },
  { name: '"100"/140 short', body: { metodo_de_pago: "cash", cash_amount: "100", notes: "" }, total: 140, notas: "Paga con $100", cash_amount: "100" },
  { name: '"abc"', body: { metodo_de_pago: "cash", cash_amount: "abc", notes: "" }, total: 140, notas: "N/A", cash_amount: null },
  { name: '"0"', body: { metodo_de_pago: "cash", cash_amount: "0", notes: "" }, total: 140, notas: "N/A", cash_amount: null },
  { name: '"" (empty)', body: { metodo_de_pago: "cash", cash_amount: "", notes: "" }, total: 140, notas: "N/A", cash_amount: null },
  { name: "absent", body: { metodo_de_pago: "cash", notes: "" }, total: 140, notas: "N/A", cash_amount: null },
  { name: 'card + "500"', body: { metodo_de_pago: "card", cash_amount: "500", notes: "" }, total: 140, notas: "N/A", cash_amount: null },
  { name: 'note + "500"/140', body: { metodo_de_pago: "cash", cash_amount: "500", notes: "sin cebolla" }, total: 140, notas: "sin cebolla · Paga con $500 — cambio $360", cash_amount: "500" },
  { name: "pickup card, no cash", body: { metodo_de_pago: "card", notes: "" }, total: 140, notas: "N/A", cash_amount: null },
  { name: "card + note", body: { metodo_de_pago: "card", notes: "sin cebolla" }, total: 140, notas: "sin cebolla", cash_amount: null },
  // Spoken forms (prevention, 30-dic follow-up): normalized, and the ticket gets the plain number.
  { name: '"500 pesos"/140', body: { metodo_de_pago: "cash", cash_amount: "500 pesos", notes: "" }, total: 140, notas: "Paga con $500 — cambio $360", cash_amount: "500" },
  { name: '"$500"/140', body: { metodo_de_pago: "cash", cash_amount: "$500", notes: "" }, total: 140, notas: "Paga con $500 — cambio $360", cash_amount: "500" },
  { name: '"500.00"/140', body: { metodo_de_pago: "cash", cash_amount: "500.00", notes: "" }, total: 140, notas: "Paga con $500 — cambio $360", cash_amount: "500" },
  { name: '"1,000"/140', body: { metodo_de_pago: "cash", cash_amount: "1,000", notes: "" }, total: 140, notas: "Paga con $1000 — cambio $860", cash_amount: "1000" },
  { name: '" 200 "/150', body: { metodo_de_pago: "cash", cash_amount: " 200 ", notes: "" }, total: 150, notas: "Paga con $200 — cambio $50", cash_amount: "200" },
  { name: '"$ 500 MXN"/140', body: { metodo_de_pago: "cash", cash_amount: "$ 500 MXN", notes: "" }, total: 140, notas: "Paga con $500 — cambio $360", cash_amount: "500" },
  { name: '"500.50"/140', body: { metodo_de_pago: "cash", cash_amount: "500.50", notes: "" }, total: 140, notas: "Paga con $500.50 — cambio $360.50", cash_amount: "500.50" },
  { name: '"quinientos"', body: { metodo_de_pago: "cash", cash_amount: "quinientos", notes: "" }, total: 140, notas: "N/A", cash_amount: null },
  { name: '"-200"', body: { metodo_de_pago: "cash", cash_amount: "-200", notes: "" }, total: 140, notas: "N/A", cash_amount: null },
  { name: '"200 o 500"', body: { metodo_de_pago: "cash", cash_amount: "200 o 500", notes: "" }, total: 140, notas: "N/A", cash_amount: null },
  { name: '"200 500"', body: { metodo_de_pago: "cash", cash_amount: "200 500", notes: "" }, total: 140, notas: "N/A", cash_amount: null },
  { name: '"1,5" (decimal comma)', body: { metodo_de_pago: "cash", cash_amount: "1,5", notes: "" }, total: 140, notas: "N/A", cash_amount: null },
  { name: '"$" alone', body: { metodo_de_pago: "cash", cash_amount: "$", notes: "" }, total: 140, notas: "N/A", cash_amount: null },
  { name: 'card + "500 pesos"', body: { metodo_de_pago: "card", cash_amount: "500 pesos", notes: "" }, total: 140, notas: "N/A", cash_amount: null },
];

const table: string[] = [];
for (const c of cases) {
  Deno.test(c.name, () => {
    const { orderPayload, notify } = fromBody(c.body, c.total);
    assertEquals(orderPayload.notas, c.notas);
    assertStrictEquals(typeof orderPayload.notas, "string");
    assertStrictEquals(orderPayload.precio_total, c.total); // the verified total is never touched
    assertStrictEquals(notify.precio_total, c.total);
    assertEquals(notify.notas, c.notas); // ticket and database carry the same notas
    if (c.cash_amount === null) {
      assert(!("cash_amount" in notify), "no cash_amount key when there is nothing to record");
      assertStrictEquals(notify, orderPayload); // exactly today's body
    } else {
      assertStrictEquals((notify as Record<string, unknown>).cash_amount, c.cash_amount);
    }
    const json = JSON.stringify(notify);
    assert(!/NaN|undefined|Infinity/.test(json), json);
    table.push(`${c.name.padEnd(22)} | notas=${JSON.stringify(orderPayload.notas).padEnd(46)} | notify=${json}`);
  });
}

Deno.test("print table", () => console.log("\n" + table.join("\n")));

// Cash orders: the bill the customer pays with, and the change the driver must carry.
// Pure (no env, no I/O) so it is testable without starting the gateway (cash_test.ts).
// It never computes or alters the order total: `total` is the server-verified quote, read only.

export interface CashPayment {
  cash_amount: string; // the normalized amount ("500" for "$500 pesos"), what the kitchen ticket prints
  nota: string; // "Paga con $500 — cambio $360" (change part only when > 0)
}

function money(n: number): string {
  return Number.isInteger(n) ? String(n) : n.toFixed(2);
}

// What Karmen may say around the number: "$500", "500 pesos", "$ 500 MXN", "500.00", "1,000".
// After dropping "$" / "peso(s)" / "mxn", what is left must be ONE plain number (thousands commas
// only in groups of three). Anything else ("quinientos", "200 o 500", "200 500", "-200", "1,5")
// is no amount: never a guess. Inner spaces are not removed, or "200 500" would read as 200500.
export function parseCashAmount(value: string): number | null {
  if (typeof value !== "string") return null;
  const s = value.toLowerCase().replace(/\$|pesos?|mxn/g, " ").trim();
  if (!/^(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?$/.test(s)) return null;
  const n = Number(s.replace(/,/g, ""));
  return Number.isFinite(n) && n > 0 ? n : null;
}

// null = nothing to record (card, or an amount that is missing / empty / zero / not readable):
// the order then goes out exactly as before, with no cash_amount and no extra text.
export function cashPayment(metodoDePago: string, cashAmount: string, total: number): CashPayment | null {
  if (metodoDePago !== "cash") return null;
  const paga = parseCashAmount(cashAmount);
  if (paga === null) return null;
  const cambio = Number.isFinite(total) ? Math.round((paga - total) * 100) / 100 : 0;
  const nota = cambio > 0 ? `Paga con $${money(paga)} — cambio $${money(cambio)}` : `Paga con $${money(paga)}`;
  return { cash_amount: money(paga), nota };
}

// The customer's note first, then the cash line; "N/A" when there is neither (today's value).
export function notasConPago(notes: string, pago: CashPayment | null): string {
  return [notes, pago?.nota].filter((s) => typeof s === "string" && s.length > 0).join(" · ") || "N/A";
}

// Body for the Order Notify webhook: the order payload, plus cash_amount only when there is one.
export function notifyBody<T extends Record<string, unknown>>(orderPayload: T, pago: CashPayment | null): T | (T & { cash_amount: string }) {
  return pago ? { ...orderPayload, cash_amount: pago.cash_amount } : orderPayload;
}

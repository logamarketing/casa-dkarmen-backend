// Cash orders: the bill the customer pays with, and the change the driver must carry.
// Pure (no env, no I/O) so it is testable without starting the gateway (cash_test.ts).
// It never computes or alters the order total: `total` is the server-verified quote, read only.

export interface CashPayment {
  cash_amount: string; // forwarded to the kitchen ticket exactly as Karmen sent it
  nota: string; // "Paga con $500 — cambio $360" (change part only when > 0)
}

function money(n: number): string {
  return Number.isInteger(n) ? String(n) : n.toFixed(2);
}

// null = nothing to record (card, or an amount that is missing / empty / zero / not a number):
// the order then goes out exactly as before, with no cash_amount and no extra text.
export function cashPayment(metodoDePago: string, cashAmount: string, total: number): CashPayment | null {
  if (metodoDePago !== "cash") return null;
  const raw = typeof cashAmount === "string" ? cashAmount.trim() : "";
  if (!raw) return null;
  const paga = Number(raw);
  if (!Number.isFinite(paga) || paga <= 0) return null;
  const cambio = Number.isFinite(total) ? Math.round((paga - total) * 100) / 100 : 0;
  const nota = cambio > 0 ? `Paga con $${money(paga)} — cambio $${money(cambio)}` : `Paga con $${money(paga)}`;
  return { cash_amount: raw, nota };
}

// The customer's note first, then the cash line; "N/A" when there is neither (today's value).
export function notasConPago(notes: string, pago: CashPayment | null): string {
  return [notes, pago?.nota].filter((s) => typeof s === "string" && s.length > 0).join(" · ") || "N/A";
}

// Body for the Order Notify webhook: the order payload, plus cash_amount only when there is one.
export function notifyBody<T extends Record<string, unknown>>(orderPayload: T, pago: CashPayment | null): T | (T & { cash_amount: string }) {
  return pago ? { ...orderPayload, cash_amount: pago.cash_amount } : orderPayload;
}

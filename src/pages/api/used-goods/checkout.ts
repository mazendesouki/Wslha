// وصّلها — POST /api/used-goods/checkout
// The money-moving route — customer phone always comes from the
// verified token. client_request_id comes from the browser (generated
// once per page load, see used-goods/checkout.astro) and is reused
// as-is on a retry so marketplace_checkout()'s idempotency check can
// catch a genuine double-submit; we only mint a fresh one here as a
// fallback for a caller that didn't send one.
// marketplace_checkout has EXECUTE revoked from anon/authenticated
// (security-313) — this route is the only path in, via the service-role key.
import type { APIRoute } from 'astro';
import { randomUUID } from 'node:crypto';
import { verifyAccessToken, svc } from '../../../lib/session';

export const prerender = false;

export const POST: APIRoute = async ({ request }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  const payload = verifyAccessToken(token);
  if (!payload) return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });

  let body: any;
  try { body = await request.json(); } catch { return new Response(JSON.stringify({ error: 'invalid_body' }), { status: 400 }); }
  const { customer_name, delivery_address, delivery_lat, delivery_lng, payment_method, client_request_id } = body || {};
  if (!customer_name || !delivery_address || !['wallet', 'cash'].includes(payment_method)) {
    return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });
  }

  const res = await svc('rpc/marketplace_checkout', {
    method: 'POST',
    body: JSON.stringify({
      p_client_request_id: client_request_id || randomUUID(),
      p_customer_phone: payload.sub,
      p_customer_name: customer_name,
      p_delivery_address: delivery_address,
      p_delivery_lat: delivery_lat ?? null,
      p_delivery_lng: delivery_lng ?? null,
      p_payment_method: payment_method,
    }),
  });
  if (!res.ok) {
    const errText = await res.text().catch(() => '');
    let errCode = 'checkout_failed';
    if (errText.includes('insufficient_wallet_balance')) errCode = 'insufficient_wallet_balance';
    else if (errText.includes('cart_has_unavailable_items')) errCode = 'cart_has_unavailable_items';
    else if (errText.includes('cart_empty')) errCode = 'cart_empty';
    else if (errText.includes('service_unavailable')) errCode = 'service_unavailable';
    return new Response(JSON.stringify({ error: errCode }), { status: 422 });
  }
  return new Response(JSON.stringify({ ok: true, order: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

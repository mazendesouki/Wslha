// وصّلها — POST /api/used-goods-seller/order-update-fulfillment
// marketplace_seller_update_fulfillment has EXECUTE revoked from
// anon/authenticated (security-314) — this route is the only path in.
import type { APIRoute } from 'astro';
import { verifyAccessToken, svc } from '../../../lib/session';

export const prerender = false;

const VALID_STATUSES = ['accepted', 'preparing', 'ready', 'dispatched', 'delivered', 'cancelled', 'returned'];

export const POST: APIRoute = async ({ request }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  const payload = verifyAccessToken(token);
  if (!payload) return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });

  let body: any;
  try { body = await request.json(); } catch { return new Response(JSON.stringify({ error: 'invalid_body' }), { status: 400 }); }
  const { seller_order_id, status, note } = body || {};
  if (!seller_order_id || !VALID_STATUSES.includes(status)) {
    return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });
  }

  const res = await svc('rpc/marketplace_seller_update_fulfillment', {
    method: 'POST',
    body: JSON.stringify({ p_seller_phone: payload.sub, p_seller_order_id: seller_order_id, p_status: status, p_note: note || null }),
  });
  if (!res.ok) {
    const errText = await res.text().catch(() => '');
    let errCode = 'update_failed';
    if (errText.includes('order_not_found')) errCode = 'order_not_found';
    else if (errText.includes('not_seller_managed')) errCode = 'not_seller_managed';
    return new Response(JSON.stringify({ error: errCode }), { status: 422 });
  }
  const ok = await res.json();
  return new Response(JSON.stringify({ ok: !!ok }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

// وصّلها — POST /api/used-goods-seller/offer-respond
// marketplace_respond_offer has EXECUTE revoked from anon/
// authenticated (security-314) — this route is the only path in.
import type { APIRoute } from 'astro';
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
  const { offer_id, action, counter_price } = body || {};
  if (!offer_id || !['accept', 'reject', 'counter'].includes(action)) {
    return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });
  }
  if (action === 'counter' && !(Number(counter_price) > 0)) {
    return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });
  }

  const res = await svc('rpc/marketplace_respond_offer', {
    method: 'POST',
    body: JSON.stringify({ p_seller_phone: payload.sub, p_offer_id: offer_id, p_action: action, p_counter_price: counter_price ?? null }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'respond_failed' }), { status: 502 });
  const ok = await res.json();
  return new Response(JSON.stringify({ ok: !!ok }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

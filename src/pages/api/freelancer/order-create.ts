// وصّلها — POST /api/freelancer/order-create
// Customer-facing: request an order/booking with a freelancer.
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
  const { freelancer_phone, listing_id, price, note } = body || {};
  if (!freelancer_phone) return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });

  const res = await svc('rpc/freelancer_create_order', {
    method: 'POST',
    body: JSON.stringify({
      p_freelancer_phone: freelancer_phone, p_customer_phone: payload.sub,
      p_listing_id: listing_id ?? null, p_price: price ?? null, p_note: note ?? null,
    }),
  });
  if (!res.ok) {
    const errText = await res.text().catch(() => '');
    const errCode = errText.includes('freelancer_not_available') ? 'freelancer_not_available' : 'order_failed';
    return new Response(JSON.stringify({ error: errCode }), { status: 422 });
  }
  return new Response(JSON.stringify({ ok: true, order: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

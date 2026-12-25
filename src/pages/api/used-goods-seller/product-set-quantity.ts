// وصّلها — POST /api/used-goods-seller/product-set-quantity
// marketplace_set_product_quantity has EXECUTE revoked from anon/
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
  const { product_id, quantity } = body || {};
  if (!product_id || quantity == null) return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });

  const res = await svc('rpc/marketplace_set_product_quantity', {
    method: 'POST',
    body: JSON.stringify({ p_seller_phone: payload.sub, p_product_id: product_id, p_quantity: Math.max(0, Number(quantity) || 0) }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'set_quantity_failed' }), { status: 502 });
  const ok = await res.json();
  return new Response(JSON.stringify({ ok: !!ok }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

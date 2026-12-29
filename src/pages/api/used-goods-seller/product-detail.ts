// وصّلها — POST /api/used-goods-seller/product-detail
// One of my own products, with images + attributes, regardless of
// status (draft/rejected/etc — public RLS only exposes approved/
// sold_out). marketplace_my_product_detail has EXECUTE revoked from
// anon/authenticated (security-314) — this route is the only path in.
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
  const { product_id } = body || {};
  if (!product_id) return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });

  const res = await svc('rpc/marketplace_my_product_detail', {
    method: 'POST',
    body: JSON.stringify({ p_seller_phone: payload.sub, p_product_id: product_id }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'detail_failed' }), { status: 502 });
  const rows = await res.json();
  const product = Array.isArray(rows) ? rows[0] ?? null : rows;
  if (!product) return new Response(JSON.stringify({ error: 'not_found' }), { status: 404 });
  return new Response(JSON.stringify({ product }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

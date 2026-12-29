// وصّلها — POST /api/used-goods/my-interactions
// Given a product_id and/or seller_phone, returns whether the verified
// customer has favorited that product / is following that seller.
// marketplace_favorites/followers have no public-read RLS policy, so
// this has to go through RPCs gated by the token-derived phone — never
// a client-supplied one, same reasoning as every other route here.
// marketplace_my_favorite_ids/my_following_phones have EXECUTE revoked
// from anon/authenticated (security-313) — this route is the only path
// in, via the service-role key.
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
  const { product_id, seller_phone } = body || {};

  const [favRes, folRes] = await Promise.all([
    svc('rpc/marketplace_my_favorite_ids', { method: 'POST', body: JSON.stringify({ p_customer_phone: payload.sub }) }),
    svc('rpc/marketplace_my_following_phones', { method: 'POST', body: JSON.stringify({ p_customer_phone: payload.sub }) }),
  ]);
  const favIds: string[] = favRes.ok ? await favRes.json() : [];
  const folPhones: string[] = folRes.ok ? await folRes.json() : [];

  return new Response(JSON.stringify({
    is_favorited: product_id ? favIds.includes(product_id) : false,
    is_following: seller_phone ? folPhones.includes(seller_phone) : false,
  }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

// وصّلها — POST /api/used-goods/cart-get
// Cart contents are personal (what someone's about to buy) — reading it
// has to be phone-scoped to the verified token too, not just writes, or
// anyone could read anyone else's cart by guessing their phone.
// marketplace_get_cart has EXECUTE revoked from anon/authenticated
// (security-313) — this route is the only path in, via the service-role
// key, so that's enforced at the DB layer too, not just here.
import type { APIRoute } from 'astro';
import { verifyAccessToken, svc } from '../../../lib/session';

export const prerender = false;

export const POST: APIRoute = async ({ request }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  const payload = verifyAccessToken(token);
  if (!payload) return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });

  const res = await svc('rpc/marketplace_get_cart', {
    method: 'POST',
    body: JSON.stringify({ p_customer_phone: payload.sub }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'cart_fetch_failed' }), { status: 502 });
  return new Response(JSON.stringify({ items: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

// وصّلها — POST /api/used-goods/toggle-favorite
// Same IDOR-fix shape as /api/marketplace/update-item.ts: the customer
// phone passed to the RPC comes from the verified access token, never
// from the request body, so one user can't toggle another's favorites.
// marketplace_toggle_favorite has EXECUTE revoked from anon/authenticated
// (security-313) — this route is the only path in, via the service-role
// key, so the app-layer phone check above can't be bypassed by calling
// the RPC directly with the anon key.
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

  const res = await svc('rpc/marketplace_toggle_favorite', {
    method: 'POST',
    body: JSON.stringify({ p_customer_phone: payload.sub, p_product_id: product_id }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'toggle_failed' }), { status: 502 });
  const favorited = await res.json();
  return new Response(JSON.stringify({ favorited }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

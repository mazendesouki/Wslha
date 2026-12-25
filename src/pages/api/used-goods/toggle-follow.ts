// وصّلها — POST /api/used-goods/toggle-follow
// marketplace_toggle_follow has EXECUTE revoked from anon/authenticated
// (security-313) — this route is the only path in, via the service-role key.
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
  const { seller_phone } = body || {};
  if (!seller_phone) return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });

  const res = await svc('rpc/marketplace_toggle_follow', {
    method: 'POST',
    body: JSON.stringify({ p_customer_phone: payload.sub, p_seller_phone: seller_phone }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'toggle_failed' }), { status: 502 });
  const following = await res.json();
  return new Response(JSON.stringify({ following }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

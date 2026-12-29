// وصّلها — POST /api/used-goods-seller/profile
// My own seller profile (null if not registered yet).
// marketplace_my_seller_profile has EXECUTE revoked from anon/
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

  const res = await svc('rpc/marketplace_my_seller_profile', {
    method: 'POST',
    body: JSON.stringify({ p_seller_phone: payload.sub }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'profile_failed' }), { status: 502 });
  const seller = await res.json();
  return new Response(JSON.stringify({ seller: seller && seller.id ? seller : null }), {
    status: 200, headers: { 'Content-Type': 'application/json' },
  });
};

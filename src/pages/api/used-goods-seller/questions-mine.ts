// وصّلها — POST /api/used-goods-seller/questions-mine
// marketplace_my_seller_questions has EXECUTE revoked from anon/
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

  const res = await svc('rpc/marketplace_my_seller_questions', {
    method: 'POST',
    body: JSON.stringify({ p_seller_phone: payload.sub }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'list_failed' }), { status: 502 });
  return new Response(JSON.stringify({ questions: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

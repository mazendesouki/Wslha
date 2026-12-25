// وصّلها — POST /api/used-goods/ask-question
// marketplace_ask_question has EXECUTE revoked from anon/authenticated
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
  const { product_id, question } = body || {};
  if (!product_id || !question || String(question).trim().length < 3) {
    return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });
  }

  const res = await svc('rpc/marketplace_ask_question', {
    method: 'POST',
    body: JSON.stringify({ p_product_id: product_id, p_customer_phone: payload.sub, p_question: String(question).trim() }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'ask_failed' }), { status: 502 });
  return new Response(JSON.stringify({ ok: true, question: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

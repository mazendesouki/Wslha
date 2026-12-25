// وصّلها — POST /api/used-goods-seller/question-answer
// marketplace_answer_question has EXECUTE revoked from anon/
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
  const { question_id, answer } = body || {};
  if (!question_id || !answer) return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });

  const res = await svc('rpc/marketplace_answer_question', {
    method: 'POST',
    body: JSON.stringify({ p_seller_phone: payload.sub, p_question_id: question_id, p_answer: answer }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'answer_failed' }), { status: 502 });
  const ok = await res.json();
  return new Response(JSON.stringify({ ok: !!ok }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

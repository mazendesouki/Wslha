// وصّلها — POST /api/freelancer/submit-verification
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
  const { document_type, document_url } = body || {};
  if (!document_url) return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });

  const res = await svc('rpc/freelancer_submit_verification', {
    method: 'POST',
    body: JSON.stringify({ p_phone: payload.sub, p_document_type: document_type || 'national_id', p_document_url: document_url }),
  });
  if (!res.ok) {
    const errText = await res.text().catch(() => '');
    const errCode = errText.includes('freelancer_not_registered') ? 'freelancer_not_registered' : 'submit_failed';
    return new Response(JSON.stringify({ error: errCode }), { status: 422 });
  }
  return new Response(JSON.stringify({ ok: true, verification: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

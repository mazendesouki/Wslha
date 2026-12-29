// وصّلها — POST /api/freelancer/inquiry-submit
// Customer-facing: send an inquiry to a freelancer.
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
  const { freelancer_phone, message, listing_id } = body || {};
  if (!freelancer_phone || !message) return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });

  const res = await svc('rpc/freelancer_submit_inquiry', {
    method: 'POST',
    body: JSON.stringify({
      p_freelancer_phone: freelancer_phone, p_customer_phone: payload.sub,
      p_message: message, p_listing_id: listing_id ?? null,
    }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'submit_failed' }), { status: 422 });
  return new Response(JSON.stringify({ ok: true, inquiry: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

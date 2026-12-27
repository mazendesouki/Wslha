// وصّلها — POST /api/freelancer/order-status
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
  const { order_id, status } = body || {};
  if (!order_id || !['accepted', 'completed', 'cancelled'].includes(status)) {
    return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });
  }

  const res = await svc('rpc/freelancer_set_order_status', {
    method: 'POST',
    body: JSON.stringify({ p_phone: payload.sub, p_order_id: order_id, p_status: status }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'update_failed' }), { status: 422 });
  const ok = await res.json();
  return new Response(JSON.stringify({ ok: !!ok }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

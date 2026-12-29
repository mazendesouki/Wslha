// وصّلها — POST /api/orders/merchant-accept
// merchant_accept_order already checks stores.owner_phone against whatever
// phone the caller sends — but a client-supplied phone can be spoofed to
// act as a different merchant. The verified token's phone is what actually
// gets checked against store ownership now.
import type { APIRoute } from 'astro';
import { verifyAccessToken, svc } from '../../../lib/session';

export const prerender = false;

export const POST: APIRoute = async ({ request }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) {
    return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  }
  const payload = verifyAccessToken(token);
  if (!payload) {
    return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });
  }

  let body: { order_id?: string; prep_minutes?: number };
  try {
    body = await request.json();
  } catch {
    return new Response(JSON.stringify({ error: 'bad_json' }), { status: 400 });
  }
  if (!body.order_id) {
    return new Response(JSON.stringify({ error: 'missing_order_id' }), { status: 400 });
  }

  // Security audit: this RPC's anon/authenticated EXECUTE grant is being
  // revoked now that every legitimate caller goes through this
  // service-role-keyed route instead of calling it directly.
  const res = await svc('rpc/merchant_accept_order', {
    method: 'POST',
    body: JSON.stringify({
      p_order_id: body.order_id,
      p_merchant_phone: payload.sub,
      p_prep_minutes: body.prep_minutes ?? null,
    }),
  });
  const text = await res.text().catch(() => '');
  if (!res.ok) {
    return new Response(JSON.stringify({ error: 'accept_failed', message: text }), { status: 400 });
  }
  return new Response(text || 'true', { status: 200, headers: { 'Content-Type': 'application/json' } });
};

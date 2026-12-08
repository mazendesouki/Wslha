// وصّلها — POST /api/orders/merchant-cancel
// Same token-verified-phone conversion as merchant-accept.ts — see that
// file's header for the rationale.
import type { APIRoute } from 'astro';
import { verifyAccessToken, SB_URL } from '../../../lib/session';

export const prerender = false;

const SB_ANON_KEY = 'sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4';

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

  let body: { order_id?: string; reason?: string };
  try {
    body = await request.json();
  } catch {
    return new Response(JSON.stringify({ error: 'bad_json' }), { status: 400 });
  }
  if (!body.order_id) {
    return new Response(JSON.stringify({ error: 'missing_order_id' }), { status: 400 });
  }

  const res = await fetch(`${SB_URL}/rest/v1/rpc/merchant_cancel_order`, {
    method: 'POST',
    headers: { apikey: SB_ANON_KEY, Authorization: `Bearer ${SB_ANON_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({
      p_order_id: body.order_id,
      p_merchant_phone: payload.sub,
      p_reason: body.reason ?? null,
    }),
  });
  const text = await res.text().catch(() => '');
  if (!res.ok) {
    return new Response(JSON.stringify({ error: 'cancel_failed', message: text }), { status: 400 });
  }
  return new Response(text || 'true', { status: 200, headers: { 'Content-Type': 'application/json' } });
};

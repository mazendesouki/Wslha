// وصّلها — POST /api/orders/driver-claim
// driver_claim_delivery_order writes p_driver_phone onto the order as the
// assigned driver — a spoofed phone could assign unclaimed orders to an
// arbitrary real driver's number. The verified token's phone is now the
// only phone that can end up on the row.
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

  let body: { order_id?: string; driver_name?: string };
  try {
    body = await request.json();
  } catch {
    return new Response(JSON.stringify({ error: 'bad_json' }), { status: 400 });
  }
  if (!body.order_id) {
    return new Response(JSON.stringify({ error: 'missing_order_id' }), { status: 400 });
  }

  const res = await fetch(`${SB_URL}/rest/v1/rpc/driver_claim_delivery_order`, {
    method: 'POST',
    headers: { apikey: SB_ANON_KEY, Authorization: `Bearer ${SB_ANON_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({
      p_order_id: body.order_id,
      p_driver_phone: payload.sub,
      p_driver_name: body.driver_name ?? null,
    }),
  });
  const text = await res.text().catch(() => '');
  if (!res.ok) {
    return new Response(JSON.stringify({ error: 'claim_failed', message: text }), { status: 400 });
  }
  return new Response(text, { status: 200, headers: { 'Content-Type': 'application/json' } });
};

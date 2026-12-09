// وصّلها — POST /api/rides/customer-cancel
// customer_cancel_ride already checks rides.customer_phone against
// whatever phone the caller sends — converting so that phone is the
// verified token's, not a client-supplied one.
//
// db/security-247 gave this RPC a p_reason param and changed its return
// type from boolean to jsonb ({fee_charged, fee_amount}) — pass the reason
// through and let the jsonb body flow back to the client as-is.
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

  let body: { ride_id?: string; reason?: string };
  try {
    body = await request.json();
  } catch {
    return new Response(JSON.stringify({ error: 'bad_json' }), { status: 400 });
  }
  if (!body.ride_id) {
    return new Response(JSON.stringify({ error: 'missing_ride_id' }), { status: 400 });
  }

  const res = await fetch(`${SB_URL}/rest/v1/rpc/customer_cancel_ride`, {
    method: 'POST',
    headers: { apikey: SB_ANON_KEY, Authorization: `Bearer ${SB_ANON_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_ride_id: body.ride_id, p_customer_phone: payload.sub, p_reason: body.reason ?? null }),
  });
  const text = await res.text().catch(() => '');
  if (!res.ok) {
    return new Response(JSON.stringify({ error: 'cancel_failed', message: text }), { status: 400 });
  }
  return new Response(text, { status: 200, headers: { 'Content-Type': 'application/json' } });
};

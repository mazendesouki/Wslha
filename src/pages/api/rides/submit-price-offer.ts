// وصّلها — POST /api/rides/submit-price-offer
// submit_ride_price_offer writes p_driver_phone onto the offer row as
// whose bid it is — a spoofed phone could place offers under a different
// real driver's number. Converting so the phone is the verified token's,
// not a client-supplied one.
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

  let body: { ride_id?: string; driver_name?: string; price?: number };
  try {
    body = await request.json();
  } catch {
    return new Response(JSON.stringify({ error: 'bad_json' }), { status: 400 });
  }
  const price = Number(body.price);
  if (!body.ride_id || !Number.isFinite(price) || price <= 0) {
    return new Response(JSON.stringify({ error: 'missing_or_invalid_fields' }), { status: 400 });
  }

  const res = await fetch(`${SB_URL}/rest/v1/rpc/submit_ride_price_offer`, {
    method: 'POST',
    headers: { apikey: SB_ANON_KEY, Authorization: `Bearer ${SB_ANON_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({
      p_ride_id: body.ride_id,
      p_driver_phone: payload.sub,
      p_driver_name: body.driver_name ?? null,
      p_price: price,
    }),
  });
  const text = await res.text().catch(() => '');
  if (!res.ok) {
    return new Response(JSON.stringify({ error: 'offer_failed', message: text }), { status: 400 });
  }
  return new Response(text, { status: 200, headers: { 'Content-Type': 'application/json' } });
};

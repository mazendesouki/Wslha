// وصّلها — GET /api/history/orders
// Same access-token pattern as /api/wallet/*: returns orders belonging
// to the phone in the signed token — matched against BOTH
// customer_phone and driver_phone (rather than trusting a client-sent
// "role") so it's correct regardless of what role the caller claims to
// have; a phone can only ever match rows it actually owns either way.
import type { APIRoute } from 'astro';
import { verifyAccessToken, SB_URL } from '../../../lib/session';

export const prerender = false;

const SB_ANON_KEY = 'sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4';

export const GET: APIRoute = async ({ request }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) {
    return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  }
  const payload = verifyAccessToken(token);
  if (!payload) {
    return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });
  }

  // NOT select-trimmed, deliberately: this one endpoint is shared by far
  // more consumers than it first looked — profile.astro's order history/
  // stats, driver-dashboard.astro's restoreActiveRide()/showActiveOrder()
  // (customer_name, area, address, delivery_fee, store_lat/lng,
  // customer_phone, picked_up_at, ...), and the Flutter app's
  // OrdersRepository (store_id for "اطلب تاني", customer_phone/driver_phone
  // for _findActiveOrderViaToken). A prior pass trimmed this to only
  // profile.astro's needs and silently broke every one of the others —
  // each missing field just came back undefined, no error, so the
  // breakage wasn't visible until traced consumer-by-consumer. Hand-
  // maintaining a precise column list across 4 call sites in 2 codebases
  // is too fragile to be worth the bandwidth saving here; this route stays
  // full-row while the actually-single-consumer trims elsewhere stand.
  //
  // db/security-244 — orders lost its open SELECT grant, so the raw
  // filtered select below would now return nothing for this route's own
  // anon-key request even though the token was already verified above;
  // get_my_orders (security definer) does the same phone-variant match
  // server-side, bypassing RLS the same way every other admin/ownership
  // RPC in this project already does.
  const res = await fetch(`${SB_URL}/rest/v1/rpc/get_my_orders`, {
    method: 'POST',
    headers: { apikey: SB_ANON_KEY, Authorization: `Bearer ${SB_ANON_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_phone: payload.sub }),
  });
  if (!res.ok) {
    return new Response(JSON.stringify({ error: 'orders_fetch_failed' }), { status: 502 });
  }
  const orders = await res.json();
  return new Response(JSON.stringify({ orders }), {
    status: 200,
    headers: { 'Content-Type': 'application/json' },
  });
};

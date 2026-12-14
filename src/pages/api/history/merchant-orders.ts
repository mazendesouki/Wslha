// وصّلها — GET /api/history/merchant-orders
// Same access-token pattern as /api/history/orders|rides, but scoped by
// store ownership instead of customer_phone/driver_phone: a merchant's
// orders live under their store(s), not directly under their own phone
// column on the orders table. Resolves the caller's own store id(s) from
// their signed token's phone via get_my_store() (stores.owner_phone lost
// its anon SELECT grant in security-243; get_my_store does the same
// phone-variant ownership match server-side) and returns that store's
// orders, newest first.
import type { APIRoute } from 'astro';
import { verifyAccessToken, SB_URL } from '../../../lib/session';

export const prerender = false;

const SB_ANON_KEY = 'sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4';
const SB_H = { apikey: SB_ANON_KEY, Authorization: `Bearer ${SB_ANON_KEY}` };

export const GET: APIRoute = async ({ request, url }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) {
    return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  }
  const payload = verifyAccessToken(token);
  if (!payload) {
    return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });
  }

  // db/security-243 — stores.owner_phone lost its anon SELECT grant
  // (column-level lockdown), so a raw owner_phone filter no longer works
  // even when only `id` is selected; get_my_store() does the same
  // ownership lookup server-side instead.
  const storesRes = await fetch(`${SB_URL}/rest/v1/rpc/get_my_store`, {
    method: 'POST',
    headers: { ...SB_H, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_merchant_phone: payload.sub }),
  });
  if (!storesRes.ok) {
    return new Response(JSON.stringify({ error: 'stores_fetch_failed' }), { status: 502 });
  }
  const stores = await storesRes.json();
  const storeIds = Array.isArray(stores) ? stores.map((s: { id: string }) => s.id) : [];
  if (storeIds.length === 0) {
    return new Response(JSON.stringify({ orders: [] }), { status: 200, headers: { 'Content-Type': 'application/json' } });
  }

  const limit = Math.min(Number(url.searchParams.get('limit')) || 1000, 1000);
  // db/security-244 — orders lost its open SELECT grant, so the raw
  // store_id filter below would now return nothing; get_my_store_orders
  // (ownership-gated, security-244) does the same lookup server-side.
  // get_my_store always resolves to at most one store per owner phone
  // (every ownership RPC in this project assumes that), so the first id
  // covers it.
  const res = await fetch(`${SB_URL}/rest/v1/rpc/get_my_store_orders`, {
    method: 'POST',
    headers: { ...SB_H, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_merchant_phone: payload.sub, p_store_id: storeIds[0], p_limit: limit }),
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

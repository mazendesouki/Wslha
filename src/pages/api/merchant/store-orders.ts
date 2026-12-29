// وصّلها — GET /api/merchant/store-orders
// Security audit finding: get_my_store_orders had EXECUTE granted to
// anon/authenticated with only a p_merchant_phone ownership check —
// fully client-supplied. /api/history/merchant-orders.ts already covers
// the plain "all my orders" read, but merchant-dashboard.astro also
// needs status-filtered reads (today's delivered/completed stats, order
// history) that route doesn't support. This route resolves the phone
// from the signed access token instead; the RPC's anon/authenticated
// EXECUTE grant is being revoked since every legitimate caller now goes
// through a route like this one.
import type { APIRoute } from 'astro';
import { verifyAccessToken, svc } from '../../../lib/session';

export const prerender = false;

export const GET: APIRoute = async ({ request, url }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  const payload = verifyAccessToken(token);
  if (!payload) return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });

  const storeId = url.searchParams.get('store_id');
  if (!storeId) return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });
  const statusesParam = url.searchParams.get('statuses');
  const statuses = statusesParam ? statusesParam.split(',') : null;
  const limit = Math.min(Number(url.searchParams.get('limit')) || 200, 1000);

  const rpcBody: Record<string, unknown> = { p_merchant_phone: payload.sub, p_store_id: storeId, p_limit: limit };
  if (statuses) rpcBody.p_statuses = statuses;

  const res = await svc('rpc/get_my_store_orders', { method: 'POST', body: JSON.stringify(rpcBody) });
  if (!res.ok) return new Response(JSON.stringify({ error: 'orders_fetch_failed' }), { status: 502 });
  return new Response(JSON.stringify({ orders: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

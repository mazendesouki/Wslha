// وصّلها — POST /api/used-goods/my-orders
// Returns the verified customer's own marketplace orders with a unified
// shipment status (pending review / in progress / searching for a
// driver / on the way / received). marketplace_my_orders has EXECUTE
// revoked from anon/authenticated (security-323) — this route is the
// only path in, via the service-role key, same shape as my-interactions.ts.
import type { APIRoute } from 'astro';
import { verifyAccessToken, svc } from '../../../lib/session';

export const prerender = false;

export const POST: APIRoute = async ({ request }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  const payload = verifyAccessToken(token);
  if (!payload) return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });

  const res = await svc('rpc/marketplace_my_orders', {
    method: 'POST', body: JSON.stringify({ p_customer_phone: payload.sub }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'fetch_failed' }), { status: 502 });
  const orders = await res.json();

  return new Response(JSON.stringify({ orders }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

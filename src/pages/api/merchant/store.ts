// وصّلها — GET /api/merchant/store
// Security audit finding: get_my_store had EXECUTE still granted to
// anon/authenticated with no caller-identity check of its own — anyone
// holding the public anon key could pass any phone as p_merchant_phone
// and read that merchant's full store row (wallet_numbers included).
// This route resolves the phone from the signed access token instead;
// get_my_store's EXECUTE grant for anon/authenticated is being revoked
// now that every legitimate caller goes through a route like this one.
import type { APIRoute } from 'astro';
import { verifyAccessToken, svc } from '../../../lib/session';

export const prerender = false;

export const GET: APIRoute = async ({ request }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  const payload = verifyAccessToken(token);
  if (!payload) return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });

  const res = await svc('rpc/get_my_store', {
    method: 'POST',
    body: JSON.stringify({ p_merchant_phone: payload.sub }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'store_fetch_failed' }), { status: 502 });
  const rows = await res.json();
  const store = Array.isArray(rows) ? rows[0] ?? null : rows;
  return new Response(JSON.stringify({ store }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

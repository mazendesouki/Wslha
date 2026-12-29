// وصّلها — GET/POST /api/merchant/wallet-numbers
// Security audit finding: merchant_get_wallet_numbers (decrypts the
// merchant's mobile-wallet payout numbers) and merchant_set_wallet_numbers
// (overwrites them) both had EXECUTE granted to anon/authenticated with
// only a p_merchant_phone ownership check — fully client-supplied, no
// password or session check at all. Anyone with the public anon key and a
// merchant's phone number could read that merchant's wallet numbers, or
// worse, silently redirect a store's customer payments to a different
// number by overwriting them. This route resolves the phone from the
// signed access token instead; both RPCs' anon/authenticated EXECUTE
// grants are being revoked since this is now the only path in.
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

  const res = await svc('rpc/merchant_get_wallet_numbers', {
    method: 'POST',
    body: JSON.stringify({ p_merchant_phone: payload.sub, p_store_id: storeId }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'fetch_failed' }), { status: 502 });
  return new Response(JSON.stringify({ wallet_numbers: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

export const POST: APIRoute = async ({ request }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  const payload = verifyAccessToken(token);
  if (!payload) return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });

  const body = await request.json().catch(() => null);
  const storeId = body?.store_id;
  const walletNumbers = body?.wallet_numbers;
  if (typeof storeId !== 'string' || typeof walletNumbers !== 'object' || walletNumbers === null) {
    return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });
  }

  const res = await svc('rpc/merchant_set_wallet_numbers', {
    method: 'POST',
    body: JSON.stringify({ p_merchant_phone: payload.sub, p_store_id: storeId, p_wallet_numbers: walletNumbers }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'update_failed' }), { status: 502 });
  return new Response(JSON.stringify({ ok: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

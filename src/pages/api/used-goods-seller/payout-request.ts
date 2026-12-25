// وصّلها — POST /api/used-goods-seller/payout-request
// marketplace_request_payout has EXECUTE revoked from anon/
// authenticated (security-314) — this route is the only path in.
import type { APIRoute } from 'astro';
import { verifyAccessToken, svc } from '../../../lib/session';

export const prerender = false;

export const POST: APIRoute = async ({ request }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  const payload = verifyAccessToken(token);
  if (!payload) return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });

  let body: any;
  try { body = await request.json(); } catch { return new Response(JSON.stringify({ error: 'invalid_body' }), { status: 400 }); }
  const { amount, payout_method, payout_destination } = body || {};
  if (!(Number(amount) > 0) || !payout_method || !payout_destination) {
    return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });
  }

  const res = await svc('rpc/marketplace_request_payout', {
    method: 'POST',
    body: JSON.stringify({ p_seller_phone: payload.sub, p_amount: amount, p_payout_method: payout_method, p_payout_destination: payout_destination }),
  });
  if (!res.ok) {
    const errText = await res.text().catch(() => '');
    const errCode = errText.includes('insufficient_wallet_balance') ? 'insufficient_wallet_balance' : 'payout_failed';
    return new Response(JSON.stringify({ error: errCode }), { status: 422 });
  }
  return new Response(JSON.stringify({ ok: true, payout: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

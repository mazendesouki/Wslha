// وصّلها — POST /api/merchant/store-open
// Security audit finding: merchant_set_store_open had EXECUTE granted to
// anon/authenticated and only checks that p_store_id belongs to
// p_merchant_phone — both fully client-supplied, so anyone with the
// public anon key and a merchant's phone number could flip their store
// open/closed with no password at all. merchant-dashboard.astro already
// re-verified the caller's password via verify_login right before this
// call (task "Password-gate the merchant store open/close toggle") — this
// route keeps that same password re-check, but now ties it to the phone
// in the signed access token instead of a client-supplied one, and is the
// only path left in once anon/authenticated lose EXECUTE on both RPCs.
import type { APIRoute } from 'astro';
import { verifyAccessToken, svc, SB_URL } from '../../../lib/session';

export const prerender = false;

const SB_ANON_KEY = 'sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4';

export const POST: APIRoute = async ({ request }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  const payload = verifyAccessToken(token);
  if (!payload) return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });

  const body = await request.json().catch(() => null);
  const storeId = body?.store_id;
  const open = body?.open;
  const password = body?.password;
  if (typeof storeId !== 'string' || typeof open !== 'boolean' || typeof password !== 'string') {
    return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });
  }

  const checkRes = await fetch(`${SB_URL}/rest/v1/rpc/verify_login`, {
    method: 'POST',
    headers: { apikey: SB_ANON_KEY, Authorization: `Bearer ${SB_ANON_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_phone: payload.sub, p_password: password }),
  });
  const checkRows = checkRes.ok ? await checkRes.json() : [];
  if (!Array.isArray(checkRows) || checkRows.length === 0) {
    return new Response(JSON.stringify({ error: 'invalid_password' }), { status: 401 });
  }

  const res = await svc('rpc/merchant_set_store_open', {
    method: 'POST',
    body: JSON.stringify({ p_merchant_phone: payload.sub, p_store_id: storeId, p_open: open }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'update_failed' }), { status: 502 });
  return new Response(JSON.stringify({ ok: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

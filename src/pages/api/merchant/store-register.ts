// وصّلها — POST /api/merchant/store-register
// Security audit finding: the stores table had a stores_insert_public
// RLS policy (INSERT, anon+authenticated, with_check: true) relied on by
// merchant-dashboard.astro's own store-registration form — but the
// approval gate before that form (merchant_applications.status =
// 'approved', or accounts.status = 'approved' for grandfathered
// accounts) was only ever checked in client-side JS. Anyone with the
// public anon key could POST straight to PostgREST and insert an
// arbitrary store row — with is_active defaulting to true, it would be
// immediately public with zero admin approval. This route re-checks the
// same approval gate server-side, inserts with the service-role key
// (bypassing RLS) using the phone from the signed access token, and the
// RLS policy itself is being dropped now that this is the only path in.
import type { APIRoute } from 'astro';
import { verifyAccessToken, svc, SB_URL } from '../../../lib/session';

export const prerender = false;

const SB_ANON_KEY = 'sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4';
const SB_H = { apikey: SB_ANON_KEY, Authorization: `Bearer ${SB_ANON_KEY}`, 'Content-Type': 'application/json' };

export const POST: APIRoute = async ({ request }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  const payload = verifyAccessToken(token);
  if (!payload) return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });
  const phone = payload.sub;

  const existingRes = await svc('rpc/get_my_store', { method: 'POST', body: JSON.stringify({ p_merchant_phone: phone }) });
  const existingRows = existingRes.ok ? await existingRes.json() : [];
  if (Array.isArray(existingRows) && existingRows.length > 0) {
    return new Response(JSON.stringify({ error: 'already_has_store' }), { status: 409 });
  }

  const [acctRes, appRes] = await Promise.all([
    fetch(`${SB_URL}/rest/v1/rpc/lookup_account?p_phone=${encodeURIComponent(phone)}`, { headers: SB_H }),
    svc('rpc/get_my_merchant_application', { method: 'POST', body: JSON.stringify({ p_phone: phone }) }),
  ]);
  const acctRows = acctRes.ok ? await acctRes.json() : [];
  const acct = Array.isArray(acctRows) && acctRows[0] ? acctRows[0] : null;
  const appRows = appRes.ok ? await appRes.json() : [];
  const app = Array.isArray(appRows) && appRows[0] ? appRows[0] : null;
  const effectiveStatus = (app && app.status) || (acct && acct.status === 'approved' ? 'approved' : null);
  if (effectiveStatus !== 'approved') {
    return new Response(JSON.stringify({ error: 'not_approved' }), { status: 403 });
  }

  const body = await request.json().catch(() => null);
  const name = body?.name;
  if (typeof name !== 'string' || !name.trim()) {
    return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });
  }
  const storeId = name.trim().toLowerCase().replace(/\s+/g, '-').replace(/[^a-z0-9-]/g, '') + '-' + Date.now().toString(36);

  const res = await svc('stores', {
    method: 'POST',
    headers: { Prefer: 'return=representation' },
    body: JSON.stringify({
      id: storeId, name: name.trim(), emoji: body.emoji || '🏪',
      category: body.category || body.category_id, category_id: body.category_id,
      area: body.area, address: body.address, phone: body.phone, owner_phone: phone,
      delivery_fee: body.delivery_fee ?? 20, min_order: body.min_order ?? 50,
      delivery_time: body.delivery_time || '30–45 دقيقة', tagline: body.tagline,
      rating: 5.0, reviews: 0, is_open: true, is_active: true,
    }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'register_failed' }), { status: 502 });
  return new Response(JSON.stringify({ store: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

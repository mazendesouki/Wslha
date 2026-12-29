// وصّلها — POST /api/merchant/products-reorder
// Security audit finding: merchant_reorder_products had EXECUTE granted
// to anon/authenticated with only a p_merchant_phone ownership check —
// fully client-supplied. This route resolves the phone from the signed
// access token instead; the RPC's anon/authenticated EXECUTE grant is
// being revoked since this is now the only path in.
import type { APIRoute } from 'astro';
import { verifyAccessToken, svc } from '../../../lib/session';

export const prerender = false;

export const POST: APIRoute = async ({ request }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  const payload = verifyAccessToken(token);
  if (!payload) return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });

  const body = await request.json().catch(() => null);
  const storeId = body?.store_id;
  const sectionId = body?.section_id;
  const orderedIds = body?.ordered_ids;
  if (typeof storeId !== 'string' || typeof sectionId !== 'string' || !Array.isArray(orderedIds)) {
    return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });
  }

  const res = await svc('rpc/merchant_reorder_products', {
    method: 'POST',
    body: JSON.stringify({ p_merchant_phone: payload.sub, p_store_id: storeId, p_section_id: sectionId, p_ordered_ids: orderedIds }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'reorder_failed' }), { status: 502 });
  return new Response(JSON.stringify({ ok: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

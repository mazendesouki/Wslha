// وصّلها — POST /api/merchant/collection-set-items
// Security audit finding: merchant_set_collection_items had EXECUTE
// granted to anon/authenticated with only a p_merchant_phone ownership
// check — fully client-supplied. This route resolves the phone from the
// signed access token instead; the RPC's anon/authenticated EXECUTE
// grant is being revoked since this is now the only path in.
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
  const collectionId = body?.collection_id;
  const productIds = body?.product_ids;
  if (typeof storeId !== 'string' || typeof collectionId !== 'string' || !Array.isArray(productIds)) {
    return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });
  }

  const res = await svc('rpc/merchant_set_collection_items', {
    method: 'POST',
    body: JSON.stringify({ p_merchant_phone: payload.sub, p_store_id: storeId, p_collection_id: collectionId, p_product_ids: productIds }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'update_failed' }), { status: 502 });
  return new Response(JSON.stringify({ ok: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

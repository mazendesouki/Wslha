// وصّلها — POST /api/merchant/product-update
// Security audit finding: merchant_update_product had EXECUTE granted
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
  const productId = body?.product_id;
  const name = body?.name;
  const emoji = body?.emoji;
  const price = body?.price;
  if (
    typeof storeId !== 'string' || typeof productId !== 'string' ||
    typeof name !== 'string' || typeof emoji !== 'string' || typeof price !== 'number'
  ) {
    return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });
  }

  const rpcBody: Record<string, unknown> = {
    p_merchant_phone: payload.sub, p_store_id: storeId, p_product_id: productId,
    p_name: name, p_emoji: emoji, p_price: price,
  };
  if (body.description !== undefined) rpcBody.p_description = body.description;
  if (body.compare_at_price !== undefined) rpcBody.p_compare_at_price = body.compare_at_price;
  if (body.stock_quantity !== undefined) rpcBody.p_stock_quantity = body.stock_quantity;
  if (body.image_url !== undefined) rpcBody.p_image_url = body.image_url;
  if (body.attributes !== undefined) rpcBody.p_attributes = body.attributes;

  const res = await svc('rpc/merchant_update_product', { method: 'POST', body: JSON.stringify(rpcBody) });
  if (!res.ok) return new Response(JSON.stringify({ error: 'update_failed' }), { status: 502 });
  return new Response(JSON.stringify({ ok: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

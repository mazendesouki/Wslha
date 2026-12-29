// وصّلها — POST /api/merchant/item-substitution-propose
// Security audit finding: merchant_propose_item_substitution had EXECUTE
// granted to anon/authenticated with only a p_merchant_phone ownership
// check (via the order's store) — fully client-supplied. This route
// resolves the phone from the signed access token instead; the RPC's
// anon/authenticated EXECUTE grant is being revoked since this is now
// the only path in.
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
  const orderId = body?.order_id;
  const itemProductId = body?.item_product_id;
  const suggestedProductIds = body?.suggested_product_ids;
  if (
    typeof orderId !== 'string' || typeof itemProductId !== 'string' ||
    !Array.isArray(suggestedProductIds)
  ) {
    return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });
  }

  const rpcBody: Record<string, unknown> = {
    p_order_id: orderId, p_merchant_phone: payload.sub,
    p_item_product_id: itemProductId, p_suggested_product_ids: suggestedProductIds,
  };
  if (body.timeout_minutes !== undefined) rpcBody.p_timeout_minutes = body.timeout_minutes;
  if (body.note !== undefined) rpcBody.p_note = body.note;

  const res = await svc('rpc/merchant_propose_item_substitution', { method: 'POST', body: JSON.stringify(rpcBody) });
  if (!res.ok) return new Response(JSON.stringify({ error: 'propose_failed' }), { status: 502 });
  return new Response(JSON.stringify({ id: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

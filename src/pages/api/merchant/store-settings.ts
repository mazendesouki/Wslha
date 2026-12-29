// وصّلها — POST /api/merchant/store-settings
// Security audit finding: merchant_update_store_settings had EXECUTE
// granted to anon/authenticated and only checks that p_store_id belongs
// to p_merchant_phone — both fully client-supplied. Anyone with the
// public anon key and a merchant's phone number could rewrite that
// merchant's store name, address, delivery fee/minimum, cover image, etc.
// This route resolves the phone from the signed access token instead;
// the RPC's anon/authenticated EXECUTE grant is being revoked since every
// legitimate caller now goes through a route like this one.
import type { APIRoute } from 'astro';
import { verifyAccessToken, svc } from '../../../lib/session';

export const prerender = false;

const FIELDS: Record<string, string> = {
  name: 'p_name',
  emoji: 'p_emoji',
  display_phone: 'p_display_phone',
  address: 'p_address',
  delivery_fee: 'p_delivery_fee',
  min_order: 'p_min_order',
  delivery_time: 'p_delivery_time',
  tagline: 'p_tagline',
  cover_image_url: 'p_cover_image_url',
};

export const POST: APIRoute = async ({ request }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  const payload = verifyAccessToken(token);
  if (!payload) return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });

  const body = await request.json().catch(() => null);
  const storeId = body?.store_id;
  if (typeof storeId !== 'string') return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });

  const rpcBody: Record<string, unknown> = { p_merchant_phone: payload.sub, p_store_id: storeId };
  for (const [clientKey, rpcKey] of Object.entries(FIELDS)) {
    if (body[clientKey] !== undefined) rpcBody[rpcKey] = body[clientKey];
  }

  const res = await svc('rpc/merchant_update_store_settings', { method: 'POST', body: JSON.stringify(rpcBody) });
  if (!res.ok) return new Response(JSON.stringify({ error: 'update_failed' }), { status: 502 });
  return new Response(JSON.stringify({ ok: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

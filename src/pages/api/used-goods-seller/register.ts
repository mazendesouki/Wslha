// وصّلها — POST /api/used-goods-seller/register
// Register (or update) a seller profile for the logged-in customer.
// marketplace_register_seller has EXECUTE revoked from anon/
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
  const { seller_type, display_name, bio, avatar_url, city, area, lat, lng, linked_store_id, contact_phone } = body || {};
  if (!['individual', 'commercial'].includes(seller_type) || !display_name) {
    return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });
  }

  const res = await svc('rpc/marketplace_register_seller', {
    method: 'POST',
    body: JSON.stringify({
      p_seller_phone: payload.sub, p_seller_type: seller_type, p_display_name: display_name,
      p_bio: bio ?? null, p_avatar_url: avatar_url ?? null, p_city: city ?? null, p_area: area ?? null,
      p_lat: lat ?? null, p_lng: lng ?? null, p_linked_store_id: linked_store_id ?? null,
      p_contact_phone: contact_phone ?? null,
    }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'register_failed' }), { status: 502 });
  return new Response(JSON.stringify({ ok: true, seller: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

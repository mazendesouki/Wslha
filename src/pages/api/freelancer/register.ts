// وصّلها — POST /api/freelancer/register
// Register (or update) a freelancer merchant profile for the logged-in
// customer account — same account, no duplicate signup (freelancer_apply
// has EXECUTE revoked from anon/authenticated, this route is the only
// path in).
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
  const { display_name, category_id, bio, city, area, lat, lng, contact_phone } = body || {};
  if (!display_name || !category_id) {
    return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });
  }

  const res = await svc('rpc/freelancer_apply', {
    method: 'POST',
    body: JSON.stringify({
      p_phone: payload.sub, p_display_name: display_name, p_category_id: category_id,
      p_bio: bio ?? null, p_city: city ?? null, p_area: area ?? null,
      p_lat: lat ?? null, p_lng: lng ?? null, p_contact_phone: contact_phone ?? null,
    }),
  });
  if (!res.ok) {
    const errText = await res.text().catch(() => '');
    const errCode = errText.includes('service_unavailable') ? 'service_unavailable' : 'register_failed';
    return new Response(JSON.stringify({ error: errCode }), { status: 422 });
  }
  return new Response(JSON.stringify({ ok: true, freelancer: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

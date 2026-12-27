// وصّلها — POST /api/freelancer/listing-create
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
  const { category_id, title, price, description, availability_note, images } = body || {};
  if (!category_id || !title) return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });

  const res = await svc('rpc/freelancer_create_listing', {
    method: 'POST',
    body: JSON.stringify({
      p_phone: payload.sub, p_category_id: category_id, p_title: title,
      p_price: price ?? null, p_description: description || null,
      p_availability_note: availability_note || null, p_images: images || [],
    }),
  });
  if (!res.ok) {
    const errText = await res.text().catch(() => '');
    let errCode = 'create_failed';
    if (errText.includes('freelancer_not_registered')) errCode = 'freelancer_not_registered';
    else if (errText.includes('freelancer_not_approved')) errCode = 'freelancer_not_approved';
    return new Response(JSON.stringify({ error: errCode }), { status: 422 });
  }
  return new Response(JSON.stringify({ ok: true, listing: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

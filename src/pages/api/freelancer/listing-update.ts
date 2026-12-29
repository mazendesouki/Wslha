// وصّلها — POST /api/freelancer/listing-update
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
  const { listing_id, title, price, description, availability_note, status, images } = body || {};
  if (!listing_id) return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });

  const res = await svc('rpc/freelancer_update_listing', {
    method: 'POST',
    body: JSON.stringify({
      p_phone: payload.sub, p_listing_id: listing_id, p_title: title ?? null, p_price: price ?? null,
      p_description: description ?? null, p_availability_note: availability_note ?? null,
      p_status: status ?? null, p_images: images ?? null,
    }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'update_failed' }), { status: 422 });
  const ok = await res.json();
  return new Response(JSON.stringify({ ok: !!ok }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

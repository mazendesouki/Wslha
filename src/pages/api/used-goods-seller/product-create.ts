// وصّلها — POST /api/used-goods-seller/product-create
// marketplace_create_product has EXECUTE revoked from anon/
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
  const {
    category_id, title, condition, price, description, brand, model, compare_at_price, quantity,
    city, area, lat, lng, defects, repair_history, video_url, delivery_methods, images, attributes,
    save_as_draft,
  } = body || {};
  if (!category_id || !title || !condition || !(Number(price) >= 0)) {
    return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });
  }

  const res = await svc('rpc/marketplace_create_product', {
    method: 'POST',
    body: JSON.stringify({
      p_seller_phone: payload.sub, p_category_id: category_id, p_title: title, p_condition: condition, p_price: price,
      p_description: description || null, p_brand: brand || null, p_model: model || null,
      p_compare_at_price: compare_at_price || null,
      p_quantity: quantity == null ? 1 : Math.max(0, Number(quantity)),
      p_city: city || null, p_area: area || null, p_lat: lat ?? null, p_lng: lng ?? null,
      p_defects: defects || null, p_repair_history: repair_history || null, p_video_url: video_url || null,
      p_delivery_methods: delivery_methods || ['wslha'], p_images: images || [], p_attributes: attributes || [],
      p_save_as_draft: !!save_as_draft,
    }),
  });
  if (!res.ok) {
    const errText = await res.text().catch(() => '');
    let errCode = 'create_failed';
    if (errText.includes('seller_not_registered')) errCode = 'seller_not_registered';
    else if (errText.includes('seller_not_active')) errCode = 'seller_not_active';
    else if (errText.includes('service_unavailable')) errCode = 'service_unavailable';
    else if (errText.includes('merchant_not_verified')) errCode = 'merchant_not_verified';
    return new Response(JSON.stringify({ error: errCode }), { status: 422 });
  }
  return new Response(JSON.stringify({ ok: true, product: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

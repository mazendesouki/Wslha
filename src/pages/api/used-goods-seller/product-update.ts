// وصّلها — POST /api/used-goods-seller/product-update
// marketplace_update_product has EXECUTE revoked from anon/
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
    product_id, title, description, brand, model, condition, price, compare_at_price,
    category_id, defects, repair_history, video_url, delivery_methods,
  } = body || {};
  if (!product_id) return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });

  const res = await svc('rpc/marketplace_update_product', {
    method: 'POST',
    body: JSON.stringify({
      p_seller_phone: payload.sub, p_product_id: product_id,
      p_title: title ?? null, p_description: description ?? null, p_brand: brand ?? null, p_model: model ?? null,
      p_condition: condition ?? null, p_price: price ?? null, p_compare_at_price: compare_at_price ?? null,
      p_category_id: category_id ?? null, p_defects: defects ?? null, p_repair_history: repair_history ?? null,
      p_video_url: video_url ?? null, p_delivery_methods: delivery_methods ?? null,
    }),
  });
  if (!res.ok) {
    const errText = await res.text().catch(() => '');
    let errCode = 'update_failed';
    if (errText.includes('product_not_found')) errCode = 'product_not_found';
    else if (errText.includes('product_not_editable')) errCode = 'product_not_editable';
    return new Response(JSON.stringify({ error: errCode }), { status: 422 });
  }
  return new Response(JSON.stringify({ ok: true, product: await res.json() }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

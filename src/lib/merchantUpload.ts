// وصّلها — shared upload helper for merchant-owned storage buckets
// (security-297). Both product-images and store-covers used to accept
// a direct, unauthenticated POST straight to Supabase Storage (an "anon
// upload" policy with no check at all); both buckets now have no
// insert policy whatsoever, so this -- gate on merchant ownership via
// merchant_verify_store_ownership, then upload with the service-role
// key -- is the ONLY way either bucket can be written to. Same shape as
// src/pages/api/admin/upload-promotion-image.ts, but merchant-ownership
// gated instead of admin-password gated.
//
// Security audit fix: this used to trust the client-supplied
// `merchantPhone` form field outright (merchant_verify_store_ownership
// only checks that THAT phone owns the store, not that the caller
// actually is that phone) — anyone with the anon key and a merchant's
// phone number could upload arbitrary files as them. The merchant
// dashboard now has the same signed-access-token system as the rest of
// the site; the phone is resolved from that instead.
import { verifyAccessToken, svc, SB_URL } from './session';

const MAX_FILE_BYTES = 5 * 1024 * 1024; // 5MB — product/cover photos, never meant to be huge

function requireEnv(name: string): string {
  const v = import.meta.env[name];
  if (!v) throw new Error(`Missing required env var: ${name}`);
  return v;
}

export async function uploadMerchantImage(
  request: Request,
  bucket: string,
): Promise<Response> {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  const payload = verifyAccessToken(token);
  if (!payload) return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });
  const merchantPhone = payload.sub;

  let form: FormData;
  try {
    form = await request.formData();
  } catch {
    return new Response(JSON.stringify({ error: 'bad_form' }), { status: 400 });
  }
  const storeId = form.get('storeId');
  const file = form.get('file');
  if (typeof storeId !== 'string' || !storeId || !(file instanceof File)) {
    return new Response(JSON.stringify({ error: 'missing_fields' }), { status: 400 });
  }
  if (file.size > MAX_FILE_BYTES) {
    return new Response(JSON.stringify({ error: 'file_too_large' }), { status: 400 });
  }

  const ownsRes = await svc('rpc/merchant_verify_store_ownership', {
    method: 'POST',
    body: JSON.stringify({ p_merchant_phone: merchantPhone, p_store_id: storeId }),
  });
  const owns = ownsRes.ok && (await ownsRes.json()) === true;
  if (!owns) {
    return new Response(JSON.stringify({ error: 'forbidden' }), { status: 403 });
  }

  let serviceKey: string;
  try {
    serviceKey = requireEnv('SUPABASE_SERVICE_ROLE_KEY');
  } catch {
    return new Response(JSON.stringify({ error: 'server_misconfigured' }), { status: 500 });
  }

  const safeName = file.name.replace(/[^a-zA-Z0-9._-]/g, '_');
  const path = `${Date.now()}-${Math.random().toString(36).slice(2, 8)}-${safeName}`;
  const buf = await file.arrayBuffer();
  const uploadRes = await fetch(`${SB_URL}/storage/v1/object/${bucket}/${path}`, {
    method: 'POST',
    headers: {
      apikey: serviceKey,
      Authorization: `Bearer ${serviceKey}`,
      'Content-Type': file.type || 'application/octet-stream',
    },
    body: buf,
  });
  if (!uploadRes.ok) {
    return new Response(JSON.stringify({ error: 'upload_failed' }), { status: 502 });
  }

  const url = `${SB_URL}/storage/v1/object/public/${bucket}/${path}`;
  return new Response(JSON.stringify({ url }), { status: 200, headers: { 'Content-Type': 'application/json' } });
}

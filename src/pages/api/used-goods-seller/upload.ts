// وصّلها — POST /api/used-goods-seller/upload
// Shared upload endpoint for the seller dashboard (product photos,
// seller avatar, seller verification documents) — same shape as
// src/lib/merchantUpload.ts, but gated on a verified access token
// (any logged-in customer may upload — ownership of a specific
// product/profile is only established later, when the returned
// URL/path is attached via marketplace_create_product /
// marketplace_set_product_images / marketplace_register_seller /
// marketplace_submit_seller_verification, which are themselves
// phone-scoped to the token's own phone) instead of a client-supplied
// merchantPhone + ownership RPC. Product photos and avatars go to the
// public `marketplace-uploads` bucket; verification documents go to
// the private `marketplace-verifications` bucket and this route
// returns only the storage path (not a fetchable URL) — admin's
// Phase 8 review tooling reads them with the service-role key.
import type { APIRoute } from 'astro';
import { verifyAccessToken, SB_URL } from '../../../lib/session';

export const prerender = false;

const MAX_FILE_BYTES = 5 * 1024 * 1024;
const KIND_CONFIG: Record<string, { bucket: string; prefix: string; public: boolean }> = {
  product: { bucket: 'marketplace-uploads', prefix: 'products', public: true },
  avatar: { bucket: 'marketplace-uploads', prefix: 'avatars', public: true },
  verification: { bucket: 'marketplace-verifications', prefix: 'verifications', public: false },
};

function requireEnv(name: string): string {
  const v = import.meta.env[name];
  if (!v) throw new Error(`Missing required env var: ${name}`);
  return v;
}

export const POST: APIRoute = async ({ request }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  const payload = verifyAccessToken(token);
  if (!payload) return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });

  let form: FormData;
  try { form = await request.formData(); } catch { return new Response(JSON.stringify({ error: 'bad_form' }), { status: 400 }); }
  const kind = form.get('kind');
  const file = form.get('file');
  if (typeof kind !== 'string' || !KIND_CONFIG[kind] || !(file instanceof File)) {
    return new Response(JSON.stringify({ error: 'missing_fields' }), { status: 400 });
  }
  if (file.size > MAX_FILE_BYTES) return new Response(JSON.stringify({ error: 'file_too_large' }), { status: 400 });

  let serviceKey: string;
  try {
    serviceKey = requireEnv('SUPABASE_SERVICE_ROLE_KEY');
  } catch {
    return new Response(JSON.stringify({ error: 'server_misconfigured' }), { status: 500 });
  }

  const cfg = KIND_CONFIG[kind];
  const safeName = file.name.replace(/[^a-zA-Z0-9._-]/g, '_');
  const path = `${cfg.prefix}/${Date.now()}-${Math.random().toString(36).slice(2, 8)}-${safeName}`;
  const buf = await file.arrayBuffer();

  const uploadRes = await fetch(`${SB_URL}/storage/v1/object/${cfg.bucket}/${path}`, {
    method: 'POST',
    headers: {
      apikey: serviceKey,
      Authorization: `Bearer ${serviceKey}`,
      'Content-Type': file.type || 'application/octet-stream',
    },
    body: buf,
  });
  if (!uploadRes.ok) return new Response(JSON.stringify({ error: 'upload_failed' }), { status: 502 });

  if (cfg.public) {
    return new Response(JSON.stringify({ url: `${SB_URL}/storage/v1/object/public/${cfg.bucket}/${path}` }), {
      status: 200, headers: { 'Content-Type': 'application/json' },
    });
  }
  return new Response(JSON.stringify({ path }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

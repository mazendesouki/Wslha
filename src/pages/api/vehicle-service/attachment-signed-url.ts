// وصّلها — POST /api/vehicle-service/attachment-signed-url
// Short-lived signed URLs for one maintenance record's attachments
// (db/security-224-vehicle-maintenance-approval-attachments.sql) — these
// live in the existing private `driver-docs` bucket (security-125), same
// "private:driver-docs:<path>" marker convention as every other document
// this app stores there, with no anon/authenticated read policy at all.
// Identity comes from the signed, server-verified session access token
// (Authorization: Bearer <token>), never a phone the client sends
// directly — same pattern as /api/rides/ticket-signed-url.ts and
// /api/wallet/balance.ts.
//
// get_my_vehicle_service_attachments() (security definer) only returns
// rows for service logs that actually belong to the token's own phone —
// a stranger's token just gets an empty list here.
import type { APIRoute } from 'astro';
import { verifyAccessToken, SB_URL } from '../../../lib/session';

export const prerender = false;

const SB_ANON_KEY = 'sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4';
const DOC_PREFIX = 'private:driver-docs:';

function requireEnv(name: string): string {
  const v = import.meta.env[name];
  if (!v) throw new Error(`Missing required env var: ${name}`);
  return v;
}

export const POST: APIRoute = async ({ request }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) {
    return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  }
  const payload = verifyAccessToken(token);
  if (!payload) {
    return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });
  }

  let body: { serviceLogId?: string };
  try {
    body = await request.json();
  } catch {
    return new Response(JSON.stringify({ error: 'bad_json' }), { status: 400 });
  }
  const serviceLogId = body.serviceLogId;
  if (!serviceLogId || typeof serviceLogId !== 'string') {
    return new Response(JSON.stringify({ error: 'missing_service_log_id' }), { status: 400 });
  }

  const rowsRes = await fetch(`${SB_URL}/rest/v1/rpc/get_my_vehicle_service_attachments`, {
    method: 'POST',
    headers: { apikey: SB_ANON_KEY, Authorization: `Bearer ${SB_ANON_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_service_log_id: serviceLogId, p_driver_phone: payload.sub }),
  });
  if (!rowsRes.ok) {
    return new Response(JSON.stringify({ error: 'lookup_failed' }), { status: 502 });
  }
  const rows: Array<{ id: string; kind: string; storage_path: string }> = await rowsRes.json();
  if (!Array.isArray(rows) || rows.length === 0) {
    return new Response(JSON.stringify({ attachments: [] }), {
      status: 200,
      headers: { 'Content-Type': 'application/json' },
    });
  }

  let serviceKey: string;
  try {
    serviceKey = requireEnv('SUPABASE_SERVICE_ROLE_KEY');
  } catch {
    return new Response(JSON.stringify({ error: 'server_misconfigured' }), { status: 500 });
  }

  // Short TTL (2 minutes) — fetched fresh each time the detail screen
  // opens, never cached/stored client-side.
  const attachments = await Promise.all(
    rows.map(async (r) => {
      const path = r.storage_path.startsWith(DOC_PREFIX) ? r.storage_path.slice(DOC_PREFIX.length) : null;
      if (!path) return { id: r.id, kind: r.kind, url: null };
      try {
        const signRes = await fetch(`${SB_URL}/storage/v1/object/sign/driver-docs/${path}`, {
          method: 'POST',
          headers: { apikey: serviceKey, Authorization: `Bearer ${serviceKey}`, 'Content-Type': 'application/json' },
          body: JSON.stringify({ expiresIn: 120 }),
        });
        if (!signRes.ok) return { id: r.id, kind: r.kind, url: null };
        const signed: { signedURL?: string } = await signRes.json();
        return { id: r.id, kind: r.kind, url: signed.signedURL ? `${SB_URL}/storage/v1${signed.signedURL}` : null };
      } catch {
        return { id: r.id, kind: r.kind, url: null };
      }
    })
  );

  return new Response(JSON.stringify({ attachments }), {
    status: 200,
    headers: { 'Content-Type': 'application/json' },
  });
};

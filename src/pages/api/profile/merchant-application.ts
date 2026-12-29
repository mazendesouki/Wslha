// وصّلها — GET /api/profile/merchant-application
// IDOR fix Phase 1 — see driver-application.ts in this same directory
// for the full rationale; identical pattern, just the merchant-side
// RPC (business documents instead of driver license/national ID).
import type { APIRoute } from 'astro';
import { verifyAccessToken, svc } from '../../../lib/session';

export const prerender = false;

export const GET: APIRoute = async ({ request }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) {
    return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  }
  const payload = verifyAccessToken(token);
  if (!payload) {
    return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });
  }

  // Security audit: this RPC's anon/authenticated EXECUTE grant is being
  // revoked now that every legitimate caller goes through this
  // service-role-keyed route instead of calling it directly.
  const res = await svc('rpc/get_my_merchant_application', {
    method: 'POST',
    body: JSON.stringify({ p_phone: payload.sub }),
  });
  if (!res.ok) {
    return new Response(JSON.stringify({ error: 'fetch_failed' }), { status: 502 });
  }
  const rows = await res.json();
  return new Response(JSON.stringify({ application: Array.isArray(rows) ? rows[0] ?? null : null }), {
    status: 200,
    headers: { 'Content-Type': 'application/json' },
  });
};

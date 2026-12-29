// وصّلها — POST /api/used-goods-seller/stats
// Dashboard overview counts. marketplace_seller_dashboard_stats has
// EXECUTE revoked from anon/authenticated (security-314).
import type { APIRoute } from 'astro';
import { verifyAccessToken, svc } from '../../../lib/session';

export const prerender = false;

export const POST: APIRoute = async ({ request }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  const payload = verifyAccessToken(token);
  if (!payload) return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });

  const res = await svc('rpc/marketplace_seller_dashboard_stats', {
    method: 'POST',
    body: JSON.stringify({ p_seller_phone: payload.sub }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'stats_failed' }), { status: 502 });
  const rows = await res.json();
  return new Response(JSON.stringify({ stats: Array.isArray(rows) ? rows[0] ?? null : rows }), {
    status: 200, headers: { 'Content-Type': 'application/json' },
  });
};

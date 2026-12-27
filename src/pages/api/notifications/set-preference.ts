// وصّلها — POST /api/notifications/set-preference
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
  const { promo_opt_in } = body || {};
  if (typeof promo_opt_in !== 'boolean') return new Response(JSON.stringify({ error: 'invalid_input' }), { status: 400 });

  const res = await svc('rpc/set_notification_preference', {
    method: 'POST',
    body: JSON.stringify({ p_phone: payload.sub, p_promo_opt_in: promo_opt_in }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'update_failed' }), { status: 502 });
  const saved = await res.json();
  return new Response(JSON.stringify({ ok: true, promo_opt_in: !!saved }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

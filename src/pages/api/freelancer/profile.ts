// وصّلها — POST /api/freelancer/profile
// My own freelancer profile (null if not registered yet).
import type { APIRoute } from 'astro';
import { verifyAccessToken, svc } from '../../../lib/session';

export const prerender = false;

export const POST: APIRoute = async ({ request }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  const payload = verifyAccessToken(token);
  if (!payload) return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });

  const res = await svc('rpc/freelancer_my_profile', {
    method: 'POST',
    body: JSON.stringify({ p_phone: payload.sub }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'profile_failed' }), { status: 502 });
  const freelancer = await res.json();
  return new Response(JSON.stringify({ freelancer: freelancer && freelancer.id ? freelancer : null }), {
    status: 200, headers: { 'Content-Type': 'application/json' },
  });
};

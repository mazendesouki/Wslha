// وصّلها — GET /api/follow/my-following — قائمة موحّدة بكل اللي بتابعهم
// (متاجر تقليدية + تجار فريلانس + بائعي سوق المستعمل) في استدعاء واحد.
import type { APIRoute } from 'astro';
import { verifyAccessToken, svc } from '../../../lib/session';

export const prerender = false;

export const GET: APIRoute = async ({ request }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  const payload = verifyAccessToken(token);
  if (!payload) return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });

  const res = await svc('rpc/my_followed_entities', {
    method: 'POST',
    body: JSON.stringify({ p_phone: payload.sub }),
  });
  if (!res.ok) return new Response(JSON.stringify({ error: 'fetch_failed' }), { status: 502 });
  const rows = await res.json();
  return new Response(JSON.stringify({ ok: true, entities: rows || [] }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

// وصّلها — POST /api/points/redeem
// redeem_loyalty_points (db/security-110) trusted whatever p_phone the
// caller sent with no password check at all (unlike wallet_transfer,
// which requires the sender's own password) — anyone who knew a target's
// phone number could force-redeem that account's own loyalty points into
// wallet cash without their consent. Same access-token pattern as
// /api/wallet/* and /api/points/summary: the phone that gets redeemed
// from comes from the signed, server-verified token, never a client-
// supplied one.
import type { APIRoute } from 'astro';
import { verifyAccessToken, SB_URL } from '../../../lib/session';

export const prerender = false;

const SB_ANON_KEY = 'sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4';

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

  let body: { points?: number };
  try {
    body = await request.json();
  } catch {
    return new Response(JSON.stringify({ error: 'bad_json' }), { status: 400 });
  }
  const points = Number(body.points);
  if (!Number.isFinite(points) || points <= 0) {
    return new Response(JSON.stringify({ error: 'invalid_points' }), { status: 400 });
  }

  const res = await fetch(`${SB_URL}/rest/v1/rpc/redeem_loyalty_points`, {
    method: 'POST',
    headers: { apikey: SB_ANON_KEY, Authorization: `Bearer ${SB_ANON_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_phone: payload.sub, p_points: points }),
  });
  if (!res.ok) {
    // Pass the RPC's raised exception text through (below_minimum/
    // insufficient_points/invalid_points) so the client's existing
    // loyaltyErrorMessage mapping still works the same as calling the
    // RPC directly.
    const text = await res.text().catch(() => '');
    return new Response(JSON.stringify({ error: 'redeem_failed', message: text }), { status: 400 });
  }
  const cash = await res.json();
  return new Response(JSON.stringify({ cash }), {
    status: 200,
    headers: { 'Content-Type': 'application/json' },
  });
};

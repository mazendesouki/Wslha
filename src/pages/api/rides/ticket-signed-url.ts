// وصّلها — POST /api/rides/ticket-signed-url
// Short-lived signed URL for a ride's uploaded flight-ticket photo
// (db/security-215-ride-ticket-attachment.sql) — the private
// `ride-tickets` storage bucket has no anon/authenticated read policy
// at all, same security-125 recipe as driver-docs. Unlike
// /api/admin/sign-document.ts (gated by admin password), the caller
// here is the ride's own customer or its assigned driver — identity
// comes from the signed, server-verified session access token
// (Authorization: Bearer <token>), never from a phone the client sends
// directly, same pattern as /api/wallet/balance.ts.
//
// get_ride_ticket_attachment() (security definer) only returns the
// stored path if the token's phone actually matches this ride's
// customer_phone or driver_phone — a stranger's token gets null here
// and never reaches the signing step below.
import type { APIRoute } from 'astro';
import { verifyAccessToken, SB_URL } from '../../../lib/session';

export const prerender = false;

const SB_ANON_KEY = 'sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4';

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

  let body: { rideId?: string };
  try {
    body = await request.json();
  } catch {
    return new Response(JSON.stringify({ error: 'bad_json' }), { status: 400 });
  }
  const rideId = body.rideId;
  if (!rideId || typeof rideId !== 'string') {
    return new Response(JSON.stringify({ error: 'missing_ride_id' }), { status: 400 });
  }

  const pathRes = await fetch(`${SB_URL}/rest/v1/rpc/get_ride_ticket_attachment`, {
    method: 'POST',
    headers: { apikey: SB_ANON_KEY, Authorization: `Bearer ${SB_ANON_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_ride_id: rideId, p_phone: payload.sub }),
  });
  if (!pathRes.ok) {
    return new Response(JSON.stringify({ error: 'lookup_failed' }), { status: 502 });
  }
  const path: string | null = await pathRes.json();
  if (!path) {
    // Either this ride has no ticket attachment, or the caller isn't its
    // customer or assigned driver — same response either way so a
    // stranger probing ride ids can't tell the two apart.
    return new Response(JSON.stringify({ error: 'not_found' }), { status: 404 });
  }

  let serviceKey: string;
  try {
    serviceKey = requireEnv('SUPABASE_SERVICE_ROLE_KEY');
  } catch {
    return new Response(JSON.stringify({ error: 'server_misconfigured' }), { status: 500 });
  }

  // Short TTL (2 minutes) — this is fetched fresh each time the viewer
  // screen opens, not cached/stored client-side, so there's no reason
  // for the signed link itself to outlive the viewing session.
  const signRes = await fetch(`${SB_URL}/storage/v1/object/sign/ride-tickets/${path}`, {
    method: 'POST',
    headers: { apikey: serviceKey, Authorization: `Bearer ${serviceKey}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ expiresIn: 120 }),
  });
  if (!signRes.ok) {
    return new Response(JSON.stringify({ error: 'sign_failed' }), { status: 502 });
  }
  const signed: { signedURL?: string } = await signRes.json();
  if (!signed.signedURL) {
    return new Response(JSON.stringify({ error: 'sign_failed' }), { status: 502 });
  }

  return new Response(JSON.stringify({ url: `${SB_URL}/storage/v1${signed.signedURL}` }), {
    status: 200,
    headers: { 'Content-Type': 'application/json' },
  });
};

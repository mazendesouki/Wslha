// وصّلها — POST /api/auth/login-otp
// Same session-issuing contract as /api/auth/login (src/lib/session.ts's
// createSession + refresh cookie), but for the email-code login path
// (flutter_app/lib/features/auth/otp_login_screen.dart) instead of a
// password: verify_otp_code (db/security-90) is single-use, so it must be
// checked exactly once, here, server-side — the Flutter client used to
// call it directly and build a local-only UserSession from the result,
// which never went through createSession() and left ApiSession without a
// token for the rest of that user's session (every token-verified route
// under src/pages/api/* silently behaved as "not logged in" for them, even
// though the app showed them logged in). Checking the code a second time
// from the client's earlier direct RPC call would just fail (already used),
// so the client no longer calls verify_otp_code itself at all — this route
// is now the only place that does.
import type { APIRoute } from 'astro';
import { SB_URL, createSession, refreshCookieHeader, requestMeta, ABSOLUTE_SESSION_SECONDS } from '../../../lib/session';

export const prerender = false;

const SB_ANON_KEY = 'sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4';

export const POST: APIRoute = async ({ request }) => {
  let body: { phone?: string; code?: string };
  try {
    body = await request.json();
  } catch {
    return new Response(JSON.stringify({ error: 'bad_json' }), { status: 400 });
  }
  const phone = (body.phone || '').trim();
  const code = (body.code || '').trim();
  if (!phone || !code) {
    return new Response(JSON.stringify({ error: 'phone_and_code_required' }), { status: 400 });
  }

  const verifyRes = await fetch(`${SB_URL}/rest/v1/rpc/verify_otp_code`, {
    method: 'POST',
    headers: { apikey: SB_ANON_KEY, Authorization: `Bearer ${SB_ANON_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_phone: phone, p_code: code }),
  });
  if (!verifyRes.ok || (await verifyRes.json()) !== true) {
    return new Response(JSON.stringify({ error: 'bad_code' }), { status: 401 });
  }

  const lookupRes = await fetch(`${SB_URL}/rest/v1/rpc/lookup_account`, {
    method: 'POST',
    headers: { apikey: SB_ANON_KEY, Authorization: `Bearer ${SB_ANON_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_phone: phone }),
  });
  const rows = lookupRes.ok ? await lookupRes.json() : [];
  const account = Array.isArray(rows) && rows[0] ? rows[0] : null;
  if (!account) {
    return new Response(JSON.stringify({ error: 'account_not_found' }), { status: 404 });
  }

  try {
    const session = await createSession(account.phone, requestMeta(request));
    return new Response(
      JSON.stringify({ accessToken: session.accessToken, expiresIn: 15 * 60, account }),
      {
        status: 200,
        headers: {
          'Content-Type': 'application/json',
          'Set-Cookie': refreshCookieHeader(session.refreshToken, ABSOLUTE_SESSION_SECONDS),
        },
      },
    );
  } catch (e) {
    console.error('[api/auth/login-otp] session creation failed', e);
    return new Response(JSON.stringify({ error: 'session_creation_failed' }), { status: 500 });
  }
};

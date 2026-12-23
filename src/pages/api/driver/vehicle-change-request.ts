// وصّلها — GET/POST /api/driver/vehicle-change-request
// Driver-facing vehicle-change-request flow (driver_vehicle_change_requests).
// Modeled on plate-info.ts / driver-application.ts — phone comes from the
// verified access token, never from the client, same IDOR-prevention
// pattern as every other driver-facing route in the security-157 scoping
// plan. GET reads the caller's own latest request (any status), mirroring
// driver-application.ts's GET-only convention; POST submits a new one.
//
// submit_driver_vehicle_change_request itself raises a Postgres exception
// (surfaced by PostgREST as the response body's `message` field, already
// in Arabic) on every user-facing validation failure — phone not an
// approved driver, an existing pending request, an expiry date in the
// past, vehicle_year below get_min_vehicle_year() for non-delivery
// categories, or a plate number already in use elsewhere — so POST
// forwards that message verbatim with a 4xx status instead of a generic
// "update_failed", letting the dashboard show the real reason to the driver.
import type { APIRoute } from 'astro';
import { verifyAccessToken, SB_URL } from '../../../lib/session';

export const prerender = false;

const SB_ANON_KEY = 'sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4';

function getToken(request: Request): string | null {
  const auth = request.headers.get('authorization');
  return auth?.startsWith('Bearer ') ? auth.slice(7) : null;
}

export const GET: APIRoute = async ({ request }) => {
  const token = getToken(request);
  if (!token) {
    return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  }
  const payload = verifyAccessToken(token);
  if (!payload) {
    return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });
  }

  const res = await fetch(`${SB_URL}/rest/v1/rpc/get_my_driver_vehicle_change_request`, {
    method: 'POST',
    headers: { apikey: SB_ANON_KEY, Authorization: `Bearer ${SB_ANON_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_phone: payload.sub }),
  });
  if (!res.ok) {
    return new Response(JSON.stringify({ error: 'fetch_failed' }), { status: 502 });
  }
  const rows = await res.json();
  return new Response(JSON.stringify({ request: Array.isArray(rows) ? rows[0] ?? null : null }), {
    status: 200,
    headers: { 'Content-Type': 'application/json' },
  });
};

export const POST: APIRoute = async ({ request }) => {
  const token = getToken(request);
  if (!token) {
    return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  }
  const payload = verifyAccessToken(token);
  if (!payload) {
    return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });
  }

  let body: any;
  try {
    body = await request.json();
  } catch {
    return new Response(JSON.stringify({ error: 'invalid_body' }), { status: 400 });
  }

  const res = await fetch(`${SB_URL}/rest/v1/rpc/submit_driver_vehicle_change_request`, {
    method: 'POST',
    headers: { apikey: SB_ANON_KEY, Authorization: `Bearer ${SB_ANON_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({
      p_phone: payload.sub,
      p_vehicle_model: body.vehicle_model ?? null,
      p_vehicle_model_id: body.vehicle_model_id ?? null,
      p_vehicle_year: body.vehicle_year ?? null,
      p_vehicle_category: body.vehicle_category ?? null,
      p_vehicle_color: body.vehicle_color ?? null,
      p_vehicle_ownership: body.vehicle_ownership ?? null,
      p_vehicle_condition: body.vehicle_condition ?? null,
      p_vehicle_reg_number: body.vehicle_reg_number ?? null,
      p_vehicle_reg_expiry: body.vehicle_reg_expiry ?? null,
      p_vehicle_reg_photo_url: body.vehicle_reg_photo_url ?? null,
      p_plate_photo_url: body.plate_photo_url ?? null,
      p_handwritten_photo_url: body.handwritten_photo_url ?? null,
      p_vehicle_front_url: body.vehicle_front_url ?? null,
      p_vehicle_back_url: body.vehicle_back_url ?? null,
      p_vehicle_right_url: body.vehicle_right_url ?? null,
      p_vehicle_left_url: body.vehicle_left_url ?? null,
      p_insurance_expiry: body.insurance_expiry ?? null,
      p_insurance_photo_url: body.insurance_photo_url ?? null,
      p_inspection_expiry: body.inspection_expiry ?? null,
      p_inspection_photo_url: body.inspection_photo_url ?? null,
      p_driver_note: body.driver_note ?? null,
      p_old_vehicle_purchase_date: body.old_vehicle_purchase_date ?? null,
      p_new_vehicle_purchase_date: body.new_vehicle_purchase_date ?? null,
    }),
  });

  const text = await res.text().catch(() => '');
  if (!res.ok) {
    // PostgREST's error body is JSON ({"code":...,"message":"<Arabic
    // text>",...}) — pull just the message out so the client gets the
    // clean user-facing string instead of the whole envelope. Falls back
    // to the raw text if it isn't parseable JSON for some reason.
    let message = text;
    try {
      const parsed = JSON.parse(text);
      message = parsed?.message || parsed?.hint || parsed?.details || text;
    } catch {
      /* non-JSON body — forward raw text as-is */
    }
    return new Response(JSON.stringify({ error: 'vehicle_change_failed', message }), { status: 400 });
  }

  let id: string | null = null;
  try { id = JSON.parse(text); } catch { /* unexpected shape — omit id */ }
  return new Response(JSON.stringify({ ok: true, id }), {
    status: 200,
    headers: { 'Content-Type': 'application/json' },
  });
};

// وصّلها — Dispatch Engine
// محرك مطابقة/توزيع منفصل يشتغل جنب Supabase (مش بديل عنه): بيراقب
// الرحلات والطلبات الجديدة، ويعرضها على أقرب سائق متاح "واحد في المرة"
// بدل بثّها لكل السائقين المتصلين مرة واحدة. لو السائق رفض أو محتردش
// خلال 30 ثانية، الطلب يتحول تلقائياً لأقرب سائق تاني.
//
// لو السيرفر ده واقف أو مفيش سائقين قريبين، شاشة السائق (driver-dashboard)
// عندها fallback بثّي قديم بيشتغل تلقائياً بعد مهلة — النظام مايقفش.
//
// db/security-211: اختيار السائق نفسه بقى عن طريق dispatch_find_and_offer()
// في Postgres (نفس الدالة اللي بتستخدمها الـ triggers/cron جوه Supabase)
// بدل ما السيرفر ده يحسب أقرب سائق بنفسه بمنطق مستقل — كان فيه فعليًا
// محركين توزيع شغالين في نفس الوقت على نفس الرحلة/الطلب، وده كان بيلغّي
// أثر تقييم جودة السائق (driver_performance_score، security-202) كل ما
// محرك الـ Node ده يكسب السباق بمنطقه الأبسط (أقرب مسافة بس). دور
// السيرفر ده دلوقتي: نفس حلقة المحاولات (يعرض، يستنى، لو مرفوض/معدّاش
// يجرّب التالي) لكن الاختيار نفسه موحّد في مصدر واحد بس.
import express from 'express';
import { createClient } from '@supabase/supabase-js';

const SUPABASE_URL   = process.env.SUPABASE_URL;
const SERVICE_KEY    = process.env.SUPABASE_SERVICE_ROLE_KEY;
const PUSH_URL        = process.env.PUSH_FUNCTION_URL;   // e.g. https://<project>.supabase.co/functions/v1/send-push
const PUSH_SECRET     = process.env.PUSH_TRIGGER_SECRET;
const PORT            = process.env.PORT || 3000;

if (!SUPABASE_URL || !SERVICE_KEY) {
  console.error('[dispatch] Missing SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY env vars — exiting.');
  process.exit(1);
}

const OFFER_TIMEOUT_MS  = 30_000; // driver has 30s to respond to an offer
const POLL_MS           = 2_000;  // how often we check whether an offer was answered
const SWEEP_INTERVAL_MS = 15_000; // periodic catch-up sweep (covers missed realtime events / restarts)

const db = createClient(SUPABASE_URL, SERVICE_KEY, { auth: { persistSession: false } });

// target keys ("ride:123") currently being dispatched — prevents double-dispatch
// from an overlapping realtime event + sweep tick.
const inFlight = new Set();

async function sendPushToDriver(phone, title, body, url) {
  if (!PUSH_URL || !PUSH_SECRET) return;
  try {
    await fetch(PUSH_URL, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'x-push-secret': PUSH_SECRET },
      body: JSON.stringify({ phone, title, body, url }),
    });
  } catch (e) {
    console.error('[dispatch] push failed', e.message);
  }
}

async function isStillUnclaimed(type, id) {
  const table = type === 'ride' ? 'rides' : 'orders';
  const { data } = await db.from(table).select('driver_phone').eq('id', id).limit(1).maybeSingle();
  return !!data && !data.driver_phone;
}

async function waitForOfferResolution(offerId) {
  const deadline = Date.now() + OFFER_TIMEOUT_MS + 1000;
  while (Date.now() < deadline) {
    await new Promise(r => setTimeout(r, POLL_MS));
    const { data } = await db.from('dispatch_offers').select('status').eq('id', offerId).maybeSingle();
    if (data?.status === 'accepted') return true;
    if (data?.status === 'rejected') return false;
  }
  await db.from('dispatch_offers').update({ status: 'expired' }).eq('id', offerId).eq('status', 'pending');
  return false;
}

// db/security-211 — this used to compute its own nearest-distance (or,
// for orders, nearest-ELIGIBLE) candidate list independently of the
// Postgres trigger/sweep path that also calls dispatch_find_and_offer()
// for the exact same ride/order events. Both engines racing to dispatch
// the same target never risked a double-assignment (accept_dispatch_
// offer() atomically requires driver_phone IS NULL either way), but it
// meant whichever engine's offer landed first decided who got asked —
// and this service's own plain-nearest logic had no idea about driver
// quality scores (security-202) or, until this same migration, even
// order vehicle-category eligibility. Now this service calls the exact
// same already-quality-aware, already-eligibility-aware Postgres
// function the trigger/sweep path uses, so there's one source of truth
// for "who gets offered next" no matter which engine's event fires
// first — this service's own real, remaining job is just reliable push
// notification + wait/retry orchestration (useful when a driver's app
// isn't foregrounded for Supabase Realtime to reach it directly).
async function dispatchTarget(type, id, lat, lng, label) {
  const key = `${type}:${id}`;
  if (inFlight.has(key)) return;
  inFlight.add(key);
  try {
    if (typeof lat !== 'number' || typeof lng !== 'number') return;

    // Same retry shape as before (try a candidate, wait up to
    // OFFER_TIMEOUT_MS, move to the next one if unanswered) — only the
    // candidate selection itself changed: dispatch_find_and_offer()
    // already excludes any driver who has a prior offer row for this
    // target, so calling it again after a no-response naturally picks
    // the next-best remaining candidate.
    while (true) {
      if (!(await isStillUnclaimed(type, id))) return;

      const { data: offered, error: rpcErr } = await db.rpc('dispatch_find_and_offer', {
        p_target_type: type, p_target_id: String(id), p_pickup_lat: lat, p_pickup_lng: lng,
      });
      if (rpcErr) { console.error('[dispatch] dispatch_find_and_offer failed', rpcErr.message); return; }
      if (!offered) {
        console.log(`[dispatch] no more eligible drivers for ${key} — leaving for broadcast fallback`);
        return;
      }

      const { data: offer, error: selErr } = await db
        .from('dispatch_offers')
        .select('id, driver_phone')
        .eq('target_type', type).eq('target_id', String(id)).eq('status', 'pending')
        .order('offered_at', { ascending: false })
        .limit(1)
        .maybeSingle();
      if (selErr || !offer) { console.error('[dispatch] could not find offer just created', selErr?.message); return; }

      await sendPushToDriver(offer.driver_phone, label.title, label.body, label.url);
      console.log(`[dispatch] offered ${key} to ${offer.driver_phone} (via dispatch_find_and_offer)`);

      const accepted = await waitForOfferResolution(offer.id);
      if (accepted) { console.log(`[dispatch] ${key} accepted by ${offer.driver_phone}`); return; }
      if (!(await isStillUnclaimed(type, id))) return; // claimed via legacy fallback meanwhile
    }
  } finally {
    inFlight.delete(key);
  }
}

// ── Realtime: react immediately to new pending rides ──
db.channel('dispatch-new-rides')
  .on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'rides' }, ({ new: ride }) => {
    // Negotiable rides (db/security-35) are discovered by drivers browsing
    // directly, not through this sequential nearest-driver queue — a fixed-
    // price dispatch offer for one would let a driver accept it outright at
    // the old computed fare, short-circuiting the whole negotiation flow.
    if (ride.is_negotiable) return;
    if (ride.status === 'pending' && !ride.driver_phone) {
      dispatchTarget('ride', ride.id, ride.from_lat, ride.from_lng, {
        title: '🚗 طلب رحلة جديد!',
        body: `${ride.from_area || ''} ← ${ride.to_area || ''} — ${ride.fare || ''} ج.م`,
        url: '/driver-dashboard',
      });
    }
  })
  .subscribe();

// ── Realtime: react when a merchant marks an order ready for pickup ──
db.channel('dispatch-new-orders')
  .on('postgres_changes', { event: 'UPDATE', schema: 'public', table: 'orders' }, ({ new: order }) => {
    if (order.status === 'preparing' && !order.driver_phone) {
      dispatchTarget('order', order.id, order.store_lat, order.store_lng, {
        title: '🛵 طلب توصيل جديد!',
        body: `من ${order.store_name || order.store_id || ''}`,
        url: '/driver-dashboard',
      });
    }
  })
  .subscribe();

// ── Sweep: catches anything the realtime channel missed (dropped
//    connection, server restart mid-dispatch, etc). ──
async function sweep() {
  try {
    const { data: rides } = await db.from('rides')
      .select('id, from_lat, from_lng, from_area, to_area, fare, is_negotiable')
      .eq('status', 'pending').is('driver_phone', null);
    for (const r of (rides || []).filter(r => !r.is_negotiable)) {
      dispatchTarget('ride', r.id, r.from_lat, r.from_lng, {
        title: '🚗 طلب رحلة جديد!',
        body: `${r.from_area || ''} ← ${r.to_area || ''} — ${r.fare || ''} ج.م`,
        url: '/driver-dashboard',
      });
    }
    const { data: orders } = await db.from('orders')
      .select('id, store_lat, store_lng, store_name, store_id')
      .eq('status', 'preparing').is('driver_phone', null);
    for (const o of orders || []) {
      dispatchTarget('order', o.id, o.store_lat, o.store_lng, {
        title: '🛵 طلب توصيل جديد!',
        body: `من ${o.store_name || o.store_id || ''}`,
        url: '/driver-dashboard',
      });
    }
  } catch (e) {
    console.error('[sweep] error', e.message);
  }
}
setInterval(sweep, SWEEP_INTERVAL_MS);
sweep();

// ── Health check — also the target for an external keep-alive ping
//    (free hosts like Render sleep an idle web service; a cron ping
//    every ~10 min keeps this process, and its realtime connection, alive). ──
const app = express();
app.get('/health', (_req, res) => {
  res.json({ ok: true, inFlight: inFlight.size, time: new Date().toISOString() });
});
app.listen(PORT, () => console.log(`[dispatch] listening on :${PORT}`));

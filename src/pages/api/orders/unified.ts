// وصّلها — GET /api/orders/unified — مركز طلبات العميل الموحّد (Phase 4).
// يجمع الثلاث مصادر الموجودة بالفعل (متاجر تقليدية، سوق المستعمل، تجار
// فريلانس) في قائمة واحدة بشكل موحّد، من غير ما يلمس أي من الـ RPCs أو
// الـ routes الأصلية — كل مصدر بيُستدعى زي ما هو وبيتحوّل لشكل موحّد هنا.
import type { APIRoute } from 'astro';
import { verifyAccessToken, svc } from '../../../lib/session';

export const prerender = false;

type UnifiedOrder = {
  kind: 'store' | 'marketplace' | 'freelancer';
  id: string;
  title: string;
  subtitle: string;
  total: number | null;
  statusLabel: string;
  statusKind: 'active' | 'delivered' | 'cancelled';
  createdAt: string;
  trackUrl: string | null;
};

const STORE_STATUS: Record<string, { label: string; kind: UnifiedOrder['statusKind'] }> = {
  pending:    { label: 'قيد المراجعة',  kind: 'active' },
  accepted:   { label: 'جاري التجهيز',  kind: 'active' },
  preparing:  { label: 'جاري التجهيز',  kind: 'active' },
  ready:      { label: 'جاهز للتوصيل',  kind: 'active' },
  on_the_way: { label: 'في الطريق',     kind: 'active' },
  delivered:  { label: 'تم التسليم',    kind: 'delivered' },
  cancelled:  { label: 'ملغي',          kind: 'cancelled' },
  rejected:   { label: 'مرفوض',         kind: 'cancelled' },
};

const MARKETPLACE_STATUS: Record<string, { label: string; kind: UnifiedOrder['statusKind'] }> = {
  pending_review:   { label: 'قيد المراجعة',       kind: 'active' },
  searching_driver: { label: 'جاري البحث عن سائق', kind: 'active' },
  in_progress:      { label: 'جاري التجهيز',        kind: 'active' },
  on_the_way:       { label: 'في الطريق',           kind: 'active' },
  received:         { label: 'تم الاستلام',         kind: 'delivered' },
  cancelled:        { label: 'ملغي',                kind: 'cancelled' },
  returned:         { label: 'تم الإرجاع',          kind: 'cancelled' },
};

const FREELANCER_STATUS: Record<string, { label: string; kind: UnifiedOrder['statusKind'] }> = {
  pending:   { label: 'قيد المراجعة', kind: 'active' },
  accepted:  { label: 'جاري التنفيذ', kind: 'active' },
  completed: { label: 'تم الإنجاز',   kind: 'delivered' },
  cancelled: { label: 'ملغي',         kind: 'cancelled' },
};

export const GET: APIRoute = async ({ request }) => {
  const auth = request.headers.get('authorization');
  const token = auth?.startsWith('Bearer ') ? auth.slice(7) : null;
  if (!token) return new Response(JSON.stringify({ error: 'no_token' }), { status: 401 });
  const payload = verifyAccessToken(token);
  if (!payload) return new Response(JSON.stringify({ error: 'invalid_token' }), { status: 401 });

  const [storeRes, marketRes, flRes] = await Promise.all([
    svc('rpc/get_my_orders', { method: 'POST', body: JSON.stringify({ p_phone: payload.sub }) }),
    svc('rpc/marketplace_my_orders', { method: 'POST', body: JSON.stringify({ p_customer_phone: payload.sub }) }),
    svc('rpc/freelancer_customer_orders_detailed', { method: 'POST', body: JSON.stringify({ p_phone: payload.sub }) }),
  ]);

  const orders: UnifiedOrder[] = [];

  if (storeRes.ok) {
    const rows: any[] = await storeRes.json();
    for (const o of rows) {
      // get_my_orders مشتركة بين العميل والسائق — استبعاد صفوف السائق
      // اللي هو مش العميل فيها. (ملحوظة: orders.marketplace_order_id
      // بيشاور على نظام السوق المفتوح القديم marketplace_orders/
      // marketplace_items، مش نظام سوق المستعمل الجديد اللي
      // marketplace_my_orders بتجيب منه تحت — تحقّقنا إن مفيش تداخل
      // بينهم، فمفيش تكرار يستاهل الاستبعاد.)
      if (o.customer_phone !== payload.sub) continue;
      const sm = STORE_STATUS[o.status] || STORE_STATUS.pending;
      orders.push({
        kind: 'store', id: o.id, title: o.store_name || 'متجر', subtitle: o.items_summary || '',
        total: o.total ?? null, statusLabel: sm.label, statusKind: sm.kind,
        createdAt: o.created_at, trackUrl: sm.kind === 'active' ? `/track?q=${o.code || o.id}` : null,
      });
    }
  }

  if (marketRes.ok) {
    const rows: any[] = await marketRes.json();
    for (const o of rows) {
      const sm = MARKETPLACE_STATUS[o.customer_status] || MARKETPLACE_STATUS.pending_review;
      const itemsTitle = Array.isArray(o.items) && o.items.length ? o.items.map((i: any) => i.title).join('، ') : '';
      orders.push({
        kind: 'marketplace', id: o.seller_order_id, title: o.seller_display_name || 'بائع سوق المستعمل',
        subtitle: itemsTitle, total: o.total ?? null, statusLabel: sm.label, statusKind: sm.kind,
        createdAt: o.created_at, trackUrl: sm.kind === 'active' ? '/used-goods/orders' : null,
      });
    }
  }

  if (flRes.ok) {
    const rows: any[] = await flRes.json();
    for (const o of rows) {
      const sm = FREELANCER_STATUS[o.status] || FREELANCER_STATUS.pending;
      orders.push({
        kind: 'freelancer', id: o.id, title: o.freelancer_display_name || 'تاجر فريلانس',
        subtitle: o.listing_title || '', total: o.price ?? null, statusLabel: sm.label, statusKind: sm.kind,
        createdAt: o.created_at, trackUrl: null,
      });
    }
  }

  orders.sort((a, b) => new Date(b.createdAt).getTime() - new Date(a.createdAt).getTime());

  return new Response(JSON.stringify({ ok: true, orders }), { status: 200, headers: { 'Content-Type': 'application/json' } });
};

// وصّلها — سوق المستعمل الجديد (Used Products Marketplace, Phase 5+).
// Deliberately separate from marketplaceApi.ts (the old classifieds
// feature, left untouched) — this talks to the new marketplace_*
// schema (db/security-305..312) and its RPCs.
//
// Public reads (browse/detail/seller profile) go straight to PostgREST
// with the anon key — RLS already limits what's visible. Anything that
// identifies a specific customer/seller (favorites, follow, cart,
// checkout, offers, questions, reports) goes through a verified
// /api/used-goods/* route, with the phone coming from the access token
// there, never from this file. Unlike rides/orders elsewhere in this
// codebase, there's deliberately no RPC fallback for a missing token:
// every identity-bearing marketplace_* RPC has EXECUTE revoked from
// anon/authenticated (security-313), so a fallback call would just get
// permission-denied — these calls simply return null/false/an empty
// result when there's no session, same as "please sign in" elsewhere.
import { getValidAccessToken } from './clientSession';

const SB_URL = 'https://vtikgyiopkjnrwlqnmfx.supabase.co';
const SB_KEY = 'sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4';
const SB_H = { apikey: SB_KEY, Authorization: `Bearer ${SB_KEY}`, 'Content-Type': 'application/json' };

export interface UsedProduct {
  id: string;
  seller_phone: string;
  category_id: string | null;
  title: string;
  description: string | null;
  brand: string | null;
  model: string | null;
  condition: 'new' | 'like_new' | 'used_good' | 'used_fair' | 'for_parts';
  price: number;
  compare_at_price: number | null;
  quantity: number;
  city: string | null;
  area: string | null;
  defects: string | null;
  repair_history: string | null;
  video_url: string | null;
  delivery_methods: string[];
  status: string;
  views: number;
  favorites_count: number;
  is_featured: boolean;
  created_at: string;
}

export interface UsedSeller {
  id: string;
  seller_phone: string;
  seller_type: 'individual' | 'commercial';
  display_name: string;
  bio: string | null;
  avatar_url: string | null;
  city: string | null;
  area: string | null;
  contact_phone: string | null;
  is_verified: boolean;
  rating: number;
  reviews: number;
  status: string;
}

export const CONDITIONS: Record<string, string> = {
  new: 'جديد',
  like_new: 'كالجديد',
  used_good: 'مستعمل بحالة جيدة',
  used_fair: 'مستعمل - يحتاج صيانة',
  for_parts: 'لقطع الغيار فقط',
};

async function sbSelect<T>(path: string): Promise<T | null> {
  try {
    const res = await fetch(`${SB_URL}/rest/v1/${path}`, { headers: SB_H });
    if (!res.ok) return null;
    const text = await res.text();
    return text ? JSON.parse(text) : (null as any);
  } catch { return null; }
}

async function sbRpc<T>(fn: string, params: Record<string, unknown>): Promise<T | null> {
  try {
    const res = await fetch(`${SB_URL}/rest/v1/rpc/${fn}`, { method: 'POST', headers: SB_H, body: JSON.stringify(params) });
    if (!res.ok) return null;
    const text = await res.text();
    return text ? JSON.parse(text) : (null as any);
  } catch { return null; }
}

/** Calls a verified /api/used-goods/* route; null with no session token
 *  or on any failure (the route's own 401 included) — callers treat
 *  null as "not signed in / try again". */
async function securePost<T>(apiPath: string, apiBody: Record<string, unknown>): Promise<T | null> {
  const token = await getValidAccessToken();
  if (!token) return null;
  try {
    const res = await fetch(apiPath, { method: 'POST', headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' }, body: JSON.stringify(apiBody) });
    if (!res.ok) return null;
    return await res.json();
  } catch { return null; }
}

// ───────────────────────── browse / detail / seller (public) ─────────────────────────
export async function fetchCategories(): Promise<{ id: string; name_ar: string; name_en: string; icon: string | null }[]> {
  const rows = await sbSelect<any[]>('marketplace_categories?is_active=eq.true&order=sort_order.asc&select=id,name_ar,name_en,icon');
  return rows ?? [];
}

export async function fetchProducts(filters: { category?: string; search?: string } = {}): Promise<UsedProduct[]> {
  const parts = ['status=in.(approved,sold_out)', 'order=created_at.desc', 'limit=200', 'select=*'];
  if (filters.category) parts.push(`category_id=eq.${encodeURIComponent(filters.category)}`);
  const rows = await sbSelect<UsedProduct[]>(`marketplace_products?${parts.join('&')}`);
  let items = rows ?? [];
  if (filters.search) {
    const q = filters.search.toLowerCase();
    items = items.filter((i) => i.title.toLowerCase().includes(q) || (i.description || '').toLowerCase().includes(q));
  }
  return items;
}

export async function fetchProduct(id: string): Promise<UsedProduct | null> {
  const rows = await sbSelect<UsedProduct[]>(`marketplace_products?id=eq.${encodeURIComponent(id)}&select=*&limit=1`);
  return rows?.[0] ?? null;
}

export async function fetchProductImages(productId: string): Promise<string[]> {
  const rows = await sbSelect<{ image_url: string }[]>(`marketplace_product_images?product_id=eq.${encodeURIComponent(productId)}&order=sort_order.asc&select=image_url`);
  return (rows ?? []).map((r) => r.image_url);
}

export async function fetchProductAttributes(productId: string): Promise<{ attr_key: string; attr_value: string }[]> {
  return (await sbSelect<any[]>(`marketplace_product_attributes?product_id=eq.${encodeURIComponent(productId)}&order=sort_order.asc&select=attr_key,attr_value`)) ?? [];
}

export async function fetchProductQuestions(productId: string): Promise<{ id: string; question: string; answer: string | null; created_at: string }[]> {
  return (await sbSelect<any[]>(`marketplace_questions?product_id=eq.${encodeURIComponent(productId)}&order=created_at.desc&select=id,question,answer,created_at`)) ?? [];
}

export async function fetchSeller(phone: string): Promise<UsedSeller | null> {
  const rows = await sbSelect<UsedSeller[]>(`marketplace_sellers?seller_phone=eq.${encodeURIComponent(phone)}&select=*&limit=1`);
  return rows?.[0] ?? null;
}

export async function fetchSellerProducts(phone: string): Promise<UsedProduct[]> {
  return (await sbSelect<UsedProduct[]>(`marketplace_products?seller_phone=eq.${encodeURIComponent(phone)}&status=in.(approved,sold_out)&order=created_at.desc&select=*`)) ?? [];
}

export async function incrementViews(productId: string): Promise<void> {
  await sbRpc('marketplace_increment_product_views', { p_product_id: productId });
}

// ───────────────────────── customer actions (verified) ─────────────────────────
export async function myInteractions(productId?: string, sellerPhone?: string): Promise<{ is_favorited: boolean; is_following: boolean }> {
  const token = await getValidAccessToken();
  if (token) {
    try {
      const res = await fetch('/api/used-goods/my-interactions', {
        method: 'POST', headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
        body: JSON.stringify({ product_id: productId, seller_phone: sellerPhone }),
      });
      if (res.ok) return await res.json();
    } catch { /* ignore */ }
  }
  return { is_favorited: false, is_following: false };
}

export async function toggleFavorite(productId: string): Promise<boolean | null> {
  const r = await securePost<{ favorited: boolean }>('/api/used-goods/toggle-favorite', { product_id: productId });
  return r ? r.favorited : null;
}

export async function toggleFollow(sellerPhone: string): Promise<boolean | null> {
  const r = await securePost<{ following: boolean }>('/api/used-goods/toggle-follow', { seller_phone: sellerPhone });
  return r ? r.following : null;
}

export async function makeOffer(productId: string, offerPrice: number, message?: string): Promise<boolean> {
  const r = await securePost('/api/used-goods/make-offer', { product_id: productId, offer_price: offerPrice, message });
  return !!r;
}

export async function askQuestion(productId: string, question: string): Promise<boolean> {
  const r = await securePost('/api/used-goods/ask-question', { product_id: productId, question });
  return !!r;
}

export async function reportProduct(productId: string, reason: string): Promise<boolean> {
  const r = await securePost('/api/used-goods/report-product', { product_id: productId, reason });
  return !!r;
}

// ───────────────────────── cart ─────────────────────────
export interface CartLine {
  product_id: string; title: string; image_url: string | null; unit_price: number; quantity: number;
  delivery_method: 'wslha' | 'seller'; seller_phone: string; seller_name: string; max_quantity: number; is_available: boolean;
}

export async function getCart(): Promise<CartLine[]> {
  const r = await securePost<{ items: CartLine[] }>('/api/used-goods/cart-get', {});
  return r?.items ?? [];
}

export async function addToCart(productId: string, quantity: number, deliveryMethod: 'wslha' | 'seller'): Promise<boolean> {
  const r = await securePost('/api/used-goods/cart-add', { product_id: productId, quantity, delivery_method: deliveryMethod });
  return !!r;
}

export async function removeFromCart(productId: string): Promise<boolean> {
  const r = await securePost('/api/used-goods/cart-remove', { product_id: productId });
  return !!r;
}

// ───────────────────────── checkout ─────────────────────────
export interface CheckoutResult {
  id: string; subtotal: number; delivery_total: number; service_fee: number; grand_total: number;
  payment_method: string; payment_status: string; status: string;
}

export async function checkout(input: { customerName: string; address: string; lat?: number; lng?: number; paymentMethod: 'wallet' | 'cash'; clientRequestId: string }): Promise<{ ok: true; order: CheckoutResult } | { ok: false; error: string }> {
  const token = await getValidAccessToken();
  if (!token) return { ok: false, error: 'no_token' };
  try {
    const res = await fetch('/api/used-goods/checkout', {
      method: 'POST', headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        customer_name: input.customerName, delivery_address: input.address,
        delivery_lat: input.lat, delivery_lng: input.lng, payment_method: input.paymentMethod,
        client_request_id: input.clientRequestId,
      }),
    });
    const data = await res.json();
    if (!res.ok) return { ok: false, error: data?.error || 'checkout_failed' };
    return { ok: true, order: data.order };
  } catch {
    return { ok: false, error: 'network_error' };
  }
}

// ───────────────────────── my orders (shipment status) ─────────────────────────
export type CustomerOrderStatus =
  | 'pending_review' | 'in_progress' | 'searching_driver' | 'on_the_way' | 'received' | 'cancelled' | 'returned';

export interface MyOrder {
  checkout_order_id: string; seller_order_id: string;
  seller_phone: string; seller_display_name: string | null;
  delivery_method: 'wslha' | 'seller'; fulfillment_status: string; customer_status: CustomerOrderStatus;
  subtotal: number; delivery_fee: number; total: number;
  driver_name: string | null; driver_phone: string | null;
  items: { title: string; quantity: number; unit_price: number; line_total: number }[];
  created_at: string;
}

export async function getMyOrders(): Promise<MyOrder[]> {
  const data = await securePost<{ orders: MyOrder[] }>('/api/used-goods/my-orders', {});
  return data?.orders || [];
}

// وصّلها — سوق المستعمل: seller dashboard client helpers (Phase 7).
// Mirrors usedMarketApi.ts's shape, but every call here is identity-
// bearing (acting as a seller, not just browsing), so every function
// requires a valid access token and goes straight to
// /api/used-goods-seller/* — no public-read path, no RPC fallback
// (marketplace_register_seller and every other seller RPC have
// EXECUTE revoked from anon/authenticated, security-314). A missing/
// expired session makes every call below resolve to null/false/empty,
// same convention as usedMarketApi.ts's securePost().
import { getValidAccessToken } from './clientSession';

async function securePost<T>(apiPath: string, apiBody: Record<string, unknown>): Promise<T | null> {
  const token = await getValidAccessToken();
  if (!token) return null;
  try {
    const res = await fetch(apiPath, {
      method: 'POST',
      headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' },
      body: JSON.stringify(apiBody),
    });
    if (!res.ok) {
      // Our own API routes send a JSON { error: '<code>' } body on a
      // non-200 failure (e.g. merchant_not_verified) — pass it through so
      // callers can map specific error codes instead of only ever seeing
      // a generic failure (this previously discarded that body entirely,
      // silently breaking every error-code mapping below).
      try {
        const parsed = await res.json();
        if (parsed && typeof parsed === 'object' && 'error' in parsed) return parsed as T;
      } catch { /* non-JSON error body — fall through to null */ }
      return null;
    }
    return await res.json();
  } catch {
    return null;
  }
}

export interface SellerProfile {
  id: string;
  seller_phone: string;
  seller_type: 'individual' | 'commercial';
  display_name: string;
  bio: string | null;
  avatar_url: string | null;
  city: string | null;
  area: string | null;
  // Separate from seller_phone (the account's own login phone, never
  // shown to customers) — an optional public contact number for the shop.
  contact_phone: string | null;
  // Commercial-only business identity (null for individual sellers —
  // those already have everything the marketplace needs on their own
  // accounts row: name/phone/email/national_id, required since signup).
  legal_entity_name: string | null;
  commercial_registration_number: string | null;
  tax_id: string | null;
  is_verified: boolean;
  verification_status: 'unverified' | 'pending' | 'verified' | 'rejected';
  rating: number;
  reviews: number;
  status: 'active' | 'suspended' | 'banned';
}

export interface SellerStats {
  active_products: number;
  pending_products: number;
  draft_products: number;
  pending_orders: number;
  pending_offers: number;
  open_questions: number;
  wallet_balance: number;
  lifetime_sales: number;
}

export interface MyProduct {
  id: string;
  category_id: string | null;
  title: string;
  condition: string;
  price: number;
  compare_at_price: number | null;
  quantity: number;
  status: string;
  rejection_reason: string | null;
  admin_note: string | null;
  views: number;
  favorites_count: number;
  cover_image: string | null;
  created_at: string;
  updated_at: string;
}

export interface MyProductDetail {
  id: string;
  category_id: string | null;
  title: string;
  description: string | null;
  brand: string | null;
  model: string | null;
  condition: string;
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
  rejection_reason: string | null;
  admin_note: string | null;
  images: { url: string }[];
  attributes: { key: string; value: string }[];
}

export interface MyOffer {
  id: string;
  product_id: string;
  product_title: string;
  buyer_phone: string;
  offer_price: number;
  status: string;
  counter_price: number | null;
  message: string | null;
  created_at: string;
}

export interface MyQuestion {
  id: string;
  product_id: string;
  product_title: string;
  customer_phone: string;
  question: string;
  answer: string | null;
  created_at: string;
}

export interface MySellerOrder {
  id: string;
  checkout_order_id: string;
  customer_name: string | null;
  delivery_address: string | null;
  payment_method: string;
  subtotal: number;
  delivery_fee: number;
  commission_amount: number;
  seller_payable: number;
  delivery_method: 'wslha' | 'seller';
  fulfillment_status: string;
  created_at: string;
  items: { title: string; unit_price: number; quantity: number; line_total: number }[];
}

export interface MyPayout {
  id: string;
  seller_phone: string;
  amount: number;
  status: string;
  payout_method: string | null;
  payout_destination: string | null;
  requested_at: string;
  processed_at: string | null;
}

export async function myProfile(): Promise<SellerProfile | null> {
  const r = await securePost<{ seller: SellerProfile | null }>('/api/used-goods-seller/profile', {});
  return r?.seller ?? null;
}

export async function registerSeller(input: {
  sellerType: 'individual' | 'commercial'; displayName: string; bio?: string; avatarUrl?: string;
  city?: string; area?: string; contactPhone?: string;
  legalEntityName?: string; commercialRegistrationNumber?: string; taxId?: string;
}): Promise<SellerProfile | null> {
  const r = await securePost<{ ok: true; seller: SellerProfile }>('/api/used-goods-seller/register', {
    seller_type: input.sellerType, display_name: input.displayName, bio: input.bio, avatar_url: input.avatarUrl,
    city: input.city, area: input.area, contact_phone: input.contactPhone,
    legal_entity_name: input.legalEntityName, commercial_registration_number: input.commercialRegistrationNumber,
    tax_id: input.taxId,
  });
  return r?.seller ?? null;
}

export async function submitVerification(documentType: string, documentUrl: string): Promise<boolean> {
  const r = await securePost<{ ok: true }>('/api/used-goods-seller/submit-verification', { document_type: documentType, document_url: documentUrl });
  return !!r?.ok;
}

export async function dashboardStats(): Promise<SellerStats | null> {
  const r = await securePost<{ stats: SellerStats | null }>('/api/used-goods-seller/stats', {});
  return r?.stats ?? null;
}

/** Uploads one file; returns a public URL ('product'/'avatar') or a private storage path ('verification'). */
export async function uploadSellerFile(kind: 'product' | 'avatar' | 'verification', file: File): Promise<string | null> {
  const token = await getValidAccessToken();
  if (!token) return null;
  const form = new FormData();
  form.append('kind', kind);
  form.append('file', file);
  try {
    const res = await fetch('/api/used-goods-seller/upload', { method: 'POST', headers: { Authorization: `Bearer ${token}` }, body: form });
    if (!res.ok) return null;
    const data = await res.json();
    return data.url ?? data.path ?? null;
  } catch {
    return null;
  }
}

export async function myProducts(): Promise<MyProduct[]> {
  const r = await securePost<{ products: MyProduct[] }>('/api/used-goods-seller/products-mine', {});
  return r?.products ?? [];
}

export async function productDetail(productId: string): Promise<MyProductDetail | null> {
  const r = await securePost<{ product: MyProductDetail }>('/api/used-goods-seller/product-detail', { product_id: productId });
  return r?.product ?? null;
}

export interface ProductInput {
  categoryId: string; title: string; condition: string; price: number;
  description?: string; brand?: string; model?: string; compareAtPrice?: number; quantity?: number;
  city?: string; area?: string; defects?: string; repairHistory?: string; videoUrl?: string;
  deliveryMethods?: string[]; images?: { url: string }[]; attributes?: { key: string; value: string }[];
  saveAsDraft?: boolean;
}

export async function createProduct(input: ProductInput): Promise<{ ok: boolean; error?: string; product?: MyProduct }> {
  const r = await securePost<{ ok: true; product: MyProduct } | { error: string }>('/api/used-goods-seller/product-create', {
    category_id: input.categoryId, title: input.title, condition: input.condition, price: input.price,
    description: input.description, brand: input.brand, model: input.model, compare_at_price: input.compareAtPrice,
    quantity: input.quantity, city: input.city, area: input.area, defects: input.defects,
    repair_history: input.repairHistory, video_url: input.videoUrl, delivery_methods: input.deliveryMethods,
    images: input.images, attributes: input.attributes, save_as_draft: input.saveAsDraft,
  });
  if (!r) return { ok: false, error: 'network_error' };
  if ('error' in r) return { ok: false, error: r.error };
  return { ok: true, product: r.product };
}

export async function updateProduct(productId: string, input: Partial<ProductInput>): Promise<boolean> {
  const r = await securePost<{ ok: true }>('/api/used-goods-seller/product-update', {
    product_id: productId, title: input.title, description: input.description, brand: input.brand, model: input.model,
    condition: input.condition, price: input.price, compare_at_price: input.compareAtPrice, category_id: input.categoryId,
    defects: input.defects, repair_history: input.repairHistory, video_url: input.videoUrl, delivery_methods: input.deliveryMethods,
  });
  return !!r?.ok;
}

export async function submitProductForReview(productId: string): Promise<{ ok: boolean; error?: string }> {
  const r = await securePost<{ ok: boolean } | { error: string }>('/api/used-goods-seller/product-submit-review', { product_id: productId });
  if (!r) return { ok: false, error: 'network_error' };
  if ('error' in r) return { ok: false, error: r.error };
  return { ok: !!r.ok };
}

export async function setProductQuantity(productId: string, quantity: number): Promise<boolean> {
  const r = await securePost<{ ok: boolean }>('/api/used-goods-seller/product-set-quantity', { product_id: productId, quantity });
  return !!r?.ok;
}

export async function setProductImages(productId: string, images: { url: string }[]): Promise<boolean> {
  const r = await securePost<{ ok: boolean }>('/api/used-goods-seller/product-set-images', { product_id: productId, images });
  return !!r?.ok;
}

export async function archiveProduct(productId: string): Promise<boolean> {
  const r = await securePost<{ ok: boolean }>('/api/used-goods-seller/product-archive', { product_id: productId });
  return !!r?.ok;
}

export async function myOffers(): Promise<MyOffer[]> {
  const r = await securePost<{ offers: MyOffer[] }>('/api/used-goods-seller/offers-mine', {});
  return r?.offers ?? [];
}

export async function respondOffer(offerId: string, action: 'accept' | 'reject' | 'counter', counterPrice?: number): Promise<boolean> {
  const r = await securePost<{ ok: boolean }>('/api/used-goods-seller/offer-respond', { offer_id: offerId, action, counter_price: counterPrice });
  return !!r?.ok;
}

export async function myQuestions(): Promise<MyQuestion[]> {
  const r = await securePost<{ questions: MyQuestion[] }>('/api/used-goods-seller/questions-mine', {});
  return r?.questions ?? [];
}

export async function answerQuestion(questionId: string, answer: string): Promise<boolean> {
  const r = await securePost<{ ok: boolean }>('/api/used-goods-seller/question-answer', { question_id: questionId, answer });
  return !!r?.ok;
}

export async function myOrders(): Promise<MySellerOrder[]> {
  const r = await securePost<{ orders: MySellerOrder[] }>('/api/used-goods-seller/orders-mine', {});
  return r?.orders ?? [];
}

export async function updateFulfillment(sellerOrderId: string, status: string, note?: string): Promise<{ ok: boolean; error?: string }> {
  const r = await securePost<{ ok: boolean } | { error: string }>('/api/used-goods-seller/order-update-fulfillment', { seller_order_id: sellerOrderId, status, note });
  if (!r) return { ok: false, error: 'network_error' };
  if ('error' in r) return { ok: false, error: r.error };
  return { ok: !!r.ok };
}

export async function myPayouts(): Promise<MyPayout[]> {
  const r = await securePost<{ payouts: MyPayout[] }>('/api/used-goods-seller/payouts-mine', {});
  return r?.payouts ?? [];
}

export async function requestPayout(amount: number, payoutMethod: string, payoutDestination: string): Promise<{ ok: boolean; error?: string }> {
  const r = await securePost<{ ok: true } | { error: string }>('/api/used-goods-seller/payout-request', {
    amount, payout_method: payoutMethod, payout_destination: payoutDestination,
  });
  if (!r) return { ok: false, error: 'network_error' };
  if ('error' in r) return { ok: false, error: r.error };
  return { ok: true };
}

// وصّلها — Traditional stores: Freelancer Merchant client helpers.
// Every call here is identity-bearing, so every function requires a valid
// access token and goes straight to /api/freelancer/* — freelancer_* RPCs
// have EXECUTE revoked from anon/authenticated (security-327), same
// pattern as usedMarketSellerApi.ts.
import { getValidAccessToken } from './clientSession';

const SB_URL = 'https://vtikgyiopkjnrwlqnmfx.supabase.co';
const SB_KEY = 'sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4';
const SB_H = { apikey: SB_KEY, Authorization: `Bearer ${SB_KEY}`, 'Content-Type': 'application/json' };

async function sbSelect<T>(path: string): Promise<T | null> {
  try {
    const res = await fetch(`${SB_URL}/rest/v1/${path}`, { headers: SB_H });
    if (!res.ok) return null;
    const text = await res.text();
    return text ? JSON.parse(text) : (null as any);
  } catch { return null; }
}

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
      try {
        const parsed = await res.json();
        if (parsed && typeof parsed === 'object' && 'error' in parsed) return parsed as T;
      } catch { /* non-JSON error body */ }
      return null;
    }
    return await res.json();
  } catch {
    return null;
  }
}

export interface FreelancerProfile {
  id: string;
  phone: string;
  display_name: string;
  category_id: string | null;
  bio: string | null;
  city: string | null;
  area: string | null;
  avatar_url: string | null;
  contact_phone: string | null;
  status: 'pending' | 'active' | 'suspended' | 'rejected';
  verification_status: 'unverified' | 'pending' | 'verified' | 'rejected';
  rating: number;
  reviews: number;
}

export interface FreelancerListing {
  id: string;
  freelancer_phone: string;
  category_id: string | null;
  title: string;
  description: string | null;
  price: number | null;
  availability_note: string | null;
  images: string[];
  status: 'active' | 'inactive';
}

export interface FreelancerInquiry {
  id: string;
  freelancer_phone: string;
  customer_phone: string;
  listing_id: string | null;
  message: string;
  reply: string | null;
  status: 'open' | 'answered' | 'closed';
}

export interface FreelancerOrder {
  id: string;
  freelancer_phone: string;
  customer_phone: string;
  listing_id: string | null;
  price: number | null;
  note: string | null;
  status: 'pending' | 'accepted' | 'completed' | 'cancelled';
}

export async function registerFreelancer(input: {
  displayName: string; categoryId: string; bio?: string; city?: string; area?: string;
  lat?: number; lng?: number; contactPhone?: string;
}): Promise<{ ok: boolean; error?: string; freelancer?: FreelancerProfile }> {
  const r = await securePost<{ ok?: boolean; error?: string; freelancer?: FreelancerProfile }>('/api/freelancer/register', {
    display_name: input.displayName, category_id: input.categoryId, bio: input.bio, city: input.city,
    area: input.area, lat: input.lat, lng: input.lng, contact_phone: input.contactPhone,
  });
  if (!r) return { ok: false, error: 'network_error' };
  return r.ok ? { ok: true, freelancer: r.freelancer } : { ok: false, error: r.error || 'register_failed' };
}

export async function myFreelancerProfile(): Promise<FreelancerProfile | null> {
  const r = await securePost<{ freelancer: FreelancerProfile | null }>('/api/freelancer/profile', {});
  return r?.freelancer ?? null;
}

export async function submitFreelancerVerification(documentType: string, documentUrl: string): Promise<{ ok: boolean; error?: string }> {
  const r = await securePost<{ ok?: boolean; error?: string }>('/api/freelancer/submit-verification', { document_type: documentType, document_url: documentUrl });
  if (!r) return { ok: false, error: 'network_error' };
  return r.ok ? { ok: true } : { ok: false, error: r.error || 'submit_failed' };
}

export async function createFreelancerListing(input: {
  categoryId: string; title: string; price?: number; description?: string; availabilityNote?: string; images?: string[];
}): Promise<{ ok: boolean; error?: string; listing?: FreelancerListing }> {
  const r = await securePost<{ ok?: boolean; error?: string; listing?: FreelancerListing }>('/api/freelancer/listing-create', {
    category_id: input.categoryId, title: input.title, price: input.price, description: input.description,
    availability_note: input.availabilityNote, images: input.images,
  });
  if (!r) return { ok: false, error: 'network_error' };
  return r.ok ? { ok: true, listing: r.listing } : { ok: false, error: r.error || 'create_failed' };
}

export async function updateFreelancerListing(input: {
  listingId: string; title?: string; price?: number; description?: string; availabilityNote?: string; status?: 'active' | 'inactive'; images?: string[];
}): Promise<boolean> {
  const r = await securePost<{ ok?: boolean }>('/api/freelancer/listing-update', {
    listing_id: input.listingId, title: input.title, price: input.price, description: input.description,
    availability_note: input.availabilityNote, status: input.status, images: input.images,
  });
  return !!r?.ok;
}

export async function myFreelancerListings(): Promise<FreelancerListing[]> {
  const r = await securePost<{ listings: FreelancerListing[] }>('/api/freelancer/listings-mine', {});
  return r?.listings ?? [];
}

export async function submitFreelancerInquiry(freelancerPhone: string, message: string, listingId?: string): Promise<boolean> {
  const r = await securePost<{ ok?: boolean }>('/api/freelancer/inquiry-submit', { freelancer_phone: freelancerPhone, message, listing_id: listingId });
  return !!r?.ok;
}

export async function replyFreelancerInquiry(inquiryId: string, reply: string): Promise<boolean> {
  const r = await securePost<{ ok?: boolean }>('/api/freelancer/inquiry-reply', { inquiry_id: inquiryId, reply });
  return !!r?.ok;
}

export async function myFreelancerInquiries(): Promise<FreelancerInquiry[]> {
  const r = await securePost<{ inquiries: FreelancerInquiry[] }>('/api/freelancer/inquiries-mine', {});
  return r?.inquiries ?? [];
}

export async function createFreelancerOrder(freelancerPhone: string, input: { listingId?: string; price?: number; note?: string } = {}): Promise<{ ok: boolean; error?: string }> {
  const r = await securePost<{ ok?: boolean; error?: string }>('/api/freelancer/order-create', {
    freelancer_phone: freelancerPhone, listing_id: input.listingId, price: input.price, note: input.note,
  });
  if (!r) return { ok: false, error: 'network_error' };
  return r.ok ? { ok: true } : { ok: false, error: r.error || 'order_failed' };
}

export async function setFreelancerOrderStatus(orderId: string, status: 'accepted' | 'completed' | 'cancelled'): Promise<boolean> {
  const r = await securePost<{ ok?: boolean }>('/api/freelancer/order-status', { order_id: orderId, status });
  return !!r?.ok;
}

export async function myFreelancerOrders(): Promise<FreelancerOrder[]> {
  const r = await securePost<{ orders: FreelancerOrder[] }>('/api/freelancer/orders-mine', {});
  return r?.orders ?? [];
}

export async function myFreelancerCustomerOrders(): Promise<FreelancerOrder[]> {
  const r = await securePost<{ orders: FreelancerOrder[] }>('/api/freelancer/orders-customer', {});
  return r?.orders ?? [];
}

export async function toggleFollowFreelancer(freelancerPhone: string): Promise<boolean | null> {
  const r = await securePost<{ ok?: boolean; following?: boolean }>('/api/freelancer/toggle-follow', { freelancer_phone: freelancerPhone });
  if (!r?.ok) return null;
  return !!r.following;
}

// ───────────────────────── public discovery (direct PostgREST reads — RLS already limits to active/public rows) ─────────────────────────

export interface FreelancerCategory { id: string; name_ar: string; name_en: string | null; icon: string | null; }

export async function listFreelancerCategories(): Promise<FreelancerCategory[]> {
  const rows = await sbSelect<FreelancerCategory[]>('freelancer_categories?is_active=eq.true&order=sort_order.asc&select=id,name_ar,name_en,icon');
  return rows ?? [];
}

export async function listActiveFreelancers(categoryId?: string): Promise<FreelancerProfile[]> {
  const filter = categoryId ? `&category_id=eq.${encodeURIComponent(categoryId)}` : '';
  const rows = await sbSelect<FreelancerProfile[]>(`freelancer_merchants?status=eq.active${filter}&order=rating.desc&select=*`);
  return rows ?? [];
}

export async function getPublicFreelancerProfile(phone: string): Promise<FreelancerProfile | null> {
  const rows = await sbSelect<FreelancerProfile[]>(`freelancer_merchants?status=eq.active&phone=eq.${encodeURIComponent(phone)}&select=*`);
  return rows?.[0] ?? null;
}

export async function listFreelancerPublicListings(phone: string): Promise<FreelancerListing[]> {
  const rows = await sbSelect<FreelancerListing[]>(`freelancer_listings?status=eq.active&freelancer_phone=eq.${encodeURIComponent(phone)}&order=created_at.desc&select=*`);
  return rows ?? [];
}

export async function freelancerFollowerCount(phone: string): Promise<number> {
  try {
    const res = await fetch(`${SB_URL}/rest/v1/freelancer_followers?freelancer_phone=eq.${encodeURIComponent(phone)}&select=follower_phone`, {
      headers: { ...SB_H, Prefer: 'count=exact' },
    });
    const range = res.headers.get('content-range');
    return range ? Number(range.split('/')[1] || 0) : 0;
  } catch { return 0; }
}

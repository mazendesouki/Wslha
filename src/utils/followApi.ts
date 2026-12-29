// وصّلها — نظام المتابعة الموحّد (security-328): متاجر تقليدية + تجار
// فريلانس + بائعي سوق المستعمل، وتفضيلات إشعارات العروض/الترويج.
// كل الدوال هنا identity-bearing فبتعدي من /api/* بتوكن متحقق منه، ما
// عدا عدّادات المتابعين اللي مجرد إحصائية عامة فبتتقرأ مباشرة من PostgREST.
import { getValidAccessToken } from './clientSession';

const SB_URL = 'https://vtikgyiopkjnrwlqnmfx.supabase.co';
const SB_KEY = 'sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4';
const SB_H = { apikey: SB_KEY, Authorization: `Bearer ${SB_KEY}`, 'Content-Type': 'application/json' };

async function sbRpcPublic<T>(fn: string, args: Record<string, unknown>): Promise<T | null> {
  try {
    const res = await fetch(`${SB_URL}/rest/v1/rpc/${fn}`, { method: 'POST', headers: SB_H, body: JSON.stringify(args) });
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

async function secureGet<T>(apiPath: string): Promise<T | null> {
  const token = await getValidAccessToken();
  if (!token) return null;
  try {
    const res = await fetch(apiPath, { headers: { Authorization: `Bearer ${token}` } });
    if (!res.ok) return null;
    return await res.json();
  } catch {
    return null;
  }
}

export interface FollowedEntity {
  kind: 'store' | 'freelancer' | 'marketplace_individual' | 'marketplace_business';
  entity_id: string;
  name: string;
  avatar_url: string | null;
  followed_at: string;
}

// ── متابعة المتاجر التقليدية ──
export async function toggleFollowStore(storeId: string): Promise<boolean | null> {
  const r = await securePost<{ ok: boolean; following: boolean }>('/api/stores/toggle-follow', { store_id: storeId });
  return r?.ok ? r.following : null;
}

export async function amIFollowingStore(storeId: string): Promise<boolean | null> {
  const r = await securePost<{ ok: boolean; following: boolean }>('/api/stores/am-i-following', { store_id: storeId });
  return r?.ok ? r.following : null;
}

export async function storeFollowerCount(storeId: string): Promise<number> {
  const n = await sbRpcPublic<number>('store_follower_count', { p_store_id: storeId });
  return typeof n === 'number' ? n : 0;
}

// ── متابعة تجار الفريلانس ──
export async function amIFollowingFreelancer(freelancerPhone: string): Promise<boolean | null> {
  const r = await securePost<{ ok: boolean; following: boolean }>('/api/freelancer/am-i-following', { freelancer_phone: freelancerPhone });
  return r?.ok ? r.following : null;
}

// ── متابعة بائعي سوق المستعمل ──
export async function marketplaceFollowerCount(sellerPhone: string): Promise<number> {
  const n = await sbRpcPublic<number>('marketplace_follower_count', { p_seller_phone: sellerPhone });
  return typeof n === 'number' ? n : 0;
}

// ── القائمة الموحّدة: كل اللي بتابعهم عبر الأنظمة الأربعة ──
export async function myFollowedEntities(): Promise<FollowedEntity[]> {
  const r = await secureGet<{ ok: boolean; entities: FollowedEntity[] }>('/api/follow/my-following');
  return r?.ok ? r.entities : [];
}

// ── تفضيلات إشعارات العروض/الترويج (موافقة صريحة مطلوبة) ──
export async function getPromoNotificationPreference(): Promise<boolean | null> {
  const r = await secureGet<{ ok: boolean; promo_opt_in: boolean }>('/api/notifications/get-preference');
  return r?.ok ? r.promo_opt_in : null;
}

export async function setPromoNotificationPreference(optIn: boolean): Promise<boolean | null> {
  const r = await securePost<{ ok: boolean; promo_opt_in: boolean }>('/api/notifications/set-preference', { promo_opt_in: optIn });
  return r?.ok ? r.promo_opt_in : null;
}

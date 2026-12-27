// وصّلها — مركز طلبات العميل الموحّد (Phase 4): جلب الطلبات الحقيقية
// من السيرفر (متاجر + سوق المستعمل + فريلانس) لصفحة /orders بدل ما كانت
// بتعرض بس اللي في localStorage.
import { getValidAccessToken } from './clientSession';

export interface UnifiedOrder {
  kind: 'store' | 'marketplace' | 'freelancer';
  id: string;
  title: string;
  subtitle: string;
  total: number | null;
  statusLabel: string;
  statusKind: 'active' | 'delivered' | 'cancelled';
  createdAt: string;
  trackUrl: string | null;
}

export async function fetchUnifiedOrders(): Promise<UnifiedOrder[]> {
  const token = await getValidAccessToken();
  if (!token) return [];
  try {
    const res = await fetch('/api/orders/unified', { headers: { Authorization: `Bearer ${token}` } });
    if (!res.ok) return [];
    const data = await res.json();
    return Array.isArray(data.orders) ? data.orders : [];
  } catch {
    return [];
  }
}

// وصّلها — POST /api/merchant/upload-store-cover
// New bucket (security-297, "merchant visual control center" — stores
// 2027 spec section 7), locked down from the start: `store-covers` has
// public read but no insert policy at all, so this route — gated by
// merchant ownership of the store (merchant_verify_store_ownership) —
// is the only way to add an image to it.
import type { APIRoute } from 'astro';
import { uploadMerchantImage } from '../../../lib/merchantUpload';

export const prerender = false;

export const POST: APIRoute = async ({ request }) => uploadMerchantImage(request, 'store-covers');

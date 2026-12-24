// وصّلها — POST /api/merchant/upload-product-image
// The `product-images` storage bucket used to have an "anon upload"
// INSERT policy — ANYONE could POST an arbitrary file straight to
// /storage/v1/object/product-images/* with no auth at all
// (security-297, same bug shape as security-175's `promotions` fix,
// just never applied here). That policy is now removed; this route is
// the only way to add an image to the bucket, gated by merchant
// ownership of the store (merchant_verify_store_ownership) before ever
// touching the service-role key.
import type { APIRoute } from 'astro';
import { uploadMerchantImage } from '../../../lib/merchantUpload';

export const prerender = false;

export const POST: APIRoute = async ({ request }) => uploadMerchantImage(request, 'product-images');

// وصّلها — shared helper for the stores/products image CDN transform
// (WSLHA 2027 spec §10, "Technical architecture"). This Supabase project
// has Storage image transformation enabled: a public object URL served
// from /storage/v1/object/public/... can be re-requested from
// /storage/v1/render/image/public/... with width/height/quality query
// params and comes back resized and re-compressed. Store covers and
// product photos are raw merchant uploads (often multi-MB phone camera
// shots) that only ever render inside small, fixed-size boxes, so there's
// no reason to ship the original bytes to every visitor.
//
// Only rewrites URLs that actually point at this project's public storage
// — anything else (a demo store's placeholder, an empty string, a URL
// that's already been transformed) passes through unchanged.
const SB_OBJECT_PREFIX = '/storage/v1/object/public/';
const SB_RENDER_PREFIX = '/storage/v1/render/image/public/';

export function transformedImageUrl(
  url: string | null | undefined,
  width: number,
  height: number,
  quality = 70,
): string {
  if (!url || !url.includes(SB_OBJECT_PREFIX)) return url || '';
  const rewritten = url.replace(SB_OBJECT_PREFIX, SB_RENDER_PREFIX);
  const sep = rewritten.includes('?') ? '&' : '?';
  return `${rewritten}${sep}width=${width}&height=${height}&resize=cover&quality=${quality}`;
}

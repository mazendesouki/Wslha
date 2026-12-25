-- Two small read RPCs the customer website needs for Phase 5: whether
-- the signed-in customer has already favorited a product / is already
-- following a seller, so the UI can show the right toggle state.
-- marketplace_favorites/followers have no public-read RLS policy
-- (sensitive-ish personal data), so this is the RPC-gated read path —
-- same convention as everything else in this schema.
create or replace function public.marketplace_my_favorite_ids(p_customer_phone text)
returns setof uuid
language sql security definer set search_path to 'public','extensions' as $$
  select product_id from public.marketplace_favorites where customer_phone = p_customer_phone;
$$;

create or replace function public.marketplace_my_following_phones(p_customer_phone text)
returns setof text
language sql security definer set search_path to 'public','extensions' as $$
  select seller_phone from public.marketplace_followers where customer_phone = p_customer_phone;
$$;

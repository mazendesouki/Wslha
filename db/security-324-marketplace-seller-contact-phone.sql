-- A seller account is keyed by the same phone number used to log in
-- (marketplace_sellers.seller_phone === the account's own login phone,
-- same convention as stores.owner_phone — see security-305's header
-- comment), and that phone was never shown to customers anywhere (web
-- or Flutter) — [phone].astro/used_goods_seller_screen.dart only use it
-- internally as a routing key. Adds an optional, separate public
-- contact number a seller can give out (e.g. a shop line), independent
-- of their login phone, which marketplace_register_seller's upsert
-- already lets them edit later via the profile-settings page.
alter table public.marketplace_sellers add column if not exists contact_phone text;

-- Adding a trailing parameter changes the function's signature (Postgres
-- identifies overloads by parameter types, not names/defaults) — drop the
-- old 10-arg version first so PostgREST doesn't end up with two
-- candidate overloads for rpc/marketplace_register_seller.
drop function if exists public.marketplace_register_seller(text, text, text, text, text, text, text, double precision, double precision, text);

create or replace function public.marketplace_register_seller(
  p_seller_phone text, p_seller_type text, p_display_name text,
  p_bio text default null, p_avatar_url text default null,
  p_city text default null, p_area text default null,
  p_lat double precision default null, p_lng double precision default null,
  p_linked_store_id text default null, p_contact_phone text default null
) returns public.marketplace_sellers
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_row public.marketplace_sellers;
begin
  if not public.is_service_active('marketplace_products') then
    raise exception 'service_unavailable: marketplace_products';
  end if;
  if p_seller_type not in ('individual','commercial') then raise exception 'invalid_seller_type'; end if;
  insert into public.marketplace_sellers (seller_phone, seller_type, display_name, bio, avatar_url, city, area, lat, lng, linked_store_id, contact_phone)
  values (p_seller_phone, p_seller_type, p_display_name, p_bio, p_avatar_url, p_city, p_area, p_lat, p_lng, p_linked_store_id, p_contact_phone)
  on conflict (seller_phone) do update set
    display_name = excluded.display_name, bio = excluded.bio, avatar_url = excluded.avatar_url,
    city = excluded.city, area = excluded.area, lat = excluded.lat, lng = excluded.lng,
    contact_phone = excluded.contact_phone, updated_at = now()
  returning * into v_row;
  return v_row;
end;
$$;

revoke execute on function public.marketplace_register_seller(text, text, text, text, text, text, text, double precision, double precision, text, text) from anon, authenticated, public;

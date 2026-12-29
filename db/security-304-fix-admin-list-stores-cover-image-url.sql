-- Fix admin_list_stores() crashing since security-297 added stores.cover_
-- image_url: s.* now expands to 22 columns but the function's declared
-- RETURNS TABLE only accounted for the pre-297 21, so Postgres raises
-- "structure of query does not match function result type" on every call
-- — the admin "المتاجر" page has been unable to load the stores list
-- since 297 shipped (it falls back to clearAdminPass() + a password-error
-- toast, which is misleading: the password was never the problem).
drop function if exists public.admin_list_stores(text, text);

create function public.admin_list_stores(p_admin_phone text, p_admin_password text)
returns table(
  id text, name text, category text, category_id text, emoji text, area text,
  phone text, address text, owner_phone text, rating numeric, reviews integer,
  delivery_time text, delivery_fee numeric, min_order numeric, tagline text,
  is_open boolean, is_active boolean, created_at timestamptz, lat double precision,
  lng double precision, wallet_numbers jsonb, cover_image_url text,
  product_count bigint, featured_product_count bigint, collection_count bigint
)
language plpgsql security definer set search_path to 'public', 'extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query
    select
      s.*,
      coalesce(pc.cnt, 0) as product_count,
      coalesce(pc.featured_cnt, 0) as featured_product_count,
      coalesce(cc.cnt, 0) as collection_count
    from public.stores s
    left join lateral (
      select count(*) as cnt, count(*) filter (where p.is_featured) as featured_cnt
        from public.products p where p.store_id = s.id
    ) pc on true
    left join lateral (
      select count(*) as cnt from public.store_collections c where c.store_id = s.id
    ) cc on true
    order by s.created_at desc
    limit 200;
end;
$$;

grant execute on function public.admin_list_stores(text, text) to anon, authenticated;

-- Admin-side registry+stats for merchant stores (requested after the
-- 2027 stores redesign shipped on web/Flutter) -- mirrors the stats-
-- tiles-plus-enriched-table pattern already established for the vehicle
-- registry (security-280/283), which the stores section never had: it
-- was a plain searchable table with no stats and no visibility into
-- whether a merchant has actually used the security-292 merchandising
-- tools (featured products, collections).
--
-- admin_list_stores's return type changes (3 new aggregate columns), so
-- the old signature is explicitly dropped first per this project's
-- established convention.
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Verified inside a rolled-back transaction: product_count/
-- featured_product_count/collection_count correctly reflect a store's
-- real products/collections (including 0 for a store with none, via
-- the left join lateral + coalesce); admin_stores_registry_stats'
-- merchandising_active_stores count correctly unions featured-product
-- stores and collection stores without double-counting a store that
-- has both.

drop function if exists public.admin_list_stores(text, text);

create or replace function public.admin_list_stores(
  p_admin_phone text,
  p_admin_password text
) returns table (
  id text, name text, category text, category_id text, emoji text, area text, phone text, address text,
  owner_phone text, rating numeric, reviews int, delivery_time text, delivery_fee numeric, min_order numeric,
  tagline text, is_open boolean, is_active boolean, created_at timestamptz, lat double precision, lng double precision,
  wallet_numbers jsonb,
  product_count bigint,
  featured_product_count bigint,
  collection_count bigint
)
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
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
$function$;

create or replace function public.admin_stores_registry_stats(
  p_admin_phone text,
  p_admin_password text
) returns jsonb
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_total int;
  v_active int;
  v_open int;
  v_featured_stores int;
  v_with_collections int;
  v_merchandising_active int;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return null; end if;

  select count(*) into v_total from public.stores;
  select count(*) into v_active from public.stores where is_active = true;
  select count(*) into v_open from public.stores where is_active = true and is_open = true;

  select count(distinct store_id) into v_featured_stores
    from public.products where is_featured = true;

  select count(distinct store_id) into v_with_collections
    from public.store_collections;

  select count(distinct store_id) into v_merchandising_active from (
    select store_id from public.products where is_featured = true
    union
    select store_id from public.store_collections
  ) t;

  return jsonb_build_object(
    'total', v_total,
    'active', v_active,
    'open_now', v_open,
    'featured_stores', v_featured_stores,
    'stores_with_collections', v_with_collections,
    'merchandising_active_stores', v_merchandising_active
  );
end;
$function$;

revoke all on function public.admin_list_stores(text, text) from public;
grant execute on function public.admin_list_stores(text, text) to anon, authenticated;
revoke all on function public.admin_stores_registry_stats(text, text) from public;
grant execute on function public.admin_stores_registry_stats(text, text) to anon, authenticated;

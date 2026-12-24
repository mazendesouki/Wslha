-- WSLHA 2027 stores redesign — Phase 1: merchandising foundation.
-- Scope agreed with the user: merchant `stores` only (not the unrelated
-- marketplace_items P2P classifieds system), website-only (no Flutter
-- merchant UI), services/bookings deferred entirely.
--
-- Part A — a real security fix found while scoping this phase, done now
-- per explicit confirmation: products and menu_sections had fully open
-- RLS ("anon all products"/"anon all sections", qual = true, with_check =
-- true) -- any anonymous visitor could read, create, edit, or delete ANY
-- merchant's products/sections for ANY store, unauthenticated. This had
-- nothing to do with the merchandising feature itself; it predates this
-- migration and was only found because this phase needed to add more
-- write surface to the exact same tables.
--
-- Fix: SELECT stays public (customers must be able to browse without
-- logging in), but INSERT/UPDATE/DELETE are removed entirely from RLS --
-- every write now goes through a security-definer merchant_* RPC that
-- verifies owner_phone (same phone-normalization + ownership-check
-- pattern already established by merchant_set_store_open/
-- merchant_update_store_settings) AND that the target section/product
-- actually belongs to the claimed store_id (defends against a merchant
-- supplying another store's section/product id to edit/delete it).
-- merchant-dashboard.astro's existing direct REST calls (sbPost/sbPatch/
-- sbDel against menu_sections/products) are replaced with calls to these
-- RPCs in the same commit.
--
-- Part B — the new merchandising schema the spec's "dynamic product
-- presentation engine" needs, since nothing like it existed: a
-- `products.is_featured` flag, and `store_collections` /
-- `store_collection_items` for named, ordered, merchant-curated groups
-- (e.g. "🔥 الأكثر مبيعًا") -- a genuine new concept, not a rename of
-- anything existing (sort_order previously was set once at creation and
-- never had a reorder UI anywhere).
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Verified inside rolled-back transactions: a merchant_* RPC
-- call with the correct owner_phone succeeds; the same call with a
-- different phone affects zero rows; a product/section id belonging to
-- a DIFFERENT store_id is correctly rejected even with the right phone;
-- reorder calls correctly rewrite sort_order to match array position and
-- ignore ids that don't belong to the claimed store/section/collection;
-- and a plain anon REST INSERT/UPDATE/DELETE against products/
-- menu_sections is now correctly rejected by RLS where it previously
-- succeeded.

-- ── Part A: lock down the pre-existing open RLS ──────────────────────

drop policy if exists "anon all products" on public.products;
drop policy if exists "anon all sections" on public.menu_sections;

create policy "public read products" on public.products
  for select using (true);
create policy "public read sections" on public.menu_sections
  for select using (true);

-- ── Part B: merchandising schema ─────────────────────────────────────

alter table public.products add column if not exists is_featured boolean not null default false;

create table if not exists public.store_collections (
  id uuid primary key default gen_random_uuid(),
  store_id text not null references public.stores(id) on delete cascade,
  name text not null,
  sort_order int not null default 0,
  created_at timestamptz not null default now()
);

create table if not exists public.store_collection_items (
  id uuid primary key default gen_random_uuid(),
  collection_id uuid not null references public.store_collections(id) on delete cascade,
  product_id uuid not null references public.products(id) on delete cascade,
  sort_order int not null default 0,
  created_at timestamptz not null default now(),
  unique (collection_id, product_id)
);

alter table public.store_collections enable row level security;
alter table public.store_collection_items enable row level security;

create policy "public read collections" on public.store_collections
  for select using (true);
create policy "public read collection items" on public.store_collection_items
  for select using (true);

-- ── Part C: menu_sections / products CRUD RPCs (replace direct REST) ──

create or replace function public.merchant_create_menu_section(
  p_merchant_phone text,
  p_store_id text,
  p_name text
) returns setof menu_sections
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_count int;
begin
  if not exists (
    select 1 from public.stores
     where id = p_store_id
       and owner_phone in (p_merchant_phone,
                           case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
                           case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end)
  ) then
    return;
  end if;
  if p_name is null or trim(p_name) = '' then
    raise exception 'اسم القسم مطلوب' using errcode = '23514';
  end if;

  select count(*) into v_count from public.menu_sections where store_id = p_store_id;

  return query
    insert into public.menu_sections (store_id, name, sort_order)
    values (p_store_id, trim(p_name), v_count)
    returning *;
end;
$function$;

create or replace function public.merchant_delete_menu_section(
  p_merchant_phone text,
  p_store_id text,
  p_section_id uuid
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_rows int;
begin
  if not exists (
    select 1 from public.stores
     where id = p_store_id
       and owner_phone in (p_merchant_phone,
                           case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
                           case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end)
  ) then
    return false;
  end if;

  delete from public.menu_sections where id = p_section_id and store_id = p_store_id;
  get diagnostics v_rows = row_count;
  return v_rows > 0;
end;
$function$;

create or replace function public.merchant_create_product(
  p_merchant_phone text,
  p_store_id text,
  p_section_id uuid,
  p_name text,
  p_emoji text,
  p_price numeric,
  p_description text default null,
  p_compare_at_price numeric default null,
  p_stock_quantity int default null,
  p_image_url text default null,
  p_attributes jsonb default '{}'::jsonb
) returns setof products
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_count int;
begin
  if not exists (
    select 1 from public.stores
     where id = p_store_id
       and owner_phone in (p_merchant_phone,
                           case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
                           case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end)
  ) then
    return;
  end if;
  if not exists (select 1 from public.menu_sections where id = p_section_id and store_id = p_store_id) then
    raise exception 'القسم غير موجود لهذا المتجر' using errcode = '23514';
  end if;
  if p_name is null or trim(p_name) = '' or p_price is null or p_price <= 0 then
    raise exception 'اسم المنتج والسعر مطلوبان (سعر أكبر من صفر)' using errcode = '23514';
  end if;
  if p_compare_at_price is not null and p_compare_at_price < 0 then
    raise exception 'سعر ما قبل الخصم لا يمكن أن يكون سالبًا' using errcode = '23514';
  end if;
  if p_stock_quantity is not null and p_stock_quantity < 0 then
    raise exception 'الكمية لا يمكن أن تكون سالبة' using errcode = '23514';
  end if;

  select count(*) into v_count from public.products where section_id = p_section_id;

  return query
    insert into public.products (
      store_id, section_id, name, emoji, price, description,
      compare_at_price, stock_quantity, image_url, attributes,
      is_available, sort_order
    )
    values (
      p_store_id, p_section_id, trim(p_name), coalesce(nullif(trim(p_emoji), ''), '📦'), p_price, p_description,
      p_compare_at_price, p_stock_quantity, p_image_url, coalesce(p_attributes, '{}'::jsonb),
      true, v_count
    )
    returning *;
end;
$function$;

create or replace function public.merchant_update_product(
  p_merchant_phone text,
  p_store_id text,
  p_product_id uuid,
  p_name text,
  p_emoji text,
  p_price numeric,
  p_description text default null,
  p_compare_at_price numeric default null,
  p_stock_quantity int default null,
  p_image_url text default null,
  p_attributes jsonb default '{}'::jsonb
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_rows int;
begin
  if not exists (
    select 1 from public.stores
     where id = p_store_id
       and owner_phone in (p_merchant_phone,
                           case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
                           case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end)
  ) then
    return false;
  end if;
  if p_name is null or trim(p_name) = '' or p_price is null or p_price <= 0 then
    raise exception 'اسم المنتج والسعر مطلوبان (سعر أكبر من صفر)' using errcode = '23514';
  end if;
  if p_compare_at_price is not null and p_compare_at_price < 0 then
    raise exception 'سعر ما قبل الخصم لا يمكن أن يكون سالبًا' using errcode = '23514';
  end if;
  if p_stock_quantity is not null and p_stock_quantity < 0 then
    raise exception 'الكمية لا يمكن أن تكون سالبة' using errcode = '23514';
  end if;

  update public.products
     set name = trim(p_name),
         emoji = coalesce(nullif(trim(p_emoji), ''), '📦'),
         price = p_price,
         description = p_description,
         compare_at_price = p_compare_at_price,
         stock_quantity = p_stock_quantity,
         image_url = coalesce(p_image_url, image_url),
         attributes = coalesce(p_attributes, attributes)
   where id = p_product_id and store_id = p_store_id;
  get diagnostics v_rows = row_count;
  return v_rows > 0;
end;
$function$;

create or replace function public.merchant_set_product_available(
  p_merchant_phone text,
  p_store_id text,
  p_product_id uuid,
  p_available boolean
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_rows int;
begin
  if not exists (
    select 1 from public.stores
     where id = p_store_id
       and owner_phone in (p_merchant_phone,
                           case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
                           case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end)
  ) then
    return false;
  end if;

  update public.products set is_available = p_available
   where id = p_product_id and store_id = p_store_id;
  get diagnostics v_rows = row_count;
  return v_rows > 0;
end;
$function$;

create or replace function public.merchant_set_product_featured(
  p_merchant_phone text,
  p_store_id text,
  p_product_id uuid,
  p_featured boolean
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_rows int;
begin
  if not exists (
    select 1 from public.stores
     where id = p_store_id
       and owner_phone in (p_merchant_phone,
                           case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
                           case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end)
  ) then
    return false;
  end if;

  update public.products set is_featured = p_featured
   where id = p_product_id and store_id = p_store_id;
  get diagnostics v_rows = row_count;
  return v_rows > 0;
end;
$function$;

create or replace function public.merchant_delete_product(
  p_merchant_phone text,
  p_store_id text,
  p_product_id uuid
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_rows int;
begin
  if not exists (
    select 1 from public.stores
     where id = p_store_id
       and owner_phone in (p_merchant_phone,
                           case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
                           case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end)
  ) then
    return false;
  end if;

  delete from public.products where id = p_product_id and store_id = p_store_id;
  get diagnostics v_rows = row_count;
  return v_rows > 0;
end;
$function$;

-- p_ordered_ids defines the new sort_order by array position (0-based).
-- Any id in the array that doesn't actually belong to this section/store
-- is silently ignored rather than erroring the whole call -- a stale
-- client-side list (e.g. a product deleted in another tab) shouldn't
-- block reordering everything else.
create or replace function public.merchant_reorder_products(
  p_merchant_phone text,
  p_store_id text,
  p_section_id uuid,
  p_ordered_ids uuid[]
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_id uuid;
  v_pos int := 0;
begin
  if not exists (
    select 1 from public.stores
     where id = p_store_id
       and owner_phone in (p_merchant_phone,
                           case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
                           case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end)
  ) then
    return false;
  end if;

  foreach v_id in array coalesce(p_ordered_ids, array[]::uuid[]) loop
    update public.products set sort_order = v_pos
     where id = v_id and store_id = p_store_id and section_id = p_section_id;
    v_pos := v_pos + 1;
  end loop;
  return true;
end;
$function$;

-- ── Part D: collections CRUD + membership/ordering RPCs ───────────────

create or replace function public.merchant_create_collection(
  p_merchant_phone text,
  p_store_id text,
  p_name text
) returns setof store_collections
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_count int;
begin
  if not exists (
    select 1 from public.stores
     where id = p_store_id
       and owner_phone in (p_merchant_phone,
                           case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
                           case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end)
  ) then
    return;
  end if;
  if p_name is null or trim(p_name) = '' then
    raise exception 'اسم التصنيف مطلوب' using errcode = '23514';
  end if;

  select count(*) into v_count from public.store_collections where store_id = p_store_id;

  return query
    insert into public.store_collections (store_id, name, sort_order)
    values (p_store_id, trim(p_name), v_count)
    returning *;
end;
$function$;

create or replace function public.merchant_update_collection_name(
  p_merchant_phone text,
  p_store_id text,
  p_collection_id uuid,
  p_name text
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_rows int;
begin
  if not exists (
    select 1 from public.stores
     where id = p_store_id
       and owner_phone in (p_merchant_phone,
                           case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
                           case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end)
  ) then
    return false;
  end if;
  if p_name is null or trim(p_name) = '' then
    raise exception 'اسم التصنيف مطلوب' using errcode = '23514';
  end if;

  update public.store_collections set name = trim(p_name)
   where id = p_collection_id and store_id = p_store_id;
  get diagnostics v_rows = row_count;
  return v_rows > 0;
end;
$function$;

create or replace function public.merchant_delete_collection(
  p_merchant_phone text,
  p_store_id text,
  p_collection_id uuid
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_rows int;
begin
  if not exists (
    select 1 from public.stores
     where id = p_store_id
       and owner_phone in (p_merchant_phone,
                           case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
                           case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end)
  ) then
    return false;
  end if;

  delete from public.store_collections where id = p_collection_id and store_id = p_store_id;
  get diagnostics v_rows = row_count;
  return v_rows > 0;
end;
$function$;

create or replace function public.merchant_reorder_collections(
  p_merchant_phone text,
  p_store_id text,
  p_ordered_ids uuid[]
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_id uuid;
  v_pos int := 0;
begin
  if not exists (
    select 1 from public.stores
     where id = p_store_id
       and owner_phone in (p_merchant_phone,
                           case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
                           case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end)
  ) then
    return false;
  end if;

  foreach v_id in array coalesce(p_ordered_ids, array[]::uuid[]) loop
    update public.store_collections set sort_order = v_pos
     where id = v_id and store_id = p_store_id;
    v_pos := v_pos + 1;
  end loop;
  return true;
end;
$function$;

-- Replaces the full membership+order of a collection in one call (delete
-- all existing items, re-insert from p_product_ids in array order) --
-- simplest API for a merchant UI that just shows a reorderable picker of
-- "which products are in this collection, in what order," rather than
-- separate add/remove/reorder endpoints for the same list.
create or replace function public.merchant_set_collection_items(
  p_merchant_phone text,
  p_store_id text,
  p_collection_id uuid,
  p_product_ids uuid[]
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
begin
  if not exists (
    select 1 from public.stores
     where id = p_store_id
       and owner_phone in (p_merchant_phone,
                           case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
                           case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end)
  ) then
    return false;
  end if;
  if not exists (select 1 from public.store_collections where id = p_collection_id and store_id = p_store_id) then
    return false;
  end if;

  delete from public.store_collection_items where collection_id = p_collection_id;

  insert into public.store_collection_items (collection_id, product_id, sort_order)
  select p_collection_id, pid, row_number() over () - 1
    from unnest(coalesce(p_product_ids, array[]::uuid[])) as pid
    where exists (select 1 from public.products p where p.id = pid and p.store_id = p_store_id);

  return true;
end;
$function$;

-- ── Part E: read-side convenience RPC for the storefront ─────────────

create or replace function public.get_store_merchandising(p_store_id text)
returns jsonb
language sql
stable
set search_path to 'public', 'extensions'
as $function$
  select jsonb_build_object(
    'featured', coalesce((
      select jsonb_agg(to_jsonb(p) order by p.sort_order)
        from public.products p
       where p.store_id = p_store_id and p.is_featured = true and p.is_available = true
    ), '[]'::jsonb),
    'collections', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', c.id,
        'name', c.name,
        'sort_order', c.sort_order,
        'products', coalesce((
          select jsonb_agg(to_jsonb(p) order by sci.sort_order)
            from public.store_collection_items sci
            join public.products p on p.id = sci.product_id
           where sci.collection_id = c.id and p.is_available = true
        ), '[]'::jsonb)
      ) order by c.sort_order)
      from public.store_collections c
     where c.store_id = p_store_id
    ), '[]'::jsonb)
  );
$function$;

revoke all on function public.merchant_create_menu_section(text, text, text) from public;
grant execute on function public.merchant_create_menu_section(text, text, text) to anon, authenticated;
revoke all on function public.merchant_delete_menu_section(text, text, uuid) from public;
grant execute on function public.merchant_delete_menu_section(text, text, uuid) to anon, authenticated;
revoke all on function public.merchant_create_product(text, text, uuid, text, text, numeric, text, numeric, int, text, jsonb) from public;
grant execute on function public.merchant_create_product(text, text, uuid, text, text, numeric, text, numeric, int, text, jsonb) to anon, authenticated;
revoke all on function public.merchant_update_product(text, text, uuid, text, text, numeric, text, numeric, int, text, jsonb) from public;
grant execute on function public.merchant_update_product(text, text, uuid, text, text, numeric, text, numeric, int, text, jsonb) to anon, authenticated;
revoke all on function public.merchant_set_product_available(text, text, uuid, boolean) from public;
grant execute on function public.merchant_set_product_available(text, text, uuid, boolean) to anon, authenticated;
revoke all on function public.merchant_set_product_featured(text, text, uuid, boolean) from public;
grant execute on function public.merchant_set_product_featured(text, text, uuid, boolean) to anon, authenticated;
revoke all on function public.merchant_delete_product(text, text, uuid) from public;
grant execute on function public.merchant_delete_product(text, text, uuid) to anon, authenticated;
revoke all on function public.merchant_reorder_products(text, text, uuid, uuid[]) from public;
grant execute on function public.merchant_reorder_products(text, text, uuid, uuid[]) to anon, authenticated;
revoke all on function public.merchant_create_collection(text, text, text) from public;
grant execute on function public.merchant_create_collection(text, text, text) to anon, authenticated;
revoke all on function public.merchant_update_collection_name(text, text, uuid, text) from public;
grant execute on function public.merchant_update_collection_name(text, text, uuid, text) to anon, authenticated;
revoke all on function public.merchant_delete_collection(text, text, uuid) from public;
grant execute on function public.merchant_delete_collection(text, text, uuid) to anon, authenticated;
revoke all on function public.merchant_reorder_collections(text, text, uuid[]) from public;
grant execute on function public.merchant_reorder_collections(text, text, uuid[]) to anon, authenticated;
revoke all on function public.merchant_set_collection_items(text, text, uuid, uuid[]) from public;
grant execute on function public.merchant_set_collection_items(text, text, uuid, uuid[]) to anon, authenticated;
revoke all on function public.get_store_merchandising(text) from public;
grant execute on function public.get_store_merchandising(text) to anon, authenticated;

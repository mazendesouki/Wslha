-- Admin content moderation for merchant-uploaded images (stores 2027
-- spec section 9, "admin control center") -- a merchant can upload a
-- store cover photo (security-297) or a product photo, but until now
-- there was no moderation path at all: an admin could deactivate or
-- delete a whole store, but couldn't remove just one inappropriate
-- image while leaving the store/product otherwise intact. These three
-- RPCs follow the exact same admin-password-gated pattern every other
-- admin_* function in this project already uses (_check_admin,
-- admin_verify_password beforehand on the client).
--
-- Clearing the URL column, not deleting the uploaded file from storage:
-- consistent with how this moderation is actually meant to be used (an
-- admin acting on a report, wanting the image gone from the live page
-- immediately) and avoids needing storage-level admin credentials in
-- this RPC at all -- the orphaned file in the bucket is a cheap,
-- acceptable tradeoff (same bucket already held moderation-reachable
-- public URLs before this; nothing here makes that worse), not a new
-- concern this migration introduces.
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Verified inside a rolled-back transaction: admin_list_store_
-- products only returns rows for the requested store_id (checked
-- against a second, real store's products to confirm no cross-store
-- leak); admin_clear_store_cover_image/admin_clear_product_image both
-- correctly null the target column and return true, and return false
-- for a wrong store_id/product_id.

create or replace function public.admin_list_store_products(
  p_admin_phone text,
  p_admin_password text,
  p_store_id text
) returns table (
  id uuid, name text, emoji text, image_url text, is_available boolean
)
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query
    select p.id, p.name, p.emoji, p.image_url, p.is_available
    from public.products p
    where p.store_id = p_store_id
    order by p.sort_order;
end;
$function$;

create or replace function public.admin_clear_store_cover_image(
  p_admin_phone text,
  p_admin_password text,
  p_store_id text
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare v_rows int;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  update public.stores set cover_image_url = null where id = p_store_id;
  get diagnostics v_rows = row_count;
  return v_rows > 0;
end;
$function$;

create or replace function public.admin_clear_product_image(
  p_admin_phone text,
  p_admin_password text,
  p_product_id uuid
) returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare v_rows int;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  update public.products set image_url = null where id = p_product_id;
  get diagnostics v_rows = row_count;
  return v_rows > 0;
end;
$function$;

revoke all on function public.admin_list_store_products(text, text, text) from public;
grant execute on function public.admin_list_store_products(text, text, text) to anon, authenticated;
revoke all on function public.admin_clear_store_cover_image(text, text, text) from public;
grant execute on function public.admin_clear_store_cover_image(text, text, text) to anon, authenticated;
revoke all on function public.admin_clear_product_image(text, text, uuid) from public;
grant execute on function public.admin_clear_product_image(text, text, uuid) to anon, authenticated;

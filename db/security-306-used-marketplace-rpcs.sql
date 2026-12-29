-- RPC layer for the used-marketplace schema (security-305). Settings +
-- service control + seller/product/catalog RPCs + admin moderation.
-- Cart/checkout/fulfillment/settlement RPCs follow in security-307.

-- sold_out products must stay publicly visible (just unpurchasable) —
-- widen the publish-gate policy from security-305.
drop policy "public read approved products" on public.marketplace_products;
create policy "public read approved products" on public.marketplace_products for select to public
  using (status in ('approved','sold_out'));

insert into public.service_controls (service_key, label_ar, status)
values ('marketplace_products', '🛒 سوق المستعمل (منتجات)', 'on')
on conflict (service_key) do nothing;

insert into public.app_settings (key, value) values
  ('marketplace_commission_pct_individual', '8'),
  ('marketplace_commission_pct_commercial', '12'),
  ('marketplace_service_fee_flat', '0'),
  ('marketplace_delivery_fee_flat', '20')
on conflict (key) do nothing;

-- ───────────────────────── seller ─────────────────────────
create or replace function public.marketplace_register_seller(
  p_seller_phone text, p_seller_type text, p_display_name text,
  p_bio text default null, p_avatar_url text default null,
  p_city text default null, p_area text default null,
  p_lat double precision default null, p_lng double precision default null,
  p_linked_store_id text default null
) returns public.marketplace_sellers
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_row public.marketplace_sellers;
begin
  if not public.is_service_active('marketplace_products') then
    raise exception 'service_unavailable: marketplace_products';
  end if;
  if p_seller_type not in ('individual','commercial') then raise exception 'invalid_seller_type'; end if;
  insert into public.marketplace_sellers (seller_phone, seller_type, display_name, bio, avatar_url, city, area, lat, lng, linked_store_id)
  values (p_seller_phone, p_seller_type, p_display_name, p_bio, p_avatar_url, p_city, p_area, p_lat, p_lng, p_linked_store_id)
  on conflict (seller_phone) do update set
    display_name = excluded.display_name, bio = excluded.bio, avatar_url = excluded.avatar_url,
    city = excluded.city, area = excluded.area, lat = excluded.lat, lng = excluded.lng,
    updated_at = now()
  returning * into v_row;
  return v_row;
end;
$$;

create or replace function public.marketplace_my_seller_profile(p_seller_phone text)
returns public.marketplace_sellers
language sql security definer set search_path to 'public','extensions' as $$
  select * from public.marketplace_sellers where seller_phone = p_seller_phone;
$$;

create or replace function public.marketplace_submit_seller_verification(
  p_seller_phone text, p_document_type text, p_document_url text
) returns public.marketplace_seller_verifications
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_row public.marketplace_seller_verifications;
begin
  if not exists (select 1 from public.marketplace_sellers where seller_phone = p_seller_phone) then
    raise exception 'seller_not_registered';
  end if;
  insert into public.marketplace_seller_verifications (seller_phone, document_type, document_url)
  values (p_seller_phone, p_document_type, p_document_url)
  returning * into v_row;
  update public.marketplace_sellers set verification_status = 'pending', updated_at = now()
    where seller_phone = p_seller_phone;
  return v_row;
end;
$$;

create or replace function public.admin_marketplace_review_verification(
  p_admin_phone text, p_admin_password text, p_verification_id uuid,
  p_approve boolean, p_note text default null
) returns boolean
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_phone text;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  update public.marketplace_seller_verifications
    set status = case when p_approve then 'approved' else 'rejected' end,
        reviewed_by = p_admin_phone, review_note = p_note, reviewed_at = now()
    where id = p_verification_id
    returning seller_phone into v_phone;
  if v_phone is null then return false; end if;
  update public.marketplace_sellers set
    verification_status = case when p_approve then 'verified' else 'rejected' end,
    is_verified = p_approve,
    updated_at = now()
  where seller_phone = v_phone;
  return true;
end;
$$;

create or replace function public.admin_marketplace_set_seller_status(
  p_admin_phone text, p_admin_password text, p_seller_phone text, p_status text
) returns boolean
language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  if p_status not in ('active','suspended','banned') then raise exception 'invalid_status'; end if;
  update public.marketplace_sellers set status = p_status, updated_at = now() where seller_phone = p_seller_phone;
  return found;
end;
$$;

create or replace function public.admin_marketplace_list_sellers(p_admin_phone text, p_admin_password text)
returns setof public.marketplace_sellers
language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query select * from public.marketplace_sellers order by created_at desc limit 500;
end;
$$;

-- ───────────────────────── categories (admin-managed) ─────────────────────────
create or replace function public.admin_marketplace_upsert_category(
  p_admin_phone text, p_admin_password text, p_id text, p_name_ar text, p_name_en text,
  p_icon text default null, p_parent_id text default null, p_sort_order integer default 0, p_is_active boolean default true
) returns boolean
language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  insert into public.marketplace_categories (id, name_ar, name_en, icon, parent_id, sort_order, is_active)
  values (p_id, p_name_ar, p_name_en, p_icon, p_parent_id, p_sort_order, p_is_active)
  on conflict (id) do update set
    name_ar = excluded.name_ar, name_en = excluded.name_en, icon = excluded.icon,
    parent_id = excluded.parent_id, sort_order = excluded.sort_order, is_active = excluded.is_active;
  return true;
end;
$$;

-- ───────────────────────── products ─────────────────────────
create or replace function public.marketplace_create_product(
  p_seller_phone text, p_category_id text, p_title text, p_condition text, p_price numeric,
  p_description text default null, p_brand text default null, p_model text default null,
  p_compare_at_price numeric default null, p_quantity integer default 1,
  p_city text default null, p_area text default null, p_lat double precision default null, p_lng double precision default null,
  p_defects text default null, p_repair_history text default null, p_video_url text default null,
  p_delivery_methods jsonb default '["wslha"]'::jsonb,
  p_images jsonb default '[]'::jsonb, p_attributes jsonb default '[]'::jsonb,
  p_save_as_draft boolean default false
) returns public.marketplace_products
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_row public.marketplace_products; v_seller public.marketplace_sellers; v_img jsonb; v_attr jsonb; v_i integer := 0;
begin
  if not public.is_service_active('marketplace_products') then raise exception 'service_unavailable: marketplace_products'; end if;
  select * into v_seller from public.marketplace_sellers where seller_phone = p_seller_phone;
  if v_seller.seller_phone is null then raise exception 'seller_not_registered'; end if;
  if v_seller.status <> 'active' then raise exception 'seller_not_active'; end if;

  insert into public.marketplace_products (
    seller_phone, category_id, title, description, brand, model, condition, price, compare_at_price,
    quantity, city, area, lat, lng, defects, repair_history, video_url, delivery_methods, status
  ) values (
    p_seller_phone, p_category_id, p_title, p_description, p_brand, p_model, p_condition, p_price, p_compare_at_price,
    greatest(p_quantity, 0), p_city, p_area, p_lat, p_lng, p_defects, p_repair_history, p_video_url, p_delivery_methods,
    case when p_save_as_draft then 'draft' else 'submitted' end
  ) returning * into v_row;

  for v_img in select * from jsonb_array_elements(coalesce(p_images, '[]'::jsonb)) loop
    insert into public.marketplace_product_images (product_id, image_url, sort_order)
    values (v_row.id, v_img->>'url', v_i);
    v_i := v_i + 1;
  end loop;

  for v_attr in select * from jsonb_array_elements(coalesce(p_attributes, '[]'::jsonb)) loop
    insert into public.marketplace_product_attributes (product_id, attr_key, attr_value)
    values (v_row.id, v_attr->>'key', v_attr->>'value');
  end loop;

  return v_row;
end;
$$;

create or replace function public.marketplace_submit_product_for_review(p_seller_phone text, p_product_id uuid)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  update public.marketplace_products set status = 'submitted', updated_at = now()
    where id = p_product_id and seller_phone = p_seller_phone and status in ('draft','changes_requested','rejected');
  return found;
end;
$$;

-- Material-field edits on an already-approved product drop it back to
-- 'submitted' for reapproval ("material changes must trigger reapproval").
-- Non-material fields (quantity/images/attributes handled by their own
-- RPCs below) never do.
create or replace function public.marketplace_update_product(
  p_seller_phone text, p_product_id uuid,
  p_title text default null, p_description text default null, p_brand text default null, p_model text default null,
  p_condition text default null, p_price numeric default null, p_compare_at_price numeric default null,
  p_category_id text default null, p_defects text default null, p_repair_history text default null,
  p_video_url text default null, p_delivery_methods jsonb default null
) returns public.marketplace_products
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_old public.marketplace_products; v_row public.marketplace_products; v_material boolean := false;
begin
  select * into v_old from public.marketplace_products where id = p_product_id and seller_phone = p_seller_phone;
  if v_old.id is null then raise exception 'product_not_found'; end if;
  if v_old.status in ('archived','suspended') then raise exception 'product_not_editable'; end if;

  v_material :=
    (p_title is not null and p_title <> v_old.title) or
    (p_description is not null and p_description is distinct from v_old.description) or
    (p_brand is not null and p_brand is distinct from v_old.brand) or
    (p_model is not null and p_model is distinct from v_old.model) or
    (p_condition is not null and p_condition <> v_old.condition) or
    (p_price is not null and p_price <> v_old.price) or
    (p_category_id is not null and p_category_id is distinct from v_old.category_id) or
    (p_defects is not null and p_defects is distinct from v_old.defects);

  update public.marketplace_products set
    title = coalesce(p_title, title), description = coalesce(p_description, description),
    brand = coalesce(p_brand, brand), model = coalesce(p_model, model),
    condition = coalesce(p_condition, condition), price = coalesce(p_price, price),
    compare_at_price = coalesce(p_compare_at_price, compare_at_price),
    category_id = coalesce(p_category_id, category_id), defects = coalesce(p_defects, defects),
    repair_history = coalesce(p_repair_history, repair_history), video_url = coalesce(p_video_url, video_url),
    delivery_methods = coalesce(p_delivery_methods, delivery_methods),
    status = case when v_material and v_old.status = 'approved' then 'submitted' else status end,
    approved_at = case when v_material and v_old.status = 'approved' then null else approved_at end,
    approved_by = case when v_material and v_old.status = 'approved' then null else approved_by end,
    updated_at = now()
  where id = p_product_id
  returning * into v_row;
  return v_row;
end;
$$;

create or replace function public.marketplace_set_product_quantity(p_seller_phone text, p_product_id uuid, p_quantity integer)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  update public.marketplace_products set
    quantity = greatest(p_quantity, 0),
    status = case when p_quantity <= 0 and status = 'approved' then 'sold_out'
                  when p_quantity > 0 and status = 'sold_out' then 'approved'
                  else status end,
    updated_at = now()
  where id = p_product_id and seller_phone = p_seller_phone;
  return found;
end;
$$;

create or replace function public.marketplace_set_product_images(p_seller_phone text, p_product_id uuid, p_images jsonb)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_img jsonb; v_i integer := 0;
begin
  if not exists (select 1 from public.marketplace_products where id = p_product_id and seller_phone = p_seller_phone) then
    return false;
  end if;
  delete from public.marketplace_product_images where product_id = p_product_id;
  for v_img in select * from jsonb_array_elements(coalesce(p_images, '[]'::jsonb)) loop
    insert into public.marketplace_product_images (product_id, image_url, sort_order) values (p_product_id, v_img->>'url', v_i);
    v_i := v_i + 1;
  end loop;
  update public.marketplace_products set updated_at = now() where id = p_product_id;
  return true;
end;
$$;

create or replace function public.marketplace_archive_product(p_seller_phone text, p_product_id uuid)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  update public.marketplace_products set status = 'archived', updated_at = now()
    where id = p_product_id and seller_phone = p_seller_phone;
  return found;
end;
$$;

create or replace function public.marketplace_increment_product_views(p_product_id uuid)
returns boolean language sql security definer set search_path to 'public','extensions' as $$
  update public.marketplace_products set views = views + 1 where id = p_product_id and status in ('approved','sold_out')
  returning true;
$$;

-- ───────────────────────── admin product moderation ─────────────────────────
create or replace function public.admin_marketplace_list_pending_products(p_admin_phone text, p_admin_password text)
returns setof public.marketplace_products
language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query select * from public.marketplace_products where status in ('submitted','under_review')
    order by created_at asc limit 500;
end;
$$;

create or replace function public.admin_marketplace_approve_product(p_admin_phone text, p_admin_password text, p_product_id uuid)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  update public.marketplace_products set
    status = case when quantity > 0 then 'approved' else 'sold_out' end,
    approved_at = now(), approved_by = p_admin_phone, rejection_reason = null, admin_note = null, updated_at = now()
  where id = p_product_id and status in ('submitted','under_review');
  return found;
end;
$$;

create or replace function public.admin_marketplace_reject_product(p_admin_phone text, p_admin_password text, p_product_id uuid, p_reason text)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  if p_reason is null or length(trim(p_reason)) = 0 then raise exception 'rejection_reason_required'; end if;
  update public.marketplace_products set status = 'rejected', rejection_reason = p_reason, updated_at = now()
    where id = p_product_id and status in ('submitted','under_review');
  return found;
end;
$$;

create or replace function public.admin_marketplace_request_changes(p_admin_phone text, p_admin_password text, p_product_id uuid, p_note text)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  if p_note is null or length(trim(p_note)) = 0 then raise exception 'note_required'; end if;
  update public.marketplace_products set status = 'changes_requested', admin_note = p_note, updated_at = now()
    where id = p_product_id and status in ('submitted','under_review');
  return found;
end;
$$;

create or replace function public.admin_marketplace_suspend_product(p_admin_phone text, p_admin_password text, p_product_id uuid, p_reason text default null)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  update public.marketplace_products set status = 'suspended', admin_note = p_reason, updated_at = now()
    where id = p_product_id and status not in ('archived');
  return found;
end;
$$;

create or replace function public.admin_marketplace_archive_product(p_admin_phone text, p_admin_password text, p_product_id uuid)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  update public.marketplace_products set status = 'archived', updated_at = now() where id = p_product_id;
  return found;
end;
$$;

create or replace function public.admin_marketplace_list_products(p_admin_phone text, p_admin_password text, p_status text default null)
returns setof public.marketplace_products
language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query select * from public.marketplace_products
    where (p_status is null or status = p_status)
    order by created_at desc limit 500;
end;
$$;

-- ───────────────────────── favorites / follow / offers / questions / reports ─────────────────────────
create or replace function public.marketplace_toggle_favorite(p_customer_phone text, p_product_id uuid)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_existed boolean;
begin
  delete from public.marketplace_favorites where customer_phone = p_customer_phone and product_id = p_product_id
    returning true into v_existed;
  if v_existed then
    update public.marketplace_products set favorites_count = greatest(favorites_count - 1, 0) where id = p_product_id;
    return false;
  end if;
  insert into public.marketplace_favorites (customer_phone, product_id) values (p_customer_phone, p_product_id);
  update public.marketplace_products set favorites_count = favorites_count + 1 where id = p_product_id;
  return true;
end;
$$;

create or replace function public.marketplace_toggle_follow(p_customer_phone text, p_seller_phone text)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_existed boolean;
begin
  delete from public.marketplace_followers where customer_phone = p_customer_phone and seller_phone = p_seller_phone
    returning true into v_existed;
  if v_existed then return false; end if;
  insert into public.marketplace_followers (customer_phone, seller_phone) values (p_customer_phone, p_seller_phone);
  return true;
end;
$$;

create or replace function public.marketplace_make_offer(p_product_id uuid, p_buyer_phone text, p_offer_price numeric, p_message text default null)
returns public.marketplace_offers
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_row public.marketplace_offers;
begin
  if not exists (select 1 from public.marketplace_products where id = p_product_id and status in ('approved')) then
    raise exception 'product_not_available';
  end if;
  insert into public.marketplace_offers (product_id, buyer_phone, offer_price, message)
  values (p_product_id, p_buyer_phone, p_offer_price, p_message)
  returning * into v_row;
  return v_row;
end;
$$;

create or replace function public.marketplace_respond_offer(p_seller_phone text, p_offer_id uuid, p_action text, p_counter_price numeric default null)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if p_action not in ('accept','reject','counter') then raise exception 'invalid_action'; end if;
  update public.marketplace_offers o set
    status = case p_action when 'accept' then 'accepted' when 'reject' then 'rejected' else 'countered' end,
    counter_price = case when p_action = 'counter' then p_counter_price else o.counter_price end,
    responded_at = now()
  from public.marketplace_products p
  where o.id = p_offer_id and o.product_id = p.id and p.seller_phone = p_seller_phone and o.status = 'pending';
  return found;
end;
$$;

create or replace function public.marketplace_ask_question(p_product_id uuid, p_customer_phone text, p_question text)
returns public.marketplace_questions
language sql security definer set search_path to 'public','extensions' as $$
  insert into public.marketplace_questions (product_id, customer_phone, question) values (p_product_id, p_customer_phone, p_question)
  returning *;
$$;

create or replace function public.marketplace_answer_question(p_seller_phone text, p_question_id uuid, p_answer text)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  update public.marketplace_questions q set answer = p_answer, answered_at = now()
  from public.marketplace_products p
  where q.id = p_question_id and q.product_id = p.id and p.seller_phone = p_seller_phone;
  return found;
end;
$$;

create or replace function public.marketplace_report_product(p_reporter_phone text, p_product_id uuid, p_reason text)
returns public.marketplace_product_reports
language sql security definer set search_path to 'public','extensions' as $$
  insert into public.marketplace_product_reports (reporter_phone, product_id, reason) values (p_reporter_phone, p_product_id, p_reason)
  returning *;
$$;

create or replace function public.admin_marketplace_list_reports(p_admin_phone text, p_admin_password text)
returns setof public.marketplace_product_reports
language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query select * from public.marketplace_product_reports where status = 'open' order by created_at desc limit 500;
end;
$$;

create or replace function public.admin_marketplace_resolve_report(p_admin_phone text, p_admin_password text, p_report_id uuid, p_action text)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_product_id uuid;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  if p_action not in ('dismiss','suspend_product') then raise exception 'invalid_action'; end if;
  update public.marketplace_product_reports set status = case when p_action = 'dismiss' then 'dismissed' else 'reviewed' end
    where id = p_report_id returning product_id into v_product_id;
  if v_product_id is null then return false; end if;
  if p_action = 'suspend_product' then
    update public.marketplace_products set status = 'suspended', admin_note = 'تم الإيقاف بناءً على بلاغ', updated_at = now()
      where id = v_product_id;
  end if;
  return true;
end;
$$;

-- Individual sellers already have everything the marketplace needs on
-- their own accounts row (register.astro requires name/phone/email/
-- national_id at normal signup) — nothing new to collect for them.
-- Commercial sellers need real business identity the marketplace never
-- asked for: legal entity name, commercial registration number, tax ID
-- (mirrors merchant_applications' commercial_reg_number/tax_card_number
-- fields from the unrelated stores/merchant-apply vertical, same idea,
-- own table — marketplace_sellers is deliberately separate from that
-- vertical per security-305's header comment, so this doesn't touch it).
-- Per the approved design: registration/verification data differs by
-- seller_type, but the product-listing form stays unified for both —
-- no per-type fields there.
alter table public.marketplace_sellers
  add column if not exists legal_entity_name text,
  add column if not exists commercial_registration_number text,
  add column if not exists tax_id text;

create unique index if not exists marketplace_sellers_commercial_reg_uidx
  on public.marketplace_sellers (commercial_registration_number)
  where commercial_registration_number is not null;

-- Adding trailing params changes the signature — drop the 11-arg
-- version from security-324 first (see that file's own comment on why).
drop function if exists public.marketplace_register_seller(text, text, text, text, text, text, text, double precision, double precision, text, text);

create or replace function public.marketplace_register_seller(
  p_seller_phone text, p_seller_type text, p_display_name text,
  p_bio text default null, p_avatar_url text default null,
  p_city text default null, p_area text default null,
  p_lat double precision default null, p_lng double precision default null,
  p_linked_store_id text default null, p_contact_phone text default null,
  p_legal_entity_name text default null, p_commercial_registration_number text default null,
  p_tax_id text default null
) returns public.marketplace_sellers
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_row public.marketplace_sellers;
begin
  if not public.is_service_active('marketplace_products') then
    raise exception 'service_unavailable: marketplace_products';
  end if;
  if p_seller_type not in ('individual','commercial') then raise exception 'invalid_seller_type'; end if;
  insert into public.marketplace_sellers (
    seller_phone, seller_type, display_name, bio, avatar_url, city, area, lat, lng,
    linked_store_id, contact_phone, legal_entity_name, commercial_registration_number, tax_id
  )
  values (
    p_seller_phone, p_seller_type, p_display_name, p_bio, p_avatar_url, p_city, p_area, p_lat, p_lng,
    p_linked_store_id, p_contact_phone, p_legal_entity_name, p_commercial_registration_number, p_tax_id
  )
  on conflict (seller_phone) do update set
    display_name = excluded.display_name, bio = excluded.bio, avatar_url = excluded.avatar_url,
    city = excluded.city, area = excluded.area, lat = excluded.lat, lng = excluded.lng,
    contact_phone = excluded.contact_phone, legal_entity_name = excluded.legal_entity_name,
    commercial_registration_number = excluded.commercial_registration_number, tax_id = excluded.tax_id,
    updated_at = now()
  returning * into v_row;
  return v_row;
end;
$$;

revoke execute on function public.marketplace_register_seller(text, text, text, text, text, text, text, double precision, double precision, text, text, text, text, text) from anon, authenticated, public;

-- Document type must match the seller's own type — an individual can
-- only submit a national-ID proof, a commercial seller only a
-- commercial-register or tax-card document. Defense in depth: the web/
-- Flutter UI already only offers the matching choices, this just makes
-- sure a direct call can't submit a mismatched one either.
create or replace function public.marketplace_submit_seller_verification(
  p_seller_phone text, p_document_type text, p_document_url text
) returns public.marketplace_seller_verifications
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_row public.marketplace_seller_verifications;
declare v_seller_type text;
begin
  select seller_type into v_seller_type from public.marketplace_sellers where seller_phone = p_seller_phone;
  if v_seller_type is null then raise exception 'seller_not_registered'; end if;
  if v_seller_type = 'individual' and p_document_type <> 'national_id' then
    raise exception 'invalid_document_type_for_individual';
  end if;
  if v_seller_type = 'commercial' and p_document_type not in ('commercial_register','tax_card') then
    raise exception 'invalid_document_type_for_commercial';
  end if;
  insert into public.marketplace_seller_verifications (seller_phone, document_type, document_url)
  values (p_seller_phone, p_document_type, p_document_url)
  returning * into v_row;
  update public.marketplace_sellers set verification_status = 'pending', updated_at = now()
    where seller_phone = p_seller_phone;
  return v_row;
end;
$$;

-- Commercial ("تاجر") sellers must be verified before a listing can go
-- out for review/go live — individuals face no such gate (approved
-- design explicitly excludes extra listing-stage requirements for
-- either type; this gate lives at submission, not at listing-creation,
-- so drafts are still unaffected either way).
create or replace function public.marketplace_submit_product_for_review(p_seller_phone text, p_product_id uuid)
returns boolean language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_seller_type text; declare v_verification_status text;
begin
  select seller_type, verification_status into v_seller_type, v_verification_status
    from public.marketplace_sellers where seller_phone = p_seller_phone;
  if v_seller_type = 'commercial' and v_verification_status <> 'verified' then
    raise exception 'merchant_not_verified';
  end if;
  update public.marketplace_products set status = 'submitted', updated_at = now()
    where id = p_product_id and seller_phone = p_seller_phone and status in ('draft','changes_requested','rejected');
  return found;
end;
$$;

-- marketplace_create_product (security-306) sets status straight to
-- 'submitted' when not saving as a draft, bypassing
-- marketplace_submit_product_for_review entirely — the same gate needs
-- to apply here too, or a commercial seller could skip it just by
-- creating a new (non-draft) listing instead of resubmitting one.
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
  if not p_save_as_draft and v_seller.seller_type = 'commercial' and v_seller.verification_status <> 'verified' then
    raise exception 'merchant_not_verified';
  end if;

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

-- Extend the admin review queue with the business-identity fields so
-- an admin reviewing a commercial seller's submitted document can see
-- the registration/tax numbers alongside it, not just the raw file.
drop function if exists public.admin_marketplace_list_pending_verifications(text, text);

create or replace function public.admin_marketplace_list_pending_verifications(p_admin_phone text, p_admin_password text)
returns table(
  id uuid, seller_phone text, seller_display_name text, seller_type text,
  legal_entity_name text, commercial_registration_number text, tax_id text,
  document_type text, document_url text, status text, created_at timestamptz
)
language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query
    select v.id, v.seller_phone, s.display_name, s.seller_type,
      s.legal_entity_name, s.commercial_registration_number, s.tax_id,
      v.document_type, v.document_url, v.status, v.created_at
    from public.marketplace_seller_verifications v
    left join public.marketplace_sellers s on s.seller_phone = v.seller_phone
    where v.status = 'pending'
    order by v.created_at asc limit 200;
end;
$$;

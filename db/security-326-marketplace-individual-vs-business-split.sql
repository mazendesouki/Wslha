-- Used marketplace: split marketplace_sellers into two real, separately
-- owned tables so a "business merchant" is a genuinely distinct identity
-- from a personal seller profile, not just extra columns on the same row
-- (security-325). Still the same login/account (same seller_phone) —
-- see this session's architecture note: full multi-user business-account
-- access was explicitly deferred, not built here.
--
-- marketplace_individual_profiles — every normal customer selling personal
-- used items, under their own customer account. No business fields.
--
-- marketplace_business_accounts — commercial sellers: legal entity name,
-- commercial registration number, tax id, same verification-gate rules
-- as before, own dashboard.
--
-- No table has a formal FK to marketplace_sellers (confirmed: zero rows in
-- pg_constraint with confrelid = marketplace_sellers), so nothing else in
-- the schema needs to change. A backward-compatible VIEW named
-- marketplace_sellers (same column shape/order as before) is created in
-- place of the old table so every existing read-only RPC/join and the two
-- app-layer REST reads (usedMarketApi.ts, used_goods_repository.dart)
-- keep working with zero code changes. Only the 4 functions that WRITE to
-- marketplace_sellers are rewritten here to target the correct physical
-- table.

create table public.marketplace_individual_profiles (
  id uuid primary key default gen_random_uuid(),
  seller_phone text not null unique,
  display_name text not null,
  bio text,
  avatar_url text,
  city text,
  area text,
  lat double precision,
  lng double precision,
  is_verified boolean not null default false,
  verification_status text not null default 'unverified',
  rating numeric not null default 0,
  reviews integer not null default 0,
  linked_store_id text,
  status text not null default 'active',
  contact_phone text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.marketplace_business_accounts (
  id uuid primary key default gen_random_uuid(),
  seller_phone text not null unique,
  display_name text not null,
  bio text,
  avatar_url text,
  city text,
  area text,
  lat double precision,
  lng double precision,
  is_verified boolean not null default false,
  verification_status text not null default 'unverified',
  rating numeric not null default 0,
  reviews integer not null default 0,
  linked_store_id text,
  status text not null default 'active',
  contact_phone text,
  legal_entity_name text,
  commercial_registration_number text,
  tax_id text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index idx_marketplace_individual_profiles_status on public.marketplace_individual_profiles(status);
create index idx_marketplace_business_accounts_status on public.marketplace_business_accounts(status);
create unique index marketplace_business_accounts_commercial_reg_uidx
  on public.marketplace_business_accounts (commercial_registration_number)
  where commercial_registration_number is not null;

-- migrate existing rows (production currently has 1 individual seller, 0 commercial)
insert into public.marketplace_individual_profiles
  (id, seller_phone, display_name, bio, avatar_url, city, area, lat, lng,
   is_verified, verification_status, rating, reviews, linked_store_id, status,
   contact_phone, created_at, updated_at)
select id, seller_phone, display_name, bio, avatar_url, city, area, lat, lng,
   is_verified, verification_status, rating, reviews, linked_store_id, status,
   contact_phone, created_at, updated_at
from public.marketplace_sellers where seller_type = 'individual';

insert into public.marketplace_business_accounts
  (id, seller_phone, display_name, bio, avatar_url, city, area, lat, lng,
   is_verified, verification_status, rating, reviews, linked_store_id, status,
   contact_phone, legal_entity_name, commercial_registration_number, tax_id,
   created_at, updated_at)
select id, seller_phone, display_name, bio, avatar_url, city, area, lat, lng,
   is_verified, verification_status, rating, reviews, linked_store_id, status,
   contact_phone, legal_entity_name, commercial_registration_number, tax_id,
   created_at, updated_at
from public.marketplace_sellers where seller_type = 'commercial';

alter table public.marketplace_individual_profiles enable row level security;
alter table public.marketplace_business_accounts enable row level security;

create policy "public read active individual sellers" on public.marketplace_individual_profiles for select to public
  using (status = 'active');
create policy "public read active business accounts" on public.marketplace_business_accounts for select to public
  using (status = 'active');

grant select, insert, update, delete on public.marketplace_individual_profiles to anon, authenticated;
grant select, insert, update, delete on public.marketplace_business_accounts to anon, authenticated;

drop table public.marketplace_sellers;

create view public.marketplace_sellers
  with (security_invoker = true) as
select id, seller_phone, 'individual'::text as seller_type, display_name, bio, avatar_url,
  city, area, lat, lng, is_verified, verification_status, rating, reviews, linked_store_id,
  status, created_at, updated_at, contact_phone,
  null::text as legal_entity_name, null::text as commercial_registration_number, null::text as tax_id
from public.marketplace_individual_profiles
union all
select id, seller_phone, 'commercial'::text as seller_type, display_name, bio, avatar_url,
  city, area, lat, lng, is_verified, verification_status, rating, reviews, linked_store_id,
  status, created_at, updated_at, contact_phone,
  legal_entity_name, commercial_registration_number, tax_id
from public.marketplace_business_accounts;

grant select on public.marketplace_sellers to anon, authenticated;

-- ───────────────────────── rewritten write-RPCs ─────────────────────────

drop function if exists public.marketplace_register_seller(text, text, text, text, text, text, text, double precision, double precision, text, text, text, text, text);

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

  if p_seller_type = 'individual' then
    insert into public.marketplace_individual_profiles (
      seller_phone, display_name, bio, avatar_url, city, area, lat, lng, linked_store_id, contact_phone
    ) values (
      p_seller_phone, p_display_name, p_bio, p_avatar_url, p_city, p_area, p_lat, p_lng, p_linked_store_id, p_contact_phone
    )
    on conflict (seller_phone) do update set
      display_name = excluded.display_name, bio = excluded.bio, avatar_url = excluded.avatar_url,
      city = excluded.city, area = excluded.area, lat = excluded.lat, lng = excluded.lng,
      contact_phone = excluded.contact_phone, updated_at = now();
    delete from public.marketplace_business_accounts where seller_phone = p_seller_phone;
  else
    insert into public.marketplace_business_accounts (
      seller_phone, display_name, bio, avatar_url, city, area, lat, lng, linked_store_id, contact_phone,
      legal_entity_name, commercial_registration_number, tax_id
    ) values (
      p_seller_phone, p_display_name, p_bio, p_avatar_url, p_city, p_area, p_lat, p_lng, p_linked_store_id, p_contact_phone,
      p_legal_entity_name, p_commercial_registration_number, p_tax_id
    )
    on conflict (seller_phone) do update set
      display_name = excluded.display_name, bio = excluded.bio, avatar_url = excluded.avatar_url,
      city = excluded.city, area = excluded.area, lat = excluded.lat, lng = excluded.lng,
      contact_phone = excluded.contact_phone, legal_entity_name = excluded.legal_entity_name,
      commercial_registration_number = excluded.commercial_registration_number, tax_id = excluded.tax_id,
      updated_at = now();
    delete from public.marketplace_individual_profiles where seller_phone = p_seller_phone;
  end if;

  select * into v_row from public.marketplace_sellers where seller_phone = p_seller_phone;
  return v_row;
end;
$$;

revoke execute on function public.marketplace_register_seller(text, text, text, text, text, text, text, double precision, double precision, text, text, text, text, text) from anon, authenticated, public;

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

  if v_seller_type = 'individual' then
    update public.marketplace_individual_profiles set verification_status = 'pending', updated_at = now()
      where seller_phone = p_seller_phone;
  else
    update public.marketplace_business_accounts set verification_status = 'pending', updated_at = now()
      where seller_phone = p_seller_phone;
  end if;
  return v_row;
end;
$$;

create or replace function public.admin_marketplace_review_verification(
  p_admin_phone text, p_admin_password text, p_verification_id uuid,
  p_approve boolean, p_note text default null
) returns boolean
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_phone text;
declare v_seller_type text;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  update public.marketplace_seller_verifications
    set status = case when p_approve then 'approved' else 'rejected' end,
        reviewed_by = p_admin_phone, review_note = p_note, reviewed_at = now()
    where id = p_verification_id
    returning seller_phone into v_phone;
  if v_phone is null then return false; end if;

  select seller_type into v_seller_type from public.marketplace_sellers where seller_phone = v_phone;
  if v_seller_type = 'individual' then
    update public.marketplace_individual_profiles set
      verification_status = case when p_approve then 'verified' else 'rejected' end,
      is_verified = p_approve, updated_at = now()
    where seller_phone = v_phone;
  elsif v_seller_type = 'commercial' then
    update public.marketplace_business_accounts set
      verification_status = case when p_approve then 'verified' else 'rejected' end,
      is_verified = p_approve, updated_at = now()
    where seller_phone = v_phone;
  end if;
  return true;
end;
$$;

create or replace function public.admin_marketplace_set_seller_status(
  p_admin_phone text, p_admin_password text, p_seller_phone text, p_status text
) returns boolean
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_seller_type text;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  if p_status not in ('active','suspended','banned') then raise exception 'invalid_status'; end if;

  select seller_type into v_seller_type from public.marketplace_sellers where seller_phone = p_seller_phone;
  if v_seller_type = 'individual' then
    update public.marketplace_individual_profiles set status = p_status, updated_at = now() where seller_phone = p_seller_phone;
  elsif v_seller_type = 'commercial' then
    update public.marketplace_business_accounts set status = p_status, updated_at = now() where seller_phone = p_seller_phone;
  end if;
  return v_seller_type is not null;
end;
$$;

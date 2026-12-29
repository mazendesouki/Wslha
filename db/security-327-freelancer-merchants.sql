-- Traditional stores: Freelancer Merchant — a seller/service provider who
-- does not own a store (spec: "Traditional Stores = Retail Merchant +
-- Freelancer Merchant"). Deliberately NOT built on the stores/
-- merchant_applications/accounts.role pipeline (that pipeline assumes a
-- mandatory store and heavy legal docs — commercial_reg/tax_card/
-- work_permit, all NOT NULL on merchant_applications). Instead this
-- mirrors the used-marketplace seller pattern (security-305/326): its own
-- table keyed by the same login phone, accounts.role stays 'customer' —
-- "don't duplicate the account" applies here exactly as it does for a
-- marketplace individual seller.
--
-- Admin approval gates the MERCHANT (status), not each listing — lighter
-- weight than the used marketplace's per-product moderation, matching the
-- spec's framing that verification/approval is about registering as a
-- freelancer, not about reviewing every listing.

insert into public.service_controls (service_key, label_ar, status)
values ('freelancer_merchants', '🧰 تجار الفريلانس', 'on')
on conflict (service_key) do nothing;

create table public.freelancer_categories (
  id text primary key,
  name_ar text not null,
  name_en text,
  icon text,
  sort_order integer not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

insert into public.freelancer_categories (id, name_ar, name_en, icon, sort_order) values
  ('home_repair', 'صيانة وتصليحات منزلية', 'Home repair', '🔧', 1),
  ('electrician', 'كهربائي', 'Electrician', '💡', 2),
  ('plumber', 'سباك', 'Plumber', '🚰', 3),
  ('painter', 'نقاش وديكور', 'Painter & decor', '🎨', 4),
  ('cleaning', 'تنظيف', 'Cleaning', '🧹', 5),
  ('tutoring', 'دروس خصوصية', 'Tutoring', '📚', 6),
  ('photography', 'تصوير', 'Photography', '📷', 7),
  ('tailoring', 'خياطة وتفصيل', 'Tailoring', '🧵', 8),
  ('it_services', 'خدمات تقنية وبرمجة', 'IT services', '💻', 9),
  ('other', 'أخرى', 'Other', '🧰', 99);

create table public.freelancer_merchants (
  id uuid primary key default gen_random_uuid(),
  phone text not null unique,
  display_name text not null,
  category_id text references public.freelancer_categories(id),
  bio text,
  city text,
  area text,
  lat double precision,
  lng double precision,
  avatar_url text,
  contact_phone text,
  status text not null default 'pending', -- pending | active | suspended | rejected
  verification_status text not null default 'unverified', -- unverified | pending | verified | rejected
  rating numeric not null default 0,
  reviews integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index idx_freelancer_merchants_status on public.freelancer_merchants(status);
create index idx_freelancer_merchants_category on public.freelancer_merchants(category_id);

create table public.freelancer_verifications (
  id uuid primary key default gen_random_uuid(),
  freelancer_phone text not null,
  document_type text not null default 'national_id',
  document_url text not null,
  status text not null default 'pending', -- pending | approved | rejected
  reviewed_by text,
  review_note text,
  reviewed_at timestamptz,
  created_at timestamptz not null default now()
);
create index idx_freelancer_verifications_phone on public.freelancer_verifications(freelancer_phone);

create table public.freelancer_listings (
  id uuid primary key default gen_random_uuid(),
  freelancer_phone text not null,
  category_id text references public.freelancer_categories(id),
  title text not null,
  description text,
  price numeric,
  availability_note text,
  images jsonb not null default '[]'::jsonb,
  status text not null default 'active', -- active | inactive
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index idx_freelancer_listings_phone on public.freelancer_listings(freelancer_phone);
create index idx_freelancer_listings_status on public.freelancer_listings(status);

create table public.freelancer_inquiries (
  id uuid primary key default gen_random_uuid(),
  freelancer_phone text not null,
  customer_phone text not null,
  listing_id uuid references public.freelancer_listings(id),
  message text not null,
  reply text,
  status text not null default 'open', -- open | answered | closed
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index idx_freelancer_inquiries_freelancer on public.freelancer_inquiries(freelancer_phone);
create index idx_freelancer_inquiries_customer on public.freelancer_inquiries(customer_phone);

create table public.freelancer_orders (
  id uuid primary key default gen_random_uuid(),
  freelancer_phone text not null,
  customer_phone text not null,
  listing_id uuid references public.freelancer_listings(id),
  price numeric,
  note text,
  status text not null default 'pending', -- pending | accepted | completed | cancelled
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index idx_freelancer_orders_freelancer on public.freelancer_orders(freelancer_phone);
create index idx_freelancer_orders_customer on public.freelancer_orders(customer_phone);

create table public.freelancer_followers (
  freelancer_phone text not null,
  follower_phone text not null,
  created_at timestamptz not null default now(),
  primary key (freelancer_phone, follower_phone)
);

alter table public.freelancer_categories enable row level security;
alter table public.freelancer_merchants enable row level security;
alter table public.freelancer_verifications enable row level security;
alter table public.freelancer_listings enable row level security;
alter table public.freelancer_inquiries enable row level security;
alter table public.freelancer_orders enable row level security;
alter table public.freelancer_followers enable row level security;

create policy "public read active freelancer categories" on public.freelancer_categories for select to public
  using (is_active = true);
create policy "public read active freelancers" on public.freelancer_merchants for select to public
  using (status = 'active');
create policy "public read active freelancer listings" on public.freelancer_listings for select to public
  using (status = 'active');
create policy "public read freelancer follower counts" on public.freelancer_followers for select to public
  using (true);

grant select on public.freelancer_categories, public.freelancer_merchants, public.freelancer_listings, public.freelancer_followers to anon, authenticated;

-- ───────────────────────── seller-facing RPCs (identity-bearing — EXECUTE revoked from anon/authenticated below, same pattern as marketplace security-314) ─────────────────────────

create or replace function public.freelancer_apply(
  p_phone text, p_display_name text, p_category_id text,
  p_bio text default null, p_city text default null, p_area text default null,
  p_lat double precision default null, p_lng double precision default null,
  p_contact_phone text default null
) returns public.freelancer_merchants
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_row public.freelancer_merchants;
begin
  if not public.is_service_active('freelancer_merchants') then
    raise exception 'service_unavailable: freelancer_merchants';
  end if;
  insert into public.freelancer_merchants (phone, display_name, category_id, bio, city, area, lat, lng, contact_phone)
  values (p_phone, p_display_name, p_category_id, p_bio, p_city, p_area, p_lat, p_lng, p_contact_phone)
  on conflict (phone) do update set
    display_name = excluded.display_name, category_id = excluded.category_id, bio = excluded.bio,
    city = excluded.city, area = excluded.area, lat = excluded.lat, lng = excluded.lng,
    contact_phone = excluded.contact_phone, updated_at = now()
  returning * into v_row;
  return v_row;
end;
$$;
revoke execute on function public.freelancer_apply(text, text, text, text, text, text, double precision, double precision, text) from anon, authenticated, public;

create or replace function public.freelancer_my_profile(p_phone text)
returns public.freelancer_merchants
language sql security definer set search_path to 'public','extensions' as $$
  select * from public.freelancer_merchants where phone = p_phone;
$$;
revoke execute on function public.freelancer_my_profile(text) from anon, authenticated, public;

create or replace function public.freelancer_submit_verification(
  p_phone text, p_document_type text, p_document_url text
) returns public.freelancer_verifications
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_row public.freelancer_verifications;
begin
  if not exists (select 1 from public.freelancer_merchants where phone = p_phone) then
    raise exception 'freelancer_not_registered';
  end if;
  insert into public.freelancer_verifications (freelancer_phone, document_type, document_url)
  values (p_phone, p_document_type, p_document_url)
  returning * into v_row;
  update public.freelancer_merchants set verification_status = 'pending', updated_at = now() where phone = p_phone;
  return v_row;
end;
$$;
revoke execute on function public.freelancer_submit_verification(text, text, text) from anon, authenticated, public;

create or replace function public.freelancer_create_listing(
  p_phone text, p_category_id text, p_title text, p_price numeric default null,
  p_description text default null, p_availability_note text default null, p_images jsonb default '[]'::jsonb
) returns public.freelancer_listings
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_row public.freelancer_listings; v_status text;
begin
  select status into v_status from public.freelancer_merchants where phone = p_phone;
  if v_status is null then raise exception 'freelancer_not_registered'; end if;
  if v_status <> 'active' then raise exception 'freelancer_not_approved'; end if;
  insert into public.freelancer_listings (freelancer_phone, category_id, title, price, description, availability_note, images)
  values (p_phone, p_category_id, p_title, p_price, p_description, p_availability_note, p_images)
  returning * into v_row;
  return v_row;
end;
$$;
revoke execute on function public.freelancer_create_listing(text, text, text, numeric, text, text, jsonb) from anon, authenticated, public;

create or replace function public.freelancer_update_listing(
  p_phone text, p_listing_id uuid, p_title text default null, p_price numeric default null,
  p_description text default null, p_availability_note text default null, p_status text default null,
  p_images jsonb default null
) returns boolean
language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if p_status is not null and p_status not in ('active','inactive') then raise exception 'invalid_status'; end if;
  update public.freelancer_listings set
    title = coalesce(p_title, title), price = coalesce(p_price, price),
    description = coalesce(p_description, description), availability_note = coalesce(p_availability_note, availability_note),
    status = coalesce(p_status, status), images = coalesce(p_images, images), updated_at = now()
  where id = p_listing_id and freelancer_phone = p_phone;
  return found;
end;
$$;
revoke execute on function public.freelancer_update_listing(text, uuid, text, numeric, text, text, text, jsonb) from anon, authenticated, public;

create or replace function public.freelancer_my_listings(p_phone text)
returns setof public.freelancer_listings
language sql security definer set search_path to 'public','extensions' as $$
  select * from public.freelancer_listings where freelancer_phone = p_phone order by created_at desc;
$$;
revoke execute on function public.freelancer_my_listings(text) from anon, authenticated, public;

create or replace function public.freelancer_submit_inquiry(
  p_freelancer_phone text, p_customer_phone text, p_message text, p_listing_id uuid default null
) returns public.freelancer_inquiries
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_row public.freelancer_inquiries;
begin
  insert into public.freelancer_inquiries (freelancer_phone, customer_phone, listing_id, message)
  values (p_freelancer_phone, p_customer_phone, p_listing_id, p_message)
  returning * into v_row;
  return v_row;
end;
$$;
revoke execute on function public.freelancer_submit_inquiry(text, text, text, uuid) from anon, authenticated, public;

create or replace function public.freelancer_reply_inquiry(p_phone text, p_inquiry_id uuid, p_reply text)
returns boolean
language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  update public.freelancer_inquiries set reply = p_reply, status = 'answered', updated_at = now()
  where id = p_inquiry_id and freelancer_phone = p_phone;
  return found;
end;
$$;
revoke execute on function public.freelancer_reply_inquiry(text, uuid, text) from anon, authenticated, public;

create or replace function public.freelancer_my_inquiries(p_phone text)
returns setof public.freelancer_inquiries
language sql security definer set search_path to 'public','extensions' as $$
  select * from public.freelancer_inquiries where freelancer_phone = p_phone order by created_at desc;
$$;
revoke execute on function public.freelancer_my_inquiries(text) from anon, authenticated, public;

create or replace function public.freelancer_create_order(
  p_freelancer_phone text, p_customer_phone text, p_listing_id uuid default null,
  p_price numeric default null, p_note text default null
) returns public.freelancer_orders
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_row public.freelancer_orders; v_status text;
begin
  select status into v_status from public.freelancer_merchants where phone = p_freelancer_phone;
  if v_status is null or v_status <> 'active' then raise exception 'freelancer_not_available'; end if;
  insert into public.freelancer_orders (freelancer_phone, customer_phone, listing_id, price, note)
  values (p_freelancer_phone, p_customer_phone, p_listing_id, p_price, p_note)
  returning * into v_row;
  return v_row;
end;
$$;
revoke execute on function public.freelancer_create_order(text, text, uuid, numeric, text) from anon, authenticated, public;

create or replace function public.freelancer_set_order_status(p_phone text, p_order_id uuid, p_status text)
returns boolean
language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if p_status not in ('accepted','completed','cancelled') then raise exception 'invalid_status'; end if;
  update public.freelancer_orders set status = p_status, updated_at = now()
  where id = p_order_id and freelancer_phone = p_phone;
  return found;
end;
$$;
revoke execute on function public.freelancer_set_order_status(text, uuid, text) from anon, authenticated, public;

create or replace function public.freelancer_my_orders(p_phone text)
returns setof public.freelancer_orders
language sql security definer set search_path to 'public','extensions' as $$
  select * from public.freelancer_orders where freelancer_phone = p_phone order by created_at desc;
$$;
revoke execute on function public.freelancer_my_orders(text) from anon, authenticated, public;

create or replace function public.freelancer_customer_orders(p_phone text)
returns setof public.freelancer_orders
language sql security definer set search_path to 'public','extensions' as $$
  select * from public.freelancer_orders where customer_phone = p_phone order by created_at desc;
$$;
revoke execute on function public.freelancer_customer_orders(text) from anon, authenticated, public;

create or replace function public.freelancer_toggle_follow(p_follower_phone text, p_freelancer_phone text)
returns boolean
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_following boolean;
begin
  if exists (select 1 from public.freelancer_followers where freelancer_phone = p_freelancer_phone and follower_phone = p_follower_phone) then
    delete from public.freelancer_followers where freelancer_phone = p_freelancer_phone and follower_phone = p_follower_phone;
    v_following := false;
  else
    insert into public.freelancer_followers (freelancer_phone, follower_phone) values (p_freelancer_phone, p_follower_phone);
    v_following := true;
  end if;
  return v_following;
end;
$$;
revoke execute on function public.freelancer_toggle_follow(text, text) from anon, authenticated, public;

-- ───────────────────────── admin RPCs ─────────────────────────

create or replace function public.admin_freelancer_list_pending(p_admin_phone text, p_admin_password text)
returns setof public.freelancer_merchants
language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query select * from public.freelancer_merchants where status = 'pending' order by created_at asc limit 500;
end;
$$;

create or replace function public.admin_freelancer_list_all(p_admin_phone text, p_admin_password text)
returns setof public.freelancer_merchants
language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query select * from public.freelancer_merchants order by created_at desc limit 500;
end;
$$;

create or replace function public.admin_freelancer_review(
  p_admin_phone text, p_admin_password text, p_freelancer_phone text, p_status text, p_reason text default null
) returns boolean
language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  if p_status not in ('active','rejected','suspended') then raise exception 'invalid_status'; end if;
  update public.freelancer_merchants set status = p_status, updated_at = now() where phone = p_freelancer_phone;
  return found;
end;
$$;

create or replace function public.admin_freelancer_list_pending_verifications(p_admin_phone text, p_admin_password text)
returns table(
  id uuid, freelancer_phone text, freelancer_display_name text,
  document_type text, document_url text, status text, created_at timestamptz
)
language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query
    select v.id, v.freelancer_phone, f.display_name, v.document_type, v.document_url, v.status, v.created_at
    from public.freelancer_verifications v
    left join public.freelancer_merchants f on f.phone = v.freelancer_phone
    where v.status = 'pending'
    order by v.created_at asc limit 200;
end;
$$;

create or replace function public.admin_freelancer_review_verification(
  p_admin_phone text, p_admin_password text, p_verification_id uuid, p_approve boolean, p_note text default null
) returns boolean
language plpgsql security definer set search_path to 'public','extensions' as $$
declare v_phone text;
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  update public.freelancer_verifications
    set status = case when p_approve then 'approved' else 'rejected' end,
        reviewed_by = p_admin_phone, review_note = p_note, reviewed_at = now()
    where id = p_verification_id
    returning freelancer_phone into v_phone;
  if v_phone is null then return false; end if;
  update public.freelancer_merchants set
    verification_status = case when p_approve then 'verified' else 'rejected' end,
    updated_at = now()
  where phone = v_phone;
  return true;
end;
$$;

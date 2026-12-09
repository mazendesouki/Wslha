-- وصّلها — Vehicle quality tiers become a genuinely dynamic, admin-managed
-- list instead of 3 names hardcoded across 6+ SQL functions and 2 fixed
-- Flutter maps. Per explicit product-owner request: adding a brand-new
-- tier from the admin panel must automatically work everywhere — fare
-- calculation, driver-eligibility matching, and both the customer's and
-- driver's picker UI — with no further code change.
--
-- New data model:
--   quality_tiers(id, label_ar, label_en, icon, price_pct, is_active,
--   sort_order) — the single source of truth, replacing the hardcoded
--   CASE statements in guard_ride_fare() (security-250) and every
--   matching function below. Seeded from the current app_settings
--   values (security-250's tier_price_pct_* keys) so any admin edit
--   already made is preserved, not reset.
--
--   driver_quality_tags(driver_phone, tier_id) — replaces the fixed
--   has_ac/is_clean/is_modern booleans on driver_applications for all
--   NEW matching/fare logic. A driver can hold any subset of active
--   tiers, and a brand-new tier needs no schema change to become
--   assignable. Backfilled from each phone's MOST RECENT application
--   row (matching the `distinct on (phone) ... order by created_at
--   desc` pattern already used everywhere else these flags are read).
--   The old boolean columns are left in place, untouched, for safety —
--   nothing currently reading them directly breaks; they're simply no
--   longer the source of truth for anything written after this
--   migration.
--
-- Along the way this fixes a pre-existing inconsistency found while
-- auditing every call site: accept_airport_ride checked 'modern' via
-- `vehicle_year >= current_year - 3` instead of a driver-declared flag
-- (and never even selected is_modern) — unlike every other matching
-- function, which used the is_modern flag. Now unified.

create table if not exists public.quality_tiers (
  id text primary key,
  label_ar text not null,
  label_en text not null,
  icon text not null default '',
  price_pct numeric not null default 0,
  is_active boolean not null default true,
  sort_order int not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

insert into public.quality_tiers (id, label_ar, label_en, icon, price_pct, sort_order)
values
  ('clean',  'نظيفة',       'Clean',             '🧼', public._pricing_setting_num('tier_price_pct_clean', 15, 0),  1),
  ('ac',     'مكيّفة',      'Air-conditioned',   '❄️', public._pricing_setting_num('tier_price_pct_ac', 25, 0),     2),
  ('modern', 'موديل حديث', 'Modern model',      '✨', public._pricing_setting_num('tier_price_pct_modern', 35, 0), 3)
on conflict (id) do nothing;

create table if not exists public.driver_quality_tags (
  driver_phone text not null,
  tier_id text not null references public.quality_tiers(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (driver_phone, tier_id)
);
create index if not exists idx_driver_quality_tags_driver on public.driver_quality_tags(driver_phone);

revoke all on public.quality_tiers from anon, authenticated;
revoke all on public.driver_quality_tags from anon, authenticated;

with latest_apps as (
  select distinct on (phone) phone, has_ac, is_clean, is_modern
  from public.driver_applications
  order by phone, created_at desc
)
insert into public.driver_quality_tags (driver_phone, tier_id)
select phone, 'ac' from latest_apps where has_ac = true
union all
select phone, 'clean' from latest_apps where is_clean = true
union all
select phone, 'modern' from latest_apps where is_modern = true
on conflict do nothing;

-- ── Fare calculation: dynamic lookup instead of a 3-way CASE ───────────
create or replace function public.guard_ride_fare()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public', 'extensions'
as $function$
declare
  v_category     text;
  v_km_per_liter numeric;
  v_mult         numeric;
  v_effrate      numeric;
  v_km           numeric;
  v_tiered       numeric;
  v_zone         record;
  v_raw          numeric;
  v_fuel_cost    numeric;
  v_fuel_price   numeric;
  v_rate_local    numeric;
  v_rate_external numeric;
  v_local_base    numeric;
  v_local_min     numeric;
  v_external_base numeric;
  v_external_min  numeric;
  v_tier_mult     numeric;
  v_tier_pct      numeric;
begin
  select category, km_per_liter into v_category, v_km_per_liter
    from public.vehicle_rates where id = new.vehicle_model;
  if v_category is null then
    v_category := 'sedan';
  end if;

  v_mult := least(1.35, greatest(0.8, 1 + (coalesce(new.vehicle_year, 2022) - 2021) * 0.035));
  v_fuel_price := public._pricing_setting_num('fuel_price_per_liter', 13.5, 0);

  v_tier_pct := 0;
  if new.airport_quality_tier is not null and new.airport_quality_tier <> 'regular' then
    select price_pct into v_tier_pct
    from public.quality_tiers
    where id = new.airport_quality_tier and is_active;
  end if;
  v_tier_mult := 1 + coalesce(v_tier_pct, 0) / 100;

  v_rate_local := case v_category
    when 'suv' then public._pricing_setting_num('local_rate_suv', 10.4, 0)
    when 'van' then public._pricing_setting_num('local_rate_van', 11.2, 0)
    else             public._pricing_setting_num('local_rate_sedan', 8, 0)
  end;
  v_rate_external := case v_category
    when 'suv' then public._pricing_setting_num('external_rate_suv', 9.1, 0)
    when 'van' then public._pricing_setting_num('external_rate_van', 9.8, 0)
    else             public._pricing_setting_num('external_rate_sedan', 7, 0)
  end;
  v_local_base    := public._pricing_setting_num('local_base_fee', 25, 0);
  v_local_min     := public._pricing_setting_num('local_min_fare', 40, 0);
  v_external_base := public._pricing_setting_num('external_base_fee', 50, 0);
  v_external_min  := public._pricing_setting_num('external_min_fare', 150, 0);

  if new.ride_type is null or new.ride_type = 'local' then
    v_effrate := v_rate_local * v_mult;

    v_km := coalesce(new.distance_km, 0);
    v_tiered := least(v_km, 3) * 1.15
              + least(greatest(v_km - 3, 0), 7) * 1.0
              + greatest(v_km - 10, 0) * 0.9;

    select * into v_zone from public.fare_zones z
     where new.to_area is not null and exists (
       select 1 from unnest(z.keywords) k where new.to_area ilike '%' || k || '%'
     )
     limit 1;

    v_fuel_cost := case when v_km_per_liter > 0 then (v_km / v_km_per_liter) * v_fuel_price else 0 end;

    v_raw := ((v_local_base + v_tiered * v_effrate) * coalesce(v_zone.factor, 1) + coalesce(v_zone.surcharge, 0)) * v_tier_mult + v_fuel_cost;
    new.fare := ceil(greatest(v_raw, v_local_min * v_tier_mult) / 5) * 5;

  elsif new.ride_type = 'external' then
    v_effrate := v_rate_external * v_mult;
    v_km := coalesce(new.distance_km, 0);
    v_fuel_cost := case when v_km_per_liter > 0 then (v_km / v_km_per_liter) * v_fuel_price else 0 end;
    v_raw := (v_external_base + v_km * v_effrate) * v_tier_mult + v_fuel_cost;
    new.fare := ceil(greatest(v_raw, v_external_min * v_tier_mult) / 5) * 5;
  end if;
  return new;
end;
$function$;

-- ── Driver-eligibility matching: dynamic tag membership check ──────────
create or replace function public.accept_dispatch_offer(p_offer_id text, p_driver_phone text, p_driver_name text default null)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_offer public.dispatch_offers;
  v_row   jsonb;
  v_required_cat   text;
  v_required_tier  text;
  v_ride_model     text;
  v_driver_cat     text;
  v_tier_ok        boolean;
begin
  select * into v_offer
  from public.dispatch_offers
  where id::text = p_offer_id and driver_phone::text = p_driver_phone
  for update;

  if not found or v_offer.status <> 'pending' or v_offer.expires_at <= now() then
    return jsonb_build_object('ok', false, 'reason', 'expired_or_taken');
  end if;

  if v_offer.target_type = 'ride' then
    select vehicle_category into v_driver_cat
    from public.driver_applications
    where phone::text = p_driver_phone
    order by created_at desc
    limit 1;

    if v_driver_cat in ('motorcycle', 'cargo', 'box_truck', 'flatbed') then
      update public.dispatch_offers set status = 'rejected', responded_at = now() where id::text = p_offer_id;
      return jsonb_build_object('ok', false, 'reason', 'delivery_only_vehicle');
    end if;

    select airport_vehicle_category, airport_quality_tier, vehicle_model
      into v_required_cat, v_required_tier, v_ride_model
    from public.rides
    where id::text = v_offer.target_id;

    if v_required_cat is null and v_ride_model is not null then
      select category into v_required_cat from public.vehicle_rates where id = v_ride_model;
    end if;

    if v_required_cat is not null or v_required_tier is not null then
      select vehicle_category into v_driver_cat
      from public.driver_applications
      where phone::text = p_driver_phone and status = 'approved'
      order by created_at desc
      limit 1;

      if v_required_cat is not null and v_driver_cat is distinct from v_required_cat then
        update public.dispatch_offers set status = 'rejected', responded_at = now() where id::text = p_offer_id;
        return jsonb_build_object('ok', false, 'reason', 'vehicle_category_mismatch');
      end if;

      if v_required_tier is not null then
        if v_required_tier = 'regular' then
          v_tier_ok := not exists (select 1 from public.driver_quality_tags where driver_phone = p_driver_phone);
        else
          v_tier_ok := exists (
            select 1 from public.driver_quality_tags
            where driver_phone = p_driver_phone and tier_id = v_required_tier
          );
        end if;

        if not v_tier_ok then
          update public.dispatch_offers set status = 'rejected', responded_at = now() where id::text = p_offer_id;
          return jsonb_build_object('ok', false, 'reason', 'quality_tier_mismatch');
        end if;
      end if;
    end if;

    update public.rides
       set status = 'accepted', driver_phone = p_driver_phone,
           driver_name = coalesce(p_driver_name, driver_name), accepted_at = now()
     where id::text = v_offer.target_id and driver_phone is null
     returning to_jsonb(rides.*) into v_row;
  else
    if not public.driver_eligible_for_order(p_driver_phone, v_offer.target_id) then
      update public.dispatch_offers set status = 'rejected', responded_at = now() where id::text = p_offer_id;
      return jsonb_build_object('ok', false, 'reason', 'vehicle_category_mismatch');
    end if;

    update public.orders
       set status = 'on_the_way', driver_phone = p_driver_phone,
           driver_name = coalesce(p_driver_name, driver_name), picked_up_at = null
     where id::text = v_offer.target_id and driver_phone is null and status = 'preparing'
     returning to_jsonb(orders.*) into v_row;
  end if;

  if v_row is null then
    update public.dispatch_offers set status = 'expired', responded_at = now() where id::text = p_offer_id;
    return jsonb_build_object('ok', false, 'reason', 'already_taken');
  end if;

  update public.dispatch_offers set status = 'accepted', responded_at = now() where id::text = p_offer_id;

  return jsonb_build_object('ok', true, 'target_type', v_offer.target_type, 'data', v_row);
end;
$function$;

create or replace function public.accept_missed_request(p_offer_id text, p_driver_phone text, p_driver_name text default null)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', 'extensions'
as $function$
declare
  v_offer public.dispatch_offers;
  v_row   jsonb;
  v_required_cat   text;
  v_required_tier  text;
  v_driver_cat     text;
  v_tier_ok        boolean;
begin
  select * into v_offer
  from public.dispatch_offers
  where id::text = p_offer_id and driver_phone::text = p_driver_phone
  for update;

  if not found or v_offer.status <> 'expired' then
    return jsonb_build_object('ok', false, 'reason', 'not_a_missed_request');
  end if;

  if v_offer.target_type = 'ride' then
    select airport_vehicle_category, airport_quality_tier
      into v_required_cat, v_required_tier
    from public.rides
    where id::text = v_offer.target_id;

    if v_required_cat is not null or v_required_tier is not null then
      select vehicle_category into v_driver_cat
      from public.driver_applications
      where phone::text = p_driver_phone and status = 'approved'
      order by created_at desc
      limit 1;

      if v_required_cat is not null and v_driver_cat is distinct from v_required_cat then
        return jsonb_build_object('ok', false, 'reason', 'vehicle_category_mismatch');
      end if;

      if v_required_tier is not null then
        if v_required_tier = 'regular' then
          v_tier_ok := not exists (select 1 from public.driver_quality_tags where driver_phone = p_driver_phone);
        else
          v_tier_ok := exists (
            select 1 from public.driver_quality_tags
            where driver_phone = p_driver_phone and tier_id = v_required_tier
          );
        end if;
        if not v_tier_ok then
          return jsonb_build_object('ok', false, 'reason', 'quality_tier_mismatch');
        end if;
      end if;
    end if;

    update public.rides
       set status = 'accepted', driver_phone = p_driver_phone,
           driver_name = coalesce(p_driver_name, driver_name), accepted_at = now()
     where id::text = v_offer.target_id and driver_phone is null and status = 'pending'
     returning to_jsonb(rides.*) into v_row;
  else
    if not public.driver_eligible_for_order(p_driver_phone, v_offer.target_id) then
      return jsonb_build_object('ok', false, 'reason', 'vehicle_category_mismatch');
    end if;

    update public.orders
       set status = 'on_the_way', driver_phone = p_driver_phone,
           driver_name = coalesce(p_driver_name, driver_name), picked_up_at = null
     where id::text = v_offer.target_id and driver_phone is null and status = 'preparing'
     returning to_jsonb(orders.*) into v_row;
  end if;

  if v_row is null then
    update public.dispatch_offers set driver_dismissed_at = now() where id::text = p_offer_id;
    return jsonb_build_object('ok', false, 'reason', 'already_taken');
  end if;

  update public.dispatch_offers set driver_dismissed_at = now() where id::text = p_offer_id;

  return jsonb_build_object('ok', true, 'target_type', v_offer.target_type, 'data', v_row);
end;
$function$;

create or replace function public.dispatch_find_and_offer(p_target_type text, p_target_id text, p_pickup_lat double precision, p_pickup_lng double precision)
 returns boolean
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_driver_phone text;
  v_offer_id text;
  v_pool_size int;
  v_required_tier text;
begin
  if p_pickup_lat is null or p_pickup_lng is null then
    return false;
  end if;

  if not public.is_within_egypt(p_pickup_lat, p_pickup_lng) then
    return false;
  end if;

  select coalesce((value)::int, 3) into v_pool_size
  from public.app_settings where key = 'dispatch_quality_pool_size';
  v_pool_size := greatest(coalesce(v_pool_size, 3), 1);

  if p_target_type = 'ride' then
    select airport_quality_tier into v_required_tier from public.rides where id::text = p_target_id;
  end if;

  with candidates as (
    select dl.driver_phone,
           point(dl.lng, dl.lat) <-> point(p_pickup_lng, p_pickup_lat) as dist
    from public.driver_locations dl
    where dl.is_online = true
      and dl.ride_id is null
      and dl.current_order_id is null
      and dl.updated_at > now() - interval '5 minutes'
      and public.is_within_egypt(dl.lat, dl.lng)
      and (
        p_target_type <> 'order'
        or exists (
          select 1 from (
            select distinct on (phone) phone, vehicle_category
            from public.driver_applications
            where status = 'approved'
            order by phone, created_at desc
          ) da
          where da.phone = dl.driver_phone
            and da.vehicle_category = any(public.required_vehicle_categories_for_order(p_target_id))
        )
      )
      and (
        v_required_tier is null
        or (
          v_required_tier = 'regular'
          and not exists (select 1 from public.driver_quality_tags dqt where dqt.driver_phone = dl.driver_phone)
        )
        or (
          v_required_tier <> 'regular'
          and exists (
            select 1 from public.driver_quality_tags dqt
            where dqt.driver_phone = dl.driver_phone and dqt.tier_id = v_required_tier
          )
        )
      )
      and not exists (
        select 1 from public.dispatch_offers o
        where o.target_type = p_target_type and o.target_id = p_target_id
          and o.driver_phone = dl.driver_phone
      )
    order by dist asc
    limit v_pool_size
  ),
  scored as (
    select c.driver_phone, c.dist,
           (public.driver_performance_score(c.driver_phone) ->> 'score')::numeric as score
    from candidates c
  )
  select s.driver_phone into v_driver_phone
  from scored s
  order by coalesce(s.score, -1) desc, s.dist asc
  limit 1;

  if v_driver_phone is null then
    return false;
  end if;

  v_offer_id := 'do-' || extract(epoch from clock_timestamp())::bigint || '-' || substr(md5(random()::text), 1, 6);
  insert into public.dispatch_offers (id, target_type, target_id, driver_phone, expires_at)
  values (v_offer_id, p_target_type, p_target_id, v_driver_phone, now() + interval '25 seconds');

  return true;
end;
$function$;

-- accept_airport_ride: fixing the pre-existing bug here too — 'modern'
-- was checked via vehicle_year instead of a driver-declared flag (and
-- never selected is_modern at all), unlike every other matching
-- function above. Now unified on the same dynamic tag check.
create or replace function public.accept_airport_ride(p_ride_id uuid, p_driver_phone text, p_driver_name text default null)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', 'extensions'
as $function$
declare
  v_required_cat    text;
  v_required_tier   text;
  v_driver_cat      text;
  v_tier_ok         boolean;
  v_row             jsonb;
begin
  select airport_vehicle_category, airport_quality_tier
    into v_required_cat, v_required_tier
  from public.rides
  where id = p_ride_id and ride_type = 'airport' and status = 'pending' and driver_phone is null;

  if not found then
    return jsonb_build_object('ok', false, 'reason', 'already_taken');
  end if;

  if v_required_cat is not null or v_required_tier is not null then
    select vehicle_category into v_driver_cat
    from public.driver_applications
    where phone = p_driver_phone and status = 'approved'
    order by created_at desc
    limit 1;

    if v_required_cat is not null and v_driver_cat is distinct from v_required_cat then
      return jsonb_build_object('ok', false, 'reason', 'vehicle_category_mismatch');
    end if;

    if v_required_tier is not null then
      if v_required_tier = 'regular' then
        v_tier_ok := not exists (select 1 from public.driver_quality_tags where driver_phone = p_driver_phone);
      else
        v_tier_ok := exists (
          select 1 from public.driver_quality_tags
          where driver_phone = p_driver_phone and tier_id = v_required_tier
        );
      end if;

      if not v_tier_ok then
        return jsonb_build_object('ok', false, 'reason', 'quality_tier_mismatch');
      end if;
    end if;
  end if;

  update public.rides
     set status = 'accepted', driver_phone = p_driver_phone,
         driver_name = coalesce(p_driver_name, driver_name), accepted_at = now()
   where id = p_ride_id and driver_phone is null
   returning to_jsonb(rides.*) into v_row;

  if v_row is null then
    return jsonb_build_object('ok', false, 'reason', 'already_taken');
  end if;

  return jsonb_build_object('ok', true, 'data', v_row);
end;
$function$;

-- ── Read-only driver-profile lookups: additive only (quality_tags added
--    alongside the existing has_ac/is_clean fields, is_modern added for
--    the first time — nothing existing breaks, new tiers show up via
--    quality_tags without another signature change). ──────────────────
drop function if exists public.get_approved_driver_badge(text);
create or replace function public.get_approved_driver_badge(p_driver_phone text)
 returns table(full_name text, driver_photo_url text, vehicle_model text, vehicle_color text, vehicle_year text, has_ac boolean, is_clean boolean, is_modern boolean, quality_tags text[])
 language sql
 security definer
 set search_path to 'public', 'extensions'
as $function$
  select a.full_name, a.driver_photo_url, a.vehicle_model, a.vehicle_color, a.vehicle_year, a.has_ac, a.is_clean, a.is_modern,
         coalesce((select array_agg(dqt.tier_id order by dqt.tier_id) from public.driver_quality_tags dqt where dqt.driver_phone = a.phone), array[]::text[])
    from public.driver_applications a
   where a.phone = p_driver_phone and a.status = 'approved'
   order by a.created_at desc
   limit 1;
$function$;

drop function if exists public.get_approved_driver_detail(text);
create or replace function public.get_approved_driver_detail(p_driver_phone text)
 returns table(full_name text, driver_photo_url text, vehicle_category text, vehicle_model text, vehicle_color text, vehicle_year text, vehicle_reg_number text, vehicle_front_url text, has_ac boolean, is_clean boolean, is_modern boolean, quality_tags text[], wallet_numbers jsonb)
 language sql
 security definer
 set search_path to 'public', 'extensions'
as $function$
  select a.full_name, a.driver_photo_url, a.vehicle_category, a.vehicle_model, a.vehicle_color,
         a.vehicle_year, a.vehicle_reg_number, a.vehicle_front_url, a.has_ac, a.is_clean, a.is_modern,
         coalesce((select array_agg(dqt.tier_id order by dqt.tier_id) from public.driver_quality_tags dqt where dqt.driver_phone = a.phone), array[]::text[]),
         public._dec_wallet_numbers_jsonb(a.wallet_numbers)
    from public.driver_applications a
   where a.phone = p_driver_phone and a.status = 'approved'
   order by a.created_at desc
   limit 1;
$function$;

-- ── Driver self-edit: generic set instead of a hardcoded 3-column allow-list ──
create or replace function public.set_driver_quality_tag(p_phone text, p_tier_id text, p_enabled boolean)
 returns boolean
 language plpgsql
 security definer
 set search_path to 'public', 'extensions'
as $function$
begin
  if not exists (select 1 from public.quality_tiers where id = p_tier_id and is_active) then
    raise exception 'invalid_tier';
  end if;

  if p_enabled then
    insert into public.driver_quality_tags (driver_phone, tier_id) values (p_phone, p_tier_id)
    on conflict do nothing;
  else
    delete from public.driver_quality_tags where driver_phone = p_phone and tier_id = p_tier_id;
  end if;

  return true;
end;
$function$;

create or replace function public.get_driver_quality_tags(p_driver_phone text)
 returns text[]
 language sql
 stable security definer
 set search_path to 'public', 'extensions'
as $function$
  select coalesce(array_agg(tier_id order by tier_id), array[]::text[])
  from public.driver_quality_tags
  where driver_phone = p_driver_phone;
$function$;

-- ── Customer/driver picker UI: the full active tier list, publicly readable ──
create or replace function public.get_active_quality_tiers()
 returns table(id text, label_ar text, label_en text, icon text, price_pct numeric, sort_order int)
 language sql
 stable security definer
 set search_path to 'public', 'extensions'
as $function$
  select id, label_ar, label_en, icon, price_pct, sort_order
  from public.quality_tiers
  where is_active
  order by sort_order, id;
$function$;

-- ── Admin CRUD, modeled on admin_create_coupon's shape ──────────────────
create or replace function public.admin_list_quality_tiers(p_admin_phone text, p_admin_password text)
 returns table(id text, label_ar text, label_en text, icon text, price_pct numeric, is_active boolean, sort_order int)
 language plpgsql
 stable security definer
 set search_path to 'public', 'extensions'
as $function$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;

  return query
    select t.id, t.label_ar, t.label_en, t.icon, t.price_pct, t.is_active, t.sort_order
    from public.quality_tiers t
    order by t.sort_order, t.id;
end;
$function$;

create or replace function public.admin_create_quality_tier(
  p_admin_phone text, p_admin_password text,
  p_id text, p_label_ar text, p_label_en text, p_icon text, p_price_pct numeric, p_sort_order int default 0
) returns boolean
 language plpgsql
 security definer
 set search_path to 'public', 'extensions'
as $function$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  if p_id is null or length(trim(p_id)) = 0 or p_id !~ '^[a-z0-9_]+$' then
    raise exception 'invalid_tier_id';
  end if;

  insert into public.quality_tiers (id, label_ar, label_en, icon, price_pct, sort_order)
  values (lower(trim(p_id)), p_label_ar, p_label_en, coalesce(p_icon, ''), coalesce(p_price_pct, 0), coalesce(p_sort_order, 0));

  return true;
exception when unique_violation then
  return false;
end;
$function$;

create or replace function public.admin_update_quality_tier(
  p_admin_phone text, p_admin_password text,
  p_id text, p_label_ar text, p_label_en text, p_icon text, p_price_pct numeric, p_is_active boolean, p_sort_order int
) returns boolean
 language plpgsql
 security definer
 set search_path to 'public', 'extensions'
as $function$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;

  update public.quality_tiers
     set label_ar = coalesce(p_label_ar, label_ar),
         label_en = coalesce(p_label_en, label_en),
         icon = coalesce(p_icon, icon),
         price_pct = coalesce(p_price_pct, price_pct),
         is_active = coalesce(p_is_active, is_active),
         sort_order = coalesce(p_sort_order, sort_order),
         updated_at = now()
   where id = p_id;

  return found;
end;
$function$;

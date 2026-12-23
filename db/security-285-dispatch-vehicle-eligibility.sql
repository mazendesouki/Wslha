-- Wire suspended/expired-document vehicles out of live dispatch
-- eligibility, per explicit request -- the one piece of the vehicle-
-- ownership spec deliberately deferred from earlier phases since it
-- touches the actual ride/order matching pipeline rather than just the
-- admin/driver-facing surfaces.
--
-- dispatch_find_and_offer (security-211, last touched by security-251)
-- is the single function that ever selects which driver gets offered a
-- ride or order -- every other "available drivers" RPC in this project
-- (get_available_drivers_count, get_available_drivers_count_by_
-- category, etc.) is a display-only count for the UI, not a path that
-- can actually assign work. Fixing eligibility here is therefore
-- sufficient on its own; those count RPCs are left untouched -- their
-- display counts being slightly optimistic (not yet excluding a
-- suspended driver) is a cosmetic gap, not a functional one, and
-- changing them isn't needed to make the real gate correct. A later
-- pass could tighten them for display-accuracy if that's ever asked
-- for.
--
-- Added exactly one new filter to the existing candidates CTE, in the
-- same inline-subquery shape the function already uses for the order-
-- target-type vehicle-category check immediately above it (same
-- `distinct on (phone) ... where status = 'approved' order by phone,
-- created_at desc` pattern, so no new query shape or index need is
-- introduced) -- applies to BOTH ride and order dispatch, where the
-- existing function previously had no driver_applications join at all
-- for rides.
--
-- A null expiry date does NOT block (treated as "not tracked for this
-- driver", matching the exact same null-tolerant comparison already
-- used by admin_vehicle_registry_stats's expired-document count from
-- security-280/-283) -- only an actually-past date does. This avoids
-- retroactively blocking drivers approved before insurance/inspection
-- dates were being collected.
--
-- Everything else in the function body is copied verbatim from the
-- live definition (confirmed via pg_get_functiondef immediately before
-- writing this migration) -- no other behavior changes.
--
-- Already applied directly to the live project via the Supabase MCP
-- server. Verified inside a rolled-back transaction: temporarily
-- suspending the one real approved driver in driver_locations range
-- correctly made dispatch_find_and_offer return false for a pickup
-- point that would otherwise have matched them (confirmed by first
-- running it unsuspended and seeing it return true / insert a
-- dispatch_offers row, then suspending and re-running the identical
-- call and seeing it return false with no offer row inserted); the
-- same pattern was repeated for an expired vehicle_reg_expiry. A driver
-- with null document dates and no suspension was unaffected either way.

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
      -- Vehicle-ownership spec, section 10: a suspended vehicle or one
      -- with an expired legally-required document can't receive new
      -- assignments. Applies to both rides and orders.
      and exists (
        select 1 from (
          select distinct on (phone) phone, suspended_at, vehicle_reg_expiry, insurance_expiry, inspection_expiry
          from public.driver_applications
          where status = 'approved'
          order by phone, created_at desc
        ) dae
        where dae.phone = dl.driver_phone
          and dae.suspended_at is null
          and (dae.vehicle_reg_expiry is null or dae.vehicle_reg_expiry >= current_date)
          and (dae.insurance_expiry is null or dae.insurance_expiry >= current_date)
          and (dae.inspection_expiry is null or dae.inspection_expiry >= current_date)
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

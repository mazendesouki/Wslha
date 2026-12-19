-- architecture-audit-2026-12-17.md §6.5/Phase 2 (items 7 and 8).
--
-- Item 7: the "credit a coupon discount to the wallet, then log it"
-- two-statement block (add_wallet_balance + wallet_transactions insert)
-- was copy-pasted identically inside both _apply_first_order_coupon() and
-- _redeem_ride_coupon_on_completion(), differing only in
-- phone/amount/reference_id/note. Extracted verbatim into
-- _credit_coupon_discount(), both callers updated to call it. No logic
-- change -- same statements, same generated id format.
--
-- Item 8: _award_loyalty_points() and sync_driver_modern_tag() had their
-- trigger bodies inlined directly in the trigger function. Extracted into
-- explicit, independently-callable functions
-- (award_loyalty_points_for_completion, sync_driver_modern_tag_for) so the
-- logic is testable/callable outside a trigger context; the triggers
-- themselves keep the exact same events/WHEN-gating and are now thin
-- wrappers that derive the same values from NEW/OLD and delegate.
--
-- Already applied directly to the live project via the Supabase MCP server
-- (tracked-history record, same convention as other db/security-*.sql
-- files). Both extractions were verified with live dry-run tests before
-- being treated as safe:
--   - _credit_coupon_discount(): called directly inside a rolled-back
--     transaction against a real wallet, confirmed the balance and
--     wallet_transactions row were correct, then rolled back.
--   - award_loyalty_points_for_completion() / sync_driver_modern_tag_for():
--     each verified two ways -- (a) called directly with explicit
--     arguments, and (b) exercised through its *actual* trigger by
--     creating a temporary table literally named `rides`/`orders`/
--     `driver_applications` (Postgres transparently shadows the real
--     table with a session-local temp table of the same name, inside a
--     transaction that was rolled back at the end -- the real tables were
--     never touched) with only the one trigger under test attached, to
--     confirm the trigger-wrapper's derived values and the extracted
--     function's behavior match, including the "don't double-award on an
--     unrelated update after completion" and the modern-tag add/remove
--     paths. A final check confirmed zero rows were left behind in any
--     real table by this testing.
--
-- Item 6 (merging the duplicated driver-eligibility logic across
-- accept_dispatch_offer/accept_missed_request/get_my_pending_offer(s)) was
-- investigated but NOT applied here: the four functions are not just
-- copy-pasted, they encode real behavioral differences (e.g.
-- accept_missed_request has no delivery-vehicle exclusion check and no
-- vehicle_rates category fallback that accept_dispatch_offer has; the two
-- "pending offers" listing functions don't apply the category/tier
-- eligibility check at all). Unifying them would be a product decision
-- about which behavior is correct, not a safe mechanical refactor -- see
-- the follow-up chat message for the full breakdown.

create or replace function public._credit_coupon_discount(
  p_phone text,
  p_amount numeric,
  p_reference_id text,
  p_note text
) returns void
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
begin
  perform public.add_wallet_balance(p_phone, p_amount);
  insert into public.wallet_transactions (id, phone, amount, type, reference_id, note, created_at)
  values (
    'wtx-coupon-' || extract(epoch from now())::bigint || '-' || substr(md5(random()::text), 1, 6),
    p_phone, p_amount, 'coupon_discount', p_reference_id, p_note, now()
  );
end;
$function$;

create or replace function public._apply_first_order_coupon(p_phone text, p_service_type text, p_reference_id text, p_amount numeric)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare
  v_prior_count int;
  v_c record;
  v_uses int;
  v_discount numeric;
begin
  if p_phone is null or p_amount is null or p_amount <= 0 then return; end if;

  select
    (select count(*) from public.rides  where customer_phone = p_phone and id::text <> p_reference_id) +
    (select count(*) from public.orders where customer_phone = p_phone and id::text <> p_reference_id)
  into v_prior_count;
  if v_prior_count > 0 then return; end if;

  select * into v_c from public.coupons
   where active and auto_apply_first_order
     and (expires_at is null or expires_at > now())
     and (applies_to = 'all' or applies_to = p_service_type)
     and min_amount <= p_amount
   order by created_at asc
   limit 1;
  if v_c.id is null then return; end if;

  select count(*) into v_uses from public.coupon_redemptions r where r.coupon_id = v_c.id;
  if v_c.usage_limit is not null and v_uses >= v_c.usage_limit then return; end if;

  if v_c.discount_type = 'percent' then
    v_discount := p_amount * v_c.discount_value / 100.0;
    if v_c.max_discount is not null then v_discount := least(v_discount, v_c.max_discount); end if;
  else
    v_discount := v_c.discount_value;
  end if;
  v_discount := least(v_discount, p_amount);
  v_discount := round(v_discount, 2);
  if v_discount <= 0 then return; end if;

  insert into public.coupon_redemptions (coupon_id, phone, service_type, reference_id, discount_amount)
  values (v_c.id, p_phone, p_service_type, p_reference_id, v_discount)
  on conflict (service_type, reference_id) do nothing;
  if not found then return; end if;

  perform public._credit_coupon_discount(p_phone, v_discount, p_reference_id, 'خصم ترحيبي تلقائي (' || v_c.code || ') لأول رحلة/طلب');
exception when unique_violation then
  return;
end;
$function$;

create or replace function public._redeem_ride_coupon_on_completion()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v_check record;
begin
  if new.status = 'completed' and old.status is distinct from 'completed' and new.coupon_code is not null then
    begin
      if exists (
        select 1 from public.coupon_redemptions
        where service_type = 'ride' and reference_id = new.id::text
      ) then
        return new;
      end if;

      select * into v_check from public._check_coupon(new.coupon_code, new.customer_phone, new.fare::numeric, 'ride');
      if v_check.ok then
        insert into public.coupon_redemptions (coupon_id, phone, service_type, reference_id, discount_amount)
        values (v_check.coupon_id, new.customer_phone, 'ride', new.id::text, v_check.discount_amount);

        perform public._credit_coupon_discount(new.customer_phone, v_check.discount_amount, new.id::text, 'خصم كود ' || upper(trim(new.coupon_code)));
      end if;
    exception when others then
      null;
    end;
  end if;
  return new;
end;
$function$;

create or replace function public.award_loyalty_points_for_completion(
  p_phone text,
  p_amount numeric,
  p_point_tx_id text,
  p_reference_id text
) returns void
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_enabled text;
  v_rate numeric;
  v_phone text;
  v_points int;
  v_inserted text;
begin
  select value into v_enabled from public.app_settings where key = 'feature_loyalty_enabled';
  if coalesce(v_enabled, 'true') <> 'true' then return; end if;

  if p_phone is null or coalesce(p_amount, 0) <= 0 then return; end if;

  select phone into v_phone from public.accounts
   where phone in (p_phone,
                   case when p_phone like '+20%' then '0'||substr(p_phone,4) else p_phone end,
                   case when p_phone like '0%'   then '+2'||p_phone           else p_phone end)
   limit 1;
  if v_phone is null then return; end if;

  v_rate := public._pricing_setting_num('loyalty_earn_rate', 0.1, 0);
  v_points := floor(p_amount * v_rate)::int;
  if v_points <= 0 then return; end if;

  begin
    insert into public.point_transactions (id, phone, points, type, reference_id, created_at)
    values (p_point_tx_id, v_phone, v_points, 'earned', p_reference_id, now())
    on conflict (id) do nothing
    returning id into v_inserted;

    if v_inserted is not null then
      perform public.add_points_balance(v_phone, v_points);
    end if;
  exception when others then
    null;
  end;
end;
$function$;

create or replace function public._award_loyalty_points()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
begin
  if tg_table_name = 'rides' then
    if new.status <> 'completed' or old.status = 'completed' then return new; end if;
    perform public.award_loyalty_points_for_completion(new.customer_phone, new.fare, 'pts-ride-' || new.id, new.id::text);
  elsif tg_table_name = 'orders' then
    if new.status <> 'delivered' or old.status = 'delivered' then return new; end if;
    perform public.award_loyalty_points_for_completion(new.customer_phone, new.total, 'pts-order-' || new.id, new.id::text);
  end if;
  return new;
end;
$function$;

create or replace function public.sync_driver_modern_tag_for(
  p_phone text,
  p_vehicle_year int,
  p_vehicle_category text
) returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_eligible boolean;
begin
  v_eligible := p_vehicle_year is not null
    and coalesce(p_vehicle_category, '') not in ('motorcycle', 'cargo', 'box_truck', 'flatbed')
    and p_vehicle_year >= public.get_min_vehicle_year();

  if v_eligible then
    insert into public.driver_quality_tags (driver_phone, tier_id) values (p_phone, 'modern')
    on conflict do nothing;
  else
    delete from public.driver_quality_tags where driver_phone = p_phone and tier_id = 'modern';
  end if;
end;
$function$;

create or replace function public.sync_driver_modern_tag()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if tg_op = 'INSERT' or new.vehicle_year is distinct from old.vehicle_year or new.vehicle_category is distinct from old.vehicle_category then
    perform public.sync_driver_modern_tag_for(new.phone, new.vehicle_year, new.vehicle_category);
  end if;

  return new;
end;
$function$;

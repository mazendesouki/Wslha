-- وصّلها — Customer Intelligence, module 2: Customer Loyalty Tiers.
--
-- The existing loyalty system (security-110/183) is purely mechanical:
-- earn points automatically per completed ride/order, redeem for
-- wallet cashback — no recognition layer at all for a customer who's
-- been genuinely loyal over time. This adds a tier classification
-- (Bronze/Silver/Gold/Platinum) for display/gamification purposes
-- only — it does NOT touch earn rates, redeem rates, or any wallet/
-- points balance logic, so there is no financial decision buried in
-- this migration (consistent with this project's practice of treating
-- any earn/redeem-rate change as a separate, explicitly-confirmed
-- financial change, not bundled into a display feature).
--
-- Deliberately based on LIFETIME POINTS EARNED (sum of positive
-- point_transactions rows), not points.total_points (the current
-- redeemable balance) — a customer's tier must never drop just because
-- they redeemed points, or the "reward" would actively discourage
-- redeeming, defeating the point of the loyalty program. Verified this
-- reconciles exactly against real data before building: for all 3 real
-- point-earning accounts, lifetime-earned minus lifetime-redeemed
-- matches points.total_points exactly (e.g. 01143370822: 272 earned -
-- 100 redeemed = 172, matching their real current balance).
--
-- Tier thresholds are admin-configurable via app_settings, same
-- pattern as every other configurable threshold in this project.
--
-- Safe to re-run.
set search_path = public, extensions;

insert into public.app_settings (key, value) values
  ('loyalty_tier_silver_min', '50'),
  ('loyalty_tier_gold_min', '200'),
  ('loyalty_tier_platinum_min', '500')
on conflict (key) do nothing;

create or replace function public.customer_loyalty_tier(p_customer_phone text)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public', 'extensions'
as $$
declare
  v_silver_min numeric;
  v_gold_min numeric;
  v_platinum_min numeric;
  v_lifetime numeric;
  v_tier text;
  v_next_tier text;
  v_points_to_next numeric;
begin
  if p_customer_phone is null or p_customer_phone = '' then
    return jsonb_build_object('lifetime_points', 0, 'tier', 'bronze', 'next_tier', null, 'points_to_next_tier', null);
  end if;

  select coalesce((value)::numeric, 50) into v_silver_min
  from public.app_settings where key = 'loyalty_tier_silver_min';
  v_silver_min := coalesce(v_silver_min, 50);

  select coalesce((value)::numeric, 200) into v_gold_min
  from public.app_settings where key = 'loyalty_tier_gold_min';
  v_gold_min := coalesce(v_gold_min, 200);

  select coalesce((value)::numeric, 500) into v_platinum_min
  from public.app_settings where key = 'loyalty_tier_platinum_min';
  v_platinum_min := coalesce(v_platinum_min, 500);

  select coalesce(sum(points), 0) into v_lifetime
  from public.point_transactions
  where phone = p_customer_phone and points > 0;

  v_tier := case
    when v_lifetime >= v_platinum_min then 'platinum'
    when v_lifetime >= v_gold_min then 'gold'
    when v_lifetime >= v_silver_min then 'silver'
    else 'bronze'
  end;

  v_next_tier := case v_tier
    when 'bronze' then 'silver'
    when 'silver' then 'gold'
    when 'gold' then 'platinum'
    else null
  end;

  v_points_to_next := case v_next_tier
    when 'silver' then v_silver_min - v_lifetime
    when 'gold' then v_gold_min - v_lifetime
    when 'platinum' then v_platinum_min - v_lifetime
    else null
  end;

  return jsonb_build_object(
    'lifetime_points', v_lifetime,
    'tier', v_tier,
    'next_tier', v_next_tier,
    'points_to_next_tier', v_points_to_next
  );
end;
$$;

-- وصّلها — Follow-up to security-232: sometimes it's the assigned driver,
-- not the merchant, who collects a wallet payment from the customer (the
-- driver then settles with the merchant separately, outside the app).
-- The merchant's wallet numbers already show at checkout (security-232);
-- this adds the same thing for the driver, but only becomes relevant once
-- a driver is actually assigned to the order — the customer already saw
-- the merchant's number at checkout, and the driver's number becomes an
-- additional option on the order tracking screen once the driver accepts.
--
-- Driver wallet numbers are self-declared, same honesty-only pattern as
-- has_ac/is_clean/is_modern (update_driver_quality_flag) — no server-side
-- way to verify a phone number actually belongs to that wallet.
--
-- get_order_driver_wallet_numbers is ownership-gated (verifies the caller
-- is actually this order's customer) rather than a bare phone-keyed
-- lookup, same convention as every other get_* RPC added this session —
-- driver_applications itself has no anon SELECT grant at all, so this is
-- the only way to read it from the client regardless.
--
-- Safe to re-run (ADD COLUMN IF NOT EXISTS; CREATE OR REPLACE FUNCTION).
set search_path = public, extensions;

alter table public.driver_applications
  add column if not exists wallet_numbers jsonb;

create or replace function public.driver_set_wallet_numbers(p_driver_phone text, p_wallet_numbers jsonb)
returns boolean
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_rows int; v_clean jsonb := '{}'::jsonb; v_key text; v_val text;
begin
  if p_wallet_numbers is not null then
    for v_key, v_val in select * from jsonb_each_text(p_wallet_numbers)
    loop
      if v_key not in ('vodafone', 'orange', 'etisalat', 'instapay') then
        raise exception 'invalid_wallet_provider: %', v_key;
      end if;
      if v_val is not null and length(trim(v_val)) > 0 then
        v_clean := v_clean || jsonb_build_object(v_key, trim(v_val));
      end if;
    end loop;
  end if;

  update public.driver_applications set wallet_numbers = nullif(v_clean, '{}'::jsonb) where phone = p_driver_phone;
  get diagnostics v_rows = row_count;
  return v_rows > 0;
end;
$$;

create or replace function public.get_order_driver_wallet_numbers(p_order_id uuid, p_customer_phone text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_variants text[] := array[
    p_customer_phone,
    case when p_customer_phone like '+20%' then '0'||substr(p_customer_phone,4) else p_customer_phone end,
    case when p_customer_phone like '0%'   then '+2'||p_customer_phone           else p_customer_phone end
  ];
  v_driver_phone text;
  v_wallets jsonb;
begin
  select driver_phone into v_driver_phone
    from public.orders
   where id = p_order_id and customer_phone = any(v_variants);

  if v_driver_phone is null then
    return null;
  end if;

  select wallet_numbers into v_wallets
    from public.driver_applications
   where phone = v_driver_phone
   order by created_at desc
   limit 1;

  return v_wallets;
end;
$$;

grant execute on function public.driver_set_wallet_numbers(text, jsonb) to anon, authenticated;
grant execute on function public.get_order_driver_wallet_numbers(uuid, text) to anon, authenticated;

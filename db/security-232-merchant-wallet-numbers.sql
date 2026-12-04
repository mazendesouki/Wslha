-- وصّلها — Merchant-requested: when a customer picks "محفظة" (mobile
-- wallet) as the payment method at store checkout, show them which
-- wallet provider(s) the merchant actually accepts and the merchant's
-- number for the one they pick — today "محفظة" is just a payment-method
-- label with no number behind it at all (confirmed: stores has no
-- wallet-related column, checkout_sheet.dart never shows one).
--
-- Merchant configures their own numbers per provider (any left blank
-- just don't show up as an option to the customer); the provider+number
-- the customer actually used is snapshotted onto the order itself
-- (orders.payment_wallet_provider/_number) so order history stays
-- accurate even if the merchant changes their number later.
--
-- Provider set: Vodafone Cash / Orange Cash / Etisalat Cash / InstaPay —
-- matches wallet.astro's existing top-up page (vodafone/instapay) plus
-- the other two common Egyptian mobile-wallet providers. Easy to extend:
-- just widen the check constraint and the clients' provider list.
--
-- Safe to re-run (ADD COLUMN IF NOT EXISTS; CREATE OR REPLACE FUNCTION).
set search_path = public, extensions;

alter table public.stores
  add column if not exists wallet_numbers jsonb;

alter table public.orders
  add column if not exists payment_wallet_provider text,
  add column if not exists payment_wallet_number text;

create or replace function public.merchant_set_wallet_numbers(
  p_merchant_phone text, p_store_id text, p_wallet_numbers jsonb
)
returns boolean
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_owns boolean; v_rows int; v_clean jsonb := '{}'::jsonb;
  v_key text; v_val text;
  v_merchant_variants text[] := array[
    p_merchant_phone,
    case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
    case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end
  ];
begin
  select exists(select 1 from public.stores where id = p_store_id and owner_phone = any(v_merchant_variants)) into v_owns;
  if not v_owns then raise exception 'not_your_store'; end if;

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

  update public.stores set wallet_numbers = nullif(v_clean, '{}'::jsonb) where id = p_store_id;
  get diagnostics v_rows = row_count;
  return v_rows > 0;
end;
$$;

grant execute on function public.merchant_set_wallet_numbers(text, text, jsonb) to anon, authenticated;

-- وصّلها — "strict protection": encrypt payment/bank account numbers at
-- rest + add input guards on wallet/payment RPCs.
--
-- Confirmed before this migration: public.stores and public.app_settings
-- both have a wide-open anon/authenticated SELECT grant (stores: public
-- store listing, security-171; app_settings: never locked down) — so
-- stores.wallet_numbers (merchant's own Vodafone/Orange/Etisalat/InstaPay
-- numbers) and app_settings' company_wallet_*/company_bank_account rows
-- were both readable in PLAINTEXT by any anonymous REST call, no auth at
-- all, just `select * from stores` / `select * from app_settings`. Not a
-- theoretical risk — a live, exploitable leak of real payment numbers.
-- driver_applications.wallet_numbers is already SELECT-locked (security-122)
-- but is encrypted here too for defense-in-depth and consistency, since it
-- holds the exact same kind of data.
--
-- Approach: BEFORE INSERT/UPDATE triggers transparently encrypt these
-- columns no matter which RPC or code path writes them (merchant_set_
-- wallet_numbers, driver_set_wallet_numbers, admin_set_setting, the
-- raw client-side insert into orders at checkout, ...) — this covers every
-- existing and future write path without having to touch each one. Only
-- the read side needs updating, in the handful of functions that return
-- these columns to a legitimate recipient (decrypt there), plus two new
-- decrypting RPCs for the two spots that used to read the raw column
-- directly (checkout's merchant-number display, merchant's own settings
-- screen).
--
-- Key storage: a random 32-byte key generated once and stored in Supabase
-- Vault (same pattern as security-25's push_trigger_secret) — never
-- appears in any SQL file, never leaves the database. Ciphertext is
-- tagged with a "v1:" prefix so encrypt/decrypt are idempotent (safe to
-- re-run this file, safe to run the backfill UPDATEs more than once) and
-- so decrypt can pass through any already-plaintext legacy value
-- untouched instead of erroring, as a safety net.
--
-- Safe to re-run (CREATE OR REPLACE FUNCTION; DO-block guarded triggers
-- and vault secret creation; backfill UPDATEs are no-ops on already
-- encrypted values).
set search_path = public, extensions;

-- ── 1) encryption key (Supabase Vault, generated once) ──────────────────
do $$
begin
  if not exists (select 1 from vault.secrets where name = 'payment_data_key') then
    perform vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'payment_data_key');
  end if;
end;
$$;

create or replace function public._payment_enc_key()
returns text
language sql
stable
security definer
set search_path = public, extensions, vault
as $$
  select decrypted_secret from vault.decrypted_secrets where name = 'payment_data_key' limit 1;
$$;
revoke all on function public._payment_enc_key() from public, anon, authenticated;

-- ── 2) encrypt/decrypt helpers (single values + flat text-valued jsonb) ─
create or replace function public._enc_payment_value(p_val text)
returns text
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  if p_val is null or length(trim(p_val)) = 0 then return p_val; end if;
  if p_val like 'v1:%' then return p_val; end if; -- already encrypted, idempotent
  return 'v1:' || encode(extensions.pgp_sym_encrypt(p_val, public._payment_enc_key()), 'base64');
end;
$$;
revoke all on function public._enc_payment_value(text) from public, anon, authenticated;

create or replace function public._dec_payment_value(p_val text)
returns text
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  if p_val is null then return null; end if;
  if p_val like 'v1:%' then
    return extensions.pgp_sym_decrypt(decode(substring(p_val from 4), 'base64'), public._payment_enc_key());
  end if;
  return p_val; -- legacy plaintext safety net, should not occur after backfill
exception when others then
  return null; -- corrupt/foreign ciphertext should never surface raw to a caller
end;
$$;
revoke all on function public._dec_payment_value(text) from public, anon, authenticated;

create or replace function public._enc_wallet_numbers_jsonb(p_json jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare v_out jsonb := '{}'::jsonb; v_key text; v_val text;
begin
  if p_json is null then return null; end if;
  for v_key, v_val in select * from jsonb_each_text(p_json)
  loop
    v_out := v_out || jsonb_build_object(v_key, public._enc_payment_value(v_val));
  end loop;
  return v_out;
end;
$$;
revoke all on function public._enc_wallet_numbers_jsonb(jsonb) from public, anon, authenticated;

create or replace function public._dec_wallet_numbers_jsonb(p_json jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare v_out jsonb := '{}'::jsonb; v_key text; v_val text;
begin
  if p_json is null then return null; end if;
  for v_key, v_val in select * from jsonb_each_text(p_json)
  loop
    v_out := v_out || jsonb_build_object(v_key, public._dec_payment_value(v_val));
  end loop;
  return v_out;
end;
$$;
revoke all on function public._dec_wallet_numbers_jsonb(jsonb) from public, anon, authenticated;

-- ── 3) transparent write-side encryption (triggers) ─────────────────────
create or replace function public._trg_encrypt_stores_wallet_numbers()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  new.wallet_numbers := public._enc_wallet_numbers_jsonb(new.wallet_numbers);
  return new;
end;
$$;
drop trigger if exists trg_encrypt_stores_wallet_numbers on public.stores;
create trigger trg_encrypt_stores_wallet_numbers
  before insert or update of wallet_numbers on public.stores
  for each row execute function public._trg_encrypt_stores_wallet_numbers();

create or replace function public._trg_encrypt_driver_apps_wallet_numbers()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  new.wallet_numbers := public._enc_wallet_numbers_jsonb(new.wallet_numbers);
  return new;
end;
$$;
drop trigger if exists trg_encrypt_driver_apps_wallet_numbers on public.driver_applications;
create trigger trg_encrypt_driver_apps_wallet_numbers
  before insert or update of wallet_numbers on public.driver_applications
  for each row execute function public._trg_encrypt_driver_apps_wallet_numbers();

create or replace function public._trg_encrypt_orders_payment_wallet_number()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  new.payment_wallet_number := public._enc_payment_value(new.payment_wallet_number);
  return new;
end;
$$;
drop trigger if exists trg_encrypt_orders_payment_wallet_number on public.orders;
create trigger trg_encrypt_orders_payment_wallet_number
  before insert or update of payment_wallet_number on public.orders
  for each row execute function public._trg_encrypt_orders_payment_wallet_number();

create or replace function public._trg_encrypt_app_settings_payment_value()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  if new.key in ('company_wallet_vodafone', 'company_wallet_orange', 'company_wallet_etisalat',
                 'company_wallet_instapay', 'company_bank_account') then
    new.value := public._enc_payment_value(new.value);
  end if;
  return new;
end;
$$;
drop trigger if exists trg_encrypt_app_settings_payment_value on public.app_settings;
create trigger trg_encrypt_app_settings_payment_value
  before insert or update of value on public.app_settings
  for each row execute function public._trg_encrypt_app_settings_payment_value();

-- ── 4) backfill existing plaintext rows (idempotent, re-run safe) ──────
update public.stores set wallet_numbers = wallet_numbers where wallet_numbers is not null;
update public.driver_applications set wallet_numbers = wallet_numbers where wallet_numbers is not null;
update public.orders set payment_wallet_number = payment_wallet_number where payment_wallet_number is not null;
update public.app_settings set value = value
 where key in ('company_wallet_vodafone', 'company_wallet_orange', 'company_wallet_etisalat',
               'company_wallet_instapay', 'company_bank_account')
   and value is not null;

-- ── 5) read-side decryption in every RPC that returns these columns ────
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

  return public._dec_wallet_numbers_jsonb(v_wallets);
end;
$$;

drop function if exists public.get_approved_driver_detail(text);
create function public.get_approved_driver_detail(p_driver_phone text)
returns table(
  full_name text, driver_photo_url text, vehicle_category text, vehicle_model text,
  vehicle_color text, vehicle_year text, vehicle_reg_number text, vehicle_front_url text,
  has_ac boolean, is_clean boolean, wallet_numbers jsonb
)
language sql
security definer
set search_path = public, extensions
as $$
  select full_name, driver_photo_url, vehicle_category, vehicle_model, vehicle_color,
         vehicle_year, vehicle_reg_number, vehicle_front_url, has_ac, is_clean,
         public._dec_wallet_numbers_jsonb(wallet_numbers)
    from public.driver_applications
   where phone = p_driver_phone and status = 'approved'
   order by created_at desc
   limit 1;
$$;
grant execute on function public.get_approved_driver_detail(text) to anon, authenticated;

create or replace function public.get_company_payment_numbers()
returns jsonb
language sql
stable
security definer
set search_path = public, extensions
as $$
  select coalesce(jsonb_object_agg(short_key, public._dec_payment_value(value)), '{}'::jsonb)
    from (
      select
        case key
          when 'company_wallet_vodafone' then 'vodafone'
          when 'company_wallet_orange'   then 'orange'
          when 'company_wallet_etisalat' then 'etisalat'
          when 'company_wallet_instapay' then 'instapay'
          when 'company_bank_account'    then 'bank'
        end as short_key,
        value
      from public.app_settings
      where key in ('company_wallet_vodafone', 'company_wallet_orange', 'company_wallet_etisalat', 'company_wallet_instapay', 'company_bank_account')
        and value is not null and length(trim(value)) > 0
    ) s;
$$;

create or replace function public.get_my_driver_application(p_phone text)
returns setof public.driver_applications
language plpgsql
security definer
set search_path = public, extensions
as $$
declare r public.driver_applications;
begin
  select * into r from public.driver_applications
   where phone = p_phone
   order by created_at desc
   limit 1;

  if r.phone is null then
    return;
  end if;

  r.wallet_numbers := public._dec_wallet_numbers_jsonb(r.wallet_numbers);
  return next r;
end;
$$;

-- New: checkout (any customer, unauthenticated) needs to see a store's own
-- numbers to pay — same exposure the feature always had, just no longer
-- bulk-scrapable in plaintext via a raw `select * from stores`.
create or replace function public.get_store_wallet_numbers(p_store_id text)
returns jsonb
language sql
stable
security definer
set search_path = public, extensions
as $$
  select public._dec_wallet_numbers_jsonb(wallet_numbers) from public.stores where id = p_store_id;
$$;
grant execute on function public.get_store_wallet_numbers(text) to anon, authenticated;

-- New: merchant's own settings screen, so they can see/edit what they
-- already saved — ownership-gated the same way merchant_set_wallet_numbers
-- (security-232) is.
create or replace function public.merchant_get_wallet_numbers(p_merchant_phone text, p_store_id text)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_wallets jsonb;
  v_merchant_variants text[] := array[
    p_merchant_phone,
    case when p_merchant_phone like '+20%' then '0'||substr(p_merchant_phone,4) else p_merchant_phone end,
    case when p_merchant_phone like '0%'   then '+2'||p_merchant_phone           else p_merchant_phone end
  ];
begin
  select wallet_numbers into v_wallets
    from public.stores
   where id = p_store_id and owner_phone = any(v_merchant_variants);

  return public._dec_wallet_numbers_jsonb(v_wallets);
end;
$$;
grant execute on function public.merchant_get_wallet_numbers(text, text) to anon, authenticated;

-- ── 6) strict schema validation on wallet/payment RPCs ──────────────────
-- A hard length cap on self-declared wallet numbers (merchant/driver) —
-- defends against garbage/abuse input; Egyptian phone numbers and IBANs
-- both comfortably fit under 40 chars.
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
      if v_val is not null and length(trim(v_val)) > 40 then
        raise exception 'wallet_number_too_long: %', v_key;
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
      if v_val is not null and length(trim(v_val)) > 40 then
        raise exception 'wallet_number_too_long: %', v_key;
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

-- add_wallet_balance (security-241) had no input guards at all — this is
-- the single choke point every balance mutation goes through, so a null
-- phone or null amount here would either silently no-op (wasteful) or, for
-- a malformed phone, upsert a stray wallets row for a non-account phone.
create or replace function public.add_wallet_balance(p_phone text, p_amount numeric)
returns numeric
language plpgsql
security definer
set search_path = public, extensions
as $$
declare v_new numeric;
begin
  if p_phone is null or length(trim(p_phone)) = 0 then
    raise exception 'invalid_phone';
  end if;
  if p_amount is null then
    raise exception 'invalid_amount';
  end if;

  insert into public.wallets (phone, balance, updated_at)
  values (p_phone, p_amount, now())
  on conflict (phone)
  do update set balance = public.wallets.balance + excluded.balance,
                updated_at = now()
  returning balance into v_new;

  perform realtime.send(jsonb_build_object('phone', p_phone), 'update', 'wallet-updates', false);

  return v_new;
end;
$$;

-- CHECK constraint on orders.payment_wallet_provider — defense in depth
-- alongside the client-side provider list, consistent with the jsonb-key
-- validation merchant_set_wallet_numbers/driver_set_wallet_numbers already do.
do $$
begin
  if not exists (
    select 1 from pg_constraint where conname = 'orders_payment_wallet_provider_check'
  ) then
    alter table public.orders
      add constraint orders_payment_wallet_provider_check
      check (payment_wallet_provider is null or payment_wallet_provider in ('vodafone', 'orange', 'etisalat', 'instapay'));
  end if;
end;
$$;

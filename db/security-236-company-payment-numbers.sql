-- وصّلها — Phase 2 of the wallet/financial-dashboard redesign: a driver
-- who owes the company money (driver_cash_reminders, security-92) can now
-- see exactly where to send it — the company's own collection wallet
-- numbers, admin-configurable. Settlement itself stays admin-confirmed
-- (admin_settle_cash_reminder already exists and is unchanged) — this is
-- purely "show the driver where to pay", the same manual-transfer pattern
-- already built this session for merchant/driver wallet numbers
-- (security-232/233).
--
-- Stored as individual app_settings keys (company_wallet_vodafone/orange/
-- etisalat/instapay, company_bank_account), matching this table's existing
-- flat key/value convention (commission_ride, etc.) rather than a new
-- table or a jsonb blob — app_settings already has a generic admin-gated
-- writer (admin_set_setting), so no new write RPC is needed, only a read
-- one (app_settings itself has no anon/authenticated SELECT grant at all).
--
-- Safe to re-run (CREATE OR REPLACE FUNCTION).
set search_path = public, extensions;

create or replace function public.get_company_payment_numbers()
returns jsonb
language sql
stable
security definer
set search_path = public, extensions
as $$
  select coalesce(jsonb_object_agg(short_key, value), '{}'::jsonb)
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

grant execute on function public.get_company_payment_numbers() to anon, authenticated;

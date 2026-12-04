-- وصّلها — the driver couldn't find "the company's payment history, amounts
-- due, payment dates, or the pay-now button" because:
--   1. get_driver_active_cash_reminders (security-92) only ever returns
--      UNSETTLED rows, and the wallet screen hides the whole section when
--      that list is empty — so a driver with nothing currently due, or
--      whose only reminders are already settled, sees no section at all
--      and no way to check past dues.
--   2. Both existing driver_cash_reminders rows already have settled=true,
--      so right now EVERY driver gets an empty list from that RPC.
--   3. get_driver_active_cash_reminders (and admin_create_cash_reminder's
--      driver lookup) matched driver_phone with a plain `=`, not the
--      +20/0 phone-variant matching every other driver-facing RPC this
--      session added uses — a latent bug if the phone was ever typed in
--      a different format than the app's own session.phone.
--
-- Fixes (2) is just real admin-entered data staying as-is — nothing to
-- migrate. Fixes (1) with a new history RPC (settled + unsettled, so the
-- wallet screen can show a persistent "دفعات الشركة" section instead of
-- one that disappears), and (3) by adding the same variant matching here.
--
-- Safe to re-run (CREATE OR REPLACE FUNCTION).
set search_path = public, extensions;

create or replace function public.get_driver_active_cash_reminders(p_driver_phone text)
returns table(id uuid, amount numeric, note text, created_at timestamptz, due_at timestamptz)
language sql
stable
security definer
set search_path = public, extensions
as $$
  select id, amount, note, created_at, due_at
    from public.driver_cash_reminders
   where driver_phone = any(array[
           p_driver_phone,
           case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end,
           case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end
         ])
     and not settled
   order by created_at desc;
$$;

grant execute on function public.get_driver_active_cash_reminders(text) to anon, authenticated;

create or replace function public.get_driver_cash_reminders_history(p_driver_phone text, p_limit int default 50)
returns table(id uuid, amount numeric, note text, created_at timestamptz, due_at timestamptz, settled boolean, settled_at timestamptz)
language sql
stable
security definer
set search_path = public, extensions
as $$
  select id, amount, note, created_at, due_at, settled, settled_at
    from public.driver_cash_reminders
   where driver_phone = any(array[
           p_driver_phone,
           case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end,
           case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end
         ])
   order by created_at desc
   limit greatest(coalesce(p_limit, 50), 1);
$$;

grant execute on function public.get_driver_cash_reminders_history(text, int) to anon, authenticated;

-- وصّلها — automates the "دفعات الشركة" cash-commission dues instead of
-- requiring an admin to create each driver_cash_reminders row by hand:
-- "the schedule of the amounts due and required to be paid monthly and the
-- monthly percentage and alerts in this regard."
--
-- Background: settle_ride_commission/settle_order_commission (security-02/
-- 235) credit the driver's in-app wallet with the NET amount (fare minus
-- commission) and the platform's wallet with the commission, for EVERY
-- completed ride/order regardless of payment method. For a cash-paid trip
-- the driver physically collected the FULL fare from the customer, so the
-- commission portion was never actually handed over — that's exactly what
-- driver_cash_reminders already tracks, previously only via an admin
-- manually creating a reminder (admin_create_cash_reminder, security-92).
--
-- This adds a monthly cron job that, on the 1st of each month, sums the
-- previous month's commission from cash-paid rides/orders per driver and
-- auto-creates the reminder — the existing daily escalate_cash_reminders
-- job (security-92/146, unchanged) then handles the advance/overdue alerts
-- exactly as it already does for admin-created ones.
--
-- Safe to re-run (idempotent column add, CREATE OR REPLACE FUNCTION, and
-- cron.schedule's own "if not exists" guard below).
set search_path = public, extensions;

alter table public.driver_cash_reminders add column if not exists period_start date;

-- One auto-generated reminder per driver per month — re-running the
-- generator for a month that's already been processed is a no-op per
-- driver, not a duplicate charge.
create unique index if not exists driver_cash_reminders_driver_period_uq
  on public.driver_cash_reminders (driver_phone, period_start)
  where period_start is not null;

create or replace function public.generate_monthly_cash_dues(p_period_start date default null)
returns int
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_start  timestamptz;
  v_end    timestamptz;
  v_due_at timestamptz;
  v_row    record;
  v_count  int := 0;
begin
  -- Defaults to LAST calendar month, so a run on the 1st settles the month
  -- that just ended. Passing an explicit date lets an admin re-run a past
  -- month by hand if needed.
  v_start  := date_trunc('month', coalesce(p_period_start, (now() - interval '1 month')::date));
  v_end    := v_start + interval '1 month';
  v_due_at := v_end + interval '7 days';

  for v_row in
    with cash_commission as (
      select r.driver_phone as phone, wt.amount
        from public.wallet_transactions wt
        join public.rides r on r.id::text = wt.reference_id
       where wt.type = 'commission'
         and wt.service_category like 'ride%'
         and wt.created_at >= v_start and wt.created_at < v_end
         and r.payment = 'cash'
      union all
      select o.driver_phone as phone, wt.amount
        from public.wallet_transactions wt
        join public.orders o on o.id::text = wt.reference_id
       where wt.type = 'commission'
         and wt.service_category like 'order%'
         and wt.created_at >= v_start and wt.created_at < v_end
         and o.payment in ('كاش', 'كاش عند الاستلام')
    )
    select phone, sum(amount) as total
      from cash_commission
     where phone is not null and length(trim(phone)) > 0
     group by phone
    having sum(amount) > 0
  loop
    insert into public.driver_cash_reminders (driver_phone, amount, note, created_by_phone, due_at, period_start)
    values (
      v_row.phone, v_row.total,
      'عمولة كاش مستحقة عن شهر ' || to_char(v_start, 'MM/YYYY'),
      'system', v_due_at, v_start::date
    )
    on conflict (driver_phone, period_start) where period_start is not null do nothing;
    if found then
      v_count := v_count + 1;
    end if;
  end loop;

  return v_count;
end;
$$;

-- No anon/authenticated grant — this only ever runs from pg_cron (same
-- security-definer-but-cron-only pattern as escalate_cash_reminders).

select cron.schedule('generate-monthly-cash-dues', '0 6 1 * *', $$select public.generate_monthly_cash_dues();$$)
 where not exists (select 1 from cron.job where jobname = 'generate-monthly-cash-dues');

-- وصّلها — Admin Intelligence, module 3: Fraud Detection
-- (anomalous manual wallet adjustment monitor).
--
-- Every wallet credit/debit in this project flows through a specific,
-- auditable settlement function (settle_ride_commission,
-- settle_order_merchant_credit, driver_report_no_show, ...) EXCEPT one
-- path: admin_credit/admin_debit, a raw manual wallet.balance adjustment
-- an admin can apply directly with no settlement logic behind it at
-- all. Checked real data before building anything: 5 real
-- admin_credit/admin_debit transactions exist today (100-3000 ج.م,
-- legitimate-looking — subscription fee, expenses, a reward, a
-- customer-churn compensation), each with a human-written note and an
-- admin name. That is exactly the kind of path worth watching: it is
-- also exactly the path a compromised admin account or a mistaken
-- large-amount entry would use, and nothing currently flags a large one
-- for a second pair of eyes.
--
-- This migration does not change admin_credit_wallet/admin_debit_wallet
-- (whatever currently writes these rows keeps working exactly as
-- before) and does not block, reverse, or require approval for any
-- adjustment — it only raises an admin_alerts notification for
-- after-the-fact review, same "flag, never act" contract as every
-- other Admin Intelligence alert in this project (security-104/145/207).
--
-- Dedup key is the wallet_transactions row id itself (reference_type =
-- 'wallet_transaction'), not a time-based cooldown — each manual
-- adjustment is a one-off historical event, not a recurring score, so
-- "have we already alerted on this exact transaction" is the correct
-- and simplest idempotency check (safe to re-run the cron any number of
-- times; never double-alerts on the same row, and still catches a
-- transaction a disabled/paused period skipped).
--
-- Safe to re-run.
set search_path = public, extensions;

insert into public.app_settings (key, value) values
  ('alert_wallet_adjustment_enabled', 'true'),
  ('alert_wallet_adjustment_threshold', '500')
on conflict (key) do nothing;

create or replace function public.check_wallet_adjustment_fraud_alerts()
returns void
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $$
declare
  v_enabled boolean;
  v_threshold numeric;
  r record;
begin
  select coalesce((value)::boolean, true) into v_enabled
  from public.app_settings where key = 'alert_wallet_adjustment_enabled';
  if not coalesce(v_enabled, true) then return; end if;

  select coalesce((value)::numeric, 500) into v_threshold
  from public.app_settings where key = 'alert_wallet_adjustment_threshold';
  v_threshold := coalesce(v_threshold, 500);

  for r in
    select wt.id, wt.phone, wt.amount, wt.note, wt.created_at
    from public.wallet_transactions wt
    where wt.type in ('admin_credit', 'admin_debit')
      and abs(wt.amount) >= v_threshold
      and not exists (
        select 1 from public.admin_alerts a
        where a.alert_type = 'wallet_adjustment_large'
          and a.reference_type = 'wallet_transaction'
          and a.reference_id = wt.id
      )
  loop
    insert into public.admin_alerts (alert_type, message, metric_value, threshold, reference_type, reference_id)
    values (
      'wallet_adjustment_large',
      'تعديل محفظة يدوي كبير: ' || r.phone || ' — ' || r.amount || ' ج.م (' || coalesce(r.note, 'بدون ملاحظة') || ')',
      abs(r.amount),
      v_threshold,
      'wallet_transaction',
      r.id
    );
  end loop;
end;
$$;

-- Daily is enough — manual admin adjustments are rare (5 in this
-- project's entire history). 12:10 UTC, right after the two risk-score
-- alert jobs added in security-207 (12:00/12:05).
select cron.unschedule(jobid) from cron.job where jobname = 'check-wallet-adjustment-fraud-alerts';
select cron.schedule('check-wallet-adjustment-fraud-alerts', '10 12 * * *', $$select public.check_wallet_adjustment_fraud_alerts();$$);

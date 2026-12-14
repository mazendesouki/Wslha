-- security-265: scoped read for a single wallet_requests row's status.
-- آمن لإعادة التشغيل (idempotent) — safe to re-run.
--
-- Context: wallet.astro's Paymob poll (pollPaymobRequest) reads
-- wallet_requests directly via REST (`wallet_requests?id=eq.X&select=status`)
-- using the anon key. wallet_requests has row-level security enabled
-- (security-129) with NO policies defined for anon/authenticated, which
-- means RLS silently denies that read — it doesn't error, it just returns
-- zero rows. So that poll has never actually detected `done`/`rejected`
-- on the web either; it was quietly timing out after 100 tries with no
-- toast, while the deposit still completed underneath (the webhook credits
-- the balance via the service role, bypassing RLS). The fix is the same
-- phone-scoped security-definer pattern as get_my_wallet_balance /
-- get_my_wallet_transactions, not a new RLS policy (a policy would let
-- any phone read any wallet_requests row it can guess the id of, at
-- all its other columns too — this scopes to exactly one column,
-- for exactly the id+phone pair that created it).
create or replace function public.get_my_wallet_request_status(p_phone text, p_request_id text)
returns text
language plpgsql
security definer
set search_path = public, extensions
as $$
declare v_status text;
begin
  select status into v_status
  from public.wallet_requests
  where id = p_request_id and phone = p_phone;
  return v_status;
end;
$$;

revoke all on function public.get_my_wallet_request_status(text, text) from public;
grant execute on function public.get_my_wallet_request_status(text, text) to anon, authenticated;

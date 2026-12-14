-- Root-caused a user report: "the control panel logs me out a few seconds
-- after I sign in."
--
-- Two compounding issues, found via actual edge_logs from recent live
-- admin sessions:
--
-- 1. admin_list_quality_tiers() and admin_list_cash_reminders() were the
--    only two admin_list_* RPCs marked `stable` (every sibling RPC with
--    the same calling pattern — admin_list_accounts, admin_list_alerts,
--    admin_list_applications, etc. — is left at the default volatile).
--    Both were returning a real `405 Method Not Allowed` on every POST
--    call in production (confirmed live, before and after this fix, via
--    direct curl against the REST endpoint). admin.astro's loadQualityTiers()
--    treats any failed call as "wrong/expired admin password" and calls
--    clearAdminPass(), wiping the cached secondary admin-password gate —
--    forcing it to reprompt on the very next sensitive action. Re-creating
--    both functions without the stray `stable` marker (and triggering a
--    fresh PostgREST schema-cache reload in the process) fixed both,
--    verified live. Other `stable`-marked functions in this project
--    (get_ride_by_id, lookup_account, etc.) were already working fine via
--    POST, so `stable` alone isn't universally broken here — these two
--    specifically had a stale/bad PostgREST route, not a general pattern,
--    so this migration does NOT touch any other function.
--
-- 2. Separately (src/pages/admin.astro): the *secondary* admin-password
--    confirmation gate (getAdminPass(), shown the first time any
--    sensitive section is opened per browser tab) reused admin-login.astro's
--    exact wording — "لوحة تحكم المشرفين" / "...تأكيد الدخول" — so even
--    once #1 above stops forcing it to reappear, it still read exactly
--    like a second login / being logged out, even though the real account
--    session (localStorage wslha_admin) was never touched. Reworded to
--    make clear it's a secondary confirmation, not a new login.

create or replace function public.admin_list_quality_tiers(p_admin_phone text, p_admin_password text)
returns table(id text, label_ar text, label_en text, icon text, price_pct numeric, is_active boolean, sort_order int)
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;

  return query
    select t.id, t.label_ar, t.label_en, t.icon, t.price_pct, t.is_active, t.sort_order
    from public.quality_tiers t
    order by t.sort_order, t.id;
end;
$function$;

create or replace function public.admin_list_cash_reminders(p_admin_phone text, p_admin_password text)
returns table(id uuid, driver_phone text, driver_name text, amount numeric, note text, created_at timestamp with time zone, due_at timestamp with time zone, settled boolean, settled_at timestamp with time zone, category text)
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;

  return query
    select r.id, r.driver_phone, a.name, r.amount, r.note, r.created_at, r.due_at, r.settled, r.settled_at, r.category
    from public.driver_cash_reminders r
    left join public.accounts a on a.phone = r.driver_phone
    order by r.settled asc, r.created_at desc
    limit 200;
end;
$function$;

-- وصّلها — Two findings from the Supabase security advisor, surfaced on
-- explicit request to audit for anything requiring review:
--
-- 1. public.wslha is a foreign table (Supabase Wrappers → Cloudflare D1,
--    via a stored API token) that is NOT referenced anywhere in this
--    app's code or migrations — leftover test/example infrastructure.
--    anon/authenticated had full SELECT/INSERT/UPDATE/DELETE on it,
--    meaning any unauthenticated API caller could read it, and a write
--    would attempt to proxy through to the real Cloudflare D1 API using
--    the stored credential. Revoking access rather than dropping the
--    table/server outright, in case it's still wanted for some other
--    (non-app) purpose — this only removes the accidental public
--    exposure.
revoke all on public.wslha from anon, authenticated;

-- 2. Two functions had no pinned search_path. verify_otp is the one that
--    actually matters: it's SECURITY DEFINER (runs with elevated
--    privileges), and an unpinned search_path on a SECURITY DEFINER
--    function is a known privilege-escalation vector (an attacker who
--    can create objects earlier in the caller's search_path could shadow
--    something the function body relies on). add_points is NOT SECURITY
--    DEFINER (runs with caller's own privileges), so the same risk
--    doesn't apply — fixed anyway for consistency/lint cleanliness.
create or replace function public.verify_otp(p_phone text, p_code text)
 returns boolean
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare r record;
begin
  select * into r from public.otps
  where phone = p_phone and code = p_code
    and used = false and expires_at > now()
  order by created_at desc limit 1;
  if not found then return false; end if;
  update public.otps set used = true where id = r.id;
  return true;
end;
$function$;

create or replace function public.add_points(p_phone text, p_amount integer)
 returns void
 language plpgsql
 set search_path to 'public'
as $function$
begin
  insert into points (phone, total_points, updated_at)
  values (p_phone, p_amount, now())
  on conflict (phone) do update
  set total_points = points.total_points + p_amount,
      updated_at   = now();
end;
$function$;

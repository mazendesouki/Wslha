-- وصّلها — Harden national ID uniqueness: real unique indexes +
-- close the cross-table race-condition window.
--
-- Confirmed before building: accounts.national_id already has a real
-- unique index (accounts_national_id_uidx, security predates this
-- file) — but driver_applications.national_id_number and
-- merchant_applications.national_id_number only ever had the
-- trg_guard_national_id_* trigger's own SELECT-based check
-- (national_id_taken_elsewhere), no backing unique index at all. That
-- check-then-insert pattern has a narrow theoretical race window: two
-- submissions with the exact same national ID at the exact same
-- instant could both pass the check before either commits.
--
-- Two complementary fixes:
--
-- 1) Real partial unique indexes on both tables (same shape as
--    accounts_national_id_uidx), excluding rejected applications —
--    matching national_id_taken_elsewhere()'s own existing
--    status <> 'rejected' exclusion exactly, so a rejected application
--    still frees that national ID up for a real future use, same as
--    today. Checked for existing conflicts before creating these —
--    zero duplicates in either table today, so this applies cleanly.
--    This alone closes the race condition WITHIN each table (two
--    driver applications, or two merchant applications, can never
--    share an active national ID — enforced by Postgres itself, not
--    application logic).
--
-- 2) A per-national-ID transaction-scoped advisory lock
--    (pg_advisory_xact_lock) added to guard_national_id_unique()
--    itself, serializing concurrent inserts/updates for the SAME
--    national ID across all three guarded tables. A single index
--    can't span 3 independent tables, which is what actually matters
--    here: the explicit requirement is that one national ID is usable
--    in only ONE of {customer account, driver application, merchant
--    application} — never more than one, even for the same phone. The
--    advisory lock makes the existing cross-table
--    national_id_taken_elsewhere() check itself race-free: a second
--    concurrent transaction for the same national ID now blocks until
--    the first one commits or rolls back, then re-checks against
--    truly committed data instead of a stale snapshot.
--
-- Checked live data before applying: zero existing cross-table
-- collisions (no national ID currently appears in more than one of
-- accounts/driver_applications/merchant_applications), so this closes
-- a real gap without needing to resolve any pre-existing conflict.
--
-- Safe to re-run.
set search_path = public, extensions;

create unique index if not exists driver_applications_national_id_uidx
  on public.driver_applications (national_id_number)
  where national_id_number is not null and status <> 'rejected';

create unique index if not exists merchant_applications_national_id_uidx
  on public.merchant_applications (national_id_number)
  where national_id_number is not null and status <> 'rejected';

create or replace function public.guard_national_id_unique()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_nid text;
begin
  v_nid := coalesce(to_jsonb(new) ->> 'national_id', to_jsonb(new) ->> 'national_id_number');
  if v_nid is null or v_nid = '' then
    return new;
  end if;

  -- Serializes concurrent attempts for the exact same national ID
  -- across accounts/driver_applications/merchant_applications — held
  -- only for the rest of this transaction, released automatically at
  -- commit/rollback. Closes the check-then-insert race window the plain
  -- SELECT below would otherwise have on its own.
  perform pg_advisory_xact_lock(hashtextextended(v_nid, 0));

  if public.national_id_taken_elsewhere(v_nid, tg_table_name, new.phone) then
    raise exception 'الرقم القومي مسجّل بالفعل' using errcode = '23505';
  end if;
  return new;
end;
$function$;

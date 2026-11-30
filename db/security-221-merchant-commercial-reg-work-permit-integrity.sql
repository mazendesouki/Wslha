-- وصّلها — Extend the national-ID / driver-license duplicate-prevention +
-- expiry-validity mechanism to merchant registration: commercial
-- registration number + expiry, tax card number, and a new structured
-- practice-of-profession ("رخصة مزاولة النشاط") number + issue/expiry
-- dates. Also adds the registered establishment name (as it appears in
-- the commercial register, distinct from the trade name already captured
-- in business_name) and a document_ocr_flags column for the client-side
-- OCR authenticity check added separately in merchant-apply.astro.
--
-- Checked before building:
--   - merchant_applications.id is TEXT (not uuid), same as
--     driver_applications — no cast needed in comparisons below.
--   - Zero existing duplicate work_permit_number values (brand new field,
--     no legacy data) — a real partial unique index applies cleanly.
--   - TWO EXISTING APPROVED APPLICATIONS (mrc-1784813225875 "حكاية زمان"
--     and mrc-1786754812120 "مطعم الاصيل", different phones) already
--     share the IDENTICAL commercial_reg_number AND tax_card_number
--     ("28811251100296") — looks like leftover test data, but this is
--     user-confirmed as something to flag for manual admin review, NOT
--     something this migration resolves on its own. Because of this, a
--     real unique index on commercial_reg_number/tax_card_number would
--     fail to apply today. Instead, those two fields get the same
--     advisory-lock-hardened trigger check as work_permit_number, but
--     scoped to only fire when the value is newly set or actually
--     changed (see guard_merchant_document_integrity below) — this
--     blocks every NEW attempt to reuse either existing number without
--     retroactively breaking the two already-conflicting rows. Once the
--     conflict is resolved in admin, run the commented-out CREATE UNIQUE
--     INDEX statements at the bottom of this file to add the same hard
--     backstop security-219/220 have for national_id/license_number.
--   - Same expiry-guard nuance as security-220: the check only fires on
--     INSERT, or on UPDATE when the expiry date itself changes — so it
--     never locks an already-approved row out of an unrelated future
--     edit just because its document has since lapsed in real life.
--
-- Safe to re-run.
set search_path = public, extensions;

-- 1) New structured fields.
alter table public.merchant_applications
  add column if not exists registered_establishment_name text,
  add column if not exists commercial_reg_expiry date,
  add column if not exists work_permit_number text,
  add column if not exists work_permit_issue_date date,
  add column if not exists work_permit_expiry date,
  add column if not exists document_ocr_flags jsonb;

-- 2) Real partial unique index — safe today, zero existing data for this
--    brand-new field. Same shape/exclusion as every other identifier
--    index this session (driver_applications_license_number_uidx, etc).
create unique index if not exists merchant_applications_work_permit_number_uidx
  on public.merchant_applications (work_permit_number)
  where work_permit_number is not null and status <> 'rejected';

-- 3) Live "already registered" check RPCs for the web form.
create or replace function public.check_commercial_reg_availability(p_value text)
returns boolean
language sql
security definer
set search_path to 'public'
as $$
  select not exists (
    select 1 from public.merchant_applications
    where commercial_reg_number = p_value and status <> 'rejected'
  );
$$;

create or replace function public.check_tax_card_availability(p_value text)
returns boolean
language sql
security definer
set search_path to 'public'
as $$
  select not exists (
    select 1 from public.merchant_applications
    where tax_card_number = p_value and status <> 'rejected'
  );
$$;

create or replace function public.check_work_permit_number_availability(p_value text)
returns boolean
language sql
security definer
set search_path to 'public'
as $$
  select not exists (
    select 1 from public.merchant_applications
    where work_permit_number = p_value and status <> 'rejected'
  );
$$;

grant execute on function public.check_commercial_reg_availability(text) to anon, authenticated;
grant execute on function public.check_tax_card_availability(text) to anon, authenticated;
grant execute on function public.check_work_permit_number_availability(text) to anon, authenticated;

-- 4) Trigger: expiry guard (insert, or the date itself changing) +
--    advisory-lock-hardened uniqueness re-check.
create or replace function public.guard_merchant_document_integrity()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if (tg_op = 'INSERT' or new.commercial_reg_expiry is distinct from old.commercial_reg_expiry)
     and new.commercial_reg_expiry is not null and new.commercial_reg_expiry < current_date then
    raise exception 'السجل التجاري منتهي الصلاحية — أدخل تاريخاً سارياً' using errcode = '22007';
  end if;

  if (tg_op = 'INSERT' or new.work_permit_expiry is distinct from old.work_permit_expiry)
     and new.work_permit_expiry is not null and new.work_permit_expiry < current_date then
    raise exception 'رخصة مزاولة النشاط منتهية الصلاحية — أدخل تاريخاً سارياً' using errcode = '22007';
  end if;

  -- commercial_reg_number / tax_card_number: only re-checked when the
  -- value is newly set on INSERT or actually changed on UPDATE — see
  -- header note on the two existing conflicting rows.
  if new.commercial_reg_number is not null
     and (tg_op = 'INSERT' or new.commercial_reg_number is distinct from old.commercial_reg_number) then
    perform pg_advisory_xact_lock(hashtextextended('commercial_reg_number:' || new.commercial_reg_number, 0));
    if exists (
      select 1 from public.merchant_applications
      where commercial_reg_number = new.commercial_reg_number
        and status <> 'rejected'
        and id <> new.id
    ) then
      raise exception 'رقم السجل التجاري مسجّل بالفعل' using errcode = '23505';
    end if;
  end if;

  if new.tax_card_number is not null
     and (tg_op = 'INSERT' or new.tax_card_number is distinct from old.tax_card_number) then
    perform pg_advisory_xact_lock(hashtextextended('tax_card_number:' || new.tax_card_number, 0));
    if exists (
      select 1 from public.merchant_applications
      where tax_card_number = new.tax_card_number
        and status <> 'rejected'
        and id <> new.id
    ) then
      raise exception 'الرقم الضريبي مسجّل بالفعل' using errcode = '23505';
    end if;
  end if;

  -- work_permit_number has no legacy conflict, so it's also backed by the
  -- real unique index above — the check here just gives a friendly
  -- Arabic message before that index would raise a bare 23505.
  if new.work_permit_number is not null then
    perform pg_advisory_xact_lock(hashtextextended('work_permit_number:' || new.work_permit_number, 0));
    if exists (
      select 1 from public.merchant_applications
      where work_permit_number = new.work_permit_number
        and status <> 'rejected'
        and id <> new.id
    ) then
      raise exception 'رقم رخصة مزاولة النشاط مسجّل بالفعل' using errcode = '23505';
    end if;
  end if;

  return new;
end;
$function$;

drop trigger if exists trg_guard_merchant_document_integrity on public.merchant_applications;
create trigger trg_guard_merchant_document_integrity
  before insert or update on public.merchant_applications
  for each row execute function public.guard_merchant_document_integrity();

-- ── Run these ONLY after the conflicting commercial_reg_number/
--    tax_card_number rows above have been corrected in admin ──
-- create unique index if not exists merchant_applications_commercial_reg_number_uidx
--   on public.merchant_applications (commercial_reg_number)
--   where commercial_reg_number is not null and status <> 'rejected';
-- create unique index if not exists merchant_applications_tax_card_number_uidx
--   on public.merchant_applications (tax_card_number)
--   where tax_card_number is not null and status <> 'rejected';

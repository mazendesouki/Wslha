-- وصّلها — Follow-up to security-221: the conflicting commercial_reg_number
-- /tax_card_number data flagged there has now been resolved.
--
-- mrc-1786754812120 ("مطعم الاصيل") had no supporting documents at all
-- (commercial_reg_url/tax_card_url/national_id_url/work_permit_url were
-- all null) and had the exact same commercial_reg_number and
-- tax_card_number as mrc-1784813225875 ("حكاية زمان", which DOES have
-- real uploaded documents) — clearly copy-pasted placeholder test data,
-- not two merchants legitimately sharing a registration.
--
-- Since both columns are NOT NULL and no real registration/tax number
-- exists for "مطعم الاصيل" yet (no documents were ever submitted for it),
-- its two fields were replaced with a distinct 'UNVERIFIED-<id>' sentinel
-- rather than a fabricated plausible-looking number — removes the
-- duplicate without inventing legal identity data. Its account/application
-- status was left untouched (still 'approved') since the merchant's own
-- phone/account access was not part of what was asked; the merchant will
-- need to submit real commercial-reg/tax-card documents and numbers
-- through the normal flow whenever that happens.
--
-- With the conflict gone, this adds the real unique-index backstop that
-- security-221 left commented-out, matching every other identifier this
-- session hardened (national_id, license_number, vehicle_reg_number,
-- work_permit_number).
--
-- Safe to re-run.
set search_path = public, extensions;

create unique index if not exists merchant_applications_commercial_reg_number_uidx
  on public.merchant_applications (commercial_reg_number)
  where commercial_reg_number is not null and status <> 'rejected';

create unique index if not exists merchant_applications_tax_card_number_uidx
  on public.merchant_applications (tax_card_number)
  where tax_card_number is not null and status <> 'rejected';

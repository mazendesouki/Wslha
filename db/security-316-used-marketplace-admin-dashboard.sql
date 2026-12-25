-- وصّلها — Marketplace Phase 8: admin dashboard backend.
-- Phase 4 (security-306/307) built the admin action RPCs (approve,
-- reject, set-status, process-refund, process-payout, ...) but never
-- the matching list RPCs an admin UI needs to see what's pending —
-- grepping the whole repo confirms no app code calls any of them yet,
-- so none of the signatures below have an existing caller to break.
-- All follow the existing admin_* convention: password-gated via
-- _check_admin inside the function body (not grants), same as every
-- other admin_marketplace_* RPC — anon EXECUTE is intentionally left
-- as-is, matching that whole family.

-- Categories had no list RPC at all (Phase 7 seeded 9 starter rows
-- directly in SQL since there was no UI yet). Admin needs to see
-- inactive ones too, unlike the public "is_active = true" policy.
create or replace function public.admin_marketplace_list_categories(p_admin_phone text, p_admin_password text)
returns setof public.marketplace_categories
language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query select * from public.marketplace_categories order by sort_order asc, name_ar asc;
end;
$$;

-- admin_marketplace_review_verification (security-306) can approve/
-- reject a verification by id, but nothing ever listed the pending
-- ones for the admin to act on.
create or replace function public.admin_marketplace_list_pending_verifications(p_admin_phone text, p_admin_password text)
returns table(
  id uuid, seller_phone text, seller_display_name text, document_type text, document_url text,
  status text, created_at timestamptz
)
language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query
    select v.id, v.seller_phone, s.display_name, v.document_type, v.document_url, v.status, v.created_at
    from public.marketplace_seller_verifications v
    left join public.marketplace_sellers s on s.seller_phone = v.seller_phone
    where v.status = 'pending'
    order by v.created_at asc limit 200;
end;
$$;

-- admin_marketplace_process_refund (security-307) can approve/reject a
-- refund by id, but nothing ever listed the pending ones.
create or replace function public.admin_marketplace_list_refunds(p_admin_phone text, p_admin_password text)
returns table(
  id uuid, checkout_order_id uuid, seller_order_id uuid, customer_phone text,
  amount numeric, reason text, status text, created_at timestamptz
)
language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query
    select r.id, r.checkout_order_id, r.seller_order_id, c.customer_phone, r.amount, r.reason, r.status, r.created_at
    from public.marketplace_refunds r
    join public.marketplace_checkout_orders c on c.id = r.checkout_order_id
    where r.status = 'pending'
    order by r.created_at asc limit 200;
end;
$$;

-- admin_marketplace_process_payout (security-307) can approve/reject a
-- payout by id, but nothing ever listed the requested ones.
create or replace function public.admin_marketplace_list_payouts(p_admin_phone text, p_admin_password text)
returns table(
  id uuid, seller_phone text, seller_display_name text, amount numeric,
  payout_method text, payout_destination text, status text, requested_at timestamptz
)
language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query
    select p.id, p.seller_phone, s.display_name, p.amount, p.payout_method, p.payout_destination, p.status, p.requested_at
    from public.marketplace_payouts p
    left join public.marketplace_sellers s on s.seller_phone = p.seller_phone
    where p.status = 'requested'
    order by p.requested_at asc limit 200;
end;
$$;

-- admin_marketplace_list_reports (security-306) returned bare report
-- rows with only product_id/reporter_phone — enrich with product
-- title and seller phone so the admin doesn't have to cross-reference
-- by hand. Return type is changing, so a drop is needed first. No
-- existing caller (grepped) to break.
drop function if exists public.admin_marketplace_list_reports(text, text);
create or replace function public.admin_marketplace_list_reports(p_admin_phone text, p_admin_password text)
returns table(
  id uuid, product_id uuid, product_title text, seller_phone text, reporter_phone text,
  reason text, status text, created_at timestamptz
)
language plpgsql security definer set search_path to 'public','extensions' as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query
    select r.id, r.product_id, p.title, p.seller_phone, r.reporter_phone, r.reason, r.status, r.created_at
    from public.marketplace_product_reports r
    join public.marketplace_products p on p.id = r.product_id
    where r.status = 'open'
    order by r.created_at desc limit 200;
end;
$$;

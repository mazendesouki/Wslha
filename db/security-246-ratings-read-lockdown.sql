-- وصّلها — ratings had a fully-open anon/authenticated SELECT grant on
-- EVERY column, including driver_phone, customer_phone, customer_name,
-- and admin-only fields (admin_note, complaint_resolved_by) — anyone
-- could `select * from ratings` with no login at all and dump every
-- customer's and driver's phone number + name tied to every review ever
-- left on the platform. Same class of bug as stores/orders/rides, found
-- during the weekly advisor check (its "multiple permissive policies"
-- flag on this table was the first clue to look).
--
-- Fix: column-level grant (same tool as stores/security-243) for the
-- genuinely-public columns (store ratings display, a driver's own
-- received-reviews list, existence checks) — these never filter by
-- phone, so grants alone suffice, no RPC needed for them. The phone-
-- filtered reads ("my own reviews", "this driver/customer's trust
-- score") need SECURITY DEFINER RPCs instead, since column grants also
-- block using an ungranted column in a WHERE/filter clause, not just in
-- the output list.
--
-- Safe to re-run (REVOKE/GRANT idempotent; CREATE OR REPLACE FUNCTION).
set search_path = public, extensions;

revoke select on public.ratings from anon, authenticated;
grant select (
  id, order_code, store_id, store_rating, driver_rating, comment,
  created_at, driver_reply, rating, service_type, ride_id, order_id,
  rated_by, tags, complaint_resolved
) on public.ratings to anon, authenticated;

-- ── "my own" reviews, phone-variant matched (RatingsRepository already
-- never includes customer_phone/customer_name/admin fields in its own
-- output columns — these RPCs match that same safe set) ──────────────
create or replace function public.get_my_driver_reviews(p_phone text, p_limit int default 20)
returns table(id uuid, rating smallint, comment text, service_type text, tags text[], created_at timestamptz, driver_reply text)
language sql
stable
security definer
set search_path = public, extensions
as $$
  select r.id, r.rating, r.comment, r.service_type, r.tags, r.created_at, r.driver_reply
    from public.ratings r
   where r.rated_by = 'customer'
     and r.driver_phone in (p_phone,
                            case when p_phone like '+20%' then '0'||substr(p_phone,4) else p_phone end,
                            case when p_phone like '0%'   then '+2'||p_phone           else p_phone end)
   order by r.created_at desc
   limit p_limit;
$$;
grant execute on function public.get_my_driver_reviews(text, int) to anon, authenticated;

create or replace function public.get_my_customer_given_reviews(p_phone text, p_limit int default 30)
returns table(id uuid, rating smallint, comment text, tags text[], created_at timestamptz, driver_phone text, driver_reply text, service_type text)
language sql
stable
security definer
set search_path = public, extensions
as $$
  select r.id, r.rating, r.comment, r.tags, r.created_at, r.driver_phone, r.driver_reply, r.service_type
    from public.ratings r
   where r.rated_by = 'customer'
     and r.customer_phone in (p_phone,
                              case when p_phone like '+20%' then '0'||substr(p_phone,4) else p_phone end,
                              case when p_phone like '0%'   then '+2'||p_phone           else p_phone end)
   order by r.created_at desc
   limit p_limit;
$$;
grant execute on function public.get_my_customer_given_reviews(text, int) to anon, authenticated;

create or replace function public.get_my_customer_received_notes(p_phone text, p_limit int default 30)
returns table(id uuid, rating smallint, comment text, tags text[], created_at timestamptz, driver_phone text, service_type text)
language sql
stable
security definer
set search_path = public, extensions
as $$
  select r.id, r.rating, r.comment, r.tags, r.created_at, r.driver_phone, r.service_type
    from public.ratings r
   where r.rated_by = 'driver'
     and r.customer_phone in (p_phone,
                              case when p_phone like '+20%' then '0'||substr(p_phone,4) else p_phone end,
                              case when p_phone like '0%'   then '+2'||p_phone           else p_phone end)
   order by r.created_at desc
   limit p_limit;
$$;
grant execute on function public.get_my_customer_received_notes(text, int) to anon, authenticated;

-- ── third-party trust aggregates — avg/count/satisfied ONLY, never
-- individual rows or any PII, so these are safe to expose for any phone
-- regardless of who's asking (same exposure level a store's public
-- rating badge already has, just keyed by phone instead of store_id).
-- `satisfied` (ratings >= 4) lets a client compute the same "رضا X%"
-- satisfaction percentage utils/reputation.ts's computeRatingStats()
-- already did from individual rows, without needing them. ───────────
create or replace function public.get_driver_trust_badge(p_phone text)
returns jsonb
language sql
stable
security definer
set search_path = public, extensions
as $$
  select jsonb_build_object(
    'avg', coalesce(avg(rating), 0),
    'count', count(*),
    'satisfied', count(*) filter (where rating >= 4)
  )
  from public.ratings
  where rated_by = 'customer'
    and driver_phone in (p_phone,
                         case when p_phone like '+20%' then '0'||substr(p_phone,4) else p_phone end,
                         case when p_phone like '0%'   then '+2'||p_phone           else p_phone end);
$$;
grant execute on function public.get_driver_trust_badge(text) to anon, authenticated;

create or replace function public.get_customer_reputation(p_phone text)
returns jsonb
language sql
stable
security definer
set search_path = public, extensions
as $$
  select jsonb_build_object(
    'avg', coalesce(avg(rating), 0),
    'count', count(*),
    'satisfied', count(*) filter (where rating >= 4)
  )
  from public.ratings
  where rated_by = 'driver'
    and customer_phone in (p_phone,
                           case when p_phone like '+20%' then '0'||substr(p_phone,4) else p_phone end,
                           case when p_phone like '0%'   then '+2'||p_phone           else p_phone end);
$$;
grant execute on function public.get_customer_reputation(text) to anon, authenticated;

-- ── admin: any driver's/customer's reviews, same _check_admin gate as
-- every other admin RPC (admin.astro's per-user profile view). ───────
create or replace function public.admin_get_driver_reviews(p_admin_phone text, p_admin_password text, p_phone text, p_limit int default 30)
returns table(id uuid, rating smallint, comment text, tags text[], created_at timestamptz, service_type text, driver_reply text)
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query
    select r.id, r.rating, r.comment, r.tags, r.created_at, r.service_type, r.driver_reply
      from public.ratings r
     where r.rated_by = 'customer'
       and r.rating is not null
       and r.driver_phone in (p_phone,
                              case when p_phone like '+20%' then '0'||substr(p_phone,4) else p_phone end,
                              case when p_phone like '0%'   then '+2'||p_phone           else p_phone end)
     order by r.created_at desc
     limit p_limit;
end;
$$;
grant execute on function public.admin_get_driver_reviews(text, text, text, int) to anon, authenticated;

create or replace function public.admin_get_customer_given_reviews(p_admin_phone text, p_admin_password text, p_phone text, p_limit int default 30)
returns table(id uuid, rating smallint, comment text, tags text[], created_at timestamptz, driver_phone text, service_type text)
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;
  return query
    select r.id, r.rating, r.comment, r.tags, r.created_at, r.driver_phone, r.service_type
      from public.ratings r
     where r.rated_by = 'customer'
       and r.rating is not null
       and r.customer_phone in (p_phone,
                                case when p_phone like '+20%' then '0'||substr(p_phone,4) else p_phone end,
                                case when p_phone like '0%'   then '+2'||p_phone           else p_phone end)
     order by r.created_at desc
     limit p_limit;
end;
$$;
grant execute on function public.admin_get_customer_given_reviews(text, text, text, int) to anon, authenticated;

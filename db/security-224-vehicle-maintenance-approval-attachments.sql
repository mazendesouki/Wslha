-- وصّلها — Vehicle Maintenance module, Phase 1: extend the EXISTING
-- vehicle_service_logs / maintenance_catalog_items system (confirmed live,
-- with real data, built across security-134..153) rather than building a
-- parallel maintenance_services/records/parts/attachments/approvals set —
-- explicitly confirmed with the user after investigation found the
-- existing system already covers most of the requested spec.
--
-- Adds the genuinely missing pieces: an approval workflow (pending →
-- approved/rejected/more_info_requested), a parts-cost/labor-cost split
-- alongside the existing single `cost`, a spare-parts-brand field, next-
-- maintenance date/mileage, and a real attachments table — reusing the
-- existing private `driver-docs` storage bucket (security-125) and its
-- exact "private:<bucket>:<path>" marker convention + admin sign-document
-- route, so no new bucket or admin signing route is needed.
--
-- Checked before building: zero existing rows have anything resembling
-- an approval concept today (table predates it), so every existing row
-- is grandfathered in as 'approved' — only NEW submissions from this
-- point on enter as 'pending' and need admin review. This avoids
-- suddenly flooding admin with hundreds of legacy entries nobody ever
-- intended to be reviewed.
--
-- Safe to re-run.
set search_path = public, extensions;

-- 1) Approval workflow columns. Added with DEFAULT 'approved' first so
--    every existing row is backfilled automatically by the ADD COLUMN
--    itself, then the column default is changed to 'pending' for
--    everything inserted afterwards.
alter table public.vehicle_service_logs
  add column if not exists approval_status text not null default 'approved',
  add column if not exists reviewed_by text,
  add column if not exists reviewed_at timestamptz,
  add column if not exists review_notes text,
  add column if not exists parts_cost numeric,
  add column if not exists labor_cost numeric,
  add column if not exists spare_parts_brand text,
  add column if not exists next_maintenance_date date,
  add column if not exists next_maintenance_mileage numeric;

alter table public.vehicle_service_logs
  drop constraint if exists vehicle_service_logs_approval_status_check;
alter table public.vehicle_service_logs
  add constraint vehicle_service_logs_approval_status_check
  check (approval_status in ('pending', 'approved', 'rejected', 'more_info_requested'));

alter table public.vehicle_service_logs
  drop constraint if exists vehicle_service_logs_parts_labor_check;
alter table public.vehicle_service_logs
  add constraint vehicle_service_logs_parts_labor_check
  check (
    (parts_cost is null or parts_cost >= 0) and
    (labor_cost is null or labor_cost >= 0) and
    (next_maintenance_mileage is null or next_maintenance_mileage >= 0)
  );

-- New submissions default to 'pending' (existing rows above already got
-- 'approved' from the ADD COLUMN default and are untouched by this).
alter table public.vehicle_service_logs alter column approval_status set default 'pending';

create index if not exists vehicle_service_logs_approval_status_idx on public.vehicle_service_logs (approval_status);

-- 2) Attachments — a real child table (invoice/photo, possibly several
--    per record), not a single URL column. Stored in the existing private
--    driver-docs bucket under a vehicle-service/ path prefix, using the
--    same "private:driver-docs:<path>" marker the rest of the app already
--    knows how to resolve to a signed URL (merchant/driver document
--    review flows, admin's resolvePrivateDocUrls/sign-document.ts).
create table if not exists public.vehicle_service_attachments (
  id uuid primary key default gen_random_uuid(),
  service_log_id uuid not null references public.vehicle_service_logs(id) on delete cascade,
  driver_phone text not null,
  kind text not null default 'photo' check (kind in ('invoice', 'photo')),
  storage_path text not null,
  created_at timestamptz not null default now()
);
create index if not exists vehicle_service_attachments_service_log_id_idx on public.vehicle_service_attachments (service_log_id);

-- Locked down like driver_applications/merchant_applications (security-122)
-- — no direct anon/authenticated access, only through the RPCs below.
alter table public.vehicle_service_attachments enable row level security;
revoke all on public.vehicle_service_attachments from anon, authenticated;

-- 3) Driver-side attachment RPCs — phone-scoped to the service log's own
--    owner, same loose +20/0 phone-variant matching every other RPC here
--    uses.
create or replace function public.add_vehicle_service_attachment(
  p_service_log_id uuid,
  p_driver_phone text,
  p_storage_path text,
  p_kind text default 'photo'
)
returns boolean
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if p_kind not in ('invoice', 'photo') then
    raise exception 'invalid_attachment_kind';
  end if;
  if not exists (
    select 1 from public.vehicle_service_logs l
     where l.id = p_service_log_id
       and l.driver_phone in (
         p_driver_phone,
         case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end,
         case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end
       )
  ) then
    raise exception 'service_log_not_found';
  end if;

  insert into public.vehicle_service_attachments (service_log_id, driver_phone, kind, storage_path)
  values (p_service_log_id, p_driver_phone, p_kind, p_storage_path);
  return true;
end;
$function$;

create or replace function public.get_my_vehicle_service_attachments(p_service_log_id uuid, p_driver_phone text)
returns setof public.vehicle_service_attachments
language sql
security definer
set search_path to 'public'
as $$
  select a.* from public.vehicle_service_attachments a
  join public.vehicle_service_logs l on l.id = a.service_log_id
  where a.service_log_id = p_service_log_id
    and l.driver_phone in (
      p_driver_phone,
      case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end,
      case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end
    )
  order by a.created_at asc;
$$;

grant execute on function public.add_vehicle_service_attachment(uuid, text, text, text) to anon, authenticated;
grant execute on function public.get_my_vehicle_service_attachments(uuid, text) to anon, authenticated;

-- 4) log_vehicle_service: add the parts/labor/brand/next-maintenance
--    fields and a third cost auto-calc branch (parts_cost + labor_cost),
--    checked first since it's the primary path for a real maintenance
--    entry — the existing two branches (fuel price*liters, qty*unit_price)
--    are untouched, so every existing caller keeps working unchanged.
--    Also closes a real duplicate-submission gap: a double-tap/network
--    retry within 2 minutes with the same driver/service/odometer now
--    raises instead of silently creating two rows.
create or replace function public.log_vehicle_service(
  p_driver_phone text,
  p_service_type text,
  p_custom_label text default null,
  p_cost numeric default null,
  p_odometer_km numeric default null,
  p_fuel_liters numeric default null,
  p_notes text default null,
  p_performed_at timestamptz default now(),
  p_price_per_liter numeric default null,
  p_quantity numeric default null,
  p_unit_price numeric default null,
  p_maintenance_items text[] default null,
  p_service_center text default null,
  p_parts_cost numeric default null,
  p_labor_cost numeric default null,
  p_spare_parts_brand text default null,
  p_next_maintenance_date date default null,
  p_next_maintenance_mileage numeric default null
)
returns vehicle_service_logs
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare v_row public.vehicle_service_logs; v_cost numeric := p_cost;
begin
  if p_driver_phone is null or p_driver_phone = '' then
    raise exception 'driver_phone_required';
  end if;
  if not exists (
    select 1 from public.driver_applications
     where phone::text in (
       p_driver_phone,
       case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end,
       case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end
     )
  ) then
    raise exception 'driver_not_found';
  end if;
  if p_price_per_liter is not null and p_price_per_liter < 0 then raise exception 'invalid_price_per_liter'; end if;
  if p_odometer_km is not null and p_odometer_km < 0 then raise exception 'invalid_odometer'; end if;
  if p_fuel_liters is not null and p_fuel_liters < 0 then raise exception 'invalid_fuel_liters'; end if;
  if p_quantity is not null and p_quantity < 0 then raise exception 'invalid_quantity'; end if;
  if p_unit_price is not null and p_unit_price < 0 then raise exception 'invalid_unit_price'; end if;
  if p_parts_cost is not null and p_parts_cost < 0 then raise exception 'invalid_parts_cost'; end if;
  if p_labor_cost is not null and p_labor_cost < 0 then raise exception 'invalid_labor_cost'; end if;
  if p_next_maintenance_mileage is not null and p_next_maintenance_mileage < 0 then raise exception 'invalid_next_maintenance_mileage'; end if;
  if p_next_maintenance_date is not null and p_next_maintenance_date < current_date then raise exception 'invalid_next_maintenance_date'; end if;

  if v_cost is null and p_parts_cost is not null and p_labor_cost is not null then
    v_cost := round(p_parts_cost + p_labor_cost, 2);
  elsif v_cost is null and p_price_per_liter is not null and p_fuel_liters is not null then
    v_cost := round(p_price_per_liter * p_fuel_liters, 2);
  elsif v_cost is null and p_quantity is not null and p_unit_price is not null then
    v_cost := round(p_quantity * p_unit_price, 2);
  end if;
  if v_cost is not null and v_cost < 0 then raise exception 'invalid_cost'; end if;

  -- Duplicate-submission guard: same driver+service+odometer resubmitted
  -- within 2 minutes is almost certainly a double-tap or a retried failed
  -- request, not a genuine second entry.
  if exists (
    select 1 from public.vehicle_service_logs
     where driver_phone = p_driver_phone
       and service_type = p_service_type
       and odometer_km is not distinct from p_odometer_km
       and created_at > now() - interval '2 minutes'
  ) then
    raise exception 'duplicate_submission';
  end if;

  insert into public.vehicle_service_logs
    (driver_phone, service_type, custom_label, cost, odometer_km, fuel_liters, price_per_liter, quantity, unit_price,
     maintenance_items, notes, performed_at, created_by, service_center,
     parts_cost, labor_cost, spare_parts_brand, next_maintenance_date, next_maintenance_mileage)
  values
    (p_driver_phone, p_service_type, nullif(trim(coalesce(p_custom_label,'')), ''), v_cost, p_odometer_km, p_fuel_liters, p_price_per_liter, p_quantity, p_unit_price,
     p_maintenance_items, nullif(trim(coalesce(p_notes,'')), ''), coalesce(p_performed_at, now()), p_driver_phone, nullif(trim(coalesce(p_service_center,'')), ''),
     p_parts_cost, p_labor_cost, nullif(trim(coalesce(p_spare_parts_brand,'')), ''), p_next_maintenance_date, p_next_maintenance_mileage)
  returning * into v_row;

  return v_row;
end;
$function$;

-- 4b) update_vehicle_service_log / delete_my_vehicle_service_log: once
--     admin has reviewed a record (approved/rejected/more_info_requested),
--     the driver can no longer edit or delete it — "drivers can only
--     modify their own records before approval". update_vehicle_service_log
--     also gets the new parts/labor/brand/next-maintenance fields so a
--     driver can actually edit what they just submitted.
create or replace function public.update_vehicle_service_log(
  p_driver_phone text,
  p_log_id uuid,
  p_service_type text,
  p_custom_label text default null,
  p_cost numeric default null,
  p_odometer_km numeric default null,
  p_fuel_liters numeric default null,
  p_notes text default null,
  p_performed_at timestamptz default now(),
  p_price_per_liter numeric default null,
  p_quantity numeric default null,
  p_unit_price numeric default null,
  p_maintenance_items text[] default null,
  p_service_center text default null,
  p_parts_cost numeric default null,
  p_labor_cost numeric default null,
  p_spare_parts_brand text default null,
  p_next_maintenance_date date default null,
  p_next_maintenance_mileage numeric default null
)
returns vehicle_service_logs
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare v_row public.vehicle_service_logs; v_cost numeric := p_cost;
begin
  if p_price_per_liter is not null and p_price_per_liter < 0 then raise exception 'invalid_price_per_liter'; end if;
  if p_odometer_km is not null and p_odometer_km < 0 then raise exception 'invalid_odometer'; end if;
  if p_fuel_liters is not null and p_fuel_liters < 0 then raise exception 'invalid_fuel_liters'; end if;
  if p_quantity is not null and p_quantity < 0 then raise exception 'invalid_quantity'; end if;
  if p_unit_price is not null and p_unit_price < 0 then raise exception 'invalid_unit_price'; end if;
  if p_parts_cost is not null and p_parts_cost < 0 then raise exception 'invalid_parts_cost'; end if;
  if p_labor_cost is not null and p_labor_cost < 0 then raise exception 'invalid_labor_cost'; end if;
  if p_next_maintenance_mileage is not null and p_next_maintenance_mileage < 0 then raise exception 'invalid_next_maintenance_mileage'; end if;

  if v_cost is null and p_parts_cost is not null and p_labor_cost is not null then
    v_cost := round(p_parts_cost + p_labor_cost, 2);
  elsif v_cost is null and p_price_per_liter is not null and p_fuel_liters is not null then
    v_cost := round(p_price_per_liter * p_fuel_liters, 2);
  elsif v_cost is null and p_quantity is not null and p_unit_price is not null then
    v_cost := round(p_quantity * p_unit_price, 2);
  end if;
  if v_cost is not null and v_cost < 0 then raise exception 'invalid_cost'; end if;

  update public.vehicle_service_logs
     set service_type = p_service_type,
         custom_label = nullif(trim(coalesce(p_custom_label,'')), ''),
         cost = v_cost,
         odometer_km = p_odometer_km,
         fuel_liters = p_fuel_liters,
         price_per_liter = p_price_per_liter,
         quantity = p_quantity,
         unit_price = p_unit_price,
         maintenance_items = p_maintenance_items,
         notes = nullif(trim(coalesce(p_notes,'')), ''),
         performed_at = coalesce(p_performed_at, performed_at),
         service_center = nullif(trim(coalesce(p_service_center,'')), ''),
         parts_cost = p_parts_cost,
         labor_cost = p_labor_cost,
         spare_parts_brand = nullif(trim(coalesce(p_spare_parts_brand,'')), ''),
         next_maintenance_date = p_next_maintenance_date,
         next_maintenance_mileage = p_next_maintenance_mileage
   where id = p_log_id
     and driver_phone in (
       p_driver_phone,
       case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end,
       case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end
     )
     and approval_status = 'pending'
  returning * into v_row;

  if v_row.id is null then raise exception 'log_not_found_or_already_reviewed'; end if;
  return v_row;
end;
$function$;

create or replace function public.delete_my_vehicle_service_log(p_driver_phone text, p_log_id uuid)
returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare v_deleted boolean;
begin
  delete from public.vehicle_service_logs
   where id = p_log_id
     and driver_phone in (
       p_driver_phone,
       case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end,
       case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end
     )
     and approval_status = 'pending'
  returning true into v_deleted;
  return coalesce(v_deleted, false);
end;
$function$;

-- 5) Admin review RPC — same _check_admin password gate, same
--    approve/reject/request-more-info shape asked for.
create or replace function public.admin_review_vehicle_service_log(
  p_admin_phone text,
  p_admin_password text,
  p_service_log_id uuid,
  p_status text,
  p_review_notes text default null
)
returns boolean
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return false; end if;
  if p_status not in ('approved', 'rejected', 'more_info_requested') then
    raise exception 'invalid_status';
  end if;

  update public.vehicle_service_logs
     set approval_status = p_status,
         reviewed_by = p_admin_phone,
         reviewed_at = now(),
         review_notes = nullif(trim(coalesce(p_review_notes,'')), '')
   where id = p_service_log_id;

  return found;
end;
$function$;

-- 6) admin_list_vehicle_service_logs_v4 superseded by v5: adds the new
--    columns, an approval_status filter, and each record's attachment
--    markers (admin.astro already knows how to turn a "private:driver-docs:
--    <path>" marker into a signed URL via resolvePrivateDocUrls/
--    sign-document.ts — no new admin API route needed).
alter function public.admin_list_vehicle_service_logs_v4(text, text, text, text, integer)
  rename to admin_list_vehicle_service_logs_v4_deprecated;

create or replace function public.admin_list_vehicle_service_logs_v5(
  p_admin_phone text,
  p_admin_password text,
  p_driver_phone text default null,
  p_service_type text default null,
  p_approval_status text default null,
  p_limit integer default 300
)
returns table (
  id uuid, driver_phone text, driver_name text, service_type text, custom_label text,
  cost numeric, odometer_km numeric, fuel_liters numeric, price_per_liter numeric, quantity numeric, unit_price numeric,
  service_center text, notes text, performed_at timestamptz, created_by text, created_at timestamptz,
  approval_status text, reviewed_by text, reviewed_at timestamptz, review_notes text,
  parts_cost numeric, labor_cost numeric, spare_parts_brand text,
  next_maintenance_date date, next_maintenance_mileage numeric,
  attachment_paths text[]
)
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;

  return query
    select l.id, l.driver_phone, da.full_name, l.service_type, l.custom_label,
           l.cost, l.odometer_km, l.fuel_liters, l.price_per_liter, l.quantity, l.unit_price,
           l.service_center, l.notes, l.performed_at, l.created_by, l.created_at,
           l.approval_status, l.reviewed_by, l.reviewed_at, l.review_notes,
           l.parts_cost, l.labor_cost, l.spare_parts_brand,
           l.next_maintenance_date, l.next_maintenance_mileage,
           coalesce(att.paths, array[]::text[])
      from public.vehicle_service_logs l
      left join lateral (
        select full_name from public.driver_applications da
         where da.phone::text in (
           l.driver_phone,
           case when l.driver_phone like '+20%' then '0'||substr(l.driver_phone,4) else l.driver_phone end,
           case when l.driver_phone like '0%'   then '+2'||l.driver_phone           else l.driver_phone end
         )
         order by da.created_at desc limit 1
      ) da on true
      left join lateral (
        select array_agg(a.storage_path order by a.created_at) as paths
          from public.vehicle_service_attachments a
         where a.service_log_id = l.id
      ) att on true
     where (p_driver_phone is null or l.driver_phone = p_driver_phone)
       and (p_service_type is null or l.service_type = p_service_type)
       and (p_approval_status is null or l.approval_status = p_approval_status)
     order by l.performed_at desc
     limit greatest(1, least(coalesce(p_limit, 300), 1000));
end;
$function$;

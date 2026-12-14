-- وصّلها — Vehicle Maintenance module, Phase 4: custom service fields.
-- The 'other' service_type already goes through the full Phase 1/2
-- approval workflow and already captures custom_label (service name),
-- parts_cost/labor_cost, spare_parts_brand, next_maintenance_date/
-- mileage, service_center, notes, and attachments (all added in
-- security-224/the form screen already wires usesFlatCost = true for
-- 'other', same as the generic "maintenance"/"inspection" flat-cost
-- types) — confirmed before building, so this migration only adds the
-- 3 fields genuinely missing from the spec for a custom service:
-- category, a free-text description (distinct from the existing
-- driver-facing `notes`), and warranty info.
--
-- Safe to re-run.
set search_path = public, extensions;

alter table public.vehicle_service_logs
  add column if not exists custom_category text,
  add column if not exists custom_description text,
  add column if not exists warranty_info text;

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
  p_next_maintenance_mileage numeric default null,
  p_custom_category text default null,
  p_custom_description text default null,
  p_warranty_info text default null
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
     parts_cost, labor_cost, spare_parts_brand, next_maintenance_date, next_maintenance_mileage,
     custom_category, custom_description, warranty_info)
  values
    (p_driver_phone, p_service_type, nullif(trim(coalesce(p_custom_label,'')), ''), v_cost, p_odometer_km, p_fuel_liters, p_price_per_liter, p_quantity, p_unit_price,
     p_maintenance_items, nullif(trim(coalesce(p_notes,'')), ''), coalesce(p_performed_at, now()), p_driver_phone, nullif(trim(coalesce(p_service_center,'')), ''),
     p_parts_cost, p_labor_cost, nullif(trim(coalesce(p_spare_parts_brand,'')), ''), p_next_maintenance_date, p_next_maintenance_mileage,
     nullif(trim(coalesce(p_custom_category,'')), ''), nullif(trim(coalesce(p_custom_description,'')), ''), nullif(trim(coalesce(p_warranty_info,'')), ''))
  returning * into v_row;

  return v_row;
end;
$function$;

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
  p_next_maintenance_mileage numeric default null,
  p_custom_category text default null,
  p_custom_description text default null,
  p_warranty_info text default null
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
         next_maintenance_mileage = p_next_maintenance_mileage,
         custom_category = nullif(trim(coalesce(p_custom_category,'')), ''),
         custom_description = nullif(trim(coalesce(p_custom_description,'')), ''),
         warranty_info = nullif(trim(coalesce(p_warranty_info,'')), '')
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

-- admin_list_vehicle_service_logs_v5 superseded by v6 (return shape
-- changed — same "new name per enhanced version" convention as v4→v5).
alter function public.admin_list_vehicle_service_logs_v5(text, text, text, text, text, integer)
  rename to admin_list_vehicle_service_logs_v5_deprecated;

create or replace function public.admin_list_vehicle_service_logs_v6(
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
  custom_category text, custom_description text, warranty_info text,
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
           l.custom_category, l.custom_description, l.warranty_info,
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

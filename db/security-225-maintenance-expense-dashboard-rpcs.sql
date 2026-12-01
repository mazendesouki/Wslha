-- وصّلها — Phase 3 prep: get_my_vehicle_service_monthly_totals,
-- get_my_vehicle_service_summary, and admin_vehicle_service_summary all
-- predate the approval_status concept (security-224) and summed every
-- row unconditionally. A rejected entry (admin decided it was invalid —
-- duplicate, wrong, fraudulent) should not count toward "total expenses"
-- in either the driver's own dashboard or the admin fleet-cost report.
-- Pending/approved/more_info_requested all still count — that money was
-- genuinely spent, approval is about confirming the paperwork, not
-- whether the expense happened. Same signature/return shape on both
-- functions, so this is a safe in-place CREATE OR REPLACE (no new
-- version name needed, unlike admin_list_vehicle_service_logs_v4→v5).
--
-- Also adds get_my_vehicle_service_yearly_breakdown and
-- get_my_vehicle_service_available_years for the driver's year/month
-- expense dashboard (same drill-down idea as orders_screen.dart's
-- year/month picker, but a dedicated lightweight aggregate instead of
-- shipping every raw row to group client-side).
--
-- Safe to re-run.
set search_path = public, extensions;

create or replace function public.get_my_vehicle_service_monthly_totals(p_driver_phone text, p_year integer, p_month integer)
returns table(service_type text, entries_count bigint, total_cost numeric)
language sql
stable security definer
set search_path to 'public', 'extensions'
as $function$
  select service_type, count(*) as entries_count, sum(coalesce(cost, 0)) as total_cost
    from public.vehicle_service_logs
   where driver_phone in (
       p_driver_phone,
       case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end,
       case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end
     )
     and extract(year from performed_at) = p_year
     and extract(month from performed_at) = p_month
     and approval_status <> 'rejected'
   group by service_type
   order by total_cost desc;
$function$;

create or replace function public.get_my_vehicle_service_summary(p_driver_phone text)
returns table(service_type text, maintenance_item_key text, custom_label text, entries_count bigint, total_cost numeric, last_performed_at timestamptz)
language sql
stable security definer
set search_path to 'public', 'extensions'
as $function$
  with canon as (
    select
      service_type,
      case when service_type = 'maintenance' and maintenance_items is not null and array_length(maintenance_items, 1) = 1
           then maintenance_items[1] else null end as maintenance_item_key,
      case when service_type = 'other' then custom_label else null end as custom_label,
      cost, performed_at
      from public.vehicle_service_logs
     where driver_phone in (
         p_driver_phone,
         case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end,
         case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end
       )
       and approval_status <> 'rejected'
  )
  select service_type, maintenance_item_key, custom_label,
         count(*) as entries_count, sum(coalesce(cost, 0)) as total_cost, max(performed_at) as last_performed_at
    from canon
   group by service_type, maintenance_item_key, custom_label
   order by last_performed_at desc;
$function$;

create or replace function public.admin_vehicle_service_summary(p_admin_phone text, p_admin_password text)
returns table(service_type text, entries_count bigint, total_cost numeric, total_fuel_liters numeric)
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
begin
  if not public._check_admin(p_admin_phone, p_admin_password) then return; end if;

  return query
    select l.service_type, count(*)::bigint, coalesce(sum(l.cost), 0), coalesce(sum(l.fuel_liters), 0)
      from public.vehicle_service_logs l
     where l.approval_status <> 'rejected'
     group by l.service_type
     order by l.service_type;
end;
$function$;

create or replace function public.get_my_vehicle_service_yearly_breakdown(p_driver_phone text, p_year integer)
returns table(month integer, entries_count bigint, total_cost numeric)
language sql
stable security definer
set search_path to 'public', 'extensions'
as $function$
  select extract(month from performed_at)::integer as month, count(*) as entries_count, sum(coalesce(cost, 0)) as total_cost
    from public.vehicle_service_logs
   where driver_phone in (
       p_driver_phone,
       case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end,
       case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end
     )
     and extract(year from performed_at) = p_year
     and approval_status <> 'rejected'
   group by 1
   order by 1 desc;
$function$;

create or replace function public.get_my_vehicle_service_available_years(p_driver_phone text)
returns table(year integer)
language sql
stable security definer
set search_path to 'public', 'extensions'
as $function$
  select distinct extract(year from performed_at)::integer as year
    from public.vehicle_service_logs
   where driver_phone in (
       p_driver_phone,
       case when p_driver_phone like '+20%' then '0'||substr(p_driver_phone,4) else p_driver_phone end,
       case when p_driver_phone like '0%'   then '+2'||p_driver_phone           else p_driver_phone end
     )
   order by 1 desc;
$function$;

grant execute on function public.get_my_vehicle_service_yearly_breakdown(text, integer) to anon, authenticated;
grant execute on function public.get_my_vehicle_service_available_years(text) to anon, authenticated;

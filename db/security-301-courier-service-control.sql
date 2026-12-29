-- Gives courier its own admin kill-switch instead of silently inheriting
-- whatever on/off state rides_local happens to be in.

insert into public.service_controls (service_key, label_ar, status)
values ('rides_courier', '📦 توصيل مستندات وطرود', 'on')
on conflict (service_key) do nothing;

create or replace function public._guard_ride_service_control()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare v_key text;
begin
  v_key := case new.ride_type
    when 'external' then 'rides_external'
    when 'airport'   then 'rides_airport'
    when 'courier'   then 'rides_courier'
    else 'rides_local'
  end;
  if not public.is_service_active(v_key) then
    raise exception 'service_unavailable: %', v_key;
  end if;
  return new;
end;
$function$;

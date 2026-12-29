-- =====================================================================
--  وصّلها — Security #320: سوق المستعمل في تبويب "الإنفاق حسب الفئة" (Phase 12)
-- =====================================================================
--  اختبار رجوعي (Phase 12): get_customer_spending_by_category
--  (security-237) بيقرأ من rides/orders مباشرة، ومكنش عارف حاجة عن
--  marketplace_checkout_orders. النتيجة:
--  - طلبات سوق المستعمل اللي توصيلها "عن طريق وصّلها" (delivery_method
--    = 'wslha') بتتسجل في orders برضو (source='used_marketplace')
--    فكانت بتظهر، لكن مدموجة جوه فئة "📦 توصيل عام" العامة بدل ما
--    تتميّز كسوق مستعمل.
--  - طلبات التوصيل الذاتي من البائع (delivery_method = 'seller') مفيهاش
--    صف في orders خالص — فكانت مش بتظهر في الإنفاق خالص، يعني إجمالي
--    إنفاق العميل كان بيبان أقل من الحقيقي.
--  الإصلاح: استبعاد طلبات سوق المستعمل من فرع orders الحالي، وإضافة
--  فرع جديد يقرأ من marketplace_checkout_orders مباشرة (حالة الدفع
--  paid/partially_paid، بنفس معيار Phase 10 في security-318) تحت فئة
--  موحّدة 'marketplace' بغض النظر عن طريقة التوصيل. نفس الإصلاح بالظبط
--  مطبّق على الدالتين التانيين اللي بيستخدموا نفس النمط من security-238:
--  get_customer_spending_calendar (تقويم الإنفاق) و
--  get_customer_trip_line_items (تفاصيل الحركات خلف يوم/فئة معينة).
--  آمن لإعادة التشغيل — نفس توقيعات الدوال وأسماء الإرجاع بالظبط.
-- =====================================================================
create or replace function public.get_customer_spending_by_category(
  p_customer_phone text, p_period text default 'month', p_period_start timestamptz default null
)
returns table(service_category text, trips bigint, total_spent numeric, avg_per_trip numeric)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_variants text[] := array[
    p_customer_phone,
    case when p_customer_phone like '+20%' then '0'||substr(p_customer_phone,4) else p_customer_phone end,
    case when p_customer_phone like '0%'   then '+2'||p_customer_phone           else p_customer_phone end
  ];
  v_unit  text;
  v_start timestamptz;
  v_end   timestamptz;
begin
  if p_customer_phone is null or length(trim(p_customer_phone)) = 0 then
    raise exception 'customer_phone_required';
  end if;

  v_unit := case
    when p_period = 'day' then 'day'
    when p_period = 'week' then 'week'
    when p_period = 'year' then 'year'
    else 'month'
  end;
  v_start := date_trunc(v_unit, coalesce(p_period_start, now()));
  v_end   := v_start + case v_unit
    when 'day' then interval '1 day'
    when 'week' then interval '1 week'
    when 'year' then interval '1 year'
    else interval '1 month'
  end;

  return query
    with combined as (
      select
        case
          when r.ride_type = 'airport'  then 'ride_airport'
          when r.ride_type = 'external' then 'ride_external'
          else 'ride_local'
        end as category,
        r.fare as amount
      from public.rides r
      where r.customer_phone = any(v_variants)
        and r.status = 'completed'
        and r.created_at >= v_start and r.created_at < v_end
      union all
      select
        case
          when o.store_id is null or o.source in ('general_delivery', 'merchant_delivery') then 'order_delivery'
          else 'order_store'
        end as category,
        o.total as amount
      from public.orders o
      where o.customer_phone = any(v_variants)
        and o.status = 'delivered'
        and coalesce(o.source, '') <> 'used_marketplace'
        and o.created_at >= v_start and o.created_at < v_end
      union all
      select 'marketplace' as category, co.grand_total as amount
      from public.marketplace_checkout_orders co
      where co.customer_phone = any(v_variants)
        and co.payment_status in ('paid', 'partially_paid')
        and co.created_at >= v_start and co.created_at < v_end
    )
    select category as service_category,
           count(*) as trips,
           coalesce(sum(amount), 0) as total_spent,
           round(coalesce(avg(amount), 0), 2) as avg_per_trip
      from combined
     group by category
     order by 3 desc;
end;
$$;

--  نفس الإصلاح بالظبط على الدالتين التانيين اللي بيستخدموا نفس النمط
--  (security-238): تقويم الإنفاق، وتفاصيل الحركات خلف أي يوم/فئة فيه.
create or replace function public.get_customer_spending_calendar(
  p_customer_phone text, p_period text default 'year', p_period_start timestamptz default null
)
returns table(sub_period_start timestamptz, service_category text, trips bigint, total_spent numeric)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_variants text[] := array[
    p_customer_phone,
    case when p_customer_phone like '+20%' then '0'||substr(p_customer_phone,4) else p_customer_phone end,
    case when p_customer_phone like '0%'   then '+2'||p_customer_phone           else p_customer_phone end
  ];
  v_sub_unit text;
  v_start timestamptz;
  v_end   timestamptz;
begin
  if p_customer_phone is null or length(trim(p_customer_phone)) = 0 then
    raise exception 'customer_phone_required';
  end if;

  if p_period = 'week' then
    v_sub_unit := 'day';
    v_start := date_trunc('week', coalesce(p_period_start, now()));
    v_end   := v_start + interval '1 week';
  elsif p_period = 'month' then
    v_sub_unit := 'week';
    v_start := date_trunc('month', coalesce(p_period_start, now()));
    v_end   := v_start + interval '1 month';
  else
    v_sub_unit := 'month';
    v_start := date_trunc('year', coalesce(p_period_start, now()));
    v_end   := v_start + interval '1 year';
  end if;

  return query
    with combined as (
      select
        case
          when r.ride_type = 'airport'  then 'ride_airport'
          when r.ride_type = 'external' then 'ride_external'
          else 'ride_local'
        end as category,
        r.created_at as occurred_at,
        r.fare as amount
      from public.rides r
      where r.customer_phone = any(v_variants)
        and r.status = 'completed'
        and r.created_at >= v_start and r.created_at < v_end
      union all
      select
        case
          when o.store_id is null or o.source in ('general_delivery', 'merchant_delivery') then 'order_delivery'
          else 'order_store'
        end as category,
        o.created_at as occurred_at,
        o.total as amount
      from public.orders o
      where o.customer_phone = any(v_variants)
        and o.status = 'delivered'
        and coalesce(o.source, '') <> 'used_marketplace'
        and o.created_at >= v_start and o.created_at < v_end
      union all
      select 'marketplace' as category, co.created_at as occurred_at, co.grand_total as amount
      from public.marketplace_checkout_orders co
      where co.customer_phone = any(v_variants)
        and co.payment_status in ('paid', 'partially_paid')
        and co.created_at >= v_start and co.created_at < v_end
    )
    select date_trunc(v_sub_unit, occurred_at) as sub_period_start,
           category as service_category,
           count(*) as trips,
           coalesce(sum(amount), 0) as total_spent
      from combined
     group by 1, 2
     order by 1;
end;
$$;

create or replace function public.get_customer_trip_line_items(
  p_customer_phone text, p_period_start timestamptz, p_period_end timestamptz,
  p_category text default null, p_limit int default 50
)
returns table(id uuid, service_category text, occurred_at timestamptz, description text, amount numeric)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_variants text[] := array[
    p_customer_phone,
    case when p_customer_phone like '+20%' then '0'||substr(p_customer_phone,4) else p_customer_phone end,
    case when p_customer_phone like '0%'   then '+2'||p_customer_phone           else p_customer_phone end
  ];
begin
  if p_customer_phone is null or length(trim(p_customer_phone)) = 0 then
    raise exception 'customer_phone_required';
  end if;
  if p_period_start is null or p_period_end is null then
    raise exception 'period_required';
  end if;

  return query
    with combined as (
      select r.id as trip_id,
             case
               when r.ride_type = 'airport'  then 'ride_airport'
               when r.ride_type = 'external' then 'ride_external'
               else 'ride_local'
             end as svc_category,
             r.created_at as occ_at,
             case
               when r.ride_type = 'airport' then
                 (case r.airport_direction when 'arrival' then 'قادم من المطار' when 'departure' then 'متجه للمطار' else 'رحلة مطار' end)
                 || (case when r.flight_number is not null and length(trim(r.flight_number)) > 0 then ' - رحلة ' || r.flight_number else '' end)
               else coalesce(r.from_area, '') || ' → ' || coalesce(r.to_area, '')
             end as descr,
             r.fare as amt
        from public.rides r
       where r.customer_phone = any(v_variants)
         and r.status = 'completed'
         and r.created_at >= p_period_start and r.created_at < p_period_end
       union all
      select o.id as trip_id,
             case
               when o.store_id is null or o.source in ('general_delivery', 'merchant_delivery') then 'order_delivery'
               else 'order_store'
             end as svc_category,
             o.created_at as occ_at,
             coalesce(o.store_name, o.items_summary, 'طلب') as descr,
             o.total as amt
        from public.orders o
       where o.customer_phone = any(v_variants)
         and o.status = 'delivered'
         and coalesce(o.source, '') <> 'used_marketplace'
         and o.created_at >= p_period_start and o.created_at < p_period_end
       union all
      select co.id as trip_id,
             'marketplace' as svc_category,
             co.created_at as occ_at,
             'طلب من سوق المستعمل' as descr,
             co.grand_total as amt
        from public.marketplace_checkout_orders co
       where co.customer_phone = any(v_variants)
         and co.payment_status in ('paid', 'partially_paid')
         and co.created_at >= p_period_start and co.created_at < p_period_end
    )
    select trip_id as id, svc_category as service_category, occ_at as occurred_at, descr as description, amt as amount
      from combined
     where p_category is null or svc_category = p_category
     order by occ_at desc
     limit greatest(coalesce(p_limit, 50), 1);
end;
$$;

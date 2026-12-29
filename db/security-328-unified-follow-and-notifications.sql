-- =====================================================================
--  وصّلها — Security #328: نظام متابعة موحّد + تفضيلات الإشعارات
--
--  البائعون اللي ممكن تتابعهم دلوقتي: المتاجر التقليدية، تجار الفريلانس،
--  وبائعي سوق المستعمل (أفراد وتجار). كان فيه جدولين متابعة جاهزين من
--  مراحل سابقة (freelancer_followers, marketplace_followers) لكن المتاجر
--  التقليدية معندهاش أي آلية متابعة خالص — ده الفجوة اللي الملف ده بيسدها.
--
--  كمان بيضيف notification_preferences (مش موجود قبل كده) عشان نلتزم
--  بقاعدة "لازم موافقة صريحة على إشعارات العروض/الترويج" — افتراضيًا
--  متقفلة (promo_opt_in = false) لحد ما العميل يوافق بنفسه.
--
--  إشعارات "منتج/إعلان جديد من بائع بتابعه" بتتبعت عن طريق send-push
--  الموجودة بالفعل (نفس اللي بتبعت تنبيهات الطلبات/الرحايل) — اتوسّعت
--  هنا بس عشان تقبل قائمة أرقام (phones[]) بدل دور واحد فقط، فنقدر نبعت
--  نداء HTTP واحد لكل المتابعين بدل نداء لكل واحد فيهم.
-- =====================================================================
set search_path = public, extensions;

-- ---------------------------------------------------------------------
-- 1) store_followers — متابعة المتاجر التقليدية (مكانتش موجودة خالص)
-- ---------------------------------------------------------------------
create table if not exists public.store_followers (
  store_id       text not null references public.stores(id) on delete cascade,
  follower_phone text not null,
  created_at     timestamptz not null default now(),
  primary key (store_id, follower_phone)
);

alter table public.store_followers enable row level security;
-- بدون أي policy: الوصول كله عن طريق دوال security definer فقط،
-- نفس أسلوب marketplace_followers تمامًا (RLS مفعّل بدون policies = ممنوع
-- مباشرة لأي anon/authenticated، حتى لو عندهم GRANT على الجدول).
grant select, insert, update, delete on public.store_followers to anon, authenticated;

create index if not exists idx_store_followers_follower on public.store_followers(follower_phone);

create or replace function public.store_toggle_follow(p_follower_phone text, p_store_id text)
returns boolean
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_exists boolean;
begin
  select exists(
    select 1 from public.store_followers
    where store_id = p_store_id and follower_phone = p_follower_phone
  ) into v_exists;

  if v_exists then
    delete from public.store_followers where store_id = p_store_id and follower_phone = p_follower_phone;
    return false; -- بقى مش متابع
  else
    insert into public.store_followers(store_id, follower_phone) values (p_store_id, p_follower_phone)
    on conflict (store_id, follower_phone) do nothing;
    return true; -- بقى متابع
  end if;
end;
$$;
revoke execute on function public.store_toggle_follow(text, text) from anon, authenticated, public;

create or replace function public.store_am_i_following(p_follower_phone text, p_store_id text)
returns boolean
language sql
security definer
set search_path = public, extensions
as $$
  select exists(
    select 1 from public.store_followers
    where store_id = p_store_id and follower_phone = p_follower_phone
  );
$$;
revoke execute on function public.store_am_i_following(text, text) from anon, authenticated, public;

-- عدد المتابعين إحصائية عامة بس (مفيش فيها أرقام هواتف) — آمنة للنشر العام
create or replace function public.store_follower_count(p_store_id text)
returns integer
language sql
security definer
set search_path = public, extensions
as $$
  select count(*)::int from public.store_followers where store_id = p_store_id;
$$;
grant execute on function public.store_follower_count(text) to anon, authenticated;

-- ---------------------------------------------------------------------
-- 2) notification_preferences — موافقة العميل على إشعارات العروض/الترويج
--    افتراضي "مرفوض" (promo_opt_in = false) إلى أن يوافق صراحة.
-- ---------------------------------------------------------------------
create table if not exists public.notification_preferences (
  phone          text primary key,
  promo_opt_in   boolean not null default false,
  updated_at     timestamptz not null default now()
);

alter table public.notification_preferences enable row level security;
grant select, insert, update, delete on public.notification_preferences to anon, authenticated;

create or replace function public.get_notification_preference(p_phone text)
returns boolean
language sql
security definer
set search_path = public, extensions
as $$
  select coalesce((select promo_opt_in from public.notification_preferences where phone = p_phone), false);
$$;
revoke execute on function public.get_notification_preference(text) from anon, authenticated, public;

create or replace function public.set_notification_preference(p_phone text, p_promo_opt_in boolean)
returns boolean
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  insert into public.notification_preferences(phone, promo_opt_in, updated_at)
  values (p_phone, p_promo_opt_in, now())
  on conflict (phone) do update set promo_opt_in = excluded.promo_opt_in, updated_at = now();
  return p_promo_opt_in;
end;
$$;
revoke execute on function public.set_notification_preference(text, boolean) from anon, authenticated, public;

-- ---------------------------------------------------------------------
-- 3) عدد متابعين سوق المستعمل — ما كانش فيه دالة إحصائية جاهزة
-- ---------------------------------------------------------------------
create or replace function public.marketplace_follower_count(p_seller_phone text)
returns integer
language sql
security definer
set search_path = public, extensions
as $$
  select count(*)::int from public.marketplace_followers where seller_phone = p_seller_phone;
$$;
grant execute on function public.marketplace_follower_count(text) to anon, authenticated;

-- ---------------------------------------------------------------------
-- 4) قائمتي الموحّدة: كل اللي بتابعهم عبر الأنظمة الأربعة في استعلام واحد
-- ---------------------------------------------------------------------
create or replace function public.my_followed_entities(p_phone text)
returns table(kind text, entity_id text, name text, avatar_url text, followed_at timestamptz)
language sql
security definer
set search_path = public, extensions
as $$
  select 'store'::text, s.id, s.name, s.cover_image_url, sf.created_at
  from public.store_followers sf
  join public.stores s on s.id = sf.store_id
  where sf.follower_phone = p_phone

  union all

  select 'freelancer'::text, fm.phone, fm.display_name, fm.avatar_url, ff.created_at
  from public.freelancer_followers ff
  join public.freelancer_merchants fm on fm.phone = ff.freelancer_phone
  where ff.follower_phone = p_phone

  union all

  select
    case when ms.seller_type = 'commercial' then 'marketplace_business' else 'marketplace_individual' end,
    ms.seller_phone, ms.display_name, ms.avatar_url, mf.created_at
  from public.marketplace_followers mf
  join public.marketplace_sellers ms on ms.seller_phone = mf.seller_phone
  where mf.customer_phone = p_phone

  order by 5 desc;
$$;
revoke execute on function public.my_followed_entities(text) from anon, authenticated, public;

-- ---------------------------------------------------------------------
-- 5) تعويض فجوة Phase 2: freelancer_my_following (متوازية مع marketplace)
-- ---------------------------------------------------------------------
create or replace function public.freelancer_my_following(p_follower_phone text)
returns setof text
language sql
security definer
set search_path = public, extensions
as $$
  select freelancer_phone from public.freelancer_followers where follower_phone = p_follower_phone;
$$;
revoke execute on function public.freelancer_my_following(text) from anon, authenticated, public;

create or replace function public.freelancer_am_i_following(p_follower_phone text, p_freelancer_phone text)
returns boolean
language sql
security definer
set search_path = public, extensions
as $$
  select exists(
    select 1 from public.freelancer_followers
    where freelancer_phone = p_freelancer_phone and follower_phone = p_follower_phone
  );
$$;
revoke execute on function public.freelancer_am_i_following(text, text) from anon, authenticated, public;

-- ---------------------------------------------------------------------
-- 6) نواة الإرسال الموحّدة: فلترة المتابعين بالموافقة + استدعاء send-push
--    بنداء واحد لكل الأرقام (phones[]) بدل نداء منفصل لكل متابع.
-- ---------------------------------------------------------------------
create or replace function public._notify_followers_of_new_listing(
  p_follower_phones text[], p_title text, p_body text, p_url text, p_tag text
) returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_opted_in text[];
begin
  if p_follower_phones is null or array_length(p_follower_phones, 1) is null then
    return;
  end if;

  select array_agg(np.phone) into v_opted_in
  from public.notification_preferences np
  where np.phone = any(p_follower_phones) and np.promo_opt_in = true;

  if v_opted_in is null or array_length(v_opted_in, 1) is null then
    return;
  end if;

  perform net.http_post(
    url     := 'https://vtikgyiopkjnrwlqnmfx.supabase.co/functions/v1/send-push',
    headers := jsonb_build_object(
      'Content-Type',  'application/json',
      'x-push-secret', public._push_trigger_secret(),
      'apikey',        'sb_publishable_PLSnpvCT-sAyUMtymNgTwA_QmL2suw4'
    ),
    body    := jsonb_build_object(
      'phones', to_jsonb(v_opted_in),
      'title',  p_title,
      'body',   p_body,
      'url',    p_url,
      'tag',    p_tag,
      'type',   'new_listing'
    )
  );
end;
$$;

-- ---------------------------------------------------------------------
-- 7) Triggers: إشعار المتابعين عند نشر منتج/إعلان جديد
-- ---------------------------------------------------------------------

-- 7a) منتج جديد في متجر تقليدي
create or replace function public.notify_store_followers_new_product()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_store_name text;
  v_followers  text[];
begin
  if new.is_available then
    select name into v_store_name from public.stores where id = new.store_id;
    select array_agg(follower_phone) into v_followers
    from public.store_followers where store_id = new.store_id;

    perform public._notify_followers_of_new_listing(
      v_followers,
      '🆕 منتج جديد من ' || coalesce(v_store_name, ''),
      coalesce(new.name, ''),
      '/store/' || new.store_id,
      'wslha-newproduct-' || new.id
    );
  end if;
  return new;
end;
$$;
drop trigger if exists trg_notify_store_followers_new_product on public.products;
create trigger trg_notify_store_followers_new_product
  after insert on public.products
  for each row execute function public.notify_store_followers_new_product();

-- 7b) إعلان جديد من تاجر فريلانس
create or replace function public.notify_freelancer_followers_new_listing()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_name      text;
  v_followers text[];
begin
  if new.status = 'active' then
    select display_name into v_name from public.freelancer_merchants where phone = new.freelancer_phone;
    select array_agg(follower_phone) into v_followers
    from public.freelancer_followers where freelancer_phone = new.freelancer_phone;

    perform public._notify_followers_of_new_listing(
      v_followers,
      '🆕 خدمة جديدة من ' || coalesce(v_name, ''),
      coalesce(new.title, ''),
      '/freelancer/' || new.freelancer_phone,
      'wslha-newservice-' || new.id
    );
  end if;
  return new;
end;
$$;
drop trigger if exists trg_notify_freelancer_followers_new_listing on public.freelancer_listings;
create trigger trg_notify_freelancer_followers_new_listing
  after insert on public.freelancer_listings
  for each row execute function public.notify_freelancer_followers_new_listing();

-- 7c) منتج سوق مستعمل اتوافق عليه حديثًا (approved) — مش عند الإدراج لأنه
--     بيعدي مراجعة أول، فالإشعار المفيد هو لحظة الموافقة فعليًا.
create or replace function public.notify_marketplace_followers_new_product()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_name      text;
  v_followers text[];
begin
  if new.status = 'approved' and old.status is distinct from 'approved' then
    select display_name into v_name from public.marketplace_sellers where seller_phone = new.seller_phone;
    select array_agg(customer_phone) into v_followers
    from public.marketplace_followers where seller_phone = new.seller_phone;

    perform public._notify_followers_of_new_listing(
      v_followers,
      '🆕 إعلان جديد من ' || coalesce(v_name, ''),
      coalesce(new.title, ''),
      '/used-goods/seller/' || new.seller_phone,
      'wslha-newad-' || new.id
    );
  end if;
  return new;
end;
$$;
drop trigger if exists trg_notify_marketplace_followers_new_product on public.marketplace_products;
create trigger trg_notify_marketplace_followers_new_product
  after update of status on public.marketplace_products
  for each row execute function public.notify_marketplace_followers_new_product();

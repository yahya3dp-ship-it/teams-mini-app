-- ============================================================
-- supervisors_db  |  الإصدار v1.4  |  2026-12-24
-- بيضيف كل خانات العمال والسيارات للجدولين الموجودين.
-- شغله لوحده، سواء v1.3 اتشغل قبل كده أو لأ.
--
-- الجديد عن v1.3 (العمال بس): سواق؟ ورخصة؟ بنعم/لا، ومقاس الحذاء، ومقاس الزي.
-- "رخصة؟" (has_license) بدل "رخصة قيادة" (driving_license).
--
-- * مابيمسحش أي بيانات. عمود driving_license بيتشال بس لو كل قيمه اتنقلت أو كان فاضي.
-- * ينفع يتشغل أكتر من مرة من غير ضرر.
-- * لو حصل أي خطأ، كل التعديلات بتترجع كأن الملف ماتشغلش.
-- * آخر نتيجة بتظهر هي تقرير المراجعة (قراءة فقط).
-- ============================================================

begin;

-- 1) التأكد إن القاعدة زي المتوقع قبل أي تعديل
do $$
declare
  missing text;
begin
  select string_agg(x.t || '.' || x.c, ', ') into missing
  from (values ('workers','code'), ('workers','name'), ('workers','job'), ('workers','phone'), ('workers','active'),
               ('vehicles','code'), ('vehicles','plate'), ('vehicles','type'), ('vehicles','active')) as x(t, c)
  where not exists (select 1 from information_schema.columns i
                    where i.table_schema = 'public' and i.table_name = x.t and i.column_name = x.c);
  if missing is not null then
    raise exception 'v1.4: أعمدة متوقعة مش موجودة: %. ماحصلش أي تعديل.', missing;
  end if;

  if not exists (select 1 from information_schema.columns
                 where table_schema = 'public' and table_name = 'vehicles' and column_name = 'code'
                   and data_type in ('text', 'character varying')
                   and coalesce(character_maximum_length, 100) >= 8) then
    raise exception 'v1.4: عمود vehicles.code مش نصي أو قصير. ماحصلش أي تعديل.';
  end if;
end $$;

-- 2) العمال (code = الرقم الوظيفي، name = الاسم، phone = رقم الجوال: موجودين من v1.2)
alter table public.workers
  add column if not exists iqama_no         text,
  add column if not exists designation      text,
  add column if not exists sponsorship_type text,
  add column if not exists first_issue      text,
  add column if not exists iqama_end        date,
  add column if not exists ajeer_end        date,
  add column if not exists sceco_card_end   date,
  add column if not exists drive_link       text,
  add column if not exists is_driver        text,
  add column if not exists has_license      text,
  add column if not exists qualification    text,
  add column if not exists shoe_size        text,
  add column if not exists uniform_size     text,
  add column if not exists iqama_profession text,
  add column if not exists email            text,
  add column if not exists qiwa_start       date,
  add column if not exists qiwa_end         date,
  add column if not exists housing_location text,
  add column if not exists salary           numeric,
  add column if not exists nationality      text,
  add column if not exists rating           text,
  add column if not exists notes            text;

comment on column public.workers.code             is 'الرقم الوظيفي';
comment on column public.workers.name             is 'الاسم';
comment on column public.workers.phone            is 'رقم الجوال';
comment on column public.workers.iqama_no         is 'رقم الإقامة';
comment on column public.workers.designation      is 'الصفة';
comment on column public.workers.sponsorship_type is 'نوع الكفالة';
comment on column public.workers.first_issue      is 'إصدار لأول مرة';
comment on column public.workers.iqama_end        is 'نهاية الإقامة';
comment on column public.workers.ajeer_end        is 'نهاية عقد أجير';
comment on column public.workers.sceco_card_end   is 'نهاية كرت سكيكو';
comment on column public.workers.drive_link       is 'رابط Drive';
comment on column public.workers.is_driver        is 'سواق؟ (نعم / لا)';
comment on column public.workers.has_license      is 'رخصة؟ (نعم / لا)';
comment on column public.workers.qualification    is 'تأهيل';
comment on column public.workers.shoe_size        is 'مقاس الحذاء';
comment on column public.workers.uniform_size     is 'مقاس الزي';
comment on column public.workers.iqama_profession is 'مهنة الإقامة';
comment on column public.workers.email            is 'الإيميل';
comment on column public.workers.qiwa_start       is 'بداية عقد قوى';
comment on column public.workers.qiwa_end         is 'نهاية عقد قوى';
comment on column public.workers.housing_location is 'موقع السكن';
comment on column public.workers.salary           is 'الراتب';
comment on column public.workers.nationality      is 'الجنسية';
comment on column public.workers.rating           is 'التقييم';
comment on column public.workers.notes            is 'ملاحظات';

-- "سواق؟" و"رخصة؟" بيقبلوا نعم أو لا أو فاضي بس
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'workers_yes_no'
                 and conrelid = 'public.workers'::regclass) then
    alter table public.workers add constraint workers_yes_no check (
      is_driver in ('نعم', 'لا', '') and has_license in ('نعم', 'لا', ''));
  end if;
end $$;

-- نقل "رخصة قيادة" من v1.3 (لو موجود) لعمود "رخصة؟"
do $$
declare
  leftover boolean;
begin
  if exists (select 1 from information_schema.columns where table_schema = 'public'
             and table_name = 'workers' and column_name = 'driving_license') then
    update public.workers set has_license = btrim(driving_license)
    where btrim(driving_license) in ('نعم', 'لا') and coalesce(has_license, '') = '';

    select exists (select 1 from public.workers
                   where btrim(driving_license) <> '' and btrim(driving_license) is distinct from has_license)
      into leftover;
    if not leftover then
      alter table public.workers drop column driving_license;
    end if;
  end if;
end $$;

-- 3) السيارات (plate = رقم اللوحة: موجود من v1.2)
alter table public.vehicles
  add column if not exists registration_type   text,
  add column if not exists branch              text,
  add column if not exists make                text,
  add column if not exists model               text,
  add column if not exists model_year          text,
  add column if not exists serial_no           text,
  add column if not exists chassis_no          text,
  add column if not exists color               text,
  add column if not exists vehicle_status      text,
  add column if not exists ownership_date      date,
  add column if not exists license_end         date,
  add column if not exists inspection_end      date,
  add column if not exists actual_user_id_no   text,
  add column if not exists actual_user_name    text,
  add column if not exists inspection_status   text,
  add column if not exists insurance_status    text,
  add column if not exists impound_status      text,
  add column if not exists istimara_issue_date date,
  add column if not exists vehicle_status_2    text,
  add column if not exists body_type           text;

comment on column public.vehicles.code                is 'كود السيارة (تلقائي لو اتساب من غير قيمة)';
comment on column public.vehicles.plate               is 'رقم اللوحة';
comment on column public.vehicles.registration_type   is 'نوع التسجيل';
comment on column public.vehicles.branch              is 'الفرع';
comment on column public.vehicles.make                is 'الماركة';
comment on column public.vehicles.model               is 'الطراز';
comment on column public.vehicles.model_year          is 'سنة الصنع';
comment on column public.vehicles.serial_no           is 'الرقم التسلسلي';
comment on column public.vehicles.chassis_no          is 'رقم الهيكل';
comment on column public.vehicles.color               is 'اللون الأساسي';
comment on column public.vehicles.vehicle_status      is 'وضع المركبة';
comment on column public.vehicles.ownership_date      is 'تاريخ الملكية';
comment on column public.vehicles.license_end         is 'تاريخ انتهاء رخصة السير';
comment on column public.vehicles.inspection_end      is 'تاريخ انتهاء الفحص';
comment on column public.vehicles.actual_user_id_no   is 'رقم هوية المستخدم الفعلي';
comment on column public.vehicles.actual_user_name    is 'اسم المستخدم الفعلي';
comment on column public.vehicles.inspection_status   is 'حالة الفحص';
comment on column public.vehicles.insurance_status    is 'حالة التأمين';
comment on column public.vehicles.impound_status      is 'حالة التحفظ';
comment on column public.vehicles.istimara_issue_date is 'تاريخ إصدار الاستمارة';
comment on column public.vehicles.vehicle_status_2    is 'وضع المركبة (الخانة التانية المكررة في القائمة)';
comment on column public.vehicles.body_type           is 'نوع الهيكل';

-- 4) قواعد تسهل الاستيراد وتمنع الغلط
-- الخانات دي مش موجودة أو ممكن تكون فاضية في ملفات المستخدم
alter table public.workers  alter column job   drop not null;
alter table public.workers  alter column phone drop not null;
alter table public.vehicles alter column type  drop not null;

-- كود تلقائي للسيارة (CAR-0001 ...) وحالة "نشط" تلقائية، لو مفيش قيمة افتراضية من الأول
create sequence if not exists public.vehicles_code_seq;
do $$
begin
  if not exists (select 1 from information_schema.columns where table_schema = 'public'
                 and table_name = 'vehicles' and column_name = 'code' and column_default is not null) then
    alter table public.vehicles alter column code
      set default 'CAR-' || lpad(nextval('public.vehicles_code_seq')::text, 4, '0');
  end if;
  if not exists (select 1 from information_schema.columns where table_schema = 'public'
                 and table_name = 'workers' and column_name = 'active' and column_default is not null) then
    alter table public.workers alter column active set default true;
  end if;
  if not exists (select 1 from information_schema.columns where table_schema = 'public'
                 and table_name = 'vehicles' and column_name = 'active' and column_default is not null) then
    alter table public.vehicles alter column active set default true;
  end if;
end $$;

-- منع تكرار رقم الإقامة ورقم اللوحة (الخانات الفاضية مسموحة)
create unique index if not exists workers_iqama_no_key on public.workers (iqama_no) where iqama_no <> '';
do $$
begin
  if exists (select 1 from public.vehicles where plate <> '' group by plate having count(*) > 1) then
    raise notice 'v1.4: فيه لوحات مكررة، فقاعدة منع التكرار ماتضافتش.';
  else
    create unique index if not exists vehicles_plate_key_v1_3 on public.vehicles (plate) where plate <> '';
  end if;
end $$;

-- رفض التواريخ الهجري (1447-05-01) بدل ما تتسجل غلط كأنها ميلادي
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'workers_dates_gregorian'
                 and conrelid = 'public.workers'::regclass) then
    alter table public.workers add constraint workers_dates_gregorian check (
      least(iqama_end, ajeer_end, sceco_card_end, qiwa_start, qiwa_end) >= date '1900-01-01');
  end if;
  if not exists (select 1 from pg_constraint where conname = 'vehicles_dates_gregorian'
                 and conrelid = 'public.vehicles'::regclass) then
    alter table public.vehicles add constraint vehicles_dates_gregorian check (
      least(ownership_date, license_end, inspection_end, istimara_issue_date) >= date '1900-01-01');
  end if;
end $$;

-- 5) الجدولين يفضلوا مقفولين
alter table public.workers  enable row level security;
alter table public.vehicles enable row level security;

commit;

-- 6) تقرير المراجعة (قراءة فقط، وينفع يتشغل لوحده في أي وقت)
with expected(tbl, col, typ) as (
  values
    ('workers','code','text'), ('workers','name','text'), ('workers','phone','text'),
    ('workers','iqama_no','text'), ('workers','designation','text'), ('workers','sponsorship_type','text'),
    ('workers','first_issue','text'), ('workers','iqama_end','date'), ('workers','ajeer_end','date'),
    ('workers','sceco_card_end','date'), ('workers','drive_link','text'), ('workers','is_driver','text'), ('workers','has_license','text'),
    ('workers','qualification','text'), ('workers','shoe_size','text'), ('workers','uniform_size','text'),
    ('workers','iqama_profession','text'), ('workers','email','text'),
    ('workers','qiwa_start','date'), ('workers','qiwa_end','date'), ('workers','housing_location','text'),
    ('workers','salary','numeric'), ('workers','nationality','text'), ('workers','rating','text'), ('workers','notes','text'),
    ('vehicles','code','text'), ('vehicles','plate','text'), ('vehicles','registration_type','text'),
    ('vehicles','branch','text'), ('vehicles','make','text'), ('vehicles','model','text'), ('vehicles','model_year','text'),
    ('vehicles','serial_no','text'), ('vehicles','chassis_no','text'), ('vehicles','color','text'),
    ('vehicles','vehicle_status','text'), ('vehicles','ownership_date','date'), ('vehicles','license_end','date'),
    ('vehicles','inspection_end','date'), ('vehicles','actual_user_id_no','text'), ('vehicles','actual_user_name','text'),
    ('vehicles','inspection_status','text'), ('vehicles','insurance_status','text'), ('vehicles','impound_status','text'),
    ('vehicles','istimara_issue_date','date'), ('vehicles','vehicle_status_2','text'), ('vehicles','body_type','text')
), cols as (
  select e.*, case i.data_type when 'character varying' then 'text' else i.data_type end as actual
  from expected e
  left join information_schema.columns i
    on i.table_schema = 'public' and i.table_name = e.tbl and i.column_name = e.col
), required as (
  -- أعمدة إجبارية من غير قيمة افتراضية ومش موجودة في القالب: هتوقف الاستيراد
  select i.table_name as tbl, i.column_name as col
  from information_schema.columns i
  where i.table_schema = 'public' and i.table_name in ('workers','vehicles')
    and i.is_nullable = 'NO' and i.column_default is null and i.is_identity = 'NO'
    and not exists (select 1 from expected e where e.tbl = i.table_name and e.col = i.column_name)
), exposed as (
  select distinct v.oid::regclass::text as name
  from pg_depend d
  join pg_rewrite r on r.oid = d.objid and d.classid = 'pg_rewrite'::regclass
  join pg_class v on v.oid = r.ev_class
  cross join pg_roles g
  where d.refobjid in ('public.workers'::regclass, 'public.vehicles'::regclass)
    and g.rolname in ('anon','authenticated') and has_table_privilege(g.oid, v.oid, 'select')
)
select * from (
  select 1 as "م", 'أعمدة العمال' as "البند",
         count(*) filter (where actual = typ) || ' من ' || count(*) as "النتيجة",
         case when bool_and(actual is not distinct from typ) then 'تمام'
              else 'راجع: ' || string_agg(col || ' (' || coalesce(actual,'ناقص') || ')', ', ')
                     filter (where actual is distinct from typ) end as "الحالة"
  from cols where tbl = 'workers'
  union all
  select 2, 'أعمدة السيارات', count(*) filter (where actual = typ) || ' من ' || count(*),
         case when bool_and(actual is not distinct from typ) then 'تمام'
              else 'راجع: ' || string_agg(col || ' (' || coalesce(actual,'ناقص') || ')', ', ')
                     filter (where actual is distinct from typ) end
  from cols where tbl = 'vehicles'
  union all
  select 3, 'أعمدة إجبارية مش في القالب', count(*)::text,
         case when count(*) = 0 then 'تمام' else 'راجع: ' || string_agg(tbl || '.' || col, ', ') end
  from required
  union all
  select 4, 'منع تكرار اللوحة', '',
         case when to_regclass('public.vehicles_plate_key_v1_3') is not null then 'تمام'
              else 'راجع: فيه لوحات مكررة' end
  union all
  select 5, 'حماية RLS', count(*) filter (where relrowsecurity) || ' من 2',
         case when bool_and(relrowsecurity) then 'تمام' else 'راجع: فيه جدول مفتوح' end
  from pg_class where oid in ('public.workers'::regclass, 'public.vehicles'::regclass)
  union all
  select 6, 'صلاحيات (policies) تفتح الجدولين', count(*)::text,
         case when count(*) = 0 then 'تمام' else 'راجع: ' || string_agg(tablename || '.' || policyname, ', ') end
  from pg_policies where schemaname = 'public' and tablename in ('workers','vehicles')
  union all
  select 7, 'عروض (views) مفتوحة بتقرأ من الجدولين', count(*)::text,
         case when count(*) = 0 then 'تمام' else 'راجع: ' || string_agg(name, ', ') end
  from exposed
  union all
  select 8, 'رخصة قيادة القديمة', '',
         case when count(*) = 0 then 'تمام'
              else 'راجع: فيه قيم غير نعم/لا، والعمود القديم driving_license لسه موجود بيها' end
  from information_schema.columns
  where table_schema = 'public' and table_name = 'workers' and column_name = 'driving_license'
) report
order by 1;

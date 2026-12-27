-- ============================================================
-- ربط لوحة توزيع الفرق بالقاعدة  |  distribution  |  الإصدار v1.0  |  2026-12-27
-- يُشغّل بعد recruitment_v2.5.sql، سواء شُغّل documents_v1.2.sql و recruitment_v2.8.sql قبله أم بعده أم لم يُشغَّلا.
--
-- ما الذي يضيفه (بحساب المدير فقط):
--   * تحميل العمال والمشرفين والمركبات وتوزيع اليوم. لا يُرسل من بيانات العمال رقم الإقامة ولا الراتب ولا الجوال ولا الصور.
--   * حفظ توزيع كل يوم في جدول daily_assignments الحالي، بسطر لكل عامل. ويبقى الحضور المسجَّل كما هو عند إعادة الحفظ.
--   * إضافة المشرفين والمركبات وتعديلهم وإيقافهم من اللوحة.
--
-- تشغيل هذا الملف وحده لا يغيّر أي بيانات ولا يحذف شيئًا، ولا يغيّر الأدوار.
-- * يمكن تشغيل الملف أكثر من مرة، وإن حدث خطأ أُلغيت كل التعديلات.
-- ============================================================

begin;

-- 1) التأكد من أن القاعدة كما هو متوقع قبل أي تعديل
do $$
declare
  missing text;
begin
  if to_regprocedure('private.require_role(text)') is null then
    raise exception 'شغّل recruitment_v2.5.sql أولًا. لم يُجرَ أي تعديل.';
  end if;
  with expected (t, c) as (values
      ('workers', 'code'), ('workers', 'name'), ('workers', 'name_en'), ('workers', 'job'), ('workers', 'designation'), ('workers', 'active'),
      ('workers', 'is_driver'), ('workers', 'has_license'),
      ('supervisors', 'code'), ('supervisors', 'name'), ('supervisors', 'phone'), ('supervisors', 'active'), ('supervisors', 'telegram_id'),
      ('vehicles', 'code'), ('vehicles', 'plate'), ('vehicles', 'type'), ('vehicles', 'active'),
      ('teams', 'code'), ('teams', 'name'), ('teams', 'active'), ('teams', 'supervisor_code'),
      ('daily_assignments', 'work_date'), ('daily_assignments', 'worker_code'), ('daily_assignments', 'team_code'),
      ('daily_assignments', 'vehicle_code'), ('daily_assignments', 'supervisor_code'), ('daily_assignments', 'attendance'), ('daily_assignments', 'role'))
  select string_agg(e.t || '.' || e.c, '، ') into missing from expected e
   where not exists (select 1 from information_schema.columns i where i.table_schema = 'public' and i.table_name = e.t and i.column_name = e.c);
  if missing is not null then
    raise exception 'أعمدة متوقعة غير موجودة: %. لم يُجرَ أي تعديل.', missing;
  end if;
  -- عمود إجباري لا تعرفه اللوحة يمنع الحفظ لاحقًا، فيُكتشف هنا
  select string_agg(i.table_name || '.' || i.column_name, '، ') into missing from information_schema.columns i
   where i.table_schema = 'public' and i.is_nullable = 'NO' and i.column_default is null and i.is_identity = 'NO' and i.is_generated = 'NEVER'
     and (i.table_name = 'supervisors' and i.column_name not in ('code', 'name', 'phone', 'active', 'telegram_id')
       or i.table_name = 'vehicles' and i.column_name not in ('plate', 'type', 'active')
       or i.table_name = 'teams' and i.column_name not in ('code', 'name', 'active', 'supervisor_code')
       or i.table_name = 'daily_assignments' and i.column_name not in ('work_date', 'worker_code', 'team_code', 'vehicle_code', 'supervisor_code', 'attendance', 'role'));
  if missing is not null then
    raise exception 'أعمدة إجبارية لا تعرفها اللوحة: %. لم يُجرَ أي تعديل.', missing;
  end if;
end $$;

-- 2) ما يمكن تركه فارغًا: جوال المشرف وحسابه في تيليجرام، ومشرف الفرقة ومركبتها، ودور العامل في الفرقة
do $$
declare
  c record;
begin
  for c in select a.attrelid::regclass as tbl, a.attname as col
      from pg_attribute a join (values ('supervisors', 'phone'), ('supervisors', 'telegram_id'), ('teams', 'supervisor_code'),
             ('daily_assignments', 'vehicle_code'), ('daily_assignments', 'supervisor_code'), ('daily_assignments', 'role')) as x (t, c)
        on a.attrelid = format('public.%I', x.t)::regclass and a.attname = x.c
     where a.attnotnull loop
    execute format('alter table %s alter column %I drop not null', c.tbl, c.col);
  end loop;
end $$;

-- لا يُسجَّل العامل مرتين في اليوم نفسه
do $$
begin
  if exists (select 1 from public.daily_assignments group by work_date, worker_code having count(*) > 1) then
    raise notice 'في التوزيعات القديمة عامل مسجّل مرتين في اليوم نفسه، فلم تُضَف قاعدة منع التكرار.';
  else
    create unique index if not exists daily_assignments_worker_day_key on public.daily_assignments (work_date, worker_code);
  end if;
end $$;

-- الجداول مغلقة، ولا تصل إليها اللوحة إلا بالأوامر الآتية
alter table public.supervisors       enable row level security;
alter table public.vehicles          enable row level security;
alter table public.teams             enable row level security;
alter table public.daily_assignments enable row level security;
revoke all on public.supervisors, public.vehicles, public.teams, public.daily_assignments from anon, authenticated;

-- 3) التحميل
-- بصمة توزيع اليوم دون الحضور: تكشف أن جهازًا آخر عدّل التوزيع بعد تحميله
create or replace function private.distribution_stamp(p_date date) returns text
language sql stable set search_path = '' as $$
  select md5(coalesce(string_agg(concat_ws('|', a.worker_code, a.team_code, coalesce(a.vehicle_code::text, '-'), coalesce(a.supervisor_code::text, '-')), ',' order by a.worker_code, a.team_code), ''))
    from public.daily_assignments a where a.work_date = p_date;
$$;

create or replace function public.distribution_load(p_date date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_role('manager');
  return jsonb_build_object(
    'workers', (select coalesce(jsonb_agg(jsonb_build_object('code', w.code, 'name', w.name, 'name_en', coalesce(w.name_en, ''),
          'job', coalesce(nullif(btrim(w.job), ''), nullif(btrim(w.designation), ''), ''),
          'driver', coalesce(w.is_driver = 'نعم', false), 'license', coalesce(w.has_license = 'نعم', false),
          'active', w.active is not false) order by w.name, w.code), '[]')
        from public.workers w
       where w.active is not false or exists (select 1 from public.daily_assignments a where a.work_date = p_date and a.worker_code = w.code)),
    'supervisors', (select coalesce(jsonb_agg(jsonb_build_object('code', s.code, 'name', s.name, 'phone', coalesce(s.phone::text, ''),
          'active', s.active is not false) order by s.name, s.code), '[]') from public.supervisors s),
    'vehicles', (select coalesce(jsonb_agg(jsonb_build_object('code', v.code, 'plate', coalesce(v.plate, ''), 'type', coalesce(v.type, ''),
          'active', v.active is not false) order by v.plate, v.code), '[]') from public.vehicles v),
    'team_names', (select coalesce(jsonb_object_agg(t.code, t.name), '{}') from public.teams t),
    'teams', (select coalesce(jsonb_agg(jsonb_build_object('code', d.team_code, 'supervisor_code', coalesce(d.supervisor_code, ''),
          'vehicle_code', coalesce(d.vehicle_code, ''), 'workers', d.workers) order by char_length(d.team_code), d.team_code), '[]')
        from (select a.team_code::text as team_code, max(a.supervisor_code::text) as supervisor_code, max(a.vehicle_code::text) as vehicle_code,
                     jsonb_agg(a.worker_code order by a.worker_code) as workers
                from public.daily_assignments a where a.work_date = p_date group by a.team_code) d),
    'stamp', private.distribution_stamp(p_date),
    'previous', (select max(a.work_date) from public.daily_assignments a where a.work_date < p_date));
end $$;

-- 4) حفظ توزيع اليوم كاملًا: إما أن يُحفظ كله أو لا يُحفظ شيء
-- p_teams: [{"code": "T01", "supervisor_code": "S01", "vehicle_code": "V01", "workers": ["1001-A"]}]
create or replace function public.distribution_save(p_date date, p_teams jsonb, p_stamp text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_bad text;
begin
  perform private.require_role('manager');
  if p_date is null or p_date not between current_date - 366 and current_date + 366 then
    raise exception 'راجع تاريخ العمل.';
  end if;
  perform pg_advisory_xact_lock(hashtext('distribution'), p_date - date '2000-01-01');
  if p_stamp is distinct from private.distribution_stamp(p_date) then
    raise exception 'تغيّر توزيع هذا اليوم من جهاز آخر بعد فتحه هنا. أعد تحميل الصفحة ثم عدّله. لم يُحفظ شيء.';
  end if;

  if jsonb_typeof(p_teams) is distinct from 'array' or exists (
       select 1 from jsonb_array_elements(p_teams) t
        where coalesce(t ->> 'code', '') !~ '^T[0-9]{2,3}$' or jsonb_typeof(t -> 'workers') is distinct from 'array')
     or (select count(*) <> count(distinct t ->> 'code') from jsonb_array_elements(p_teams) t) then
    raise exception 'بيانات الفرق غير صحيحة. لم يُحفظ شيء.';
  end if;
  select string_agg(x.code, '، ') into v_bad
    from (select w.code from jsonb_array_elements(p_teams) t cross join jsonb_array_elements_text(t -> 'workers') w (code) group by 1 having count(*) > 1) x;
  if v_bad is not null then
    raise exception 'عامل في أكثر من فرقة: %. لم يُحفظ شيء.', v_bad;
  end if;
  select string_agg(n.code, '، ') into v_bad
    from (select w.code from jsonb_array_elements(p_teams) t cross join jsonb_array_elements_text(t -> 'workers') w (code)) n
   where not exists (select 1 from public.workers w where w.code = n.code
                       and (w.active is not false or exists (select 1 from public.daily_assignments a where a.work_date = p_date and a.worker_code = w.code)));
  if v_bad is not null then
    raise exception 'عامل غير موجود أو موقوف: %. أعد تحميل الصفحة. لم يُحفظ شيء.', v_bad;
  end if;
  if exists (select 1 from jsonb_array_elements(p_teams) t
              where nullif(t ->> 'supervisor_code', '') is not null and not exists (select 1 from public.supervisors s where s.code = t ->> 'supervisor_code')
                 or nullif(t ->> 'vehicle_code', '') is not null and not exists (select 1 from public.vehicles v where v.code = t ->> 'vehicle_code')) then
    raise exception 'مشرف أو مركبة لم تعد موجودة. أعد تحميل الصفحة. لم يُحفظ شيء.';
  end if;

  insert into public.teams (code, name, active)
  select t ->> 'code', 'فرقة ' || (substr(t ->> 'code', 2)::int), true from jsonb_array_elements(p_teams) t
   where jsonb_array_length(t -> 'workers') > 0 and not exists (select 1 from public.teams x where x.code = t ->> 'code');

  delete from public.daily_assignments a
   where a.work_date = p_date and not exists (
     select 1 from jsonb_array_elements(p_teams) t cross join jsonb_array_elements_text(t -> 'workers') w (code) where w.code = a.worker_code);
  -- الحضور والدور لا يتغيران بنقل العامل
  update public.daily_assignments a
     set team_code = n.team_code, supervisor_code = n.supervisor_code, vehicle_code = n.vehicle_code
    from (select t ->> 'code' as team_code, nullif(t ->> 'supervisor_code', '') as supervisor_code, nullif(t ->> 'vehicle_code', '') as vehicle_code, w.code as worker_code
            from jsonb_array_elements(p_teams) t cross join jsonb_array_elements_text(t -> 'workers') w (code)) n
   where a.work_date = p_date and a.worker_code = n.worker_code
     and (a.team_code, a.supervisor_code, a.vehicle_code) is distinct from (n.team_code, n.supervisor_code, n.vehicle_code);
  insert into public.daily_assignments (work_date, worker_code, team_code, supervisor_code, vehicle_code, attendance)
  select p_date, w.code, t ->> 'code', nullif(t ->> 'supervisor_code', ''), nullif(t ->> 'vehicle_code', ''), 'حاضر'
    from jsonb_array_elements(p_teams) t cross join jsonb_array_elements_text(t -> 'workers') w (code)
   where not exists (select 1 from public.daily_assignments a where a.work_date = p_date and a.worker_code = w.code);

  return jsonb_build_object('stamp', private.distribution_stamp(p_date),
    'saved', (select count(*) from public.daily_assignments a where a.work_date = p_date));
exception
  when unique_violation then
    raise exception 'تكرار غير مسموح في توزيع هذا اليوم (عامل أو مركبة). لم يُحفظ شيء.';
end $$;

-- 5) المشرفون والمركبات. دون code: إضافة، ومعه: تعديل. الإيقاف (active = false) يخفي ولا يحذف
create or replace function public.distribution_save_supervisors(p_rows jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare
  x       jsonb;
  v_name  text;
  v_phone text;
begin
  perform private.require_role('manager');
  lock table public.supervisors in share row exclusive mode;
  for x in select value from jsonb_array_elements(p_rows) loop
    v_name  := btrim(regexp_replace(coalesce(x ->> 'name', ''), '\s+', ' ', 'g'));
    v_phone := nullif(regexp_replace(translate(coalesce(x ->> 'phone', ''), '٠١٢٣٤٥٦٧٨٩', '0123456789'), '[\s-]', '', 'g'), '');
    if char_length(v_name) not between 2 and 120 then
      raise exception 'اكتب اسم المشرف. لم يُحفظ شيء.';
    end if;
    if v_phone !~ '^[+]?[0-9]{9,15}$' then
      raise exception 'رقم جوال المشرف «%» غير صحيح. لم يُحفظ شيء.', v_name;
    end if;
    if exists (select 1 from public.supervisors s where btrim(s.name) = v_name and s.code is distinct from x ->> 'code') then
      raise exception 'المشرف «%» مسجّل من قبل. لم يُحفظ شيء.', v_name;
    end if;
    if x ->> 'code' is null then
      insert into public.supervisors (code, name, phone, active)
      select 'S' || lpad(n::text, greatest(2, char_length(n::text)), '0'), v_name, v_phone, true
        from (select coalesce(max(substr(s.code, 2)::bigint), 0) + 1 as n from public.supervisors s where s.code ~ '^S[0-9]{1,9}$') m;
    else
      update public.supervisors s set name = v_name, phone = v_phone, active = coalesce((x ->> 'active')::boolean, true) where s.code = x ->> 'code';
      if not found then raise exception 'المشرف «%» لم يعد موجودًا. أعد تحميل الصفحة.', v_name; end if;
    end if;
  end loop;
exception
  when unique_violation then
    raise exception 'رقم الجوال أو الاسم مسجّل لمشرف آخر. لم يُحفظ شيء.';
end $$;

create or replace function public.distribution_save_vehicles(p_rows jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare
  x       jsonb;
  v_plate text;
  v_type  text;
begin
  perform private.require_role('manager');
  lock table public.vehicles in share row exclusive mode;
  for x in select value from jsonb_array_elements(p_rows) loop
    v_plate := btrim(regexp_replace(coalesce(x ->> 'plate', ''), '\s+', ' ', 'g'));
    v_type  := nullif(left(btrim(x ->> 'type'), 60), '');
    if char_length(v_plate) not between 2 and 30 then
      raise exception 'اكتب رقم لوحة المركبة. لم يُحفظ شيء.';
    end if;
    if exists (select 1 from public.vehicles v where regexp_replace(v.plate, '\s', '', 'g') = regexp_replace(v_plate, '\s', '', 'g')
                 and v.code is distinct from x ->> 'code') then
      raise exception 'المركبة «%» مسجّلة من قبل. لم يُحفظ شيء.', v_plate;
    end if;
    if x ->> 'code' is null then
      insert into public.vehicles (plate, type, active) values (v_plate, v_type, true); -- الرمز تلقائي منذ v1.4
    else
      update public.vehicles v set plate = v_plate, type = v_type, active = coalesce((x ->> 'active')::boolean, true) where v.code = x ->> 'code';
      if not found then raise exception 'المركبة «%» لم تعد موجودة. أعد تحميل الصفحة.', v_plate; end if;
    end if;
  end loop;
exception
  when unique_violation then
    raise exception 'لوحة المركبة مسجّلة من قبل. لم يُحفظ شيء.';
end $$;

-- 6) الصلاحيات (كل أمر يتحقق من الدور داخله أيضًا)
revoke all on function private.distribution_stamp(date) from public, anon, authenticated;
revoke all on function public.distribution_load(date), public.distribution_save(date, jsonb, text),
  public.distribution_save_supervisors(jsonb), public.distribution_save_vehicles(jsonb) from public, anon, authenticated;
grant execute on function public.distribution_load(date), public.distribution_save(date, jsonb, text),
  public.distribution_save_supervisors(jsonb), public.distribution_save_vehicles(jsonb) to authenticated;

commit;

notify pgrst, 'reload schema';

-- 7) تقرير المراجعة (قراءة فقط)
select * from (
  select 1 as "م", 'أوامر اللوحة مغلقة أمام الرابط العام' as "البند",
         case when count(*) = 4 and not bool_or(has_function_privilege('anon', p.oid, 'execute')) then 'سليم' else 'راجع' end as "الحالة"
    from pg_proc p where p.pronamespace = 'public'::regnamespace
     and p.proname in ('distribution_load', 'distribution_save', 'distribution_save_supervisors', 'distribution_save_vehicles')
  union all
  select 2, 'منع تكرار العامل في اليوم نفسه', case when to_regclass('public.daily_assignments_worker_day_key') is not null then 'سليم' else 'راجع' end
  union all
  select 3, 'عدد العمال المتاحين للتوزيع', count(*)::text from public.workers where active is not false
  union all
  select 4, 'عدد المشرفين الحاليين', count(*)::text from public.supervisors where active is not false
  union all
  select 5, 'عدد المركبات الحالية', count(*)::text from public.vehicles where active is not false
  union all
  select 6, 'عدد حسابات المدير', count(*)::text from private.staff_roles where role = 'manager'
) report
order by 1;

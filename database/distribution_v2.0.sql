-- ============================================================
-- لوحة توزيع الفرق: المكاتب والاعتماد والسجل اليومي  |  distribution  |  الإصدار v2.0  |  2026-12-28
-- يُشغّل بعد distribution_v1.0.sql و documents_v1.2.sql، سواء شُغّل names_split_v1.0.sql و recruitment_v2.8.sql قبله أم بعده أم لم يُشغَّلا.
--
-- ما الذي يضيفه:
--   * دور «مدير المشرفين»: يستخدم لوحة التوزيع كاملة، ويعيّن المشرفين ويزيلهم، ويضيف المناطق ويزيلها. ويبقى المدير فوق كل الأدوار.
--   * تعيين المشرف من جدول العمال مباشرة.
--   * المكاتب (المناطق): الدمام والخبر والقطيف في البداية. والأجهزة.
--   * لكل يوم سجل مستقل: مكتب كل مشرف، ومكتب كل فرقة ونوع عملها ومشرفها وجهازها ومركبتها وعمالها، واعتماد التوزيع.
--   * مسؤول فريق لكل فرقة من عمالها، وتقرير عن أي مدة: أين عمل كل عامل ومع من.
--   * أعمدة للحضور وساعات العمل الإضافي في سجل اليوم، تُملأ في إصدار لاحق حين يسجلها المشرف ويؤكدها مدير المشرفين.
--   * الإزالة إيقاف لا حذف، فلا تتغير سجلات الأيام السابقة.
--
-- لا يحذف هذا الملف شيئًا، ولا يغيّر بيانات العمال ولا التوزيعات المحفوظة. وتظل اللوحة المنشورة حاليًا تعمل بعده.
--
-- بعد التشغيل، يُحدَّد دور مدير المشرفين (بعد إنشاء حسابه من Authentication ثم Users):
--     select private.add_staff('البريد الإلكتروني', 'مدير المشرفين');
--
-- * يمكن تشغيل الملف أكثر من مرة، وإن حدث خطأ أُلغيت كل التعديلات.
-- * لا تُعد تشغيل distribution_v1.0.sql أو documents_v1.2.sql بعده. وإن حدث ذلك فأعد تشغيل هذا الملف بعدهما.
-- ============================================================

begin;

do $$
begin
  if to_regprocedure('public.distribution_save(date, jsonb, text)') is null then
    raise exception 'شغّل distribution_v1.0.sql أولًا. لم يُجرَ أي تعديل.';
  end if;
  if to_regprocedure('public.documents_test_data()') is null then
    raise exception 'شغّل documents_v1.2.sql أولًا. لم يُجرَ أي تعديل.';
  end if;
end $$;

-- 1) الدور الجديد
alter table private.staff_roles drop constraint if exists staff_roles_role_check;
alter table private.staff_roles add constraint staff_roles_role_check
  check (role in ('accountant', 'housing', 'manager', 'documents', 'supervisors_manager'));

create or replace function private.role_key(p_role text) returns text
language plpgsql immutable set search_path = '' as $$
begin
  return case btrim(p_role) when 'محاسب' then 'accountant' when 'مسؤول تسكين' then 'housing' when 'مدير' then 'manager'
    when 'مسؤول الوثائق' then 'documents' when 'مسؤول وثائق' then 'documents'
    when 'مدير المشرفين' then 'supervisors_manager' when 'مدير مشرفين' then 'supervisors_manager' end;
end $$;

create or replace function private.add_staff(p_email text, p_role text) returns text
language plpgsql set search_path = '' as $$
declare
  v_id uuid;
begin
  if private.role_key(p_role) is null then
    raise exception 'يجب أن يكون الدور: مدير، أو: محاسب، أو: مسؤول تسكين، أو: مسؤول الوثائق، أو: مدير المشرفين.';
  end if;
  select u.id into v_id from auth.users u where lower(u.email) = lower(btrim(p_email));
  if v_id is null then
    raise exception 'لا يوجد حساب بهذا البريد الإلكتروني. أنشئه أولًا من Authentication ثم Users.';
  end if;
  insert into private.staff_roles (user_id, role) values (v_id, private.role_key(p_role)) on conflict do nothing;
  return 'تم. أصبح دور الحساب: ' || btrim(p_role);
end $$;

create or replace function private.require_distribution() returns void
language plpgsql stable set search_path = '' as $$
begin
  if not (private.has_role('supervisors_manager') or private.has_role('manager')) then
    raise exception 'لا يملك هذا الحساب صلاحية مدير المشرفين.' using errcode = '42501';
  end if;
end $$;

-- 2) الجداول
do $$
begin
  if to_regclass('public.work_areas') is null then
    create table public.work_areas (
      id     bigint generated always as identity primary key,
      name   text not null check (char_length(btrim(name)) between 2 and 60),
      active boolean not null default true
    );
    create unique index work_areas_name_key on public.work_areas (lower(btrim(name)));
    insert into public.work_areas (name) values ('الدمام'), ('الخبر'), ('القطيف');
  end if;
end $$;
comment on table public.work_areas is 'المكاتب (المناطق). غير النشط أُزيل من الاختيار وبقي في سجلات الأيام السابقة';

create table if not exists public.devices (
  code   text primary key,
  name   text not null check (char_length(name) between 1 and 80),
  type   text check (char_length(type) <= 60),
  active boolean not null default true
);
create unique index if not exists devices_name_key on public.devices (lower(name));
comment on table  public.devices      is 'الأجهزة التي تُسند إلى الفرق';
comment on column public.devices.name is 'رقم الجهاز أو اسمه';

alter table public.supervisors
  add column if not exists worker_code text references public.workers (code) on update cascade,
  add column if not exists area_id     bigint references public.work_areas (id);
create unique index if not exists supervisors_worker_code_key on public.supervisors (worker_code);
comment on column public.supervisors.worker_code is 'الرقم الوظيفي للمشرف في جدول العمال';
comment on column public.supervisors.area_id     is 'آخر مكتب عُيّن فيه، ويبدأ به اليوم الجديد';

create table if not exists public.distribution_days (
  work_date   date primary key,
  approved_at timestamptz,
  approved_by uuid,
  updated_at  timestamptz not null default now(),
  updated_by  uuid
);
comment on table public.distribution_days is 'أيام التوزيع. approved_at فارغ = مسودة لم تُعتمد';

create table if not exists public.daily_supervisors (
  work_date       date not null references public.distribution_days (work_date),
  supervisor_code text not null,
  area_id         bigint not null references public.work_areas (id),
  primary key (work_date, supervisor_code)
);
comment on table public.daily_supervisors is 'مكتب كل مشرف في اليوم';

create table if not exists public.daily_teams (
  work_date       date not null references public.distribution_days (work_date),
  team_code       text not null,
  area_id         bigint references public.work_areas (id),
  work_type       text check (char_length(work_type) <= 80),
  supervisor_code text,
  vehicle_code    text,
  device_code     text references public.devices (code),
  leader_code     text,
  primary key (work_date, team_code)
);
comment on table  public.daily_teams             is 'بيانات كل فرقة في اليوم. وعمالها في daily_assignments';
comment on column public.daily_teams.leader_code is 'الرقم الوظيفي لمسؤول الفريق، وهو أحد عمال الفرقة';

alter table public.daily_assignments
  add column if not exists overtime_hours numeric(4, 2),
  add column if not exists attendance_at  timestamptz,
  add column if not exists attendance_by  uuid;
alter table public.daily_assignments drop constraint if exists daily_assignments_overtime;
alter table public.daily_assignments add constraint daily_assignments_overtime check (overtime_hours between 0 and 16);
comment on column public.daily_assignments.overtime_hours is 'ساعات العمل الإضافي';
comment on column public.daily_assignments.attendance_at  is 'وقت تسجيل الحضور. فارغ = لم يُسجَّل بعد، ولا يُعتد بقيمة attendance';

alter table public.work_areas        enable row level security;
alter table public.devices           enable row level security;
alter table public.distribution_days enable row level security;
alter table public.daily_supervisors enable row level security;
alter table public.daily_teams       enable row level security;
revoke all on public.work_areas, public.devices, public.distribution_days, public.daily_supervisors, public.daily_teams from public, anon, authenticated;

-- 3) التحميل
create or replace function private.distribution_worker_name(p_name text, p_name_en text) returns text
language sql immutable set search_path = '' as $$
  select coalesce(nullif(btrim(p_name), ''), nullif(btrim(p_name_en), ''), '');
$$;

-- توزيع اليوم دون الحضور. ومنه بصمة تكشف أن جهازًا آخر عدّل اليوم بعد تحميله.
-- الأيام المحفوظة من الإصدار السابق لا سطر لها في daily_teams، فتُقرأ من daily_assignments
create or replace function private.distribution_day(p_date date) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'approved_at', (select d.approved_at from public.distribution_days d where d.work_date = p_date),
    'supervisors', (select coalesce(jsonb_object_agg(s.supervisor_code, s.area_id), '{}') from public.daily_supervisors s where s.work_date = p_date),
    'teams', (select coalesce(jsonb_agg(jsonb_build_object('code', x.code, 'area_id', t.area_id, 'work_type', coalesce(t.work_type, ''),
          'supervisor_code', coalesce(case when t.team_code is null then a.supervisor_code else t.supervisor_code end, ''),
          'vehicle_code', coalesce(case when t.team_code is null then a.vehicle_code else t.vehicle_code end, ''),
          'device_code', coalesce(t.device_code, ''), 'leader_code', coalesce(t.leader_code, ''), 'workers', coalesce(a.workers, '[]')) order by char_length(x.code), x.code), '[]')
        from (select t.team_code as code from public.daily_teams t where t.work_date = p_date
              union select a.team_code::text from public.daily_assignments a where a.work_date = p_date) x
        left join public.daily_teams t on t.work_date = p_date and t.team_code = x.code
        left join lateral (select max(a.supervisor_code::text) as supervisor_code, max(a.vehicle_code::text) as vehicle_code, jsonb_agg(a.worker_code order by a.worker_code) as workers
                             from public.daily_assignments a where a.work_date = p_date and a.team_code = x.code) a on true));
$$;

create or replace function public.distribution_board(p_date date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_day jsonb;
begin
  perform private.require_distribution();
  v_day := private.distribution_day(p_date);
  return jsonb_build_object(
    'workers', (select coalesce(jsonb_agg(jsonb_build_object('code', w.code, 'name', private.distribution_worker_name(w.name, w.name_en), 'name_en', coalesce(w.name_en, ''),
          'job', coalesce(nullif(btrim(w.job), ''), nullif(btrim(w.designation), ''), ''),
          'driver', coalesce(w.is_driver = 'نعم', false), 'license', coalesce(w.has_license = 'نعم', false),
          'active', w.active is not false) order by private.distribution_worker_name(w.name, w.name_en), w.code), '[]')
        from public.workers w
       where w.active is not false or exists (select 1 from public.daily_assignments a where a.work_date = p_date and a.worker_code = w.code)),
    'supervisors', (select coalesce(jsonb_agg(jsonb_build_object('code', s.code, 'name', coalesce(nullif(private.distribution_worker_name(w.name, w.name_en), ''), s.name),
          'worker_code', s.worker_code, 'area_id', s.area_id, 'active', s.active is not false) order by coalesce(nullif(private.distribution_worker_name(w.name, w.name_en), ''), s.name), s.code), '[]')
        from public.supervisors s left join public.workers w on w.code = s.worker_code),
    'areas', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'name', a.name, 'active', a.active) order by a.id), '[]') from public.work_areas a),
    'vehicles', (select coalesce(jsonb_agg(jsonb_build_object('code', v.code, 'name', coalesce(v.plate, ''), 'type', coalesce(v.type, ''),
          'active', v.active is not false) order by v.plate, v.code), '[]') from public.vehicles v),
    'devices', (select coalesce(jsonb_agg(jsonb_build_object('code', d.code, 'name', d.name, 'type', coalesce(d.type, ''),
          'active', d.active) order by d.name), '[]') from public.devices d),
    'work_types', (select coalesce(jsonb_agg(distinct t.work_type), '[]') from public.daily_teams t where t.work_type is not null),
    'team_names', (select coalesce(jsonb_object_agg(t.code, t.name), '{}') from public.teams t),
    'day', v_day,
    'saved', exists (select 1 from public.distribution_days d where d.work_date = p_date) or jsonb_array_length(v_day -> 'teams') > 0,
    'stamp', md5(v_day::text),
    'previous', (select max(a.work_date) from public.daily_assignments a where a.work_date < p_date));
end $$;

-- 4) حفظ اليوم، مسودةً أو معتمدًا: إما أن يُحفظ كله أو لا يُحفظ شيء
-- p_day: {"supervisors": {"S01": 1}, "teams": [{"code": "T01", "area_id": 1, "work_type": "", "supervisor_code": "S01", "vehicle_code": "", "device_code": "", "leader_code": "", "workers": ["1001-A"]}]}
create or replace function public.distribution_save_day(p_date date, p_day jsonb, p_approve boolean, p_stamp text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_teams jsonb := p_day -> 'teams';
  v_bad   text;
  v_day   jsonb;
begin
  perform private.require_distribution();
  if p_date is null or p_date not between current_date - 366 and current_date + 366 then
    raise exception 'راجع تاريخ العمل.';
  end if;
  perform pg_advisory_xact_lock(hashtext('distribution'), p_date - date '2000-01-01');
  if p_stamp is distinct from md5(private.distribution_day(p_date)::text) then
    raise exception 'تغيّر توزيع هذا اليوم من جهاز آخر بعد فتحه هنا. أعد تحميل الصفحة ثم عدّله. لم يُحفظ شيء.';
  end if;

  if jsonb_typeof(v_teams) is distinct from 'array' or jsonb_typeof(p_day -> 'supervisors') is distinct from 'object' or exists (
       select 1 from jsonb_array_elements(v_teams) t
        where coalesce(t ->> 'code', '') !~ '^T[0-9]{2,3}$' or jsonb_typeof(t -> 'workers') is distinct from 'array')
     or (select count(*) <> count(distinct t ->> 'code') from jsonb_array_elements(v_teams) t) then
    raise exception 'بيانات الفرق غير صحيحة. لم يُحفظ شيء.';
  end if;
  select string_agg(x.code, '، ') into v_bad
    from (select w.code from jsonb_array_elements(v_teams) t cross join jsonb_array_elements_text(t -> 'workers') w (code) group by 1 having count(*) > 1) x;
  if v_bad is not null then
    raise exception 'عامل في أكثر من فرقة: %. لم يُحفظ شيء.', v_bad;
  end if;
  select string_agg(n.code, '، ') into v_bad
    from (select w.code from jsonb_array_elements(v_teams) t cross join jsonb_array_elements_text(t -> 'workers') w (code)) n
   where not exists (select 1 from public.workers w where w.code = n.code
                       and (w.active is not false or exists (select 1 from public.daily_assignments a where a.work_date = p_date and a.worker_code = w.code)));
  if v_bad is not null then
    raise exception 'عامل غير موجود أو موقوف: %. أعد تحميل الصفحة. لم يُحفظ شيء.', v_bad;
  end if;
  if exists (select 1 from jsonb_array_elements(v_teams) t
              where nullif(t ->> 'supervisor_code', '') is not null and not exists (select 1 from public.supervisors s where s.code = t ->> 'supervisor_code')
                 or nullif(t ->> 'vehicle_code', '') is not null and not exists (select 1 from public.vehicles v where v.code = t ->> 'vehicle_code')
                 or nullif(t ->> 'device_code', '') is not null and not exists (select 1 from public.devices d where d.code = t ->> 'device_code')
                 or nullif(t ->> 'area_id', '') is not null and not exists (select 1 from public.work_areas a where a.id::text = t ->> 'area_id'))
     or exists (select 1 from jsonb_each_text(p_day -> 'supervisors') e
                 where not exists (select 1 from public.supervisors s where s.code = e.key) or not exists (select 1 from public.work_areas a where a.id::text = e.value)) then
    raise exception 'مشرف أو مكتب أو مركبة أو جهاز لم يعد موجودًا. أعد تحميل الصفحة. لم يُحفظ شيء.';
  end if;
  if exists (select 1 from jsonb_array_elements(v_teams) t where char_length(t ->> 'work_type') > 80) then
    raise exception 'نوع العمل أطول من المسموح (80 حرفًا). لم يُحفظ شيء.';
  end if;
  if exists (select 1 from jsonb_array_elements(v_teams) t where nullif(t ->> 'leader_code', '') is not null and not t -> 'workers' ? (t ->> 'leader_code')) then
    raise exception 'مسؤول الفريق يجب أن يكون من عمال الفرقة. لم يُحفظ شيء.';
  end if;
  select string_agg(a.worker_code, '، ') into v_bad from public.daily_assignments a
   where a.work_date = p_date and a.attendance_at is not null and not exists (
     select 1 from jsonb_array_elements(v_teams) t cross join jsonb_array_elements_text(t -> 'workers') w (code) where w.code = a.worker_code);
  if v_bad is not null then
    raise exception 'سُجّل حضور العامل % في هذا اليوم، فلا يُزال من التوزيع. ألغِ تسجيل حضوره أولًا. لم يُحفظ شيء.', v_bad;
  end if;
  if p_approve then
    if jsonb_array_length(v_teams) = 0 then
      raise exception 'لا توجد فرق لاعتمادها.';
    end if;
    select string_agg('فرقة ' || (substr(t ->> 'code', 2)::int), '، ' order by substr(t ->> 'code', 2)::int) into v_bad from jsonb_array_elements(v_teams) t
     where jsonb_array_length(t -> 'workers') = 0 or nullif(t ->> 'supervisor_code', '') is null
        or not coalesce(p_day -> 'supervisors' ? (t ->> 'supervisor_code'), false);
    if v_bad is not null then
      raise exception 'لا يُعتمد التوزيع قبل أن يكون لكل فرقة عمال ومشرف له مكتب. راجع: %.', v_bad;
    end if;
  end if;

  insert into public.distribution_days as d (work_date, approved_at, approved_by, updated_by)
  values (p_date, case when p_approve then now() end, case when p_approve then auth.uid() end, auth.uid())
  on conflict (work_date) do update set approved_at = excluded.approved_at, approved_by = excluded.approved_by, updated_at = now(), updated_by = excluded.updated_by;

  delete from public.daily_supervisors s where s.work_date = p_date;
  insert into public.daily_supervisors (work_date, supervisor_code, area_id)
  select p_date, e.key, e.value::bigint from jsonb_each_text(p_day -> 'supervisors') e;

  -- مكتب الفرقة هو مكتب مشرفها في اليوم، وإن لم يكن لها مشرف فالمكتب المختار لها
  delete from public.daily_teams t where t.work_date = p_date;
  insert into public.daily_teams (work_date, team_code, area_id, work_type, supervisor_code, vehicle_code, device_code, leader_code)
  select p_date, t ->> 'code', coalesce(p_day -> 'supervisors' ->> (t ->> 'supervisor_code'), nullif(t ->> 'area_id', ''))::bigint,
         nullif(btrim(regexp_replace(t ->> 'work_type', '\s+', ' ', 'g')), ''),
         nullif(t ->> 'supervisor_code', ''), nullif(t ->> 'vehicle_code', ''), nullif(t ->> 'device_code', ''), nullif(t ->> 'leader_code', '')
    from jsonb_array_elements(v_teams) t;

  insert into public.teams (code, name, active)
  select t ->> 'code', 'فرقة ' || (substr(t ->> 'code', 2)::int), true from jsonb_array_elements(v_teams) t
   where not exists (select 1 from public.teams x where x.code = t ->> 'code');

  delete from public.daily_assignments a
   where a.work_date = p_date and not exists (
     select 1 from jsonb_array_elements(v_teams) t cross join jsonb_array_elements_text(t -> 'workers') w (code) where w.code = a.worker_code);
  -- الحضور والإضافي لا يتغيران بنقل العامل إلى فرقة أخرى
  update public.daily_assignments a
     set team_code = n.team_code, supervisor_code = n.supervisor_code, vehicle_code = n.vehicle_code
    from (select t ->> 'code' as team_code, nullif(t ->> 'supervisor_code', '') as supervisor_code, nullif(t ->> 'vehicle_code', '') as vehicle_code, w.code as worker_code
            from jsonb_array_elements(v_teams) t cross join jsonb_array_elements_text(t -> 'workers') w (code)) n
   where a.work_date = p_date and a.worker_code = n.worker_code
     and (a.team_code, a.supervisor_code, a.vehicle_code) is distinct from (n.team_code, n.supervisor_code, n.vehicle_code);
  insert into public.daily_assignments (work_date, worker_code, team_code, supervisor_code, vehicle_code, attendance)
  select p_date, w.code, t ->> 'code', nullif(t ->> 'supervisor_code', ''), nullif(t ->> 'vehicle_code', ''), 'حاضر'
    from jsonb_array_elements(v_teams) t cross join jsonb_array_elements_text(t -> 'workers') w (code)
   where not exists (select 1 from public.daily_assignments a where a.work_date = p_date and a.worker_code = w.code);

  -- يبدأ اليوم الجديد بآخر مكتب لكل مشرف
  if not exists (select 1 from public.distribution_days d where d.work_date > p_date) then
    update public.supervisors s set area_id = (p_day -> 'supervisors' ->> s.code)::bigint
     where s.active is not false and s.area_id is distinct from (p_day -> 'supervisors' ->> s.code)::bigint;
  end if;

  v_day := private.distribution_day(p_date);
  return jsonb_build_object('day', v_day, 'stamp', md5(v_day::text));
exception
  when unique_violation then
    raise exception 'تكرار غير مسموح في توزيع هذا اليوم (عامل أو مركبة). لم يُحفظ شيء.';
end $$;

-- 5) التقرير: سطر لكل عامل في كل يوم. ومن عمل معه يُعرف من التاريخ والفرقة
create or replace function public.distribution_report(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_distribution();
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 92 then
    raise exception 'اختر مدة لا تزيد على ثلاثة أشهر.';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('date', a.work_date, 'code', a.worker_code, 'name', private.distribution_worker_name(w.name, w.name_en),
        'team', a.team_code, 'team_name', tn.name, 'area', ar.name, 'work_type', t.work_type,
        'supervisor', coalesce(nullif(private.distribution_worker_name(sw.name, sw.name_en), ''), s.name),
        'vehicle', v.plate, 'device', d.name, 'leader', coalesce(t.leader_code = a.worker_code, false), 'approved', dd.approved_at is not null)
      order by a.work_date, char_length(a.team_code), a.team_code, a.worker_code), '[]')
    from public.daily_assignments a
    join public.workers w on w.code = a.worker_code
    left join public.distribution_days dd on dd.work_date = a.work_date
    left join public.daily_teams t on t.work_date = a.work_date and t.team_code = a.team_code
    left join public.teams tn on tn.code = a.team_code
    left join public.work_areas ar on ar.id = t.area_id
    left join public.supervisors s on s.code = a.supervisor_code
    left join public.workers sw on sw.code = s.worker_code
    left join public.vehicles v on v.code = a.vehicle_code
    left join public.devices d on d.code = t.device_code
   where a.work_date between p_from and p_to);
end $$;

-- 6) تعيين المشرفين وإزالتهم
create or replace function public.distribution_appoint_supervisor(p_worker_code text) returns text
language plpgsql security definer set search_path = '' as $$
declare
  w      public.workers;
  v_name text;
  v_code text;
begin
  perform private.require_distribution();
  lock table public.supervisors in share row exclusive mode;
  select * into w from public.workers x where x.code = p_worker_code and x.active is not false;
  if not found then
    raise exception 'هذا العامل غير موجود أو موقوف. أعد تحميل الصفحة.';
  end if;
  v_name := private.distribution_worker_name(w.name, w.name_en);
  select s.code into v_code from public.supervisors s where s.worker_code = w.code;
  if v_code is null then
    -- مشرف كُتب اسمه يدويًا من قبل: يُربط بسجله في جدول العمال بدلًا من تكراره
    select min(s.code) into v_code from public.supervisors s
     where s.worker_code is null and s.active is not false and private.documents_name_key(s.name) = private.documents_name_key(v_name)
    having count(*) = 1;
  end if;
  if v_code is null then
    select 'S' || lpad(n::text, greatest(2, char_length(n::text)), '0') into v_code
      from (select coalesce(max(substr(s.code, 2)::bigint), 0) + 1 as n from public.supervisors s where s.code ~ '^S[0-9]{1,9}$') m;
    insert into public.supervisors (code, name, worker_code, active) values (v_code, v_name, w.code, true);
  else
    update public.supervisors s set worker_code = w.code, name = v_name, active = true where s.code = v_code;
  end if;
  return v_code;
end $$;

create or replace function public.distribution_remove_supervisor(p_code text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_distribution();
  update public.supervisors s set active = false, area_id = null where s.code = p_code;
  if not found then raise exception 'هذا المشرف غير موجود. أعد تحميل الصفحة.'; end if;
end $$;

-- قائمة مسؤول التسكين: لا يظهر فيها من أُزيل، إلا إذا كان مختارًا لموظف من قبل
create or replace function public.list_supervisors() returns table (code text, name text)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_role('housing');
  return query select s.code::text, s.name::text from public.supervisors s
    where s.active is not false or exists (select 1 from public.worker_onboarding o where o.supervisor_code = s.code) order by s.name;
end $$;

-- 7) المناطق والمركبات والأجهزة
create or replace function public.distribution_add_area(p_name text) returns bigint
language plpgsql security definer set search_path = '' as $$
declare
  v_name text := btrim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g'));
  v_id   bigint;
begin
  perform private.require_distribution();
  if char_length(v_name) not between 2 and 60 then raise exception 'اكتب اسم المنطقة.'; end if;
  insert into public.work_areas as a (name) values (v_name)
  on conflict (lower(btrim(name))) do update set active = true returning a.id into v_id;
  return v_id;
end $$;

create or replace function public.distribution_remove_area(p_id bigint) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_distribution();
  update public.work_areas a set active = false where a.id = p_id;
  if not found then raise exception 'هذه المنطقة غير موجودة. أعد تحميل الصفحة.'; end if;
  update public.supervisors s set area_id = null where s.area_id = p_id;
end $$;

-- p_kind: vehicles أو devices. دون code: إضافة، ومعه: تعديل
create or replace function public.distribution_save_assets(p_kind text, p_rows jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare
  x      jsonb;
  v_name text;
  v_type text;
  v_word text := case p_kind when 'vehicles' then 'المركبة' else 'الجهاز' end;
  v_dup  boolean;
begin
  perform private.require_distribution();
  if p_kind = 'vehicles' then lock table public.vehicles in share row exclusive mode;
  elsif p_kind = 'devices' then lock table public.devices in share row exclusive mode;
  else raise exception 'قائمة غير معروفة.'; end if;
  for x in select value from jsonb_array_elements(p_rows) loop
    v_name := btrim(regexp_replace(coalesce(x ->> 'name', ''), '\s+', ' ', 'g'));
    v_type := nullif(left(btrim(x ->> 'type'), 60), '');
    if char_length(v_name) not between 1 and (case p_kind when 'vehicles' then 30 else 80 end) then
      raise exception 'اكتب رقم % بطول مقبول. لم يُحفظ شيء.', v_word;
    end if;
    if p_kind = 'vehicles' then
      v_dup := exists (select 1 from public.vehicles v where regexp_replace(v.plate, '\s', '', 'g') = regexp_replace(v_name, '\s', '', 'g') and v.code is distinct from x ->> 'code');
    else
      v_dup := exists (select 1 from public.devices d where lower(d.name) = lower(v_name) and d.code is distinct from x ->> 'code');
    end if;
    if v_dup then raise exception 'سبق تسجيل % «%». لم يُحفظ شيء.', v_word, v_name; end if;
    if x ->> 'code' is not null then
      if p_kind = 'vehicles' then
        update public.vehicles v set plate = v_name, type = v_type, active = coalesce((x ->> 'active')::boolean, true) where v.code = x ->> 'code';
      else
        update public.devices d set name = v_name, type = v_type, active = coalesce((x ->> 'active')::boolean, true) where d.code = x ->> 'code';
      end if;
      if not found then raise exception 'تعذّر العثور على % «%». أعد تحميل الصفحة.', v_word, v_name; end if;
    elsif p_kind = 'vehicles' then
      insert into public.vehicles (plate, type, active) values (v_name, v_type, true);
    else
      insert into public.devices (code, name, type)
      select 'D' || lpad(n::text, greatest(3, char_length(n::text)), '0'), v_name, v_type
        from (select coalesce(max(substr(d.code, 2)::bigint), 0) + 1 as n from public.devices d where d.code ~ '^D[0-9]{1,9}$') m;
    end if;
  end loop;
end $$;

-- 8) الصلاحيات (كل أمر يتحقق من الدور داخله أيضًا)
revoke all on function private.require_distribution(), private.distribution_day(date), private.distribution_worker_name(text, text) from public, anon, authenticated;
do $$
declare
  f regprocedure;
begin
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in
    ('distribution_board', 'distribution_save_day', 'distribution_report', 'distribution_appoint_supervisor',
     'distribution_remove_supervisor', 'distribution_add_area', 'distribution_remove_area', 'distribution_save_assets', 'list_supervisors')
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

commit;

notify pgrst, 'reload schema';

-- 9) تقرير المراجعة (قراءة فقط)
select * from (
  select 1 as "م", 'أوامر اللوحة مغلقة أمام الرابط العام' as "البند",
         case when count(*) = 8 and not bool_or(has_function_privilege('anon', p.oid, 'execute')) then 'سليم' else 'راجع' end as "الحالة"
    from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in
      ('distribution_board', 'distribution_save_day', 'distribution_report', 'distribution_appoint_supervisor',
       'distribution_remove_supervisor', 'distribution_add_area', 'distribution_remove_area', 'distribution_save_assets')
  union all
  select 2, 'الجداول مغلقة أمام الرابط العام', case when bool_or(has_any_column_privilege('anon', c.oid, 'select')) or not bool_and(c.relrowsecurity) then 'راجع' else 'سليم' end
    from pg_class c where c.relnamespace = 'public'::regnamespace and c.relname in ('work_areas', 'devices', 'distribution_days', 'daily_supervisors', 'daily_teams', 'daily_assignments', 'supervisors')
  union all
  select 3, 'المناطق', string_agg(name, '، ' order by id) from public.work_areas where active
  union all
  select 4, 'عدد حسابات مدير المشرفين', count(*)::text from private.staff_roles where role = 'supervisors_manager'
) report
order by 1;

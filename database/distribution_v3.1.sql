-- ============================================================
-- لوحة توزيع الفرق: المدخلون  |  distribution  |  الإصدار v3.1  |  2026-12-29
-- يُشغّل مرة واحدة بعد distribution_v3.0.sql. ولا يهم ترتيبه مع distribution_telegram_v1.0.sql.
--
-- ما الذي يضيفه:
--   * المدخلون: يعيّنهم مدير المشرفين من العمال كما يعيّن المشرفين (data_entry_staff).
--   * مكتب كل مدخل في كل يوم (daily_data_entry)، ويبدأ اليوم الجديد بآخر مكتب له.
--   * لا يكون الشخص مشرفًا ومدخلًا معًا، ولا مدخلًا وعضوًا في فرقة في اليوم نفسه.
-- لا يشمل هذا الملف حساب دخول للمدخلين ولا مطابقة الحضور.
--
-- لا يحذف هذا الملف شيئًا، ولا يغيّر الأيام المحفوظة. وتظل اللوحة v3.6 تعمل بعده كما هي.
-- * يمكن تشغيل الملف أكثر من مرة، وإن حدث خطأ أُلغيت كل التعديلات.
-- * لا تُعد تشغيل أي ملف distribution_v أقدم منه بعده. وإن حدث ذلك فأعد تشغيل هذا الملف.
-- ============================================================

begin;

do $$
begin
  if to_regprocedure('public.distribution_stages(date)') is null then
    raise exception 'شغّل distribution_v3.0.sql أولًا. لم يُجرَ أي تعديل.';
  end if;
end $$;

-- 1) الجداول
create table if not exists public.data_entry_staff (
  worker_code text primary key references public.workers (code) on update cascade,
  area_id     bigint references public.work_areas (id),
  active      boolean not null default true
);
comment on table  public.data_entry_staff         is 'المدخلون. غير النشط أُزيل من الاختيار وبقي في سجلات الأيام السابقة';
comment on column public.data_entry_staff.area_id is 'آخر مكتب عُيّن فيه، ويبدأ به اليوم الجديد';
create table if not exists public.daily_data_entry (
  work_date   date not null references public.distribution_days (work_date),
  worker_code text not null references public.data_entry_staff (worker_code) on update cascade,
  area_id     bigint not null references public.work_areas (id),
  primary key (work_date, worker_code)
);
comment on table public.daily_data_entry is 'مكتب كل مدخل في اليوم';
alter table public.data_entry_staff enable row level security;
alter table public.daily_data_entry enable row level security;
revoke all on public.data_entry_staff, public.daily_data_entry from public, anon, authenticated;

-- 2) التحميل
create or replace function private.distribution_day(p_date date) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'approved_at', (select d.approved_at from public.distribution_days d where d.work_date = p_date),
    'final_at', (select d.final_at from public.distribution_days d where d.work_date = p_date),
    'supervisors', (select coalesce(jsonb_object_agg(s.supervisor_code, s.area_id), '{}') from public.daily_supervisors s where s.work_date = p_date),
    'teams', (select coalesce(jsonb_agg(jsonb_build_object('code', x.code, 'area_id', t.area_id, 'work_type', coalesce(t.work_type, ''),
          'supervisor_code', coalesce(case when t.team_code is null then a.supervisor_code else t.supervisor_code end, ''),
          'vehicle_code', coalesce(case when t.team_code is null then a.vehicle_code else t.vehicle_code end, ''),
          'device_code', coalesce(t.device_code, ''), 'device2_code', coalesce(t.device2_code, ''), 'leader_code', coalesce(t.leader_code, ''), 'notes', coalesce(t.notes, ''), 'workers', coalesce(a.workers, '[]')) order by char_length(x.code), x.code), '[]')
        from (select t.team_code as code from public.daily_teams t where t.work_date = p_date
              union select a.team_code::text from public.daily_assignments a where a.work_date = p_date) x
        left join public.daily_teams t on t.work_date = p_date and t.team_code = x.code
        left join lateral (select max(a.supervisor_code::text) as supervisor_code, max(a.vehicle_code::text) as vehicle_code, jsonb_agg(a.worker_code order by a.worker_code) as workers
                             from public.daily_assignments a where a.work_date = p_date and a.team_code = x.code) a on true))
    -- لا يظهر المفتاح إلا في يوم له مدخلون، فلا تتغير بصمة الأيام المحفوظة قبل هذا الإصدار
    || coalesce((select jsonb_build_object('entry', jsonb_object_agg(e.worker_code, e.area_id)) from public.daily_data_entry e where e.work_date = p_date having count(*) > 0), '{}');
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
          'start', w.work_start_date, 'active', w.active is not false) order by private.distribution_worker_name(w.name, w.name_en), w.code), '[]')
        from public.workers w
       where w.active is not false or exists (select 1 from public.daily_assignments a where a.work_date = p_date and a.worker_code = w.code)),
    'supervisors', (select coalesce(jsonb_agg(jsonb_build_object('code', s.code, 'name', coalesce(nullif(private.distribution_worker_name(w.name, w.name_en), ''), s.name),
          'worker_code', s.worker_code, 'area_id', s.area_id, 'active', s.active is not false) order by coalesce(nullif(private.distribution_worker_name(w.name, w.name_en), ''), s.name), s.code), '[]')
        from public.supervisors s left join public.workers w on w.code = s.worker_code),
    'entry_staff', (select coalesce(jsonb_agg(jsonb_build_object('code', e.worker_code, 'name', private.distribution_worker_name(w.name, w.name_en),
          'area_id', e.area_id, 'active', e.active and w.active is not false) order by private.distribution_worker_name(w.name, w.name_en), e.worker_code), '[]')
        from public.data_entry_staff e join public.workers w on w.code = e.worker_code),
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

-- 3) الحفظ
create or replace function public.distribution_save_day(p_date date, p_day jsonb, p_approve boolean, p_stamp text, p_reasons jsonb default '{}', p_final boolean default false) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_teams jsonb := p_day -> 'teams';
  v_bad   text;
  v_day   jsonb;
  v_before jsonb;
  v_state public.distribution_days;
begin
  perform private.require_distribution();
  if p_date is null or p_date not between current_date - 366 and current_date + 366 then
    raise exception 'راجع تاريخ العمل.';
  end if;
  perform pg_advisory_xact_lock(hashtext('distribution'), p_date - date '2000-01-01');
  if p_stamp is distinct from md5(private.distribution_day(p_date)::text) then
    raise exception 'تغيّر توزيع هذا اليوم من جهاز آخر بعد فتحه هنا. أعد تحميل الصفحة ثم عدّله. لم يُحفظ شيء.';
  end if;
  select * into v_state from public.distribution_days d where d.work_date = p_date;
  if v_state.final_at is not null and not private.has_role('manager') then
    raise exception 'اعتُمد توزيع هذا اليوم نهائيًا، ولا يعدّله بعد ذلك إلا المدير. لم يُحفظ شيء.';
  end if;
  if p_final and v_state.approved_at is null then
    raise exception 'اعتمد الخطة المسائية أولًا، ثم اعتمد التوزيع نهائيًا.';
  end if;
  if p_final and p_date > (now() at time zone 'Asia/Riyadh')::date then
    raise exception 'الاعتماد النهائي يكون في يوم العمل نفسه.';
  end if;
  v_before := private.distribution_day(p_date) -> 'teams';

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
                 or nullif(t ->> 'device2_code', '') is not null and not exists (select 1 from public.devices d where d.code = t ->> 'device2_code')
                 or nullif(t ->> 'area_id', '') is not null and not exists (select 1 from public.work_areas a where a.id::text = t ->> 'area_id'))
     or exists (select 1 from jsonb_each_text(p_day -> 'supervisors') e
                 where not exists (select 1 from public.supervisors s where s.code = e.key) or not exists (select 1 from public.work_areas a where a.id::text = e.value)) then
    raise exception 'مشرف أو مكتب أو مركبة أو جهاز لم يعد موجودًا. أعد تحميل الصفحة. لم يُحفظ شيء.';
  end if;
  -- الصفحة السابقة لا ترسل المدخلين، فيبقون كما حُفظوا
  if p_day ? 'entry' then
    if jsonb_typeof(p_day -> 'entry') is distinct from 'object' then raise exception 'بيانات المدخلين غير صحيحة. لم يُحفظ شيء.'; end if;
    if exists (select 1 from jsonb_each_text(p_day -> 'entry') e
                where not exists (select 1 from public.data_entry_staff s where s.worker_code = e.key) or not exists (select 1 from public.work_areas a where a.id::text = e.value)) then
      raise exception 'مدخل أو مكتب لم يعد موجودًا. أعد تحميل الصفحة. لم يُحفظ شيء.';
    end if;
    select string_agg(w.code, '، ') into v_bad from jsonb_array_elements(v_teams) t cross join jsonb_array_elements_text(t -> 'workers') w (code) where p_day -> 'entry' ? w.code;
    if v_bad is not null then raise exception 'مدخل ضمن عمال فرقة في اليوم نفسه: %. لم يُحفظ شيء.', v_bad; end if;
  end if;
  if exists (select 1 from jsonb_array_elements(v_teams) t where nullif(t ->> 'device2_code', '') is not null and (nullif(t ->> 'device_code', '') is null or t ->> 'device_code' = t ->> 'device2_code')) then
    raise exception 'الجهاز الإضافي يكون مع جهاز آخر مختلف عنه في الفرقة نفسها. لم يُحفظ شيء.';
  end if;
  if exists (select 1 from jsonb_array_elements(v_teams) t where char_length(t ->> 'notes') > 1000) then
    raise exception 'ملاحظات الفرقة أطول من المسموح (1000 حرف). لم يُحفظ شيء.';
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
  if p_approve or v_state.approved_at is not null then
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

  -- اعتماد الخطة لا يُلغى بحفظ التعديلات بعده
  insert into public.distribution_days as d (work_date, approved_at, approved_by, updated_by)
  values (p_date, case when p_approve then now() end, case when p_approve then auth.uid() end, auth.uid())
  on conflict (work_date) do update set approved_at = coalesce(d.approved_at, excluded.approved_at),
    approved_by = case when d.approved_at is null then excluded.approved_by else d.approved_by end, updated_at = now(), updated_by = excluded.updated_by;

  delete from public.daily_supervisors s where s.work_date = p_date;
  insert into public.daily_supervisors (work_date, supervisor_code, area_id)
  select p_date, e.key, e.value::bigint from jsonb_each_text(p_day -> 'supervisors') e;

  if p_day ? 'entry' then
    delete from public.daily_data_entry e where e.work_date = p_date;
    insert into public.daily_data_entry (work_date, worker_code, area_id)
    select p_date, e.key, e.value::bigint from jsonb_each_text(p_day -> 'entry') e;
  end if;

  -- مكتب الفرقة هو مكتب مشرفها في اليوم، وإن لم يكن لها مشرف فالمكتب المختار لها
  delete from public.daily_teams t where t.work_date = p_date;
  insert into public.daily_teams (work_date, team_code, area_id, work_type, supervisor_code, vehicle_code, device_code, device2_code, leader_code, notes)
  select p_date, t ->> 'code', coalesce(p_day -> 'supervisors' ->> (t ->> 'supervisor_code'), nullif(t ->> 'area_id', ''))::bigint,
         nullif(btrim(regexp_replace(t ->> 'work_type', '\s+', ' ', 'g')), ''),
         nullif(t ->> 'supervisor_code', ''), nullif(t ->> 'vehicle_code', ''), nullif(t ->> 'device_code', ''), nullif(t ->> 'device2_code', ''), nullif(t ->> 'leader_code', ''), nullif(btrim(t ->> 'notes'), '')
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

  -- يبدأ اليوم الجديد بآخر مكتب لكل مشرف ومدخل
  if not exists (select 1 from public.distribution_days d where d.work_date > p_date) then
    update public.supervisors s set area_id = (p_day -> 'supervisors' ->> s.code)::bigint
     where s.active is not false and s.area_id is distinct from (p_day -> 'supervisors' ->> s.code)::bigint;
    if p_day ? 'entry' then
      update public.data_entry_staff s set area_id = (p_day -> 'entry' ->> s.worker_code)::bigint
       where s.active and s.area_id is distinct from (p_day -> 'entry' ->> s.worker_code)::bigint;
    end if;
  end if;

  v_day := private.distribution_day(p_date);
  if v_state.approved_at is not null then
    -- تعديل بعد اعتماد الخطة: لكل فرقة تغيّرت سبب
    select string_agg('فرقة ' || (substr(f.team_code, 2)::int), '، ' order by substr(f.team_code, 2)::int) into v_bad
      from private.distribution_diff(v_before, v_day -> 'teams') f
     where coalesce(p_reasons -> f.team_code ->> 'reason', '') not in ('absence', 'swap', 'asset', 'other')
        or p_reasons -> f.team_code ->> 'reason' = 'other' and nullif(btrim(p_reasons -> f.team_code ->> 'note'), '') is null;
    if v_bad is not null then
      raise exception 'اعتُمدت خطة هذا اليوم، فاكتب سبب التعديل لكل فرقة تغيّرت: %. وإن لم تظهر خانة السبب فأعد تحميل الصفحة. لم يُحفظ شيء.', v_bad;
    end if;
    insert into public.daily_changes (work_date, team_code, reason, note, before, after, after_final, changed_by)
    select p_date, f.team_code, p_reasons -> f.team_code ->> 'reason', nullif(left(btrim(p_reasons -> f.team_code ->> 'note'), 300), ''), f.before, f.after, v_state.final_at is not null, auth.uid()
      from private.distribution_diff(v_before, v_day -> 'teams') f;
  elsif p_approve then
    update public.distribution_days d set plan = v_day -> 'teams' where d.work_date = p_date;
  end if;
  if p_final and v_state.final_at is null then
    update public.distribution_days d set final_at = now(), final_by = auth.uid(), final_via = 'dashboard' where d.work_date = p_date;
    v_day := private.distribution_day(p_date);
  end if;
  return jsonb_build_object('day', v_day, 'stamp', md5(v_day::text));
exception
  when unique_violation then
    raise exception 'تكرار غير مسموح في توزيع هذا اليوم (عامل أو مركبة). لم يُحفظ شيء.';
end $$;

-- 4) التعيين والإزالة
create or replace function public.distribution_appoint_entry(p_worker_code text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_distribution();
  if not exists (select 1 from public.workers w where w.code = p_worker_code and w.active is not false) then
    raise exception 'هذا العامل غير موجود أو موقوف. أعد تحميل الصفحة.';
  end if;
  if exists (select 1 from public.supervisors s where s.worker_code = p_worker_code and s.active is not false) then
    raise exception 'هذا العامل من المشرفين. أزله من المشرفين أولًا، ثم عيّنه مدخلًا.';
  end if;
  insert into public.data_entry_staff as e (worker_code) values (p_worker_code)
  on conflict (worker_code) do update set active = true;
end $$;

create or replace function public.distribution_remove_entry(p_worker_code text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_distribution();
  update public.data_entry_staff e set active = false, area_id = null where e.worker_code = p_worker_code;
  if not found then raise exception 'هذا المدخل غير موجود. أعد تحميل الصفحة.'; end if;
end $$;

-- ومن الجهة الأخرى: لا يُعيَّن المدخل مشرفًا قبل إزالته من المدخلين
create or replace function private.supervisor_not_entry() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.active is not false and exists (select 1 from public.data_entry_staff e where e.worker_code = new.worker_code and e.active) then
    raise exception 'هذا العامل من المدخلين. أزله من المدخلين أولًا، ثم عيّنه مشرفًا.';
  end if;
  return new;
end $$;
revoke all on function private.supervisor_not_entry() from public, anon, authenticated;
drop trigger if exists supervisor_not_entry on public.supervisors;
create trigger supervisor_not_entry before insert or update of worker_code, active on public.supervisors
  for each row execute function private.supervisor_not_entry();

revoke all on function public.distribution_appoint_entry(text), public.distribution_remove_entry(text) from public, anon, authenticated;
grant execute on function public.distribution_appoint_entry(text), public.distribution_remove_entry(text) to authenticated;

commit;

notify pgrst, 'reload schema';

-- 5) تقرير المراجعة (قراءة فقط)
select * from (
  select 1 as "م", 'أوامر المدخلين مغلقة أمام الرابط العام' as "البند",
         case when has_function_privilege('anon', 'public.distribution_appoint_entry(text)', 'execute') or has_function_privilege('anon', 'public.distribution_remove_entry(text)', 'execute')
                or has_function_privilege('anon', 'public.distribution_board(date)', 'execute') or has_function_privilege('anon', 'public.distribution_save_day(date, jsonb, boolean, text, jsonb, boolean)', 'execute') then 'راجع' else 'سليم' end as "الحالة"
  union all
  select 2, 'جداول المدخلين مغلقة أمام القراءة المباشرة', case when has_table_privilege('anon', 'public.data_entry_staff', 'select') or has_table_privilege('authenticated', 'public.data_entry_staff', 'select')
                or has_table_privilege('anon', 'public.daily_data_entry', 'select') or has_table_privilege('authenticated', 'public.daily_data_entry', 'select') then 'راجع' else 'سليم' end
  union all
  select 3, 'عدد المدخلين الحاليين', count(*)::text from public.data_entry_staff where active
  union all
  select 4, 'الأيام المحفوظة (لم تتغير)', count(*)::text from public.distribution_days
) report
order by 1;

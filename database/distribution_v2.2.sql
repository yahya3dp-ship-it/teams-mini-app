-- ============================================================
-- لوحة توزيع الفرق: الجهاز الإضافي وتاريخ المباشرة والملاحظات  |  distribution  |  الإصدار v2.2  |  2026-12-29
-- يُشغّل مرة واحدة بعد distribution_v2.0.sql، وقبل نشر لوحة التوزيع v3.4. ويحل محل distribution_v2.1.sql، سواء شُغّل قبله أم لا.
--
-- ما الذي يضيفه:
--   * جهاز إضافي للفرقة (daily_teams.device2_code)، ويظهر في التقرير مع الجهاز الأول.
--   * تاريخ المباشرة لكل عامل (workers.work_start_date)، ومنه تُميّز اللوحة العمال الجدد بالألوان.
--     يُسجَّل من لوحة التوزيع، أو من الاستيراد الذكي في برنامج الوثائق حيث يظهر باسم «تاريخ المباشرة».
--   * ملاحظات لكل فرقة في اليوم (daily_teams.notes)، ويملؤها الاستيراد من Excel.
--
-- لا يحذف هذا الملف شيئًا، ولا يغيّر بيانات العمال ولا التوزيعات المحفوظة. وتظل اللوحة المنشورة حاليًا تعمل بعده.
-- * يمكن تشغيل الملف أكثر من مرة، وإن حدث خطأ أُلغيت كل التعديلات.
-- * لا تُعد تشغيل distribution_v2.0.sql أو distribution_v2.1.sql بعده. وإن حدث ذلك فأعد تشغيل هذا الملف.
-- ============================================================

begin;

do $$
begin
  if to_regprocedure('public.distribution_save_day(date, jsonb, boolean, text)') is null then
    raise exception 'شغّل distribution_v2.0.sql أولًا. لم يُجرَ أي تعديل.';
  end if;
end $$;

-- 1) الأعمدة
alter table public.daily_teams add column if not exists device2_code text references public.devices (code);
comment on column public.daily_teams.device2_code is 'جهاز إضافي للفرقة التي فيها أربعة عمال أو أكثر';
alter table public.daily_teams add column if not exists notes text check (char_length(notes) <= 1000);
comment on column public.daily_teams.notes is 'ملاحظات الفرقة في اليوم';
alter table public.workers add column if not exists work_start_date date;
comment on column public.workers.work_start_date is 'تاريخ المباشرة';

-- 2) التحميل
create or replace function private.distribution_day(p_date date) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'approved_at', (select d.approved_at from public.distribution_days d where d.work_date = p_date),
    'supervisors', (select coalesce(jsonb_object_agg(s.supervisor_code, s.area_id), '{}') from public.daily_supervisors s where s.work_date = p_date),
    'teams', (select coalesce(jsonb_agg(jsonb_build_object('code', x.code, 'area_id', t.area_id, 'work_type', coalesce(t.work_type, ''),
          'supervisor_code', coalesce(case when t.team_code is null then a.supervisor_code else t.supervisor_code end, ''),
          'vehicle_code', coalesce(case when t.team_code is null then a.vehicle_code else t.vehicle_code end, ''),
          'device_code', coalesce(t.device_code, ''), 'device2_code', coalesce(t.device2_code, ''), 'leader_code', coalesce(t.leader_code, ''), 'notes', coalesce(t.notes, ''), 'workers', coalesce(a.workers, '[]')) order by char_length(x.code), x.code), '[]')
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
          'start', w.work_start_date, 'active', w.active is not false) order by private.distribution_worker_name(w.name, w.name_en), w.code), '[]')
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

-- 3) الحفظ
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
                 or nullif(t ->> 'device2_code', '') is not null and not exists (select 1 from public.devices d where d.code = t ->> 'device2_code')
                 or nullif(t ->> 'area_id', '') is not null and not exists (select 1 from public.work_areas a where a.id::text = t ->> 'area_id'))
     or exists (select 1 from jsonb_each_text(p_day -> 'supervisors') e
                 where not exists (select 1 from public.supervisors s where s.code = e.key) or not exists (select 1 from public.work_areas a where a.id::text = e.value)) then
    raise exception 'مشرف أو مكتب أو مركبة أو جهاز لم يعد موجودًا. أعد تحميل الصفحة. لم يُحفظ شيء.';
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

-- 4) التقرير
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
        'vehicle', v.plate, 'device', nullif(concat_ws('، ', d.name, d2.name), ''), 'notes', t.notes, 'leader', coalesce(t.leader_code = a.worker_code, false), 'approved', dd.approved_at is not null)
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
    left join public.devices d2 on d2.code = t.device2_code
   where a.work_date between p_from and p_to);
end $$;

-- 5) تاريخ المباشرة لعامل أو أكثر. الفارغ يحذف التاريخ
create or replace function public.distribution_set_start(p_codes text[], p_date date) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_bad text;
begin
  perform private.require_distribution();
  if coalesce(cardinality(p_codes), 0) = 0 then raise exception 'حدّد عاملًا واحدًا على الأقل.'; end if;
  if p_date not between date '1980-01-01' and current_date + 366 then raise exception 'راجع تاريخ المباشرة. لم يُحفظ شيء.'; end if;
  select string_agg(c, '، ') into v_bad from unnest(p_codes) c where not exists (select 1 from public.workers w where w.code = c);
  if v_bad is not null then raise exception 'عامل غير موجود: %. أعد تحميل الصفحة. لم يُحفظ شيء.', v_bad; end if;
  update public.workers w set work_start_date = p_date where w.code = any (p_codes);
end $$;
revoke all on function public.distribution_set_start(text[], date) from public, anon, authenticated;
grant execute on function public.distribution_set_start(text[], date) to authenticated;

commit;

notify pgrst, 'reload schema';

-- 6) تقرير المراجعة (قراءة فقط)
select * from (
  select 1 as "م", 'أمر تاريخ المباشرة مغلق أمام الرابط العام' as "البند",
         case when has_function_privilege('anon', 'public.distribution_set_start(text[], date)', 'execute') then 'راجع' else 'سليم' end as "الحالة"
  union all
  select 2, 'خانة الجهاز الإضافي', case when exists (select 1 from pg_attribute where attrelid = 'public.daily_teams'::regclass and attname = 'device2_code' and not attisdropped) then 'سليم' else 'راجع' end
  union all
  select 3, 'خانة الملاحظات', case when exists (select 1 from pg_attribute where attrelid = 'public.daily_teams'::regclass and attname = 'notes' and not attisdropped) then 'سليم' else 'راجع' end
  union all
  select 4, 'عدد العمال المسجل لهم تاريخ مباشرة', count(work_start_date) || ' من ' || count(*) from public.workers
) report
order by 1;

-- ============================================================
-- لوحة توزيع الفرق: الخطة المسائية والاعتماد النهائي  |  distribution  |  الإصدار v3.0  |  2026-12-29
-- يُشغّل مرة واحدة بعد distribution_v2.2.sql.
--
-- ما الذي يضيفه:
--   * الخطة المسائية: نسخة تُحفظ عند اعتمادها ولا تتغير بعد ذلك (distribution_days.plan).
--   * التعديلات بعد اعتماد الخطة: لكل فرقة تغيّرت سبب (غياب، تبديل، سيارة أو جهاز، سبب آخر)، وتُحفظ في daily_changes.
--   * الاعتماد النهائي في يوم العمل (distribution_days.final_at). وبعده لا يعدّل التوزيع إلا المدير، مع ذكر السبب.
--   * تقرير نسبة التغيير اليومية وأسبابها. والسجل والإحصائيات من النسخة النهائية.
--
-- الأيام السابقة المعتمدة تُعد معتمدة نهائيًا. واليوم الحالي وما بعده إن كان معتمدًا تُحفظ نسخته الحالية خطةً له.
-- لا يحذف هذا الملف شيئًا، ولا يغيّر عمال أي فرقة.
-- * يمكن تشغيل الملف أكثر من مرة، وإن حدث خطأ أُلغيت كل التعديلات.
-- * لا تُعد تشغيل أي ملف distribution أقدم منه بعده. وإن حدث ذلك فأعد تشغيل هذا الملف.
-- ============================================================

begin;

do $$
begin
  if to_regprocedure('public.distribution_set_start(text[], date)') is null
     or not exists (select 1 from pg_attribute where attrelid = to_regclass('public.daily_teams') and attname = 'notes' and not attisdropped) then
    raise exception 'شغّل distribution_v2.2.sql أولًا. لم يُجرَ أي تعديل.';
  end if;
end $$;

-- 1) الجداول
create table if not exists public.daily_changes (
  id          bigint generated always as identity primary key,
  work_date   date not null references public.distribution_days (work_date),
  team_code   text not null,
  reason      text not null check (reason in ('absence', 'swap', 'asset', 'other')),
  note        text check (char_length(note) <= 300),
  before      jsonb,
  after       jsonb,
  after_final boolean not null default false,
  changed_at  timestamptz not null default now(),
  changed_by  uuid
);
create index if not exists daily_changes_day on public.daily_changes (work_date, team_code, id);
comment on table  public.daily_changes        is 'تعديلات التوزيع بعد اعتماد الخطة المسائية، مع سبب كل تعديل';
comment on column public.daily_changes.reason is 'absence غياب، swap تبديل، asset سيارة أو جهاز، other سبب آخر يُكتب في note';
alter table public.daily_changes enable row level security;
revoke all on public.daily_changes from public, anon, authenticated;

-- 2) أعمدة المرحلتين. الأيام المحفوظة تُهيّأ عند إضافة الأعمدة أول مرة فقط
do $$
begin
  if not exists (select 1 from pg_attribute where attrelid = 'public.distribution_days'::regclass and attname = 'plan' and not attisdropped) then
    alter table public.distribution_days add column plan jsonb, add column final_at timestamptz, add column final_by uuid,
      add column final_via text check (final_via in ('dashboard', 'telegram'));
    update public.distribution_days d set final_at = d.approved_at, final_by = d.approved_by
     where d.approved_at is not null and d.work_date < (now() at time zone 'Asia/Riyadh')::date;
    update public.distribution_days d set plan = private.distribution_day(d.work_date) -> 'teams'
     where d.approved_at is not null and d.work_date >= (now() at time zone 'Asia/Riyadh')::date;
  end if;
end $$;
comment on column public.distribution_days.approved_at is 'وقت اعتماد الخطة المسائية. فارغ = مسودة';
comment on column public.distribution_days.plan        is 'فرق الخطة المسائية كما اعتُمدت، ولا تتغير بعد ذلك';
comment on column public.distribution_days.final_at    is 'وقت الاعتماد النهائي. فارغ = لم يُعتمد نهائيًا بعد';

-- 3) تحميل اليوم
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
                             from public.daily_assignments a where a.work_date = p_date and a.team_code = x.code) a on true));
$$;

-- الفرق التي تختلف بين نسختين. الملاحظات لا تُعد تغييرًا
create or replace function private.distribution_team(p_team jsonb) returns jsonb
language sql immutable set search_path = '' as $$
  select case when p_team is null then null else jsonb_build_object('area_id', p_team -> 'area_id', 'work_type', p_team ->> 'work_type', 'supervisor_code', p_team ->> 'supervisor_code',
    'vehicle_code', p_team ->> 'vehicle_code', 'device_code', p_team ->> 'device_code', 'device2_code', p_team ->> 'device2_code', 'leader_code', p_team ->> 'leader_code', 'workers', p_team -> 'workers') end;
$$;
create or replace function private.distribution_diff(p_before jsonb, p_after jsonb) returns table (team_code text, before jsonb, after jsonb)
language sql immutable set search_path = '' as $$
  select coalesce(b.t ->> 'code', a.t ->> 'code'), private.distribution_team(b.t), private.distribution_team(a.t)
    from jsonb_array_elements(coalesce(p_before, '[]')) b (t) full join jsonb_array_elements(coalesce(p_after, '[]')) a (t) on a.t ->> 'code' = b.t ->> 'code'
   where private.distribution_team(b.t) is distinct from private.distribution_team(a.t);
$$;

-- 4) الحفظ. الخانتان الأخيرتان اختياريتان، فتظل الصفحة السابقة تعمل في المسودة واعتماد الخطة
drop function if exists public.distribution_save_day(date, jsonb, boolean, text);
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
revoke all on function public.distribution_save_day(date, jsonb, boolean, text, jsonb, boolean) from public, anon, authenticated;
grant execute on function public.distribution_save_day(date, jsonb, boolean, text, jsonb, boolean) to authenticated;

-- 5) الخطة المسائية وتعديلات اليوم
create or replace function public.distribution_stages(p_date date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_plan jsonb := (select d.plan from public.distribution_days d where d.work_date = p_date);
begin
  perform private.require_distribution();
  return jsonb_build_object('plan', v_plan,
    'via', (select d.final_via from public.distribution_days d where d.work_date = p_date),
    'names', (select coalesce(jsonb_object_agg(w.code, private.distribution_worker_name(w.name, w.name_en)), '{}') from public.workers w
               where exists (select 1 from jsonb_array_elements(v_plan) t where t -> 'workers' ? w.code)),
    'changes', (select coalesce(jsonb_agg(jsonb_build_object('team', c.team_code, 'reason', c.reason, 'note', coalesce(c.note, ''), 'at', c.changed_at, 'after_final', c.after_final) order by c.id), '[]')
                  from public.daily_changes c where c.work_date = p_date));
end $$;

-- 6) نسبة التغيير اليومية: الفرق والعمال الذين اختلفوا بين الخطة المسائية والتوزيع الحالي، وآخر سبب لكل فرقة
create or replace function public.distribution_change_report(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_distribution();
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 92 then
    raise exception 'اختر مدة لا تزيد على ثلاثة أشهر.';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('date', d.work_date, 'approved', d.approved_at is not null, 'final', d.final_at is not null, 'planned', d.plan is not null,
        'teams', (select count(distinct x.t ->> 'code') from (select jsonb_array_elements(d.plan) t union all select jsonb_array_elements(n.teams)) x),
        'changed', f.changed, 'reasons', f.reasons,
        'workers', (select count(*) from jsonb_array_elements(d.plan) t, jsonb_array_elements_text(t -> 'workers')),
        'moved', (select count(*) from (select w.code, t ->> 'code' as team from jsonb_array_elements(d.plan) t, jsonb_array_elements_text(t -> 'workers') w (code)) p
                    full join (select w.code, t ->> 'code' as team from jsonb_array_elements(n.teams) t, jsonb_array_elements_text(t -> 'workers') w (code)) c on c.code = p.code
                   where c.team is distinct from p.team)) order by d.work_date), '[]')
    from public.distribution_days d
    cross join lateral (select private.distribution_day(d.work_date) -> 'teams' as teams) n
    cross join lateral (select coalesce(sum(r.n), 0) as changed, coalesce(jsonb_object_agg(r.reason, r.n) filter (where r.reason is not null), '{}') as reasons
        from (select (select c.reason from public.daily_changes c where c.work_date = d.work_date and c.team_code = x.team_code order by c.id desc limit 1) as reason, count(*) as n
                from private.distribution_diff(d.plan, n.teams) x where d.plan is not null group by 1) r) f
   where d.work_date between p_from and p_to);
end $$;
revoke all on function public.distribution_stages(date), public.distribution_change_report(date, date) from public, anon, authenticated;
grant execute on function public.distribution_stages(date), public.distribution_change_report(date, date) to authenticated;

commit;

notify pgrst, 'reload schema';

-- 7) تقرير المراجعة (قراءة فقط)
select * from (
  select 1 as "م", 'أوامر التوزيع مغلقة أمام الرابط العام' as "البند",
         case when has_function_privilege('anon', 'public.distribution_save_day(date, jsonb, boolean, text, jsonb, boolean)', 'execute') or has_function_privilege('anon', 'public.distribution_stages(date)', 'execute')
                or has_function_privilege('anon', 'public.distribution_change_report(date, date)', 'execute') then 'راجع' else 'سليم' end as "الحالة"
  union all
  select 2, 'سجل التعديلات مغلق أمام القراءة المباشرة', case when has_table_privilege('anon', 'public.daily_changes', 'select') or has_table_privilege('authenticated', 'public.daily_changes', 'select') then 'راجع' else 'سليم' end
  union all
  select 3, 'أيام معتمدة نهائيًا', count(final_at)::text from public.distribution_days
  union all
  select 4, 'أيام لها خطة مسائية محفوظة', count(plan)::text from public.distribution_days
) report
order by 1;

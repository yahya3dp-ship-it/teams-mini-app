-- ============================================================
-- شاشة مسؤول التوظيف  |  recruitment  |  الإصدار v1.1  |  2026-12-24
-- قبول أو رفض طلبات الموظفين الجدد، والرقم الوظيفي التلقائي، وقائمة مهام كل موظف.
-- شغله بعد worker_requests_v1.1.sql (ولو شغلت v1.1 تاني بعد كده، شغل الملف ده وراه).
-- بدل v1.0، ويشتغل سواء v1.0 اتشغل قبل كده أو لأ. المسؤولين وآخر رقم اللي اتحددوا قبل كده بيفضلوا.
--
-- الجديد عن v1.0: ملابس السلامة بقت مهمتين (الزي لوحده والحذاء لوحده)،
-- والموظف الجديد بيتقبل تلقائي على كفالة خارجية (O) لو ماتحددش غير كده.
--
-- الرقم الوظيفي: رقم + شرطة + حرف الكفالة. A = على الكفالة، O = كفالة خارجية. مثال: 10034-A
-- الرقم الجديد = أكبر رقم موجود (في جدول العمال أو اللي اتحدد كآخر رقم) + 1.
-- لو مفيش أي رقم معروف، القبول بيقف لحد ما تحدد آخر رقم بالأمر ده:
--     select private.set_last_employee_number(<آخر رقم>);
-- الحرفين ماشيين على تسلسل واحد. لو كل حرف ليه تسلسل لوحده:
--     select private.set_last_employee_number(<آخر رقم A>, <آخر رقم O>);
--
-- إضافة مسؤول توظيف: اعمله حساب من Authentication ثم Users ثم Add user، وبعدها:
--     select private.add_recruitment_officer('الإيميل');
-- إلغاء صلاحيته:
--     select private.remove_recruitment_officer('الإيميل');
--
-- الحماية: مجرد وجود حساب مايفتحش حاجة. لازم الحساب يكون متضاف كمسؤول توظيف.
-- * مابيمسحش أي بيانات، وينفع يتشغل أكتر من مرة، ولو حصل خطأ كل حاجة بترجع.
-- ============================================================

begin;

do $$
begin
  if not exists (select 1 from information_schema.columns
                 where table_schema = 'public' and table_name = 'worker_requests' and column_name = 'passport_photo') then
    raise exception 'شغل worker_requests_v1.1.sql الأول. ماحصلش أي تعديل.';
  end if;
  if (select count(*) from information_schema.columns
      where table_schema = 'public' and table_name = 'supervisors' and column_name in ('code', 'name')) <> 2 then
    raise exception 'جدول supervisors مافيهوش code وname. ماحصلش أي تعديل.';
  end if;
end $$;

-- 1) الجداول والأعمدة
create schema if not exists private; -- مش ظاهر للـ API
revoke all on schema private from public;

create table if not exists private.recruitment_officers (
  user_id  uuid primary key references auth.users (id) on delete cascade,
  added_at timestamptz not null default now()
);

create table if not exists private.employee_numbering (
  id       int primary key default 1 check (id = 1),
  separate boolean not null default false, -- true = كل حرف ليه تسلسل
  last_a   bigint,
  last_o   bigint
);
insert into private.employee_numbering default values on conflict do nothing;

alter table public.worker_requests
  add column if not exists status        text not null default 'new',
  add column if not exists sponsorship   text,
  add column if not exists reject_reason text,
  add column if not exists decided_at    timestamptz,
  add column if not exists decided_by    uuid;
alter table public.worker_requests drop constraint if exists worker_requests_status;
alter table public.worker_requests add constraint worker_requests_status
  check (status in ('new', 'accepted', 'rejected') and sponsorship in ('A', 'O'));
comment on column public.worker_requests.status        is 'الحالة: new جديد، accepted مقبول، rejected مرفوض';
comment on column public.worker_requests.sponsorship   is 'A على الكفالة، O كفالة خارجية';
comment on column public.worker_requests.reject_reason is 'سبب الرفض';
comment on column public.worker_requests.decided_at    is 'وقت القبول أو الرفض';
comment on column public.worker_requests.decided_by    is 'حساب المسؤول اللي قبل أو رفض';

alter table public.workers
  add column if not exists name_en        text,
  add column if not exists passport_end   date,
  add column if not exists arrival_date   date,
  add column if not exists iqama_photo    text,
  add column if not exists passport_photo text;
comment on column public.workers.name_en        is 'الاسم بالإنجليزي';
comment on column public.workers.passport_end   is 'نهاية الجواز';
comment on column public.workers.arrival_date   is 'موعد الوصول';
comment on column public.workers.iqama_photo    is 'ملف صورة الإقامة في worker-documents';
comment on column public.workers.passport_photo is 'ملف صورة الجواز في worker-documents';

create table if not exists public.housings (
  id         bigint generated always as identity primary key,
  name       text not null check (char_length(btrim(name)) between 1 and 100),
  created_at timestamptz not null default now()
);
create unique index if not exists housings_name_key on public.housings (lower(btrim(name)));
comment on table public.housings is 'خيارات السكن';

create table if not exists public.worker_onboarding (
  request_id        uuid primary key references public.worker_requests (id),
  start_signed      boolean not null default false,
  housing_id        bigint references public.housings (id),
  bed_confirmed     boolean not null default false,
  safety_uniform    boolean not null default false,
  safety_shoes      boolean not null default false,
  supervisor_code   text,
  updated_at        timestamptz not null default now(),
  updated_by        uuid
);
-- لو v1.0 اتشغل: "ملابس السلامة" اللي اتعلمت بتتحسب للزي والحذاء
do $$
begin
  if exists (select 1 from information_schema.columns where table_schema = 'public'
             and table_name = 'worker_onboarding' and column_name = 'safety_clothes') then
    alter table public.worker_onboarding rename column safety_clothes to safety_uniform;
    alter table public.worker_onboarding add column safety_shoes boolean not null default false;
    update public.worker_onboarding set safety_shoes = safety_uniform;
  end if;
end $$;
drop function if exists public.save_worker_onboarding(uuid, boolean, bigint, boolean, boolean, text);

comment on table  public.worker_onboarding                 is 'قائمة مهام الموظف الجديد بعد القبول';
comment on column public.worker_onboarding.start_signed    is 'توقيع مباشرة العمل';
comment on column public.worker_onboarding.housing_id      is 'السكن';
comment on column public.worker_onboarding.bed_confirmed   is 'تأكيد وجود سرير';
comment on column public.worker_onboarding.safety_uniform  is 'استلام زي السلامة';
comment on column public.worker_onboarding.safety_shoes    is 'استلام حذاء السلامة';
comment on column public.worker_onboarding.supervisor_code is 'كود المشرف';

-- 2) الصلاحيات
create or replace function private.is_recruitment_officer() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from private.recruitment_officers o where o.user_id = (select auth.uid()));
$$;

alter table public.housings          enable row level security;
alter table public.worker_onboarding enable row level security;
revoke all on public.housings, public.worker_onboarding from public, anon, authenticated;
grant select on public.worker_requests, public.housings, public.worker_onboarding to authenticated;

drop policy if exists worker_requests_officer_read on public.worker_requests;
create policy worker_requests_officer_read on public.worker_requests
  for select to authenticated using ((select private.is_recruitment_officer()));
drop policy if exists housings_officer_read on public.housings;
create policy housings_officer_read on public.housings
  for select to authenticated using ((select private.is_recruitment_officer()));
drop policy if exists worker_onboarding_officer_read on public.worker_onboarding;
create policy worker_onboarding_officer_read on public.worker_onboarding
  for select to authenticated using ((select private.is_recruitment_officer()));
drop policy if exists worker_documents_officer_read on storage.objects;
create policy worker_documents_officer_read on storage.objects
  for select to authenticated
  using (bucket_id = 'worker-documents' and (select private.is_recruitment_officer()));

-- 3) العمليات: كل واحدة بتتأكد إن اللي بينفذ مسؤول توظيف
create or replace function private.require_officer() returns void
language plpgsql stable set search_path = '' as $$
begin
  if not private.is_recruitment_officer() then
    raise exception 'الحساب ده مالوش صلاحية مسؤول توظيف.' using errcode = '42501';
  end if;
end $$;

-- قبول الطلب: بياخد الرقم التالي، ويضيف العامل، ويفتح قائمة المهام
create or replace function public.approve_worker_request(p_id uuid, p_sponsorship text default 'O') returns text
language plpgsql security definer set search_path = '' as $$
declare
  r      public.worker_requests;
  n      private.employee_numbering;
  last_n bigint;
  v_code text;
begin
  perform private.require_officer();
  if p_sponsorship is null or p_sponsorship not in ('A', 'O') then
    raise exception 'اختار نوع الكفالة.';
  end if;

  -- القفل ده بيخلي القبول واحد واحد، فمستحيل اتنين ياخدوا نفس الرقم
  select * into n from private.employee_numbering where id = 1 for update;
  select * into r from public.worker_requests where id = p_id for update;
  if not found or r.status <> 'new' then
    raise exception 'الطلب ده اتراجع قبل كده. حدّث الصفحة.';
  end if;
  if exists (select 1 from public.workers w where w.iqama_no = r.iqama_no) then
    raise exception 'رقم الإقامة ده موجود في جدول العمال. الطلب ماتقبلش.';
  end if;

  select greatest(
           case when n.separate then case p_sponsorship when 'A' then n.last_a else n.last_o end
                else greatest(n.last_a, n.last_o) end,
           (select max(split_part(w.code, '-', 1)::bigint) from public.workers w
            where w.code ~ '^[0-9]{1,15}-[AO]$' and (not n.separate or right(w.code, 1) = p_sponsorship)))
    into last_n;
  if last_n is null then
    raise exception 'لازم يتحدد آخر رقم وظيفي قبل أول قبول.';
  end if;
  v_code := (last_n + 1) || '-' || p_sponsorship;

  insert into public.workers (code, name, name_en, iqama_no, iqama_end, iqama_profession, passport_end, arrival_date,
                              nationality, phone, is_driver, has_license, shoe_size, uniform_size, sponsorship_type,
                              iqama_photo, passport_photo)
  values (v_code, r.name, r.name_en, r.iqama_no, r.iqama_end, r.iqama_profession, r.passport_end, r.arrival_date,
          r.nationality, r.phone, r.is_driver, r.has_license, r.shoe_size, r.uniform_size,
          case p_sponsorship when 'A' then 'على الكفالة' else 'كفالة خارجية' end, r.iqama_photo, r.passport_photo);
  update public.worker_requests
     set status = 'accepted', sponsorship = p_sponsorship, employee_code = v_code,
         accepted_at = now(), decided_at = now(), decided_by = auth.uid()
   where id = p_id;
  insert into public.worker_onboarding (request_id, updated_by) values (p_id, auth.uid());
  return v_code;
end $$;

create or replace function public.reject_worker_request(p_id uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_officer();
  update public.worker_requests
     set status = 'rejected', reject_reason = left(nullif(btrim(p_reason), ''), 500),
         decided_at = now(), decided_by = auth.uid()
   where id = p_id and status = 'new';
  if not found then
    raise exception 'الطلب ده اتراجع قبل كده. حدّث الصفحة.';
  end if;
end $$;

-- حفظ قائمة المهام. السرير مايتأكدش من غير سكن
create or replace function public.save_worker_onboarding(
  p_id uuid, p_start_signed boolean, p_housing_id bigint, p_bed_confirmed boolean,
  p_safety_uniform boolean, p_safety_shoes boolean, p_supervisor_code text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_officer();
  if p_bed_confirmed and p_housing_id is null then
    raise exception 'اختار السكن قبل تأكيد السرير.';
  end if;
  if p_supervisor_code is not null
     and not exists (select 1 from public.supervisors s where s.code::text = p_supervisor_code) then
    raise exception 'المشرف ده مش موجود.';
  end if;
  update public.worker_onboarding
     set start_signed = coalesce(p_start_signed, false), housing_id = p_housing_id,
         bed_confirmed = coalesce(p_bed_confirmed, false), safety_uniform = coalesce(p_safety_uniform, false),
         safety_shoes = coalesce(p_safety_shoes, false), supervisor_code = p_supervisor_code, updated_at = now(), updated_by = auth.uid()
   where request_id = p_id;
  if not found then
    raise exception 'الموظف ده مالوش قائمة مهام.';
  end if;
  update public.workers w
     set housing_location = (select h.name from public.housings h where h.id = p_housing_id)
    from public.worker_requests r
   where r.id = p_id and w.code = r.employee_code;
end $$;

create or replace function public.add_housing(p_name text) returns bigint
language plpgsql security definer set search_path = '' as $$
declare
  v_id bigint;
begin
  perform private.require_officer();
  if coalesce(btrim(p_name), '') = '' then
    raise exception 'اكتب اسم السكن.';
  end if;
  select h.id into v_id from public.housings h where lower(btrim(h.name)) = lower(btrim(p_name));
  if v_id is null then
    insert into public.housings (name) values (btrim(p_name)) returning id into v_id;
  end if;
  return v_id;
end $$;

-- أسماء المشرفين بس، من غير فتح جدول المشرفين
create or replace function public.list_supervisors() returns table (code text, name text)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_officer();
  return query select s.code::text, s.name::text from public.supervisors s order by s.name;
end $$;

-- 4) أوامر الإعداد (من SQL Editor بس)
create or replace function private.add_recruitment_officer(p_email text) returns text
language plpgsql set search_path = '' as $$
declare
  v_id uuid;
begin
  select u.id into v_id from auth.users u where lower(u.email) = lower(btrim(p_email));
  if v_id is null then
    raise exception 'مفيش حساب بالإيميل ده. اعمله الأول من Authentication ثم Users.';
  end if;
  insert into private.recruitment_officers (user_id) values (v_id) on conflict do nothing;
  return 'تمام، الحساب بقى مسؤول توظيف';
end $$;

create or replace function private.remove_recruitment_officer(p_email text) returns text
language plpgsql set search_path = '' as $$
begin
  delete from private.recruitment_officers o using auth.users u
   where u.id = o.user_id and lower(u.email) = lower(btrim(p_email));
  return case when found then 'تمام، الصلاحية اتلغت' else 'الإيميل ده مش مسؤول توظيف' end;
end $$;

create or replace function private.set_last_employee_number(p_last bigint) returns text
language sql set search_path = '' as $$
  update private.employee_numbering set separate = false, last_a = p_last, last_o = p_last where id = 1
  returning 'تمام، تسلسل واحد للحرفين';
$$;
create or replace function private.set_last_employee_number(p_last_a bigint, p_last_o bigint) returns text
language sql set search_path = '' as $$
  update private.employee_numbering set separate = true, last_a = p_last_a, last_o = p_last_o where id = 1
  returning 'تمام، تسلسل لكل حرف';
$$;

-- 5) مين يقدر ينادي إيه
revoke all on all tables    in schema private from public, anon, authenticated;
revoke all on all functions in schema private from public, anon, authenticated;
grant usage on schema private to authenticated;
grant execute on function private.is_recruitment_officer() to authenticated;
revoke all on function public.approve_worker_request(uuid, text), public.reject_worker_request(uuid, text),
  public.save_worker_onboarding(uuid, boolean, bigint, boolean, boolean, boolean, text),
  public.add_housing(text), public.list_supervisors() from public, anon, authenticated;
grant execute on function public.approve_worker_request(uuid, text), public.reject_worker_request(uuid, text),
  public.save_worker_onboarding(uuid, boolean, bigint, boolean, boolean, boolean, text),
  public.add_housing(text), public.list_supervisors() to authenticated;

commit;

notify pgrst, 'reload schema';

-- 6) تقرير المراجعة (قراءة فقط)
select * from (
  select 1 as "م", 'اللينك العام مايقدرش يستخدم أوامر المسؤول' as "البند",
         case when bool_or(has_function_privilege('anon', p.oid, 'execute')) then 'راجع' else 'تمام' end as "الحالة"
  from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in
    ('approve_worker_request', 'reject_worker_request', 'save_worker_onboarding', 'add_housing', 'list_supervisors')
  union all
  select 2, 'اللينك العام مايقدرش يقرأ الطلبات أو المهام أو السكن',
         case when has_any_column_privilege('anon', 'public.worker_requests', 'select')
                or has_any_column_privilege('anon', 'public.worker_onboarding', 'select')
                or has_any_column_privilege('anon', 'public.housings', 'select') then 'راجع' else 'تمام' end
  union all
  select 3, 'حماية RLS على الجداول', case when bool_and(relrowsecurity) then 'تمام' else 'راجع' end
  from pg_class where oid in ('public.worker_requests'::regclass, 'public.worker_onboarding'::regclass,
                              'public.housings'::regclass, 'public.workers'::regclass, 'storage.objects'::regclass)
  union all
  select 4, 'عدد مسؤولي التوظيف', count(*)::text from private.recruitment_officers
  union all
  select 5, 'آخر رقم وظيفي',
         coalesce(greatest((select max(split_part(w.code, '-', 1)::bigint) from public.workers w where w.code ~ '^[0-9]{1,15}-[AO]$'),
                           (select greatest(last_a, last_o) from private.employee_numbering))::text, 'لسه ماتحددش')
) report
order by 1;

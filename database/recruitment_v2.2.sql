-- ============================================================
-- التوظيف: المحاسب ثم مسؤول التسكين  |  recruitment  |  الإصدار v2.2  |  2026-12-24
-- بدل v2.1، ويشتغل سواء أي إصدار قبله اتشغل أو لأ (بعد worker_requests_v1.1.sql). الأدوار اللي اتحددت بتفضل.
-- بعد الملف ده ماتشغلش worker_requests_v1.1.sql تاني. لو حصل، شغل الملف ده وراه.
--
-- الجديد عن v2.1:
--   * صورة رخصة القيادة: للمحاسب بس، وبتتنقل لجدول العمال مع القبول. إجبارية في الفورم لو معاه رخصة.
--   * مؤهلات جديدة: SSC, HSC, Diploma.
--   * الملف ده يتشغل قبل نشر الفورم v1.7. الفورم المنشور دلوقتي (v1.6) بيفضل شغال بعده.
--
-- الجديد في v2.1 عن v2.0:
--   * المؤهل: Matric, FA, FSC, I Com, B Com, DAE, BS أو لا يوجد، ومعاه صورة المؤهل (للمحاسب بس).
--   * الزي والحذاء بيتسجلوا عهدة مستهلكة على الموظف: جدول worker_issues، سطر لكل صرف
--     (الموظف، الصنف، المقاس، التاريخ، مين صرف). الصرف الجديد سطر جديد، والقديم بيفضل في التاريخ.
--     مدة التبديل فاضية لحد ما تتحدد، مثال لـ 3 شهور:
--         update public.consumable_items set replace_after_months = 3 where name = 'زي السلامة';
--     الربط بالمستودع بعدين: عمود في consumable_items بيشاور على الصنف في جدول items.
--     الملف ده مابيلمسش items ولا stock_movements.
--
-- الجديد في v2.0 عن v1.1:
--   * الفورم: الإيميل والمؤهل.
--   * دورين بدل مسؤول واحد:
--     المحاسب: يقبل أو يرفض، ويحدد الراتب والمديونيات وتوقيع مباشرة العمل والملاحظات. القبول بيصدر الرقم الوظيفي.
--     مسؤول التسكين: يوصله الموظف بعد القبول بس، ويعين السكن والسرير والمشرف ويسلم الزي والحذاء.
--   * مسؤول التسكين مايقدرش يشوف الراتب أو المديونيات أو ملاحظات المحاسب أو رقم الإقامة أو الصور.
--
-- لازم بعد الملف ده تحدد دور كل حساب (الحساب القديم مابياخدش دور لوحده):
--     select private.add_staff('الإيميل', 'محاسب');
--     select private.add_staff('الإيميل', 'مسؤول تسكين');
-- نفس الحساب ينفع ياخد الدورين. وإلغاء دور:
--     select private.remove_staff('الإيميل', 'محاسب');
--
-- الرقم الوظيفي زي ما هو: أكبر رقم + 1 وبعده حرف الكفالة. ولو محتاج تحدد آخر رقم:
--     select private.set_last_employee_number(<آخر رقم>);
--
-- * الطلبات والأرقام والمهام القديمة بتفضل زي ما هي. ينفع يتشغل أكتر من مرة، ولو حصل خطأ كل حاجة بترجع.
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

-- 1) الحسابات والأدوار، والترقيم
create schema if not exists private; -- مش ظاهر للـ API
revoke all on schema private from public;

create table if not exists private.staff_roles (
  user_id  uuid not null references auth.users (id) on delete cascade,
  role     text not null check (role in ('accountant', 'housing')),
  added_at timestamptz not null default now(),
  primary key (user_id, role)
);

create table if not exists private.employee_numbering (
  id       int primary key default 1 check (id = 1),
  separate boolean not null default false, -- true = كل حرف ليه تسلسل
  last_a   bigint,
  last_o   bigint
);
insert into private.employee_numbering default values on conflict do nothing;

create or replace function private.has_role(p_role text) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from private.staff_roles s where s.user_id = (select auth.uid()) and s.role = p_role);
$$;

create or replace function private.require_role(p_role text) returns void
language plpgsql stable set search_path = '' as $$
begin
  if not private.has_role(p_role) then
    raise exception 'الحساب ده مالوش صلاحية %.', case p_role when 'accountant' then 'محاسب' else 'مسؤول تسكين' end
      using errcode = '42501';
  end if;
end $$;

-- 2) أعمدة الطلبات
alter table public.worker_requests
  add column if not exists status           text not null default 'new',
  add column if not exists sponsorship      text,
  add column if not exists reject_reason    text,
  add column if not exists decided_at       timestamptz,
  add column if not exists decided_by       uuid,
  add column if not exists salary           numeric,
  add column if not exists has_debt         boolean,
  add column if not exists debt_amount      numeric,
  add column if not exists debt_reason      text,
  add column if not exists start_signed     boolean,
  add column if not exists accountant_notes text,
  add column if not exists qualification_photo text,
  add column if not exists license_photo text;
alter table public.worker_requests drop constraint if exists worker_requests_status;
alter table public.worker_requests add constraint worker_requests_status
  check (status in ('new', 'accepted', 'rejected') and sponsorship in ('A', 'O'));

-- الإيميل اختياري. اختيارات المؤهل بتتراجع وقت الإرسال (في سياسة الإرسال تحت)، علشان الطلبات القديمة
-- اللي فيها مؤهل بصيغة تانية تفضل سليمة وتتقبل عادي
alter table public.worker_requests drop constraint if exists worker_requests_v2_fields;
alter table public.worker_requests add constraint worker_requests_v2_fields check (
  (email is null or (char_length(email) <= 150 and email ~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'))
  and qualification_photo ~ '^[0-9a-f-]{36}[.]jpg$'
  and license_photo ~ '^[0-9a-f-]{36}[.]jpg$') not valid;
grant insert (email, qualification, qualification_photo, license_photo) on public.worker_requests to anon;


-- الفورم بيبعت مؤهل من القائمة، وصورته إجبارية إلا مع "لا يوجد".
-- صورة الرخصة ماتتبعتش غير مع "معاه رخصة".
-- المؤهل الفاضي، والرخصة من غير صورة، مسموحين علشان الفورم المنشور قبل كده يفضل شغال لحد النشر
drop policy if exists worker_requests_submit_only on public.worker_requests;
create policy worker_requests_submit_only on public.worker_requests
  for insert to anon
  with check (
    employee_code is null and accepted_at is null
    and case
      when qualification is null or qualification = 'لا يوجد' then qualification_photo is null
      else qualification in ('Matric', 'FA', 'FSC', 'I Com', 'B Com', 'DAE', 'BS', 'SSC', 'HSC', 'Diploma')
           and qualification_photo is not null and qualification_photo not in (iqama_photo, passport_photo)
    end
    and (license_photo is null
         or (has_license is not distinct from 'نعم' and license_photo not in (iqama_photo, passport_photo)
             and license_photo is distinct from qualification_photo)));

comment on column public.worker_requests.qualification_photo is 'ملف صورة المؤهل في worker-documents';
comment on column public.worker_requests.license_photo is 'ملف صورة رخصة القيادة في worker-documents';
comment on column public.worker_requests.is_driver        is 'بيعرف يسوق؟ (نعم / لا)';
comment on column public.worker_requests.email            is 'الإيميل (اختياري)';
comment on column public.worker_requests.qualification    is 'المؤهل';
comment on column public.worker_requests.status           is 'الحالة: new جديد، accepted مقبول، rejected مرفوض';
comment on column public.worker_requests.sponsorship      is 'A على الكفالة، O كفالة خارجية';
comment on column public.worker_requests.reject_reason    is 'سبب الرفض';
comment on column public.worker_requests.decided_at       is 'وقت القبول أو الرفض';
comment on column public.worker_requests.decided_by       is 'الحساب اللي قبل أو رفض';
comment on column public.worker_requests.salary           is 'الراتب اللي حدده المحاسب';
comment on column public.worker_requests.has_debt         is 'هل عليه مديونيات؟';
comment on column public.worker_requests.debt_amount      is 'مبلغ المديونية';
comment on column public.worker_requests.debt_reason      is 'سبب المديونية';
comment on column public.worker_requests.start_signed     is 'هل وقع مباشرة العمل؟';
comment on column public.worker_requests.accountant_notes is 'ملاحظات المحاسب';

-- 3) جدول العمال والسكن والمهام
alter table public.workers
  add column if not exists name_en        text,
  add column if not exists passport_end   date,
  add column if not exists arrival_date   date,
  add column if not exists iqama_photo    text,
  add column if not exists passport_photo text,
  add column if not exists debt_amount    numeric,
  add column if not exists debt_reason    text,
  add column if not exists qualification_photo text,
  add column if not exists license_photo text;
comment on column public.workers.license_photo is 'ملف صورة رخصة القيادة في worker-documents';
comment on column public.workers.qualification_photo is 'ملف صورة المؤهل في worker-documents';
comment on column public.workers.name_en        is 'الاسم بالإنجليزي';
comment on column public.workers.passport_end   is 'نهاية الجواز';
comment on column public.workers.arrival_date   is 'موعد الوصول';
comment on column public.workers.iqama_photo    is 'ملف صورة الإقامة في worker-documents';
comment on column public.workers.passport_photo is 'ملف صورة الجواز في worker-documents';
comment on column public.workers.debt_amount    is 'مبلغ المديونية';
comment on column public.workers.debt_reason    is 'سبب المديونية';

create table if not exists public.housings (
  id         bigint generated always as identity primary key,
  name       text not null check (char_length(btrim(name)) between 1 and 100),
  created_at timestamptz not null default now()
);
create unique index if not exists housings_name_key on public.housings (lower(btrim(name)));
comment on table public.housings is 'خيارات السكن';

create table if not exists public.worker_onboarding (
  request_id        uuid primary key references public.worker_requests (id),
  housing_id        bigint references public.housings (id),
  bed_confirmed     boolean not null default false,
  safety_uniform    boolean not null default false,
  safety_shoes      boolean not null default false,
  supervisor_code   text,
  updated_at        timestamptz not null default now(),
  updated_by        uuid
);
-- الترقية من الإصدارات القديمة من غير ما تضيع أي علامة
do $$
begin
  -- v1.0: ملابس السلامة كانت مهمة واحدة
  if exists (select 1 from information_schema.columns where table_schema = 'public'
             and table_name = 'worker_onboarding' and column_name = 'safety_clothes') then
    alter table public.worker_onboarding rename column safety_clothes to safety_uniform;
    alter table public.worker_onboarding add column safety_shoes boolean not null default false;
    update public.worker_onboarding set safety_shoes = safety_uniform;
  end if;
  -- v1.x: توقيع المباشرة كان في المهام، وبقى عند المحاسب
  if exists (select 1 from information_schema.columns where table_schema = 'public'
             and table_name = 'worker_onboarding' and column_name = 'start_signed') then
    update public.worker_requests r set start_signed = o.start_signed
      from public.worker_onboarding o where o.request_id = r.id and r.start_signed is null;
    alter table public.worker_onboarding drop column start_signed;
  end if;
end $$;

comment on table  public.worker_onboarding                 is 'مهام مسؤول التسكين بعد قبول المحاسب';
comment on column public.worker_onboarding.housing_id      is 'السكن';
comment on column public.worker_onboarding.bed_confirmed   is 'تأكيد وجود سرير';
comment on column public.worker_onboarding.safety_uniform  is 'استلام زي السلامة';
comment on column public.worker_onboarding.safety_shoes    is 'استلام حذاء السلامة';
comment on column public.worker_onboarding.supervisor_code is 'كود المشرف';

-- العهدة المستهلكة: الأصناف، وسجل الصرف لكل موظف
create table if not exists public.consumable_items (
  name                 text primary key,
  replace_after_months int check (replace_after_months > 0) -- فاضي = لسه ماتحددش
);
insert into public.consumable_items (name) values ('زي السلامة'), ('حذاء السلامة') on conflict do nothing;

create table if not exists public.worker_issues (
  id           bigint generated always as identity primary key,
  worker_code  text not null references public.workers (code) on update cascade,
  item         text not null references public.consumable_items (name) on update cascade,
  size         text,
  issued_on    date not null default (now() at time zone 'Asia/Riyadh')::date,
  issued_by    uuid,
  request_id   uuid references public.worker_requests (id), -- موجود = أول صرف من شاشة التسكين
  created_at   timestamptz not null default now(),
  cancelled_at timestamptz,
  cancelled_by uuid
);
-- أول صرف لكل صنف مايتسجلش مرتين
create unique index if not exists worker_issues_first_key on public.worker_issues (request_id, item) where cancelled_at is null;
create index if not exists worker_issues_worker_idx on public.worker_issues (worker_code, item, issued_on);

comment on table  public.consumable_items                      is 'أصناف العهدة المستهلكة';
comment on column public.consumable_items.replace_after_months is 'التبديل كل كام شهر (فاضي = لسه ماتحددش)';
comment on table  public.worker_issues              is 'سجل العهدة المستهلكة: سطر لكل صرف';
comment on column public.worker_issues.worker_code  is 'الرقم الوظيفي';
comment on column public.worker_issues.item         is 'الصنف';
comment on column public.worker_issues.size         is 'المقاس';
comment on column public.worker_issues.issued_on    is 'تاريخ الصرف';
comment on column public.worker_issues.issued_by    is 'الحساب اللي صرف';
comment on column public.worker_issues.request_id   is 'طلب التوظيف (لأول صرف)';
comment on column public.worker_issues.cancelled_at is 'وقت الإلغاء، لو العلامة اتشالت (السطر مابيتمسحش)';
comment on column public.worker_issues.cancelled_by is 'الحساب اللي ألغى';

-- اللي اتعلم عليه "استلم" قبل السجل ده بيتسجل مرة واحدة، بتاريخ آخر حفظ لمهامه
insert into public.worker_issues (worker_code, item, size, issued_on, issued_by, request_id)
select w.code, x.item, x.size, (o.updated_at at time zone 'Asia/Riyadh')::date, o.updated_by, r.id
  from public.worker_onboarding o
  join public.worker_requests r on r.id = o.request_id
  join public.workers w on w.code = r.employee_code
  cross join lateral (values ('زي السلامة', r.uniform_size, o.safety_uniform),
                             ('حذاء السلامة', r.shoe_size, o.safety_shoes)) as x (item, size, received)
 where x.received
   and not exists (select 1 from public.worker_issues i where i.request_id = r.id and i.item = x.item);

-- 4) القراءة: المحاسب يقرأ الطلبات والصور. مسؤول التسكين يقرأ من housing_queue بس (خانات محددة)
alter table public.housings          enable row level security;
alter table public.worker_onboarding enable row level security;
alter table public.consumable_items  enable row level security;
alter table public.worker_issues     enable row level security;
revoke all on public.housings, public.worker_onboarding, public.consumable_items, public.worker_issues from public, anon, authenticated;
grant select on public.worker_requests, public.housings to authenticated;

drop policy if exists worker_requests_officer_read   on public.worker_requests;
drop policy if exists worker_onboarding_officer_read on public.worker_onboarding;
drop policy if exists housings_officer_read          on public.housings;
drop policy if exists worker_documents_officer_read  on storage.objects;

drop policy if exists worker_requests_accountant_read on public.worker_requests;
create policy worker_requests_accountant_read on public.worker_requests
  for select to authenticated using ((select private.has_role('accountant')));
drop policy if exists housings_housing_read on public.housings;
create policy housings_housing_read on public.housings
  for select to authenticated using ((select private.has_role('housing')));
drop policy if exists worker_documents_accountant_read on storage.objects;
create policy worker_documents_accountant_read on storage.objects
  for select to authenticated
  using (bucket_id = 'worker-documents' and (select private.has_role('accountant')));

-- 5) إلغاء أوامر الإصدارات القديمة (جدول recruitment_officers القديم بيفضل، بس مابيفتحش حاجة)
drop function if exists public.approve_worker_request(uuid, text);
drop function if exists public.save_worker_onboarding(uuid, boolean, bigint, boolean, boolean, text);
drop function if exists public.save_worker_onboarding(uuid, boolean, bigint, boolean, boolean, boolean, text);
drop function if exists private.add_recruitment_officer(text);
drop function if exists private.remove_recruitment_officer(text);
drop function if exists private.require_officer();
drop function if exists private.is_recruitment_officer();

-- 6) عمليات المحاسب
-- بيانات المحاسب: بتتسجل مع القبول، وتتعدل بعده. جدول العمال بيتحدث معاها،
-- إلا لو الخانة اتعدلت هناك بإيد حد (زيادة راتب مثلاً) فبتفضل زي ما هي.
create or replace function private.set_accountant_details(
  p_id uuid, p_salary numeric, p_has_debt boolean, p_debt_amount numeric, p_debt_reason text,
  p_start_signed boolean, p_notes text) returns void
language plpgsql set search_path = '' as $$
declare
  o        public.worker_requests;
  v_amount numeric := case when p_has_debt then p_debt_amount end;
  v_reason text    := case when p_has_debt then left(nullif(btrim(p_debt_reason), ''), 500) end;
  v_notes  text    := left(nullif(btrim(p_notes), ''), 1000);
begin
  if p_salary is null or p_salary <= 0 or p_salary > 100000 then
    raise exception 'راجع الراتب.';
  end if;
  if p_has_debt is null then
    raise exception 'حدد هل عليه مديونيات.';
  end if;
  if p_has_debt and (p_debt_amount is null or p_debt_amount <= 0 or p_debt_amount > 10000000) then
    raise exception 'اكتب مبلغ المديونية.';
  end if;
  if p_start_signed is null then
    raise exception 'حدد هل العامل وقع مباشرة العمل.';
  end if;

  select * into o from public.worker_requests where id = p_id for update;
  update public.worker_requests
     set salary = p_salary, has_debt = p_has_debt, debt_amount = v_amount, debt_reason = v_reason,
         start_signed = p_start_signed, accountant_notes = v_notes
   where id = p_id;
  update public.workers w
     set salary      = case when w.salary      is not distinct from o.salary           then p_salary else w.salary end,
         debt_amount = case when w.debt_amount is not distinct from o.debt_amount      then v_amount else w.debt_amount end,
         debt_reason = case when w.debt_reason is not distinct from o.debt_reason      then v_reason else w.debt_reason end,
         notes       = case when w.notes       is not distinct from o.accountant_notes then v_notes  else w.notes end
   where w.code = o.employee_code;
end $$;

-- القبول: بياخد الرقم التالي، ويضيف العامل، ويبعته لمسؤول التسكين
create or replace function public.approve_worker_request(
  p_id uuid, p_sponsorship text, p_salary numeric, p_has_debt boolean, p_debt_amount numeric,
  p_debt_reason text, p_start_signed boolean, p_notes text) returns text
language plpgsql security definer set search_path = '' as $$
declare
  r      public.worker_requests;
  n      private.employee_numbering;
  last_n bigint;
  v_code text;
begin
  perform private.require_role('accountant');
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
                              nationality, phone, email, qualification, qualification_photo, is_driver, has_license, shoe_size, uniform_size,
                              sponsorship_type, iqama_photo, passport_photo, license_photo)
  values (v_code, r.name, r.name_en, r.iqama_no, r.iqama_end, r.iqama_profession, r.passport_end, r.arrival_date,
          r.nationality, r.phone, r.email, r.qualification, r.qualification_photo, r.is_driver, r.has_license, r.shoe_size, r.uniform_size,
          case p_sponsorship when 'A' then 'على الكفالة' else 'كفالة خارجية' end, r.iqama_photo, r.passport_photo, r.license_photo);
  update public.worker_requests
     set status = 'accepted', sponsorship = p_sponsorship, employee_code = v_code,
         accepted_at = now(), decided_at = now(), decided_by = auth.uid()
   where id = p_id;
  perform private.set_accountant_details(p_id, p_salary, p_has_debt, p_debt_amount, p_debt_reason, p_start_signed, p_notes);
  insert into public.worker_onboarding (request_id) values (p_id);
  return v_code;
end $$;

-- تعديل بيانات المحاسب بعد القبول (مثلاً العامل وقع المباشرة بعدها)
create or replace function public.save_accountant_details(
  p_id uuid, p_salary numeric, p_has_debt boolean, p_debt_amount numeric, p_debt_reason text,
  p_start_signed boolean, p_notes text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_role('accountant');
  if not exists (select 1 from public.worker_requests r where r.id = p_id and r.status = 'accepted') then
    raise exception 'الطلب ده مش مقبول. حدّث الصفحة.';
  end if;
  perform private.set_accountant_details(p_id, p_salary, p_has_debt, p_debt_amount, p_debt_reason, p_start_signed, p_notes);
end $$;

create or replace function public.reject_worker_request(p_id uuid, p_reason text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_role('accountant');
  update public.worker_requests
     set status = 'rejected', reject_reason = left(nullif(btrim(p_reason), ''), 500),
         decided_at = now(), decided_by = auth.uid()
   where id = p_id and status = 'new';
  if not found then
    raise exception 'الطلب ده اتراجع قبل كده. حدّث الصفحة.';
  end if;
end $$;

-- 7) عمليات مسؤول التسكين
-- المقبولين بس، والخانات اللي محتاجها بس
drop function if exists public.housing_queue();
create function public.housing_queue() returns table (
  id uuid, employee_code text, name text, name_en text, nationality text, phone text, arrival_date date,
  accepted_at timestamptz, uniform_size text, shoe_size text,
  housing_id bigint, bed_confirmed boolean, safety_uniform boolean, safety_shoes boolean, supervisor_code text,
  uniform_issued_on date, shoes_issued_on date)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_role('housing');
  return query
    select r.id, r.employee_code, r.name, r.name_en, r.nationality, r.phone, r.arrival_date,
           r.accepted_at, r.uniform_size, r.shoe_size,
           o.housing_id, o.bed_confirmed, o.safety_uniform, o.safety_shoes, o.supervisor_code,
           (select i.issued_on from public.worker_issues i
             where i.request_id = r.id and i.item = 'زي السلامة' and i.cancelled_at is null),
           (select i.issued_on from public.worker_issues i
             where i.request_id = r.id and i.item = 'حذاء السلامة' and i.cancelled_at is null)
      from public.worker_requests r join public.worker_onboarding o on o.request_id = r.id
     where r.status = 'accepted'
     order by r.accepted_at;
end $$;

-- تسجيل أول صرف عهدة أو إلغاؤه. الحفظ مرتين مابيكررش، وشيل العلامة بيلغي السطر من غير ما يمسحه
create or replace function private.set_first_issue(p_id uuid, p_item text, p_received boolean) returns void
language plpgsql set search_path = '' as $$
begin
  if p_received then
    insert into public.worker_issues (worker_code, item, size, issued_by, request_id)
    select r.employee_code, p_item, case p_item when 'زي السلامة' then r.uniform_size else r.shoe_size end, auth.uid(), r.id
      from public.worker_requests r where r.id = p_id
    on conflict (request_id, item) where cancelled_at is null do nothing;
  else
    update public.worker_issues set cancelled_at = now(), cancelled_by = auth.uid()
     where request_id = p_id and item = p_item and cancelled_at is null;
  end if;
end $$;

-- السرير مايتأكدش من غير سكن
create or replace function public.save_housing_tasks(
  p_id uuid, p_housing_id bigint, p_bed_confirmed boolean, p_safety_uniform boolean, p_safety_shoes boolean,
  p_supervisor_code text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_role('housing');
  if p_bed_confirmed and p_housing_id is null then
    raise exception 'اختار السكن قبل تأكيد السرير.';
  end if;
  if p_supervisor_code is not null
     and not exists (select 1 from public.supervisors s where s.code::text = p_supervisor_code) then
    raise exception 'المشرف ده مش موجود.';
  end if;
  update public.worker_onboarding
     set housing_id = p_housing_id, bed_confirmed = coalesce(p_bed_confirmed, false),
         safety_uniform = coalesce(p_safety_uniform, false), safety_shoes = coalesce(p_safety_shoes, false),
         supervisor_code = p_supervisor_code, updated_at = now(), updated_by = auth.uid()
   where request_id = p_id;
  if not found then
    raise exception 'الموظف ده مالوش قائمة مهام.';
  end if;
  perform private.set_first_issue(p_id, 'زي السلامة', coalesce(p_safety_uniform, false));
  perform private.set_first_issue(p_id, 'حذاء السلامة', coalesce(p_safety_shoes, false));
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
  perform private.require_role('housing');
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
  perform private.require_role('housing');
  return query select s.code::text, s.name::text from public.supervisors s order by s.name;
end $$;

-- أدوار الحساب اللي داخل، علشان الصفحة تعرض الشاشة المناسبة
create or replace function public.my_roles() returns text[]
language sql stable security definer set search_path = '' as $$
  select coalesce(array_agg(s.role order by s.role), '{}') from private.staff_roles s where s.user_id = (select auth.uid());
$$;

-- 8) أوامر الإعداد (من SQL Editor بس)
create or replace function private.role_key(p_role text) returns text
language plpgsql immutable set search_path = '' as $$
begin
  return case btrim(p_role) when 'محاسب' then 'accountant' when 'مسؤول تسكين' then 'housing' end;
end $$;

create or replace function private.add_staff(p_email text, p_role text) returns text
language plpgsql set search_path = '' as $$
declare
  v_id uuid;
begin
  if private.role_key(p_role) is null then
    raise exception 'الدور لازم يكون: محاسب، أو: مسؤول تسكين.';
  end if;
  select u.id into v_id from auth.users u where lower(u.email) = lower(btrim(p_email));
  if v_id is null then
    raise exception 'مفيش حساب بالإيميل ده. اعمله الأول من Authentication ثم Users.';
  end if;
  insert into private.staff_roles (user_id, role) values (v_id, private.role_key(p_role)) on conflict do nothing;
  return 'تمام، الحساب بقى ' || btrim(p_role);
end $$;

create or replace function private.remove_staff(p_email text, p_role text) returns text
language plpgsql set search_path = '' as $$
begin
  delete from private.staff_roles s using auth.users u
   where u.id = s.user_id and lower(u.email) = lower(btrim(p_email)) and s.role = private.role_key(p_role);
  return case when found then 'تمام، الدور اتلغى' else 'الحساب ده مالوش الدور ده' end;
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

-- 9) مين يقدر ينادي إيه (كل أمر بيتأكد من الدور جواه كمان)
revoke all on all tables    in schema private from public, anon, authenticated;
revoke all on all functions in schema private from public, anon, authenticated;
grant usage on schema private to authenticated;
grant execute on function private.has_role(text) to authenticated;
do $$
declare
  f regprocedure;
begin
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in
    ('approve_worker_request', 'save_accountant_details', 'reject_worker_request', 'housing_queue',
     'save_housing_tasks', 'add_housing', 'list_supervisors', 'my_roles')
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

commit;

notify pgrst, 'reload schema';

-- 10) تقرير المراجعة (قراءة فقط)
select * from (
  select 1 as "م", 'اللينك العام مايقدرش يستخدم أوامر الموظفين' as "البند",
         case when count(*) = 8 and not bool_or(has_function_privilege('anon', p.oid, 'execute')) then 'تمام' else 'راجع' end as "الحالة"
  from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in
    ('approve_worker_request', 'save_accountant_details', 'reject_worker_request', 'housing_queue',
     'save_housing_tasks', 'add_housing', 'list_supervisors', 'my_roles')
  union all
  select 2, 'اللينك العام يبعت بس، ومايقراش ولا يكتب في خانات المحاسب',
         case when has_any_column_privilege('anon', 'public.worker_requests', 'select')
                or has_any_column_privilege('anon', 'public.worker_onboarding', 'select')
                or has_any_column_privilege('anon', 'public.housings', 'select')
                or has_any_column_privilege('anon', 'public.worker_issues', 'select')
                or has_column_privilege('anon', 'public.worker_requests', 'salary', 'insert')
                or not has_column_privilege('anon', 'public.worker_requests', 'qualification_photo', 'insert')
                or not has_column_privilege('anon', 'public.worker_requests', 'license_photo', 'insert')
              then 'راجع' else 'تمام' end
  union all
  select 3, 'حماية RLS على الجداول', case when bool_and(relrowsecurity) then 'تمام' else 'راجع' end
  from pg_class where oid in ('public.worker_requests'::regclass, 'public.worker_onboarding'::regclass,
                              'public.worker_issues'::regclass, 'public.consumable_items'::regclass,
                              'public.housings'::regclass, 'public.workers'::regclass, 'storage.objects'::regclass)
  union all
  select 4, 'عدد المحاسبين', count(*)::text from private.staff_roles where role = 'accountant'
  union all
  select 5, 'عدد مسؤولي التسكين', count(*)::text from private.staff_roles where role = 'housing'
  union all
  select 6, 'آخر رقم وظيفي',
         coalesce(greatest((select max(split_part(w.code, '-', 1)::bigint) from public.workers w where w.code ~ '^[0-9]{1,15}-[AO]$'),
                           (select greatest(last_a, last_o) from private.employee_numbering))::text, 'لسه ماتحددش')
) report
order by 1;

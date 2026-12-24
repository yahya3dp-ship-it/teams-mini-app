-- ============================================================
-- فورم الموظفين الجدد  |  worker_requests  |  الإصدار v1.0  |  2026-12-24
-- جدول طلبات بيستقبل اللي الموظف يبعته من صفحة new-employee.html.
-- الطلب بيستنى المراجعة، ومابيدخلش جدول العمال غير لما الإدارة تقبله.
-- لازم supervisors_db_v1.4.sql يكون اتشغل قبله.
--
-- الحماية: اللي معاه اللينك يقدر يبعت بس. مايقدرش يقرأ أو يعدل أو يمسح أي طلب،
-- ومايقدرش يكتب في خانات الإدارة. وتكرار رقم الإقامة مابيظهرلوش، بيظهر للإدارة وقت القبول.
--
-- القبول: من Table Editor، جدول worker_requests، اكتب الرقم الوظيفي في خانة employee_code
-- واحفظ. البيانات بتتنقل لوحدها لجدول workers، وaccepted_at بياخد وقت القبول.
--
-- * مابيمسحش ولا بيغير أي بيانات موجودة، وينفع يتشغل أكتر من مرة.
-- * لو حصل أي خطأ، كل حاجة بترجع كأن الملف ماتشغلش.
-- ============================================================

begin;

do $$
begin
  if not exists (select 1 from information_schema.columns
                 where table_schema = 'public' and table_name = 'workers' and column_name = 'uniform_size') then
    raise exception 'شغل supervisors_db_v1.4.sql الأول. ماحصلش أي تعديل.';
  end if;
end $$;

-- 1) جدول الطلبات
create table if not exists public.worker_requests (
  id               uuid primary key default gen_random_uuid(),
  created_at       timestamptz not null default now(),
  -- خانات الإدارة
  employee_code    text,
  accepted_at      timestamptz,
  -- خانات الموظف
  name             text not null,
  iqama_no         text not null,
  iqama_end        date,
  iqama_profession text,
  nationality      text,
  phone            text not null,
  email            text,
  housing_location text,
  is_driver        text,
  has_license      text,
  qualification    text,
  shoe_size        text,
  uniform_size     text,
  constraint worker_requests_format check (
    char_length(btrim(name)) between 3 and 120
    and iqama_no ~ '^[0-9]{10}$'
    and phone ~ '^[+]?[0-9]{9,15}$'
    and is_driver in ('نعم', 'لا')
    and has_license in ('نعم', 'لا')
    and iqama_end between date '2000-01-01' and date '2100-12-31'),
  constraint worker_requests_length check (
    greatest(char_length(iqama_profession), char_length(nationality), char_length(email),
             char_length(housing_location), char_length(shoe_size), char_length(uniform_size)) <= 150
    and coalesce(char_length(qualification), 0) <= 500)
);

comment on table  public.worker_requests                  is 'طلبات فورم الموظفين الجدد، مستنية مراجعة الإدارة';
comment on column public.worker_requests.employee_code    is 'الرقم الوظيفي (الإدارة بس): كتابته بتقبل الطلب وتنقله لجدول العمال';
comment on column public.worker_requests.accepted_at      is 'وقت القبول (تلقائي)';
comment on column public.worker_requests.created_at       is 'وقت الإرسال (تلقائي)';
comment on column public.worker_requests.name             is 'الاسم';
comment on column public.worker_requests.iqama_no         is 'رقم الإقامة';
comment on column public.worker_requests.iqama_end        is 'نهاية الإقامة';
comment on column public.worker_requests.iqama_profession is 'مهنة الإقامة';
comment on column public.worker_requests.nationality      is 'الجنسية';
comment on column public.worker_requests.phone            is 'رقم الجوال';
comment on column public.worker_requests.email            is 'الإيميل';
comment on column public.worker_requests.housing_location is 'موقع السكن';
comment on column public.worker_requests.is_driver        is 'سواق؟ (نعم / لا)';
comment on column public.worker_requests.has_license      is 'رخصة؟ (نعم / لا)';
comment on column public.worker_requests.qualification    is 'تأهيل';
comment on column public.worker_requests.shoe_size        is 'مقاس الحذاء';
comment on column public.worker_requests.uniform_size     is 'مقاس الزي';

-- 2) الحماية: إرسال بس، وفي خانات الموظف بس
alter table public.worker_requests enable row level security;
revoke all on public.worker_requests from public, anon, authenticated;
grant insert (id, name, iqama_no, iqama_end, iqama_profession, nationality, phone, email,
              housing_location, is_driver, has_license, qualification, shoe_size, uniform_size)
  on public.worker_requests to anon;

drop policy if exists worker_requests_submit_only on public.worker_requests;
create policy worker_requests_submit_only on public.worker_requests
  for insert to anon
  with check (employee_code is null and accepted_at is null);

-- 3) القبول: كتابة الرقم الوظيفي بتنقل الطلب لجدول العمال
create or replace function public.accept_worker_request() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.employee_code := nullif(btrim(new.employee_code), '');
  if old.accepted_at is not null then
    if new.employee_code is distinct from old.employee_code then
      raise exception 'الطلب ده اتقبل قبل كده. عدّل الرقم الوظيفي من جدول workers.';
    end if;
    return new;
  end if;
  if new.employee_code is null then
    return new;
  end if;
  if exists (select 1 from public.workers w where w.code = new.employee_code) then
    raise exception 'الرقم الوظيفي ده مستخدم لعامل تاني. الطلب ماتقبلش.';
  end if;
  if exists (select 1 from public.workers w where w.iqama_no = new.iqama_no) then
    raise exception 'رقم الإقامة ده موجود في جدول العمال. الطلب ماتقبلش.';
  end if;

  insert into public.workers (code, name, iqama_no, iqama_end, iqama_profession, nationality, phone, email,
                              housing_location, is_driver, has_license, qualification, shoe_size, uniform_size)
  values (new.employee_code, new.name, new.iqama_no, new.iqama_end, new.iqama_profession, new.nationality,
          new.phone, new.email, new.housing_location, new.is_driver, new.has_license, new.qualification,
          new.shoe_size, new.uniform_size);
  new.accepted_at := now();
  return new;
end $$;
revoke all on function public.accept_worker_request() from public, anon, authenticated;

drop trigger if exists accept_worker_request on public.worker_requests;
create trigger accept_worker_request before update of employee_code on public.worker_requests
  for each row execute function public.accept_worker_request();

commit;

-- تعريف الجدول الجديد للـ API
notify pgrst, 'reload schema';

-- 4) تقرير المراجعة (قراءة فقط)
select * from (
  select 1 as "م", 'الحماية RLS على الطلبات والعمال' as "البند",
         case when bool_and(relrowsecurity) then 'تمام' else 'راجع' end as "الحالة"
  from pg_class where oid in ('public.worker_requests'::regclass, 'public.workers'::regclass)
  union all
  select 2, 'اللينك يقدر يبعت طلب',
         case when has_column_privilege('anon', 'public.worker_requests', 'name', 'insert') then 'تمام' else 'راجع' end
  union all
  select 3, 'اللينك مايقدرش يقرأ أو يعدل أو يمسح',
         case when has_any_column_privilege('anon', 'public.worker_requests', 'select')
                or has_any_column_privilege('anon', 'public.worker_requests', 'update')
                or has_table_privilege('anon', 'public.worker_requests', 'delete, truncate')
              then 'راجع' else 'تمام' end
  union all
  select 4, 'اللينك مايقدرش يكتب في خانات الإدارة',
         case when has_column_privilege('anon', 'public.worker_requests', 'employee_code', 'insert')
                or has_column_privilege('anon', 'public.worker_requests', 'accepted_at', 'insert')
              then 'راجع' else 'تمام' end
  union all
  select 5, 'جدول العمال مقفول (من غير policies)',
         case when count(*) = 0 then 'تمام' else 'راجع' end
  from pg_policies where schemaname = 'public' and tablename = 'workers'
) report
order by 1;

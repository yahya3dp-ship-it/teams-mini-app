-- ============================================================
-- فورم الموظفين الجدد  |  worker_requests  |  الإصدار v1.1  |  2026-12-24
-- جدول طلبات بيستقبل بيانات الموظف وصورة الإقامة وصورة الجواز من صفحة new-employee.html.
-- الطلب بيستنى مسؤول التوظيف، ومابيدخلش جدول العمال من هنا.
-- شغله لوحده، سواء v1.0 اتشغل قبل كده أو لأ.
--
-- الجديد عن v1.0: الاسم بالإنجليزي، صورتين الإقامة والجواز، نهاية الجواز، موعد الوصول.
-- الإيميل والسكن والتأهيل خرجوا من الفورم (العمود موجود، بس الصفحة مابتكتبش فيه).
-- القبول بكتابة الرقم الوظيفي بالإيد اتلغى، وهيحل محله شاشة مسؤول التوظيف.
--
-- الحماية: اللي معاه اللينك يقدر يبعت بس. مايقدرش يقرأ أو يعدل أو يمسح أي طلب أو صورة.
-- الصور في مكان مقفول (private): صور JPEG بس، وأقصى حجم للصورة 3 ميجا.
--
-- * مابيمسحش أي بيانات، وينفع يتشغل أكتر من مرة.
-- * لو حصل أي خطأ، كل حاجة بترجع كأن الملف ماتشغلش.
-- ============================================================

begin;

-- 1) جدول الطلبات
create table if not exists public.worker_requests (
  id               uuid primary key default gen_random_uuid(),
  created_at       timestamptz not null default now(),
  employee_code    text,
  accepted_at      timestamptz,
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
  uniform_size     text
);
alter table public.worker_requests
  add column if not exists name_en        text,
  add column if not exists iqama_photo    text,
  add column if not exists passport_end   date,
  add column if not exists passport_photo text,
  add column if not exists arrival_date   date;

comment on table  public.worker_requests                  is 'طلبات فورم الموظفين الجدد، مستنية مسؤول التوظيف';
comment on column public.worker_requests.created_at       is 'وقت الإرسال (تلقائي)';
comment on column public.worker_requests.employee_code    is 'الرقم الوظيفي (بعد القبول)';
comment on column public.worker_requests.accepted_at      is 'وقت القبول';
comment on column public.worker_requests.name             is 'الاسم بالعربي كما في الإقامة';
comment on column public.worker_requests.name_en          is 'الاسم بالإنجليزي كما في الإقامة';
comment on column public.worker_requests.iqama_no         is 'رقم الإقامة';
comment on column public.worker_requests.iqama_end        is 'نهاية الإقامة';
comment on column public.worker_requests.iqama_profession is 'مهنة الإقامة';
comment on column public.worker_requests.iqama_photo      is 'ملف صورة الإقامة في worker-documents';
comment on column public.worker_requests.passport_end     is 'نهاية الجواز';
comment on column public.worker_requests.passport_photo   is 'ملف صورة الجواز في worker-documents';
comment on column public.worker_requests.arrival_date     is 'موعد الوصول';
comment on column public.worker_requests.nationality      is 'الجنسية';
comment on column public.worker_requests.phone            is 'رقم الجوال';
comment on column public.worker_requests.is_driver        is 'سواق؟ (نعم / لا)';
comment on column public.worker_requests.has_license      is 'رخصة؟ (نعم / لا)';
comment on column public.worker_requests.shoe_size        is 'مقاس الحذاء';
comment on column public.worker_requests.uniform_size     is 'مقاس زي السلامة';
comment on column public.worker_requests.email            is 'الإيميل (مش في الفورم حالياً)';
comment on column public.worker_requests.housing_location is 'موقع السكن (مش في الفورم حالياً)';
comment on column public.worker_requests.qualification    is 'تأهيل (مش في الفورم حالياً)';

-- القواعد بتتطبق على كل طلب جديد (not valid: من غير ما ترفض طلبات تجربة v1.0 القديمة)
alter table public.worker_requests drop constraint if exists worker_requests_format;
alter table public.worker_requests drop constraint if exists worker_requests_length;
alter table public.worker_requests add constraint worker_requests_format check (
  char_length(btrim(name)) between 3 and 120
  and name_en is not null and name_en ~ '^[A-Za-z][A-Za-z .''-]{2,119}$'
  and iqama_no ~ '^[0-9]{10}$'
  and phone ~ '^[+]?[0-9]{9,15}$'
  and is_driver in ('نعم', 'لا')
  and has_license in ('نعم', 'لا')
  and least(iqama_end, passport_end, arrival_date) >= date '2000-01-01'
  and greatest(iqama_end, passport_end, arrival_date) <= date '2100-12-31'
  and iqama_photo is not null and iqama_photo ~ '^[0-9a-f-]{36}[.]jpg$'
  and passport_photo is not null and passport_photo ~ '^[0-9a-f-]{36}[.]jpg$'
  and iqama_photo <> passport_photo) not valid;
alter table public.worker_requests add constraint worker_requests_length check (
  coalesce(greatest(char_length(iqama_profession), char_length(nationality),
                    char_length(shoe_size), char_length(uniform_size)), 0) <= 150) not valid;

-- 2) إلغاء طريقة القبول القديمة (v1.0)
drop trigger if exists accept_worker_request on public.worker_requests;
drop function if exists public.accept_worker_request();

-- 3) حماية الجدول: إرسال بس، وفي خانات الفورم بس
alter table public.worker_requests enable row level security;
revoke all on public.worker_requests from public, anon, authenticated;
grant insert (id, name, name_en, iqama_no, iqama_end, iqama_profession, iqama_photo, passport_end, passport_photo,
              arrival_date, nationality, phone, is_driver, has_license, shoe_size, uniform_size)
  on public.worker_requests to anon;

drop policy if exists worker_requests_submit_only on public.worker_requests;
create policy worker_requests_submit_only on public.worker_requests
  for insert to anon
  with check (employee_code is null and accepted_at is null);

-- 4) مكان الصور: مقفول، JPEG بس، أقصى حجم 3 ميجا
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('worker-documents', 'worker-documents', false, 3145728, array['image/jpeg'])
on conflict (id) do update
  set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

-- رفع صورة جديدة بس. مفيش صلاحية قراءة أو عرض قائمة أو استبدال أو مسح
drop policy if exists worker_documents_upload_only on storage.objects;
create policy worker_documents_upload_only on storage.objects
  for insert to anon
  with check (bucket_id = 'worker-documents' and name ~ '^[0-9a-f-]{36}[.]jpg$');

commit;

-- تعريف الجدول الجديد للـ API
notify pgrst, 'reload schema';

-- 5) تقرير المراجعة (قراءة فقط)
select * from (
  select 1 as "م", 'اللينك يقدر يبعت طلب' as "البند",
         case when has_column_privilege('anon', 'public.worker_requests', 'name_en', 'insert') then 'تمام' else 'راجع' end as "الحالة"
  union all
  select 2, 'اللينك مايقدرش يقرأ أو يعدل أو يمسح الطلبات',
         case when has_any_column_privilege('anon', 'public.worker_requests', 'select')
                or has_any_column_privilege('anon', 'public.worker_requests', 'update')
                or has_table_privilege('anon', 'public.worker_requests', 'delete, truncate')
                or not (select relrowsecurity from pg_class where oid = 'public.worker_requests'::regclass)
              then 'راجع' else 'تمام' end
  union all
  select 3, 'اللينك مايقدرش يكتب في خانات الإدارة',
         case when has_column_privilege('anon', 'public.worker_requests', 'employee_code', 'insert')
                or has_column_privilege('anon', 'public.worker_requests', 'accepted_at', 'insert')
              then 'راجع' else 'تمام' end
  union all
  select 4, 'مكان الصور مقفول',
         case when exists (select 1 from storage.buckets where id = 'worker-documents' and not public
                           and file_size_limit = 3145728) then 'تمام' else 'راجع' end
  union all
  -- أي صلاحية تانية على ملفات التخزين غير الرفع لازم تتراجع
  select 5, 'مفيش صلاحية تانية على الصور غير الرفع',
         case when count(*) = 0 and (select relrowsecurity from pg_class where oid = 'storage.objects'::regclass)
              then 'تمام' else 'راجع: ' || coalesce(string_agg(policyname, ', '), 'RLS مقفولة') end
  from pg_policies where schemaname = 'storage' and tablename = 'objects'
    and policyname <> 'worker_documents_upload_only'
) report
order by 1;

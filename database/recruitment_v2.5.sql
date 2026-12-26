-- ============================================================
-- التوظيف: المحاسب ثم مسؤول التسكين  |  recruitment  |  الإصدار v2.5  |  2026-12-26
-- يحل محل v2.4 وما قبله، ويعمل سواء شُغّل إصدار سابق أم لا (بعد worker_requests_v1.1.sql). الأدوار المحددة سابقًا تبقى كما هي.
-- لا تُشغّل worker_requests_v1.1.sql بعد هذا الملف. وإن حدث ذلك فأعد تشغيل هذا الملف بعده.
--
-- الجديد في v2.5 عن v2.4:
--   * المدير ينفّذ كل عمليات المحاسب ومسؤول التسكين، ويعدّل بيانات الطلب، ويحذف الطلبات نهائيًا مع صورها.
--
-- الجديد في v2.4 عن v2.3:
--   * سؤالان للعامل: هل عمل في أعمال الكهرباء سابقًا؟ وهل يتقن حرفة أخرى؟ يراهما المحاسب والمدير، ويُنقلان إلى جدول العمال عند القبول.
--   * دور المدير: يطّلع على كل البيانات (الطلبات بكل حالاتها، والراتب والمديونيات والملاحظات والصور والسكن والعهدة).
--
-- الجديد في v2.3 عن v2.2:
--   * كل الرسائل والأوصاف بالعربية الفصيحة. لا تغيير في القيم المسجلة ولا في الصلاحيات.
--
-- الجديد في v2.2 عن v2.1:
--   * صورة رخصة القيادة: يراها المحاسب فقط، وتُنقل إلى جدول العمال عند القبول. وهي إلزامية في النموذج لمن لديه رخصة.
--   * مؤهلات جديدة: SSC, HSC, Diploma.
--   * يُشغّل هذا الملف قبل نشر النموذج v1.9. والنموذج المنشور حاليًا (v1.6) يظل يعمل بعده.
--
-- الجديد في v2.1 عن v2.0:
--   * المؤهل: Matric, FA, FSC, I Com, B Com, DAE, BS أو لا يوجد، ومعه صورة المؤهل (للمحاسب فقط).
--   * يُسجَّل الزي والحذاء عهدة مستهلكة على الموظف في جدول worker_issues، بسطر لكل عملية صرف
--     (الموظف، الصنف، المقاس، التاريخ، من صرف). كل صرف جديد سطر جديد، ويبقى القديم في السجل.
--     مدة الاستبدال فارغة إلى أن تُحدَّد، مثال لثلاثة أشهر:
--         update public.consumable_items set replace_after_months = 3 where name = 'زي السلامة';
--     الربط بالمستودع لاحقًا: عمود في consumable_items يشير إلى الصنف في جدول items.
--     هذا الملف لا يعدّل items ولا stock_movements.
--
-- الجديد في v2.0 عن v1.1:
--   * النموذج: البريد الإلكتروني والمؤهل.
--   * دوران بدلًا من مسؤول واحد:
--     المحاسب: يقبل أو يرفض، ويحدد الراتب والمديونيات وتوقيع مباشرة العمل والملاحظات. ويصدر الرقم الوظيفي عند القبول.
--     مسؤول التسكين: يصله الموظف بعد القبول فقط، فيعيّن السكن والسرير والمشرف ويسلّم الزي والحذاء.
--   * لا يستطيع مسؤول التسكين رؤية الراتب أو المديونيات أو ملاحظات المحاسب أو رقم الإقامة أو الصور.
--
-- يجب تحديد دور كل حساب جديد بعد هذا الملف (لا يحصل الحساب على دور تلقائيًا):
--     select private.add_staff('البريد الإلكتروني', 'محاسب');
--     select private.add_staff('البريد الإلكتروني', 'مسؤول تسكين');
--     select private.add_staff('البريد الإلكتروني', 'مدير');
-- يمكن للحساب نفسه أن يأخذ أكثر من دور. ولإلغاء دور:
--     select private.remove_staff('البريد الإلكتروني', 'محاسب');
--
-- الرقم الوظيفي كما هو: أكبر رقم + 1 وبعده حرف الكفالة. ولتحديد آخر رقم:
--     select private.set_last_employee_number(<آخر رقم>);
--
-- * تبقى الطلبات والأرقام والمهام القديمة كما هي. يمكن تشغيل الملف أكثر من مرة، وإن حدث خطأ أُلغيت كل التعديلات.
-- ============================================================

begin;

do $$
begin
  if not exists (select 1 from information_schema.columns
                 where table_schema = 'public' and table_name = 'worker_requests' and column_name = 'passport_photo') then
    raise exception 'شغّل worker_requests_v1.1.sql أولًا. لم يُجرَ أي تعديل.';
  end if;
  if (select count(*) from information_schema.columns
      where table_schema = 'public' and table_name = 'supervisors' and column_name in ('code', 'name')) <> 2 then
    raise exception 'جدول supervisors لا يحتوي على العمودين code و name. لم يُجرَ أي تعديل.';
  end if;
end $$;

-- 1) الحسابات والأدوار، والترقيم
create schema if not exists private; -- غير ظاهر لواجهة API
revoke all on schema private from public;

create table if not exists private.staff_roles (
  user_id  uuid not null references auth.users (id) on delete cascade,
  role     text not null,
  added_at timestamptz not null default now(),
  primary key (user_id, role)
);
alter table private.staff_roles drop constraint if exists staff_roles_role_check;
alter table private.staff_roles add constraint staff_roles_role_check check (role in ('accountant', 'housing', 'manager'));

create table if not exists private.employee_numbering (
  id       int primary key default 1 check (id = 1),
  separate boolean not null default false, -- true = لكل حرف تسلسل مستقل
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
  if not (private.has_role(p_role) or private.has_role('manager')) then -- المدير فوق الدورين
    raise exception 'لا يملك هذا الحساب صلاحية %.', case p_role when 'accountant' then 'محاسب' when 'manager' then 'مدير' else 'مسؤول تسكين' end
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
  add column if not exists license_photo text,
  add column if not exists electrical_experience text,
  add column if not exists crafts      text[],
  add column if not exists craft_other text;
alter table public.worker_requests drop constraint if exists worker_requests_status;
alter table public.worker_requests add constraint worker_requests_status
  check (status in ('new', 'accepted', 'rejected') and sponsorship in ('A', 'O'));

-- البريد الإلكتروني اختياري. تُراجَع خيارات المؤهل وقت الإرسال (في سياسة الإرسال أدناه)، لتبقى الطلبات القديمة
-- التي تحمل مؤهلًا بصيغة أخرى سليمة ويمكن قبولها
alter table public.worker_requests drop constraint if exists worker_requests_v2_fields;
alter table public.worker_requests add constraint worker_requests_v2_fields check (
  (email is null or (char_length(email) <= 150 and email ~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'))
  and qualification_photo ~ '^[0-9a-f-]{36}[.]jpg$'
  and license_photo ~ '^[0-9a-f-]{36}[.]jpg$') not valid;
grant insert (email, qualification, qualification_photo, license_photo, electrical_experience, crafts, craft_other) on public.worker_requests to anon;


-- يرسل النموذج مؤهلًا من القائمة، وصورته إلزامية إلا مع "لا يوجد".
-- لا تُرسل صورة الرخصة إلا إذا كانت لدى العامل رخصة.
-- الحِرَف من القائمة، و"لا يوجد" لا يجتمع مع غيره، و"غير ذلك" يلزمه نص.
-- المؤهل الفارغ، والرخصة دون صورة، والسؤالان دون إجابة، مسموح بها ليظل النموذج المنشور سابقًا يعمل إلى حين النشر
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
             and license_photo is distinct from qualification_photo))
    and (electrical_experience is null or electrical_experience in ('نعم', 'لا'))
    and (crafts is null
         or crafts = array['لا يوجد']
         or (cardinality(crafts) between 1 and 8
             and crafts <@ array['حداد لحام', 'حداد مسلح', 'نجار مسلح', 'نجار أبواب', 'بناء', 'مبلط', 'دهان', 'غير ذلك']))
    and case when 'غير ذلك' = any (crafts) then coalesce(char_length(btrim(craft_other)), 0) between 2 and 100
             else craft_other is null end);

comment on column public.worker_requests.qualification_photo is 'ملف صورة المؤهل في worker-documents';
comment on column public.worker_requests.license_photo is 'ملف صورة رخصة القيادة في worker-documents';
comment on column public.worker_requests.electrical_experience is 'هل عمل في أعمال الكهرباء سابقًا؟ (نعم / لا)';
comment on column public.worker_requests.crafts           is 'الحِرَف اليدوية الأخرى التي يتقنها';
comment on column public.worker_requests.craft_other      is 'حرفة أخرى كتبها العامل';
comment on column public.worker_requests.is_driver        is 'هل يعرف القيادة؟ (نعم / لا)';
comment on column public.worker_requests.email            is 'البريد الإلكتروني (اختياري)';
comment on column public.worker_requests.qualification    is 'المؤهل';
comment on column public.worker_requests.status           is 'الحالة: new جديد، accepted مقبول، rejected مرفوض';
comment on column public.worker_requests.sponsorship      is 'A على الكفالة، O كفالة خارجية';
comment on column public.worker_requests.reject_reason    is 'سبب الرفض';
comment on column public.worker_requests.decided_at       is 'وقت القبول أو الرفض';
comment on column public.worker_requests.decided_by       is 'الحساب الذي قبل أو رفض';
comment on column public.worker_requests.salary           is 'الراتب الذي حدده المحاسب';
comment on column public.worker_requests.has_debt         is 'هل عليه مديونيات؟';
comment on column public.worker_requests.debt_amount      is 'مبلغ المديونية';
comment on column public.worker_requests.debt_reason      is 'سبب المديونية';
comment on column public.worker_requests.start_signed     is 'هل وقّع مباشرة العمل؟';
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
  add column if not exists license_photo text,
  add column if not exists electrical_experience text,
  add column if not exists crafts      text[],
  add column if not exists craft_other text;
comment on column public.workers.electrical_experience is 'هل عمل في أعمال الكهرباء سابقًا؟ (نعم / لا)';
comment on column public.workers.crafts      is 'الحِرَف اليدوية الأخرى التي يتقنها';
comment on column public.workers.craft_other is 'حرفة أخرى كتبها العامل';
comment on column public.workers.license_photo is 'ملف صورة رخصة القيادة في worker-documents';
comment on column public.workers.qualification_photo is 'ملف صورة المؤهل في worker-documents';
comment on column public.workers.name_en        is 'الاسم بالإنجليزية';
comment on column public.workers.passport_end   is 'نهاية جواز السفر';
comment on column public.workers.arrival_date   is 'موعد الوصول';
comment on column public.workers.iqama_photo    is 'ملف صورة الإقامة في worker-documents';
comment on column public.workers.passport_photo is 'ملف صورة جواز السفر في worker-documents';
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
-- الترقية من الإصدارات القديمة دون فقدان أي علامة
do $$
begin
  -- v1.0: ملابس السلامة كانت مهمة واحدة
  if exists (select 1 from information_schema.columns where table_schema = 'public'
             and table_name = 'worker_onboarding' and column_name = 'safety_clothes') then
    alter table public.worker_onboarding rename column safety_clothes to safety_uniform;
    alter table public.worker_onboarding add column safety_shoes boolean not null default false;
    update public.worker_onboarding set safety_shoes = safety_uniform;
  end if;
  -- v1.x: كان توقيع المباشرة ضمن المهام، ثم انتقل إلى المحاسب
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
comment on column public.worker_onboarding.supervisor_code is 'رمز المشرف';

-- العهدة المستهلكة: الأصناف، وسجل الصرف لكل موظف
create table if not exists public.consumable_items (
  name                 text primary key,
  replace_after_months int check (replace_after_months > 0) -- فارغ = لم تُحدَّد بعد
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
-- لا يُسجَّل أول صرف لكل صنف مرتين
create unique index if not exists worker_issues_first_key on public.worker_issues (request_id, item) where cancelled_at is null;
create index if not exists worker_issues_worker_idx on public.worker_issues (worker_code, item, issued_on);

comment on table  public.consumable_items                      is 'أصناف العهدة المستهلكة';
comment on column public.consumable_items.replace_after_months is 'مدة الاستبدال بالأشهر (فارغ = لم تُحدَّد بعد)';
comment on table  public.worker_issues              is 'سجل العهدة المستهلكة: سطر لكل صرف';
comment on column public.worker_issues.worker_code  is 'الرقم الوظيفي';
comment on column public.worker_issues.item         is 'الصنف';
comment on column public.worker_issues.size         is 'المقاس';
comment on column public.worker_issues.issued_on    is 'تاريخ الصرف';
comment on column public.worker_issues.issued_by    is 'الحساب الذي صرف';
comment on column public.worker_issues.request_id   is 'طلب التوظيف (لأول صرف)';
comment on column public.worker_issues.cancelled_at is 'وقت الإلغاء إذا أُزيلت العلامة (لا يُحذف السطر)';
comment on column public.worker_issues.cancelled_by is 'الحساب الذي ألغى';

-- ما وُضعت عليه علامة الاستلام قبل هذا السجل يُسجَّل مرة واحدة، بتاريخ آخر حفظ لمهامه
insert into public.worker_issues (worker_code, item, size, issued_on, issued_by, request_id)
select w.code, x.item, x.size, (o.updated_at at time zone 'Asia/Riyadh')::date, o.updated_by, r.id
  from public.worker_onboarding o
  join public.worker_requests r on r.id = o.request_id
  join public.workers w on w.code = r.employee_code
  cross join lateral (values ('زي السلامة', r.uniform_size, o.safety_uniform),
                             ('حذاء السلامة', r.shoe_size, o.safety_shoes)) as x (item, size, received)
 where x.received
   and not exists (select 1 from public.worker_issues i where i.request_id = r.id and i.item = x.item);

-- أوصاف الأعمدة التي كُتبت في الملفات السابقة، بالعربية الفصيحة
comment on table  public.worker_requests                  is 'طلبات نموذج الموظفين الجدد، بانتظار المراجعة';
comment on column public.worker_requests.name             is 'الاسم بالعربية كما في الإقامة';
comment on column public.worker_requests.name_en          is 'الاسم بالإنجليزية كما في الإقامة';
comment on column public.worker_requests.passport_end     is 'نهاية جواز السفر';
comment on column public.worker_requests.passport_photo   is 'ملف صورة جواز السفر في worker-documents';
comment on column public.worker_requests.has_license      is 'هل لديه رخصة قيادة؟ (نعم / لا)';
comment on column public.worker_requests.housing_location is 'موقع السكن (غير موجود في النموذج حاليًا)';
do $$
declare
  c record;
begin
  for c in select * from (values
      ('workers', 'is_driver', 'هل يعرف القيادة؟ (نعم / لا)'),
      ('workers', 'has_license', 'هل لديه رخصة قيادة؟ (نعم / لا)'),
      ('workers', 'email', 'البريد الإلكتروني'),
      ('workers', 'qualification', 'المؤهل'),
      ('workers', 'sceco_card_end', 'نهاية بطاقة سكيكو'),
      ('vehicles', 'code', 'رمز المركبة (تلقائي إذا تُرك دون قيمة)'),
      ('vehicles', 'make', 'الشركة المصنّعة'),
      ('vehicles', 'vehicle_status_2', 'وضع المركبة (الحقل الثاني المكرر في القائمة)')) as t (tbl, col, txt)
    join information_schema.columns i on i.table_schema = 'public' and i.table_name = t.tbl and i.column_name = t.col
  loop
    execute format('comment on column public.%I.%I is %L', c.tbl, c.col, c.txt);
  end loop;
end $$;

-- 4) القراءة: المحاسب والمدير يقرآن الطلبات والصور. مسؤول التسكين يقرأ من housing_queue فقط (حقول محددة)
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
drop policy if exists worker_requests_manager_read on public.worker_requests;
create policy worker_requests_manager_read on public.worker_requests
  for select to authenticated using ((select private.has_role('manager')));
drop policy if exists housings_housing_read on public.housings;
create policy housings_housing_read on public.housings
  for select to authenticated using ((select private.has_role('housing')) or (select private.has_role('manager')));
drop policy if exists worker_documents_accountant_read on storage.objects;
create policy worker_documents_accountant_read on storage.objects
  for select to authenticated
  using (bucket_id = 'worker-documents' and (select private.has_role('accountant')));
drop policy if exists worker_documents_manager_read on storage.objects;
create policy worker_documents_manager_read on storage.objects
  for select to authenticated
  using (bucket_id = 'worker-documents' and (select private.has_role('manager')));

-- 5) إلغاء أوامر الإصدارات القديمة (يبقى جدول recruitment_officers القديم، لكنه لا يمنح أي صلاحية)
drop function if exists public.approve_worker_request(uuid, text);
drop function if exists public.save_worker_onboarding(uuid, boolean, bigint, boolean, boolean, text);
drop function if exists public.save_worker_onboarding(uuid, boolean, bigint, boolean, boolean, boolean, text);
drop function if exists private.add_recruitment_officer(text);
drop function if exists private.remove_recruitment_officer(text);
drop function if exists private.require_officer();
drop function if exists private.is_recruitment_officer();

-- 6) عمليات المحاسب
-- بيانات المحاسب: تُسجَّل عند القبول، ويمكن تعديلها بعده. ويُحدَّث جدول العمال معها،
-- إلا إذا عُدّل الحقل هناك يدويًا (زيادة راتب مثلًا) فيبقى كما هو.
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
    raise exception 'حدّد هل على العامل مديونيات.';
  end if;
  if p_has_debt and (p_debt_amount is null or p_debt_amount <= 0 or p_debt_amount > 10000000) then
    raise exception 'اكتب مبلغ المديونية.';
  end if;
  if p_start_signed is null then
    raise exception 'حدّد هل وقّع العامل مباشرة العمل.';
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

-- القبول: يأخذ الرقم التالي، ويضيف العامل، ويرسله إلى مسؤول التسكين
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
    raise exception 'اختر نوع الكفالة.';
  end if;

  -- يجعل هذا القفل القبول واحدًا تلو الآخر، فلا يمكن أن يحصل اثنان على الرقم نفسه
  select * into n from private.employee_numbering where id = 1 for update;
  select * into r from public.worker_requests where id = p_id for update;
  if not found or r.status <> 'new' then
    raise exception 'سبقت مراجعة هذا الطلب. حدّث الصفحة.';
  end if;
  if exists (select 1 from public.workers w where w.iqama_no = r.iqama_no) then
    raise exception 'رقم الإقامة هذا موجود في جدول العمال. لم يُقبل الطلب.';
  end if;

  select greatest(
           case when n.separate then case p_sponsorship when 'A' then n.last_a else n.last_o end
                else greatest(n.last_a, n.last_o) end,
           (select max(split_part(w.code, '-', 1)::bigint) from public.workers w
            where w.code ~ '^[0-9]{1,15}-[AO]$' and (not n.separate or right(w.code, 1) = p_sponsorship)))
    into last_n;
  if last_n is null then
    raise exception 'يجب تحديد آخر رقم وظيفي قبل أول قبول.';
  end if;
  v_code := (last_n + 1) || '-' || p_sponsorship;

  insert into public.workers (code, name, name_en, iqama_no, iqama_end, iqama_profession, passport_end, arrival_date,
                              nationality, phone, email, qualification, qualification_photo, is_driver, has_license, shoe_size, uniform_size,
                              sponsorship_type, iqama_photo, passport_photo, license_photo, electrical_experience, crafts, craft_other)
  values (v_code, r.name, r.name_en, r.iqama_no, r.iqama_end, r.iqama_profession, r.passport_end, r.arrival_date,
          r.nationality, r.phone, r.email, r.qualification, r.qualification_photo, r.is_driver, r.has_license, r.shoe_size, r.uniform_size,
          case p_sponsorship when 'A' then 'على الكفالة' else 'كفالة خارجية' end, r.iqama_photo, r.passport_photo, r.license_photo,
          r.electrical_experience, r.crafts, r.craft_other);
  update public.worker_requests
     set status = 'accepted', sponsorship = p_sponsorship, employee_code = v_code,
         accepted_at = now(), decided_at = now(), decided_by = auth.uid()
   where id = p_id;
  perform private.set_accountant_details(p_id, p_salary, p_has_debt, p_debt_amount, p_debt_reason, p_start_signed, p_notes);
  insert into public.worker_onboarding (request_id) values (p_id);
  return v_code;
end $$;

-- تعديل بيانات المحاسب بعد القبول (مثلًا إذا وقّع العامل المباشرة لاحقًا)
create or replace function public.save_accountant_details(
  p_id uuid, p_salary numeric, p_has_debt boolean, p_debt_amount numeric, p_debt_reason text,
  p_start_signed boolean, p_notes text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_role('accountant');
  if not exists (select 1 from public.worker_requests r where r.id = p_id and r.status = 'accepted') then
    raise exception 'هذا الطلب غير مقبول. حدّث الصفحة.';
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
    raise exception 'سبقت مراجعة هذا الطلب. حدّث الصفحة.';
  end if;
end $$;

-- 7) عمليات مسؤول التسكين
-- المقبولون فقط، والحقول التي يحتاج إليها فقط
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

-- تسجيل أول صرف عهدة أو إلغاؤه. الحفظ مرتين لا يكرر السطر، وإزالة العلامة تلغيه دون حذفه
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

-- لا يُؤكَّد السرير دون سكن
create or replace function public.save_housing_tasks(
  p_id uuid, p_housing_id bigint, p_bed_confirmed boolean, p_safety_uniform boolean, p_safety_shoes boolean,
  p_supervisor_code text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_role('housing');
  if p_bed_confirmed and p_housing_id is null then
    raise exception 'اختر السكن قبل تأكيد السرير.';
  end if;
  if p_supervisor_code is not null
     and not exists (select 1 from public.supervisors s where s.code::text = p_supervisor_code) then
    raise exception 'هذا المشرف غير موجود.';
  end if;
  update public.worker_onboarding
     set housing_id = p_housing_id, bed_confirmed = coalesce(p_bed_confirmed, false),
         safety_uniform = coalesce(p_safety_uniform, false), safety_shoes = coalesce(p_safety_shoes, false),
         supervisor_code = p_supervisor_code, updated_at = now(), updated_by = auth.uid()
   where request_id = p_id;
  if not found then
    raise exception 'لا توجد قائمة مهام لهذا الموظف.';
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

-- أسماء المشرفين فقط، دون فتح جدول المشرفين
create or replace function public.list_supervisors() returns table (code text, name text)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_role('housing');
  return query select s.code::text, s.name::text from public.supervisors s order by s.name;
end $$;

-- عمليات المدير
-- السكن والمهام والعهدة لكل موظف مقبول. وبقية البيانات يقرؤها من worker_requests مباشرة
drop function if exists public.manager_tasks();
create function public.manager_tasks() returns table (
  id uuid, housing_id bigint, bed_confirmed boolean, safety_uniform boolean, safety_shoes boolean,
  supervisor_code text, uniform_issued_on date, shoes_issued_on date)
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_role('manager');
  return query
    select o.request_id, o.housing_id, o.bed_confirmed, o.safety_uniform, o.safety_shoes, o.supervisor_code,
           (select i.issued_on from public.worker_issues i
             where i.request_id = o.request_id and i.item = 'زي السلامة' and i.cancelled_at is null),
           (select i.issued_on from public.worker_issues i
             where i.request_id = o.request_id and i.item = 'حذاء السلامة' and i.cancelled_at is null)
      from public.worker_onboarding o;
end $$;

-- تعديل البيانات التي كتبها العامل. ويُحدَّث جدول العمال معها، إلا الحقل الذي عُدّل هناك يدويًا
create or replace function public.update_worker_request(p_id uuid, p_data jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare
  o public.worker_requests;
  n public.worker_requests;
begin
  perform private.require_role('manager');
  select * into o from public.worker_requests where id = p_id for update;
  if not found then
    raise exception 'هذا الطلب غير موجود. حدّث الصفحة.';
  end if;
  begin
    n := jsonb_populate_record(o, (select coalesce(jsonb_object_agg(d.key, d.value), '{}'::jsonb) from jsonb_each(p_data) d
      where d.key in ('name', 'name_en', 'nationality', 'phone', 'email', 'qualification', 'iqama_no', 'iqama_end', 'iqama_profession', 'passport_end', 'arrival_date', 'is_driver', 'has_license', 'electrical_experience', 'crafts', 'craft_other', 'shoe_size', 'uniform_size')));
    if not coalesce(n.electrical_experience in ('نعم', 'لا'), true)
       or not coalesce(n.crafts = array['لا يوجد'] or (cardinality(n.crafts) between 1 and 8
            and n.crafts <@ array['حداد لحام', 'حداد مسلح', 'نجار مسلح', 'نجار أبواب', 'بناء', 'مبلط', 'دهان', 'غير ذلك']), true)
       or coalesce('غير ذلك' = any (n.crafts), false) <> (n.craft_other is not null)
       or coalesce(char_length(n.craft_other), 2) not between 2 and 100 then
      raise check_violation;
    end if;
    if o.status = 'accepted' and exists (select 1 from public.workers w
         where w.iqama_no = n.iqama_no and w.code is distinct from o.employee_code) then
      raise exception 'رقم الإقامة هذا مسجّل لعامل آخر. لم يُحفظ التعديل.';
    end if;
    update public.worker_requests set name = n.name, name_en = n.name_en, nationality = n.nationality, phone = n.phone, email = n.email, qualification = n.qualification, iqama_no = n.iqama_no, iqama_end = n.iqama_end, iqama_profession = n.iqama_profession, passport_end = n.passport_end, arrival_date = n.arrival_date, is_driver = n.is_driver, has_license = n.has_license, electrical_experience = n.electrical_experience, crafts = n.crafts, craft_other = n.craft_other, shoe_size = n.shoe_size, uniform_size = n.uniform_size
     where id = p_id;
    update public.workers w set
         name = case when w.name is not distinct from o.name then n.name else w.name end,
         name_en = case when w.name_en is not distinct from o.name_en then n.name_en else w.name_en end,
         nationality = case when w.nationality is not distinct from o.nationality then n.nationality else w.nationality end,
         phone = case when w.phone is not distinct from o.phone then n.phone else w.phone end,
         email = case when w.email is not distinct from o.email then n.email else w.email end,
         qualification = case when w.qualification is not distinct from o.qualification then n.qualification else w.qualification end,
         iqama_no = case when w.iqama_no is not distinct from o.iqama_no then n.iqama_no else w.iqama_no end,
         iqama_end = case when w.iqama_end is not distinct from o.iqama_end then n.iqama_end else w.iqama_end end,
         iqama_profession = case when w.iqama_profession is not distinct from o.iqama_profession then n.iqama_profession else w.iqama_profession end,
         passport_end = case when w.passport_end is not distinct from o.passport_end then n.passport_end else w.passport_end end,
         arrival_date = case when w.arrival_date is not distinct from o.arrival_date then n.arrival_date else w.arrival_date end,
         is_driver = case when w.is_driver is not distinct from o.is_driver then n.is_driver else w.is_driver end,
         has_license = case when w.has_license is not distinct from o.has_license then n.has_license else w.has_license end,
         electrical_experience = case when w.electrical_experience is not distinct from o.electrical_experience then n.electrical_experience else w.electrical_experience end,
         crafts = case when w.crafts is not distinct from o.crafts then n.crafts else w.crafts end,
         craft_other = case when w.craft_other is not distinct from o.craft_other then n.craft_other else w.craft_other end,
         shoe_size = case when w.shoe_size is not distinct from o.shoe_size then n.shoe_size else w.shoe_size end,
         uniform_size = case when w.uniform_size is not distinct from o.uniform_size then n.uniform_size else w.uniform_size end
     where w.code = o.employee_code;
  exception when check_violation or not_null_violation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'بعض البيانات ناقصة أو صيغتها غير صحيحة. لم يُحفظ التعديل.';
  end;
end $$;

-- حذف الطلب نهائيًا. الطلب المقبول يُحذف معه سجل العامل ومهامه وعهدته، بشرط كتابة رقمه الوظيفي للتأكيد.
-- إذا كان العامل مستخدمًا في جدول آخر (كالتوزيع اليومي) يُرفض الحذف ولا يتغير شيء.
-- لا تُحذف الصور من SQL: تُسجَّل هنا، وتحذفها الصفحة عبر Storage، وتعيد المحاولة إن تعذّر ذلك.
create table if not exists private.pending_photo_deletions (
  file       text primary key,
  created_at timestamptz not null default now()
);

create or replace function public.delete_worker_request(p_id uuid, p_employee_code text default null) returns void
language plpgsql security definer set search_path = '' as $$
declare
  r      public.worker_requests;
  t      record;
  v_used boolean;
begin
  perform private.require_role('manager');
  select * into r from public.worker_requests where id = p_id for update;
  if not found then
    raise exception 'هذا الطلب غير موجود. حدّث الصفحة.';
  end if;

  if r.employee_code is not null then
    if btrim(p_employee_code) is distinct from r.employee_code then
      raise exception 'الرقم الوظيفي المكتوب لا يطابق رقم هذا الموظف. لم يُحذف شيء.';
    end if;
    if exists (select 1 from public.workers w where w.code = r.employee_code and w.iqama_photo is distinct from r.iqama_photo) then
      raise exception 'سجل العامل % لا يطابق هذا الطلب. راجع جدول العمال. لم يُحذف شيء.', r.employee_code;
    end if;
    for t in
      select c.conrelid::regclass as tbl, a.attname as col
        from pg_catalog.pg_constraint c join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
       where c.contype = 'f' and c.confrelid = 'public.workers'::regclass and c.conrelid <> 'public.worker_issues'::regclass
         and (select f.attname from pg_catalog.pg_attribute f where f.attrelid = c.confrelid and f.attnum = c.confkey[1]) = 'code'
      union
      select k.oid::regclass, a.attname
        from pg_catalog.pg_class k join pg_catalog.pg_attribute a on a.attrelid = k.oid
       where k.relnamespace = 'public'::regnamespace and k.relkind in ('r', 'p') and a.attname = 'worker_code' and not a.attisdropped
         and k.oid <> 'public.worker_issues'::regclass
    loop
      execute format('select exists (select 1 from %s where %I::text = $1)', t.tbl, t.col) into v_used using r.employee_code;
      if v_used then
        raise exception 'لا يمكن الحذف: العامل % مستخدم في جدول %. لم يُحذف شيء.', r.employee_code, t.tbl;
      end if;
    end loop;
    delete from public.worker_issues where worker_code = r.employee_code;
  end if;

  delete from public.worker_issues where request_id = p_id;
  delete from public.worker_onboarding where request_id = p_id;
  delete from public.worker_requests where id = p_id;
  delete from public.workers where code = r.employee_code;
  insert into private.pending_photo_deletions (file)
  select f from unnest(array[r.iqama_photo, r.passport_photo, r.license_photo, r.qualification_photo]) f where f is not null
  on conflict do nothing;
end $$;

-- صور الطلبات المحذوفة التي ما زالت موجودة في التخزين
create or replace function public.pending_photo_deletions() returns text[]
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_role('manager');
  delete from private.pending_photo_deletions p
   where not exists (select 1 from storage.objects s where s.bucket_id = 'worker-documents' and s.name = p.file);
  return (select coalesce(array_agg(p.file), '{}') from private.pending_photo_deletions p);
end $$;

-- يحذف المدير صور الطلبات المحذوفة فقط، ولا يستطيع حذف صور طلب قائم
create or replace function private.can_delete_photo(p_file text) returns boolean
language sql stable security definer set search_path = '' as $$
  select private.has_role('manager') and exists (select 1 from private.pending_photo_deletions p where p.file = p_file);
$$;
drop policy if exists worker_documents_manager_delete on storage.objects;
create policy worker_documents_manager_delete on storage.objects
  for delete to authenticated
  using (bucket_id = 'worker-documents' and private.can_delete_photo(name));

-- أدوار الحساب الحالي، لتعرض الصفحة الشاشة المناسبة
create or replace function public.my_roles() returns text[]
language sql stable security definer set search_path = '' as $$
  select coalesce(array_agg(s.role order by s.role = 'manager' desc, s.role), '{}') from private.staff_roles s where s.user_id = (select auth.uid());
$$;

-- 8) أوامر الإعداد (من SQL Editor فقط)
create or replace function private.role_key(p_role text) returns text
language plpgsql immutable set search_path = '' as $$
begin
  return case btrim(p_role) when 'محاسب' then 'accountant' when 'مسؤول تسكين' then 'housing' when 'مدير' then 'manager' end;
end $$;

create or replace function private.add_staff(p_email text, p_role text) returns text
language plpgsql set search_path = '' as $$
declare
  v_id uuid;
begin
  if private.role_key(p_role) is null then
    raise exception 'يجب أن يكون الدور: مدير، أو: محاسب، أو: مسؤول تسكين.';
  end if;
  select u.id into v_id from auth.users u where lower(u.email) = lower(btrim(p_email));
  if v_id is null then
    raise exception 'لا يوجد حساب بهذا البريد الإلكتروني. أنشئه أولًا من Authentication ثم Users.';
  end if;
  insert into private.staff_roles (user_id, role) values (v_id, private.role_key(p_role)) on conflict do nothing;
  return 'تم. أصبح دور الحساب: ' || btrim(p_role);
end $$;

create or replace function private.remove_staff(p_email text, p_role text) returns text
language plpgsql set search_path = '' as $$
begin
  delete from private.staff_roles s using auth.users u
   where u.id = s.user_id and lower(u.email) = lower(btrim(p_email)) and s.role = private.role_key(p_role);
  return case when found then 'تم إلغاء الدور.' else 'لا يملك هذا الحساب هذا الدور.' end;
end $$;

create or replace function private.set_last_employee_number(p_last bigint) returns text
language sql set search_path = '' as $$
  update private.employee_numbering set separate = false, last_a = p_last, last_o = p_last where id = 1
  returning 'تم. تسلسل واحد للحرفين.';
$$;
create or replace function private.set_last_employee_number(p_last_a bigint, p_last_o bigint) returns text
language sql set search_path = '' as $$
  update private.employee_numbering set separate = true, last_a = p_last_a, last_o = p_last_o where id = 1
  returning 'تم. تسلسل مستقل لكل حرف.';
$$;

-- 9) صلاحيات استدعاء الأوامر (كل أمر يتحقق من الدور داخله أيضًا)
revoke all on all tables    in schema private from public, anon, authenticated;
revoke all on all functions in schema private from public, anon, authenticated;
grant usage on schema private to authenticated;
grant execute on function private.has_role(text), private.can_delete_photo(text) to authenticated;
do $$
declare
  f regprocedure;
begin
  for f in select p.oid::regprocedure from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in
    ('approve_worker_request', 'save_accountant_details', 'reject_worker_request', 'housing_queue',
     'save_housing_tasks', 'add_housing', 'list_supervisors', 'my_roles', 'manager_tasks',
     'update_worker_request', 'delete_worker_request', 'pending_photo_deletions')
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;

commit;

notify pgrst, 'reload schema';

-- 10) تقرير المراجعة (قراءة فقط)
select * from (
  select 1 as "م", 'الرابط العام لا يستطيع استخدام أوامر الموظفين' as "البند",
         case when count(*) = 12 and not bool_or(has_function_privilege('anon', p.oid, 'execute')) then 'سليم' else 'راجع' end as "الحالة"
  from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in
    ('approve_worker_request', 'save_accountant_details', 'reject_worker_request', 'housing_queue',
     'save_housing_tasks', 'add_housing', 'list_supervisors', 'my_roles', 'manager_tasks',
     'update_worker_request', 'delete_worker_request', 'pending_photo_deletions')
  union all
  select 2, 'الرابط العام يرسل فقط، ولا يقرأ ولا يكتب في حقول المحاسب',
         case when has_any_column_privilege('anon', 'public.worker_requests', 'select')
                or has_any_column_privilege('anon', 'public.worker_onboarding', 'select')
                or has_any_column_privilege('anon', 'public.housings', 'select')
                or has_any_column_privilege('anon', 'public.worker_issues', 'select')
                or has_column_privilege('anon', 'public.worker_requests', 'salary', 'insert')
                or not has_column_privilege('anon', 'public.worker_requests', 'qualification_photo', 'insert')
                or not has_column_privilege('anon', 'public.worker_requests', 'license_photo', 'insert')
              then 'راجع' else 'سليم' end
  union all
  select 3, 'حماية RLS على الجداول', case when bool_and(relrowsecurity) then 'سليم' else 'راجع' end
  from pg_class where oid in ('public.worker_requests'::regclass, 'public.worker_onboarding'::regclass,
                              'public.worker_issues'::regclass, 'public.consumable_items'::regclass,
                              'public.housings'::regclass, 'public.workers'::regclass, 'storage.objects'::regclass)
  union all
  select 4, 'عدد المحاسبين', count(*)::text from private.staff_roles where role = 'accountant'
  union all
  select 5, 'عدد مسؤولي التسكين', count(*)::text from private.staff_roles where role = 'housing'
  union all
  select 6, 'عدد المديرين', count(*)::text from private.staff_roles where role = 'manager'
  union all
  select 7, 'آخر رقم وظيفي',
         coalesce(greatest((select max(split_part(w.code, '-', 1)::bigint) from public.workers w where w.code ~ '^[0-9]{1,15}-[AO]$'),
                           (select greatest(last_a, last_o) from private.employee_numbering))::text, 'لم يُحدَّد بعد')
) report
order by 1;

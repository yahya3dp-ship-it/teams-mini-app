-- ============================================================
-- ربط برنامج الوثائق بقاعدة نظام الفرق  |  documents  |  الإصدار v1.2  |  2026-12-27
-- يُشغّل بعد recruitment_v2.5.sql، على القاعدة نفسها التي يعمل عليها نظام الفرق.
--
-- الجديد في v1.2 عن v1.1 (يحل محله، ويُشغّل فوقه مباشرة):
--   * حذف البيانات التجريبية من برنامج الوثائق v3.4 (بحساب المدير): تُعرض السجلات أولًا، ولا يُحذف إلا ما يختاره ويؤكده.
--     العمال المنقولون من الجدول لا يظهرون فيها ولا يُحذفون منها.
--   * سبب عدم نقل العامل يوضح المطلوب: أي خانة فارغة، ومن يحمل الرقم الوظيفي نفسه.
--   * إعادة النقل لا تُرجع سجل عمالة مشاركة حُذف من القاعدة.
--
-- ما الذي يضيفه:
--   * سجل واحد لكل عامل في جدول العمال الحالي، مع أعمدة فصيلة الدم وحالة البطاقة وحرف التسلسل وملاحظات الوثائق.
--   * جدول العمالة المشاركة، وجدول إعدادات برنامج الوثائق.
--   * دور جديد: مسؤول الوثائق. لا يرى الراتب ولا المديونيات ولا ملاحظات المحاسب ولا الصور ولا الجوال ولا السكن.
--   * نقل بيانات Google Sheets من داخل برنامج الوثائق v3.0 (بحساب المدير): تقرير أولًا، ثم حفظ بعد التأكيد، مع إمكان التراجع.
--
-- تشغيل هذا الملف وحده لا ينقل أي بيانات، ولا يغيّر بيانات العمال الحاليين، ولا يحذف شيئًا.
--
-- يجب تحديد دور كل حساب بعد هذا الملف:
--     select private.add_staff('البريد الإلكتروني', 'مسؤول الوثائق');
--     select private.add_staff('البريد الإلكتروني', 'مدير');
--
-- * يمكن تشغيل الملف أكثر من مرة، وإن حدث خطأ أُلغيت كل التعديلات.
-- * لا تُعد تشغيل recruitment_v2.5.sql أو ما قبله بعد هذا الملف. وإن حدث ذلك فأعد تشغيل هذا الملف بعده.
-- ============================================================

begin;

do $$
begin
  if to_regprocedure('private.require_role(text)') is null or to_regclass('public.worker_requests') is null then
    raise exception 'شغّل recruitment_v2.5.sql أولًا. لم يُجرَ أي تعديل.';
  end if;
  if (select count(*) from information_schema.columns where table_schema = 'public' and table_name = 'workers'
        and column_name in ('code', 'name', 'active', 'iqama_no', 'designation', 'sponsorship_type', 'first_issue',
                            'iqama_end', 'ajeer_end', 'sceco_card_end', 'drive_link')) <> 11 then
    raise exception 'جدول العمال تنقصه أعمدة. شغّل supervisors_db_v1.4.sql أولًا. لم يُجرَ أي تعديل.';
  end if;
end $$;

-- 1) الدور الجديد
alter table private.staff_roles drop constraint if exists staff_roles_role_check;
alter table private.staff_roles add constraint staff_roles_role_check
  check (role in ('accountant', 'housing', 'manager', 'documents'));

create or replace function private.require_role(p_role text) returns void
language plpgsql stable set search_path = '' as $$
begin
  if not (private.has_role(p_role) or private.has_role('manager')) then -- المدير فوق كل الأدوار
    raise exception 'لا يملك هذا الحساب صلاحية %.', case p_role when 'accountant' then 'محاسب' when 'manager' then 'مدير'
      when 'documents' then 'مسؤول الوثائق' else 'مسؤول تسكين' end
      using errcode = '42501';
  end if;
end $$;

create or replace function private.role_key(p_role text) returns text
language plpgsql immutable set search_path = '' as $$
begin
  return case btrim(p_role) when 'محاسب' then 'accountant' when 'مسؤول تسكين' then 'housing' when 'مدير' then 'manager'
    when 'مسؤول الوثائق' then 'documents' when 'مسؤول وثائق' then 'documents' end;
end $$;

create or replace function private.add_staff(p_email text, p_role text) returns text
language plpgsql set search_path = '' as $$
declare
  v_id uuid;
begin
  if private.role_key(p_role) is null then
    raise exception 'يجب أن يكون الدور: مدير، أو: محاسب، أو: مسؤول تسكين، أو: مسؤول الوثائق.';
  end if;
  select u.id into v_id from auth.users u where lower(u.email) = lower(btrim(p_email));
  if v_id is null then
    raise exception 'لا يوجد حساب بهذا البريد الإلكتروني. أنشئه أولًا من Authentication ثم Users.';
  end if;
  insert into private.staff_roles (user_id, role) values (v_id, private.role_key(p_role)) on conflict do nothing;
  return 'تم. أصبح دور الحساب: ' || btrim(p_role);
end $$;

-- 2) أعمدة العمال
create sequence if not exists public.workers_documents_position_seq;
alter table public.workers
  add column if not exists blood_type           text,
  add column if not exists card_status          text,
  add column if not exists serial_letter        text,
  add column if not exists documents_notes      text,
  add column if not exists documents_hidden     boolean not null default false,
  add column if not exists documents_position   bigint not null default nextval('public.workers_documents_position_seq'),
  add column if not exists documents_updated_at timestamptz,
  add column if not exists documents_updated_by uuid;
alter table public.workers drop constraint if exists workers_documents_fields;
alter table public.workers add constraint workers_documents_fields check (
  card_status in ('active', 'pulled', 'delivered', 'request_raised', 'issued')
  and char_length(blood_type) <= 10 and char_length(serial_letter) <= 10 and char_length(documents_notes) <= 2000);

comment on column public.workers.blood_type           is 'فصيلة الدم';
comment on column public.workers.card_status          is 'حالة بطاقة سكيكو: active نشطة، pulled سُحبت، delivered سُلّمت، request_raised رُفع الطلب';
comment on column public.workers.serial_letter        is 'حرف التسلسل في برنامج الوثائق';
comment on column public.workers.documents_notes      is 'ملاحظات برنامج الوثائق (مستقلة عن ملاحظات المحاسب)';
comment on column public.workers.documents_hidden     is 'أُوقفت متابعة وثائقه في برنامج الوثائق';
comment on column public.workers.documents_position   is 'ترتيب العامل في برنامج الوثائق';
comment on column public.workers.documents_updated_at is 'آخر تعديل من برنامج الوثائق';
comment on column public.workers.documents_updated_by is 'الحساب الذي عدّل من برنامج الوثائق';

-- 3) العمالة المشاركة والإعدادات
create table if not exists public.documents_shared_workers (
  id                   text primary key check (id ~ '^[A-Za-z0-9_-]{1,80}$'),
  name                 text not null check (char_length(name) between 1 and 200),
  iqama_no             text,
  role_type            text not null default 'shared_worker' check (role_type in ('shared_worker', 'receiver', 'issuer_receiver')),
  qualification_status text not null default 'unqualified' check (qualification_status in ('unqualified', 'tested_card_pending', 'qualified')),
  project              text,
  blood_type           text,
  status               text not null default 'active' check (status in ('active', 'pending', 'ended')),
  iqama_end            date,
  share_end            date,
  course_safety        date,
  course_fire          date,
  course_first_aid     date,
  course_electrical    date,
  course_distribution  date,
  drive_link           text,
  notes                text,
  position             bigint generated always as identity,
  updated_at           timestamptz not null default now(),
  updated_by           uuid
);
comment on table  public.documents_shared_workers          is 'العمالة المشاركة في برنامج الوثائق';
comment on column public.documents_shared_workers.iqama_no is 'رقم الإقامة، وبه يُعرف العامل في جدول العمال إن وُجد فيه';

create table if not exists public.documents_settings (
  id               int primary key default 1 check (id = 1),
  sponsorships     text[] not null default array['كفالة المؤسسة', 'كفالة خارجية', 'نقل كفالة قيد الإجراء'],
  serial_start     int not null default 1001 check (serial_start >= 1),
  min_days         int not null default 30 check (min_days between 1 and 100000),
  drive_master_url text not null default '',
  updated_at       timestamptz,
  updated_by       uuid
);
insert into public.documents_settings default values on conflict do nothing;
comment on table public.documents_settings is 'إعدادات برنامج الوثائق';

-- سجل النقل من Google Sheets، للتراجع عنه
create table if not exists private.documents_imports (
  id        bigint generated always as identity primary key,
  at        timestamptz not null default now(),
  by        uuid,
  undone_at timestamptz
);
create table if not exists private.documents_import_rows (
  import_id bigint not null references private.documents_imports (id),
  kind      text not null check (kind in ('worker', 'shared', 'settings')),
  key       text not null,
  before    jsonb, -- فارغ = سجل أضافه النقل
  after     jsonb not null,
  primary key (import_id, kind, key)
);

alter table public.documents_shared_workers enable row level security;
alter table public.documents_settings       enable row level security;
revoke all on public.documents_shared_workers, public.documents_settings from public, anon, authenticated;
revoke all on sequence public.workers_documents_position_seq from public, anon, authenticated;

-- نسخة من نصوص السجلات التي حُذفت من شاشة «حذف البيانات التجريبية» (الصور لا نسخة لها)
create table if not exists private.documents_deleted (
  id   bigint generated always as identity primary key,
  at   timestamptz not null default now(),
  by   uuid,
  key  text not null,
  data jsonb not null
);

-- 4) أدوات التحويل بين صيغة برنامج الوثائق وأعمدة القاعدة
create or replace function private.documents_clean_id(p text) returns text
language sql immutable set search_path = '' as $$
  select nullif(regexp_replace(translate(p, '٠١٢٣٤٥٦٧٨٩''', '0123456789'), '[[:space:]]', '', 'g'), '');
$$;

-- لمقارنة اسمين كُتبا بطريقتين: مسافات أو همزات أو تشكيل
create or replace function private.documents_name_key(p text) returns text
language sql immutable set search_path = '' as $$
  select translate(regexp_replace(coalesce(p, ''), '[[:space:]\u064B-\u0652\u0640]', '', 'g'), 'أإآةى', 'اااهي');
$$;

-- الجداول التي تشير إلى العمال. owned: السطر يخص العامل وحده (عمود worker_code)، فيُحذف مع سجله التجريبي
create or replace function private.documents_worker_links() returns table (tbl regclass, col name, owned boolean)
language sql stable set search_path = '' as $$
  select l.tbl, l.col, l.col = 'worker_code' and l.tbl::oid not in (
           select k.oid from pg_catalog.pg_class k where k.relnamespace = 'public'::regnamespace and k.relname in ('vehicles', 'teams', 'supervisors', 'items'))
    from (
      select c.oid::regclass as tbl, a.attname as col
        from pg_catalog.pg_class c join pg_catalog.pg_attribute a on a.attrelid = c.oid
       where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p') and not c.relispartition
         and a.attname = 'worker_code' and not a.attisdropped
      union
      select c.conrelid::regclass, a.attname
        from pg_catalog.pg_constraint c join pg_catalog.pg_class k on k.oid = c.conrelid and not k.relispartition
        join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
       where c.contype = 'f' and c.confrelid = 'public.workers'::regclass
         and (select f.attname from pg_catalog.pg_attribute f where f.attrelid = c.confrelid and f.attnum = c.confkey[1]) = 'code'
    ) l;
$$;

-- '' تعني خانة فارغة. وما ليس تاريخًا ميلاديًا صحيحًا يُرفض
create or replace function private.documents_date_ok(p text) returns boolean
language plpgsql immutable set search_path = '' as $$
begin
  if coalesce(p, '') = '' then return true; end if;
  if p !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' or left(p, 4)::int not between 1900 and 2200 then return false; end if;
  perform make_date(left(p, 4)::int, substr(p, 6, 2)::int, right(p, 2)::int);
  return true;
exception when datetime_field_overflow then
  return false;
end $$;

-- الحقول المرسلة فقط، بأسماء أعمدة جدول العمال وقيمها
create or replace function private.documents_worker_columns(p jsonb, p_designation text) returns jsonb
language plpgsql immutable set search_path = '' as $$
declare
  r jsonb := '{}';
  k text;
begin
  foreach k in array array['iqamaEnd', 'ajeerEnd', 'secCoEnd'] loop
    if not private.documents_date_ok(p ->> k) then
      raise exception 'تاريخ غير صحيح: %. اكتب التاريخ الميلادي.', p ->> k;
    end if;
  end loop;
  if p ? 'name' then
    if coalesce(btrim(p ->> 'name'), '') = '' then raise exception 'اكتب اسم العامل.'; end if;
    r := r || jsonb_build_object('name', btrim(p ->> 'name'));
  end if;
  if p ? 'iqama'       then r := r || jsonb_build_object('iqama_no',        private.documents_clean_id(p ->> 'iqama')); end if;
  if p ? 'iqamaEnd'    then r := r || jsonb_build_object('iqama_end',       nullif(p ->> 'iqamaEnd', '')); end if;
  if p ? 'ajeerEnd'    then r := r || jsonb_build_object('ajeer_end',       nullif(p ->> 'ajeerEnd', '')); end if;
  if p ? 'secCoEnd'    then r := r || jsonb_build_object('sceco_card_end',  nullif(p ->> 'secCoEnd', '')); end if;
  if p ? 'driveUrl'    then r := r || jsonb_build_object('drive_link',      nullif(btrim(p ->> 'driveUrl'), '')); end if;
  if p ? 'notes'       then r := r || jsonb_build_object('documents_notes', nullif(btrim(p ->> 'notes'), '')); end if;
  if p ? 'bloodType'   then r := r || jsonb_build_object('blood_type',      nullif(btrim(p ->> 'bloodType'), '')); end if;
  if p ? 'cardStatus'  then r := r || jsonb_build_object('card_status',     coalesce(nullif(p ->> 'cardStatus', ''), 'active')); end if;
  if p ? 'serialLetter' then r := r || jsonb_build_object('serial_letter',  coalesce(nullif(upper(btrim(p ->> 'serialLetter')), ''), 'C')); end if;
  if p ? 'firstIssue'  then r := r || jsonb_build_object('first_issue',     case when (p ->> 'firstIssue')::boolean then 'نعم' else 'لا' end); end if;
  -- التسميتان لمعنى واحد: «كفالة المؤسسة» في برنامج الوثائق هي «على الكفالة» في نظام الفرق
  if p ? 'sponsorship' then
    r := r || jsonb_build_object('sponsorship_type',
      case btrim(p ->> 'sponsorship') when 'كفالة المؤسسة' then 'على الكفالة' else nullif(btrim(p ->> 'sponsorship'), '') end);
  end if;
  -- يعرف برنامج الوثائق صفتين فقط: إداري أو عامل. فلا تُستبدل صفة أدق (مثل: فني) بكلمة «عامل»
  if p ? 'role' and ((p ->> 'role' = 'admin') is distinct from (coalesce(btrim(p_designation), '') = 'إداري')
                     or coalesce(btrim(p_designation), '') = '') then
    r := r || jsonb_build_object('designation', case p ->> 'role' when 'admin' then 'إداري' else 'عامل' end);
  end if;
  return r;
end $$;

-- يكتب أعمدة برنامج الوثائق وحدها. لا يلمس الراتب ولا المديونيات ولا غيرهما مهما كان في p_columns
create or replace function private.documents_write_worker(p_code text, p_columns jsonb, p_touch boolean) returns void
language plpgsql set search_path = '' as $$
begin
  update public.workers w
     set (name, iqama_no, iqama_end, ajeer_end, sceco_card_end, sponsorship_type, first_issue, designation, drive_link,
          blood_type, card_status, serial_letter, documents_notes, documents_hidden, documents_position, documents_updated_at, documents_updated_by)
       = (select n.name, n.iqama_no, n.iqama_end, n.ajeer_end, n.sceco_card_end, n.sponsorship_type, n.first_issue, n.designation, n.drive_link,
                 n.blood_type, n.card_status, n.serial_letter, n.documents_notes, n.documents_hidden, n.documents_position,
                 case when p_touch then now() else n.documents_updated_at end,
                 case when p_touch then auth.uid() else n.documents_updated_by end
            from jsonb_populate_record(w, p_columns) n)
   where w.code = p_code;
end $$;

create or replace function private.documents_shared_columns(p jsonb) returns jsonb
language plpgsql immutable set search_path = '' as $$
declare
  c jsonb := coalesce(p -> 'courses', '{}');
  d text;
begin
  foreach d in array array[p ->> 'iqamaEnd', p ->> 'shareEnd', c ->> 'safety', c ->> 'fire', c ->> 'firstAid', c ->> 'electrical', c ->> 'distributionSafety'] loop
    if not private.documents_date_ok(d) then
      raise exception 'العمالة المشاركة، %: تاريخ غير صحيح (%). اكتب التاريخ الميلادي.', p ->> 'name', d;
    end if;
  end loop;
  if coalesce(btrim(p ->> 'name'), '') = '' or coalesce(p ->> 'id', '') !~ '^[A-Za-z0-9_-]{1,80}$' then
    raise exception 'سجل عمالة مشاركة ينقصه الاسم أو المعرّف.';
  end if;
  return jsonb_build_object(
    'id', p ->> 'id', 'name', btrim(p ->> 'name'), 'iqama_no', private.documents_clean_id(p ->> 'iqama'),
    'role_type', case when p ->> 'roleType' in ('receiver', 'issuer_receiver') then p ->> 'roleType' else 'shared_worker' end,
    'qualification_status', case when p ->> 'qualificationStatus' in ('qualified', 'tested_card_pending') then p ->> 'qualificationStatus' else 'unqualified' end,
    'project', nullif(btrim(p ->> 'project'), ''), 'blood_type', nullif(btrim(p ->> 'bloodType'), ''),
    'status', case when p ->> 'status' in ('pending', 'ended') then p ->> 'status' else 'active' end,
    'iqama_end', nullif(p ->> 'iqamaEnd', ''), 'share_end', nullif(p ->> 'shareEnd', ''),
    'course_safety', nullif(c ->> 'safety', ''), 'course_fire', nullif(c ->> 'fire', ''), 'course_first_aid', nullif(c ->> 'firstAid', ''),
    'course_electrical', nullif(c ->> 'electrical', ''), 'course_distribution', nullif(c ->> 'distributionSafety', ''),
    'drive_link', nullif(btrim(p ->> 'driveUrl'), ''), 'notes', nullif(btrim(p ->> 'notes'), ''));
end $$;

create or replace function private.documents_write_shared(p_columns jsonb) returns void
language plpgsql set search_path = '' as $$
begin
  insert into public.documents_shared_workers as s
         (id, name, iqama_no, role_type, qualification_status, project, blood_type, status, iqama_end, share_end,
          course_safety, course_fire, course_first_aid, course_electrical, course_distribution, drive_link, notes, updated_by)
  select n.id, n.name, n.iqama_no, n.role_type, n.qualification_status, n.project, n.blood_type, n.status, n.iqama_end, n.share_end,
         n.course_safety, n.course_fire, n.course_first_aid, n.course_electrical, n.course_distribution, n.drive_link, n.notes, auth.uid()
    from jsonb_populate_record(null::public.documents_shared_workers, p_columns) n
  on conflict (id) do update set
    name = excluded.name, iqama_no = excluded.iqama_no, role_type = excluded.role_type, qualification_status = excluded.qualification_status,
    project = excluded.project, blood_type = excluded.blood_type, status = excluded.status, iqama_end = excluded.iqama_end,
    share_end = excluded.share_end, course_safety = excluded.course_safety, course_fire = excluded.course_fire,
    course_first_aid = excluded.course_first_aid, course_electrical = excluded.course_electrical,
    course_distribution = excluded.course_distribution, drive_link = excluded.drive_link, notes = excluded.notes,
    updated_at = now(), updated_by = excluded.updated_by;
end $$;

create or replace function private.documents_write_settings(p jsonb) returns void
language sql set search_path = '' as $$
  update public.documents_settings s set
    sponsorships     = case when jsonb_typeof(p -> 'sponsorships') = 'array' and jsonb_array_length(p -> 'sponsorships') > 0
                            then array(select v from jsonb_array_elements_text(p -> 'sponsorships') with ordinality e (v, i) order by i) else s.sponsorships end,
    serial_start     = coalesce((p ->> 'serialStart')::int, s.serial_start),
    min_days         = coalesce((p ->> 'minDays')::int, s.min_days),
    drive_master_url = coalesce(btrim(p ->> 'driveMasterUrl'), s.drive_master_url),
    updated_at = now(), updated_by = auth.uid()
  where s.id = 1;
$$;

-- 5) القراءة: حقول الوثائق فقط
create or replace function public.documents_load() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_role('documents');
  return jsonb_build_object(
    'workers', (select coalesce(jsonb_agg(jsonb_build_object(
        'empId', w.code, 'name', w.name, 'iqama', coalesce(w.iqama_no, ''), 'serialLetter', coalesce(nullif(w.serial_letter, ''), 'C'),
        'role', case when btrim(w.designation) = 'إداري' then 'admin' else 'worker' end,
        'sponsorship', case when coalesce(btrim(w.sponsorship_type), '') in ('', 'على الكفالة') then 'كفالة المؤسسة' else btrim(w.sponsorship_type) end,
        'firstIssue', coalesce(btrim(w.first_issue) = 'نعم', false),
        'iqamaEnd', coalesce(w.iqama_end::text, ''), 'ajeerEnd', coalesce(w.ajeer_end::text, ''), 'secCoEnd', coalesce(w.sceco_card_end::text, ''),
        'driveUrl', coalesce(w.drive_link, ''), 'notes', coalesce(w.documents_notes, ''), 'bloodType', coalesce(w.blood_type, ''),
        'cardStatus', coalesce(w.card_status, 'active')) order by w.documents_position, w.code), '[]')
      from public.workers w where w.active is not false and not w.documents_hidden),
    'sharedWorkers', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', s.id, 'name', s.name, 'iqama', coalesce(s.iqama_no, ''), 'roleType', s.role_type, 'qualificationStatus', s.qualification_status,
        'project', coalesce(s.project, ''), 'bloodType', coalesce(s.blood_type, ''), 'status', s.status,
        'iqamaEnd', coalesce(s.iqama_end::text, ''), 'shareEnd', coalesce(s.share_end::text, ''),
        'courses', jsonb_build_object('safety', coalesce(s.course_safety::text, ''), 'fire', coalesce(s.course_fire::text, ''),
          'firstAid', coalesce(s.course_first_aid::text, ''), 'electrical', coalesce(s.course_electrical::text, ''),
          'distributionSafety', coalesce(s.course_distribution::text, '')),
        'driveUrl', coalesce(s.drive_link, ''), 'notes', coalesce(s.notes, '')) order by s.position), '[]')
      from public.documents_shared_workers s),
    'settings', (select jsonb_build_object('sponsorships', to_jsonb(s.sponsorships), 'serialStart', s.serial_start,
        'minDays', s.min_days, 'driveMasterUrl', s.drive_master_url) from public.documents_settings s where s.id = 1),
    'isManager', private.has_role('manager'),
    'lastImport', (select i.at from private.documents_imports i where i.undone_at is null order by i.id desc limit 1));
end $$;

-- 6) الحفظ: التغييرات فقط، فلا يمحو حفظُ جهازٍ تعديلَ جهاز آخر على حقل مختلف. إما أن تُحفظ كلها أو لا يُحفظ شيء
create or replace function public.documents_save(p_changes jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  x       jsonb;
  w       public.workers;
  o       public.workers;
  v_code  text;
  v_iqama text;
begin
  perform private.require_role('documents');

  for x in select value from jsonb_array_elements(coalesce(p_changes -> 'update', '[]')) loop
    select * into w from public.workers t where t.code = x ->> 'code' for update;
    if not found then
      raise exception 'العامل ذو الرقم الوظيفي % غير موجود في القاعدة. حدّث الصفحة.', x ->> 'code';
    end if;
    perform private.documents_write_worker(w.code, private.documents_worker_columns(x -> 'fields', w.designation), true);
  end loop;

  for x in select value from jsonb_array_elements(coalesce(p_changes -> 'add', '[]')) loop
    v_code  := private.documents_clean_id(x ->> 'empId');
    v_iqama := private.documents_clean_id(x ->> 'iqama');
    if v_code is null or char_length(v_code) > 30 then
      raise exception 'اكتب الرقم الوظيفي للعامل %.', x ->> 'name';
    end if;
    select * into o from public.workers t where private.documents_clean_id(t.iqama_no) = v_iqama and t.code <> v_code;
    if found then
      raise exception 'رقم الإقامة % مسجّل في نظام الفرق بالرقم الوظيفي %. أعد الإضافة بهذا الرقم.', v_iqama, o.code;
    end if;
    if exists (select 1 from public.worker_requests r where r.status = 'new' and private.documents_clean_id(r.iqama_no) = v_iqama) then
      raise exception 'للعامل % طلب توظيف ينتظر المحاسب. سيظهر هنا تلقائيًا بعد قبوله.', x ->> 'name';
    end if;
    select * into o from public.workers t where t.code = v_code for update;
    if not found then
      insert into public.workers (code, name) values (v_code, btrim(x ->> 'name'));
    elsif coalesce(private.documents_clean_id(o.iqama_no), v_iqama) is distinct from v_iqama then
      raise exception 'الرقم الوظيفي % مستخدم لعامل آخر.', v_code;
    elsif o.active is false then
      raise exception 'العامل ذو الرقم الوظيفي % غير نشط في نظام الفرق.', v_code;
    end if;
    perform private.documents_write_worker(v_code, private.documents_worker_columns(x, o.designation) || '{"documents_hidden": false}', true);
  end loop;

  -- إيقاف المتابعة لا يحذف سجل العامل، لأن نظام الفرق يعتمد عليه
  update public.workers t set documents_hidden = true, documents_updated_at = now(), documents_updated_by = auth.uid()
   where t.code in (select jsonb_array_elements_text(coalesce(p_changes -> 'hide', '[]')));

  for x in select value from jsonb_array_elements(coalesce(p_changes -> 'shared', '[]')) loop
    perform private.documents_write_shared(private.documents_shared_columns(x));
  end loop;
  delete from public.documents_shared_workers s
   where s.id in (select jsonb_array_elements_text(coalesce(p_changes -> 'sharedDelete', '[]')));

  if p_changes ? 'settings' then
    perform private.documents_write_settings(p_changes -> 'settings');
  end if;
  return public.documents_load();
exception
  when unique_violation then
    raise exception 'رقم الإقامة أو الرقم الوظيفي مسجّل لعامل آخر. لم يُحفظ التعديل.';
  when check_violation or invalid_text_representation or numeric_value_out_of_range then
    raise exception 'إحدى القيم غير مقبولة. لم يُحفظ التعديل.';
end $$;

-- 7) النقل من Google Sheets
-- المطابقة برقم الإقامة أولًا، ثم بالرقم الوظيفي.
--   * الاسم والرقم الوظيفي: تبقى قيمة نظام الفرق.
--   * بيانات الوثائق ونوع الكفالة: تُعتمد قيمة الجدول، إلا لمن عُدّلت وثائقه في القاعدة من قبل، فتبقى قيمة القاعدة
--     (فلا تمحو إعادةُ النقل تعديلًا أحدث).
--   * الخانة الفارغة في الجدول لا تمحو قيمة موجودة.
create or replace function private.documents_plan(p_workers jsonb)
returns table (row_no bigint, target text, columns jsonb, report jsonb)
language plpgsql stable set search_path = '' as $$
declare
  labels constant jsonb := '{"name":"الاسم","iqama_end":"نهاية الإقامة","ajeer_end":"نهاية عقد أجير","sceco_card_end":"نهاية بطاقة سكيكو","sponsorship_type":"نوع الكفالة","first_issue":"إصدار لأول مرة","designation":"الصفة","drive_link":"رابط Drive","blood_type":"فصيلة الدم","card_status":"حالة البطاقة","serial_letter":"حرف التسلسل","documents_notes":"الملاحظات"}';
  x         record;
  w         public.workers;
  by_code   public.workers;
  cur       jsonb;
  new_cols  jsonb;
  k         text;
  v         text;
  old_v     text;
  v_code    text;
  v_iqama   text;
  problem   text;
  diffs     jsonb;
  notes     text[];
  keep_db   boolean;
  seen      text[] := '{}';
  codes     text[];
  iqamas    text[];
begin
  select array_agg(private.documents_clean_id(e ->> 'empId')), array_agg(private.documents_clean_id(e ->> 'iqama'))
    into codes, iqamas from jsonb_array_elements(p_workers) e;

  for x in select e.value as j, e.ordinality as n from jsonb_array_elements(p_workers) with ordinality e loop
    v_code := private.documents_clean_id(x.j ->> 'empId');
    v_iqama := private.documents_clean_id(x.j ->> 'iqama');
    problem := null; diffs := '[]'; notes := '{}'; w := null; by_code := null;

    if v_iqama is not null then
      select * into w from public.workers t where private.documents_clean_id(t.iqama_no) = v_iqama order by t.code limit 1;
    end if;
    if v_code is not null then
      select * into by_code from public.workers t where t.code = v_code;
    end if;

    if coalesce(btrim(x.j ->> 'name'), '') = '' and w.code is null and by_code.code is null then
      problem := 'الاسم فارغ';
    elsif cardinality(array_positions(iqamas, v_iqama)) > 1 and v_iqama is not null then
      problem := 'رقم الإقامة مكرر في الجدول';
    elsif cardinality(array_positions(codes, v_code)) > 1 and v_code is not null then
      problem := 'الرقم الوظيفي مكرر في الجدول';
    elsif w.code is not null and by_code.code is not null and w.code <> by_code.code then
      problem := format('رقم الإقامة للعامل %s، والرقم الوظيفي للعامل %s في نظام الفرق', w.code, by_code.code);
    elsif w.code is null and by_code.code is not null and v_iqama is not null and private.documents_clean_id(by_code.iqama_no) is not null then
      problem := format('الرقم الوظيفي %s مسجّل في نظام الفرق للعامل «%s» برقم إقامة مختلف. إن كان سجله تجريبيًا فاحذفه، وإلا فصحّح الرقم', v_code, by_code.name);
    elsif w.code is null and by_code.code is not null and by_code.documents_updated_at is null and coalesce(btrim(x.j ->> 'name'), '') <> ''
          and private.documents_name_key(x.j ->> 'name') <> private.documents_name_key(by_code.name) then
      problem := format('الرقم الوظيفي %s مسجّل في نظام الفرق باسم مختلف «%s». إن كان سجله تجريبيًا فاحذفه، وإن كان العامل نفسه فوحّد الاسم', v_code, by_code.name);
    elsif w.code is null and by_code.code is null and v_code is null then
      problem := 'خانة «الرقم الوظيفي» (العمود E) فارغة في الجدول';
    elsif w.code is null and by_code.code is null and char_length(v_code) > 30 then
      problem := 'الرقم الوظيفي أطول من المسموح';
    elsif w.code is null and by_code.code is null and exists (
        select 1 from public.worker_requests r where r.status = 'new' and private.documents_clean_id(r.iqama_no) = v_iqama) then
      problem := 'له طلب توظيف ينتظر المحاسب: اقبل الطلب أو ارفضه أولًا';
    else
      select format('تاريخ غير صحيح أو غير ميلادي: %s', d) into problem
        from unnest(array[x.j ->> 'iqamaEnd', x.j ->> 'ajeerEnd', x.j ->> 'secCoEnd']) d
       where not private.documents_date_ok(d) limit 1;
    end if;
    if problem is null and coalesce(x.j ->> 'cardStatus', '') not in ('', 'active', 'pulled', 'delivered', 'request_raised', 'issued') then
      problem := 'حالة البطاقة غير معروفة';
    elsif problem is null and (char_length(x.j ->> 'bloodType') > 10 or char_length(x.j ->> 'serialLetter') > 10 or char_length(x.j ->> 'notes') > 2000) then
      problem := 'فصيلة الدم أو حرف التسلسل أو الملاحظات أطول من المسموح';
    end if;

    if w.code is null then w := by_code; end if;
    if problem is null and w.code = any (seen) then
      problem := 'سجلان في الجدول للعامل نفسه';
    end if;

    if problem is not null then
      row_no := x.n; target := null; columns := null;
      report := jsonb_build_object('action', 'blocked', 'name', x.j ->> 'name', 'iqama', v_iqama, 'code', v_code, 'reason', problem);
      return next;
      continue;
    end if;

    new_cols := private.documents_worker_columns(x.j - 'name' - 'iqama', w.designation);
    if w.code is null then
      seen := seen || v_code;
      row_no := x.n; target := v_code;
      columns := new_cols || jsonb_build_object('name', btrim(x.j ->> 'name'), 'iqama_no', v_iqama);
      report := jsonb_build_object('action', 'insert', 'name', btrim(x.j ->> 'name'), 'iqama', v_iqama, 'code', v_code);
      return next;
      continue;
    end if;

    seen := seen || w.code;
    cur := to_jsonb(w);
    keep_db := w.documents_updated_at is not null;
    columns := '{}';
    if coalesce(btrim(x.j ->> 'name'), '') <> '' and regexp_replace(btrim(x.j ->> 'name'), '\s+', ' ', 'g') <> regexp_replace(btrim(w.name), '\s+', ' ', 'g') then
      diffs := diffs || jsonb_build_object('field', 'الاسم', 'database', w.name, 'sheet', btrim(x.j ->> 'name'), 'kept', 'database');
    end if;
    if v_code is not null and v_code <> w.code then
      diffs := diffs || jsonb_build_object('field', 'الرقم الوظيفي', 'database', w.code, 'sheet', v_code, 'kept', 'database');
    end if;
    if w.iqama_no is distinct from v_iqama and v_iqama is not null and private.documents_clean_id(w.iqama_no) is null then
      columns := columns || jsonb_build_object('iqama_no', v_iqama);
    end if;
    for k, v in select * from jsonb_each_text(new_cols) loop
      old_v := nullif(btrim(cur ->> k), '');
      if v is null or v = old_v then continue; end if;
      -- القيم التلقائية في الجدول ليست معلومة تُقدَّم على قيمة موجودة
      if old_v is null then
        columns := columns || jsonb_build_object(k, v);
      else
        diffs := diffs || jsonb_build_object('field', labels ->> k, 'database', old_v, 'sheet', v, 'kept', case when keep_db then 'database' else 'sheet' end);
        if not keep_db then columns := columns || jsonb_build_object(k, v); end if;
      end if;
    end loop;
    if w.documents_hidden and not keep_db then columns := columns || '{"documents_hidden": false}'; end if;
    if w.active is false then notes := notes || 'غير نشط في نظام الفرق، فلن يظهر في برنامج الوثائق'::text; end if;
    if w.documents_hidden and keep_db then notes := notes || 'أُوقفت متابعته من قبل، فلن يظهر في برنامج الوثائق'::text; end if;

    row_no := x.n; target := w.code;
    report := jsonb_build_object('action', case when columns = '{}' then 'same' else 'update' end, 'name', w.name,
      'iqama', coalesce(v_iqama, w.iqama_no), 'code', w.code, 'differences', diffs, 'notes', to_jsonb(notes));
    return next;
  end loop;
end $$;

-- دون p_token: تقرير فقط، ولا يُكتب شيء. ومع الرمز الذي في التقرير: يُحفظ ما عُرض فيه بعينه.
create or replace function public.documents_import(p_data jsonb, p_token text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_plan     jsonb;
  v_shared   jsonb;
  v_token    text;
  v_import   bigint;
  v_settings boolean;
  v_count    bigint;
  v_max_old  bigint;
  v_max_new  bigint;
  v_report   jsonb;
  x          jsonb;
  w          public.workers;
begin
  perform private.require_role('manager');
  if jsonb_typeof(p_data -> 'workers') is distinct from 'array' or jsonb_array_length(p_data -> 'workers') = 0 then
    raise exception 'لا توجد سجلات عمال في الجدول.';
  end if;
  if p_token is not null then
    lock table public.workers, public.documents_shared_workers, public.documents_settings in share row exclusive mode;
  end if;

  select coalesce(jsonb_agg(to_jsonb(p) order by p.row_no), '[]') into v_plan from private.documents_plan(p_data -> 'workers') p;
  select coalesce(jsonb_agg(c.v), '[]') into v_shared
    from (select private.documents_shared_columns(e) as v from jsonb_array_elements(coalesce(p_data -> 'sharedWorkers', '[]')) e) c
   where not exists (select 1 from public.documents_shared_workers s where s.id = c.v ->> 'id')
     and not exists (select 1 from private.documents_import_rows d join private.documents_imports i on i.id = d.import_id
                      where d.kind = 'shared' and d.key = c.v ->> 'id' and i.undone_at is null); -- نُقل من قبل ثم حُذف
  if (select count(distinct e ->> 'id') <> count(*) from jsonb_array_elements(v_shared) e) then
    raise exception 'في العمالة المشاركة سجلان بالمعرّف نفسه.';
  end if;
  select s.updated_at is null and p_data ? 'settings' into v_settings from public.documents_settings s where s.id = 1;

  -- أرقام الجدول تدخل في تسلسل الأرقام الوظيفية، فيُنبَّه المدير إن قفز التسلسل
  select greatest((select max(split_part(t.code, '-', 1)::bigint) from public.workers t where t.code ~ '^[0-9]{1,15}-[AO]$'),
                  (select greatest(n.last_a, n.last_o) from private.employee_numbering n)) into v_max_old;
  select max(split_part(e ->> 'target', '-', 1)::bigint) into v_max_new
    from jsonb_array_elements(v_plan) e where e -> 'report' ->> 'action' = 'insert' and e ->> 'target' ~ '^[0-9]{1,15}-[AO]$';

  v_token := md5(v_plan::text || v_shared::text || v_settings::text || coalesce(p_data -> 'settings', 'null')::text);
  v_report := jsonb_build_object(
    'token', v_token,
    'rows', (select jsonb_agg(e -> 'report' order by (e ->> 'row_no')::bigint) from jsonb_array_elements(v_plan) e),
    'sharedNew', jsonb_array_length(v_shared), 'settings', v_settings,
    'onlyInDatabase', (select count(*) from public.workers t where t.active is not false and not t.documents_hidden
                        and not exists (select 1 from jsonb_array_elements(v_plan) e where e ->> 'target' = t.code)),
    'numberJump', case when v_max_new > coalesce(v_max_old, 0) then v_max_new end,
    'saved', p_token is not null);
  if p_token is null then
    return v_report;
  end if;
  if p_token <> v_token then
    raise exception 'تغيّرت البيانات بعد إعداد التقرير. أعد قراءة الجدول وراجع التقرير الجديد.';
  end if;

  insert into private.documents_imports (by) values (auth.uid()) returning id into v_import;

  -- ترتيب الجدول أولًا كما هو، وبعده بقية العمال بترتيبهم
  v_count := jsonb_array_length(v_plan);
  -- يرفض Supabase أي update بلا where عند الاستدعاء من الصفحة
  update public.workers t set documents_position = t.documents_position + v_count where t.documents_position is not null;
  for x in select e from jsonb_array_elements(v_plan) e where e -> 'report' ->> 'action' <> 'blocked' loop
    if x -> 'report' ->> 'action' = 'insert' then
      w := null;
      insert into public.workers (code, name) values (x ->> 'target', x -> 'columns' ->> 'name');
    else
      select * into w from public.workers t where t.code = x ->> 'target';
    end if;
    perform private.documents_write_worker(x ->> 'target', (x -> 'columns') || jsonb_build_object('documents_position', x -> 'row_no'), true);
    insert into private.documents_import_rows (import_id, kind, key, before, after)
    select v_import, 'worker', t.code, case when w.code is not null then to_jsonb(w) end, to_jsonb(t)
      from public.workers t where t.code = x ->> 'target';
  end loop;
  perform setval('public.workers_documents_position_seq', (select max(t.documents_position) from public.workers t));

  for x in select e from jsonb_array_elements(v_shared) e loop
    perform private.documents_write_shared(x);
    insert into private.documents_import_rows (import_id, kind, key, after)
    select v_import, 'shared', s.id, to_jsonb(s) from public.documents_shared_workers s where s.id = x ->> 'id';
  end loop;
  if v_settings then
    insert into private.documents_import_rows (import_id, kind, key, before, after)
    select v_import, 'settings', '1', to_jsonb(s), '{}' from public.documents_settings s;
    perform private.documents_write_settings(p_data -> 'settings');
    update private.documents_import_rows r set after = to_jsonb(s) from public.documents_settings s where r.import_id = v_import and r.kind = 'settings';
  end if;
  return v_report;
end $$;

-- التراجع عن آخر نقل. ما عُدّل بعد النقل من برنامج الوثائق يبقى كما هو ويُذكر في النتيجة
create or replace function public.documents_undo_import() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_import  bigint;
  r         record;
  w         public.workers;
  v_back    jsonb;
  v_used    boolean;
  t         record;
  restored  int := 0;
  removed   int := 0;
  kept      jsonb := '[]';
begin
  perform private.require_role('manager');
  select i.id into v_import from private.documents_imports i where i.undone_at is null order by i.id desc limit 1 for update;
  if v_import is null then
    raise exception 'لا يوجد نقل يمكن التراجع عنه.';
  end if;
  for r in select * from private.documents_import_rows d where d.import_id = v_import and d.kind = 'worker' loop
    select * into w from public.workers q where q.code = r.key for update;
    if not found then continue; end if;
    if w.documents_updated_at is distinct from (r.after ->> 'documents_updated_at')::timestamptz then
      kept := kept || jsonb_build_object('code', w.code, 'name', w.name, 'reason', 'عُدّل بعد النقل');
    elsif r.before is not null then
      -- يعود الحقل إلى قيمته السابقة إذا لم يغيّره أحد بعد النقل
      select coalesce(jsonb_object_agg(b.key, b.value), '{}') into v_back
        from jsonb_each(r.before) b
       where b.value is distinct from r.after -> b.key and to_jsonb(w) -> b.key is not distinct from r.after -> b.key
         and b.key <> 'documents_position';
      perform private.documents_write_worker(w.code, v_back, false);
      restored := restored + 1;
    else
      v_used := exists (select 1 from public.worker_requests q where q.employee_code = w.code);
      for t in select * from private.documents_worker_links() loop
        exit when v_used;
        execute format('select exists (select 1 from %s where %I::text = $1)', t.tbl, t.col) into v_used using w.code;
      end loop;
      if v_used then
        kept := kept || jsonb_build_object('code', w.code, 'name', w.name, 'reason', 'مستخدم في نظام الفرق');
      else
        delete from public.workers q where q.code = w.code;
        removed := removed + 1;
      end if;
    end if;
  end loop;

  delete from public.documents_shared_workers s using private.documents_import_rows d
   where d.import_id = v_import and d.kind = 'shared' and s.id = d.key and s.updated_at = (d.after ->> 'updated_at')::timestamptz;
  update public.documents_settings s
     set (sponsorships, serial_start, min_days, drive_master_url, updated_at, updated_by)
       = (select b.sponsorships, b.serial_start, b.min_days, b.drive_master_url, b.updated_at, b.updated_by
            from jsonb_populate_record(null::public.documents_settings, d.before) b)
    from private.documents_import_rows d
   where d.import_id = v_import and d.kind = 'settings' and s.updated_at = (d.after ->> 'updated_at')::timestamptz;
  update private.documents_imports i set undone_at = now() where i.id = v_import;
  return jsonb_build_object('restored', restored, 'removed', removed, 'kept', kept);
end $$;

-- 8) حذف البيانات التجريبية
-- الأمثلة المكتوبة داخل برنامج الوثائق نفسه، وقد تكون وصلت إلى الجدول ومنه إلى القاعدة. تُعرف بالاسم ورقم الإقامة معًا
create or replace function private.documents_is_sample(p_name text, p_iqama text) returns boolean
language sql immutable set search_path = '' as $$
  select exists (select 1 from (values
      ('أحمد محمود السالم', '2412345678'), ('محمد عبد الله القحطاني', '2498765432'), ('طارق حسين العمري', '2455667788'),
      ('سعيد راشد الدوسري', '2433445566'), ('خالد إبراهيم الزهراني', '2477889900'),
      ('عمر سليمان الحربي', '2488112233'), ('فيصل ناصر المطيري', '2499001122')) s (name, iqama)
    where s.iqama = private.documents_clean_id(p_iqama) and private.documents_name_key(s.name) = private.documents_name_key(p_name));
$$;

-- السجلات التي يمكن أن تكون تجريبية: كل ما لم يأت من جدول Google، والأمثلة المدمجة أينما كانت.
-- stamp بصمة لمحتوى السجل وما يرتبط به: لا يُحذف سجل تغيّر بعد عرضه
create or replace function private.documents_test_rows() returns table (key text, stamp text, item jsonb, code text, requests uuid[], photos text[])
language plpgsql stable set search_path = '' as $$
declare
  t       record;
  v_links jsonb := '[]';
  v_part  jsonb;
  v_label text;
begin
  for t in select * from private.documents_worker_links() loop
    v_label := case t.tbl::oid when 'public.worker_issues'::regclass then 'العهدة المستهلكة'
      when coalesce(to_regclass('public.daily_assignments')::oid, 0) then 'التوزيع اليومي'
      else (select c.relname from pg_catalog.pg_class c where c.oid = t.tbl) end;
    execute format('select coalesce(jsonb_agg(jsonb_build_object(''code'', q.c, ''table'', $1, ''count'', q.n, ''owned'', $2::boolean)), ''[]'')
                      from (select %I::text as c, count(*) as n from %s where %I is not null group by 1) q', t.col, t.tbl, t.col)
      into v_part using v_label, t.owned;
    v_links := v_links || v_part;
  end loop;

  return query
  with sheet as (
    select distinct d.key as code from private.documents_import_rows d join private.documents_imports i on i.id = d.import_id
     where d.kind = 'worker' and i.undone_at is null
  ), w as (
    select a.code, a.name, a.iqama_no, a.active, a.documents_updated_at, to_jsonb(a) as j, private.documents_is_sample(a.name, a.iqama_no) as sample,
           a.code in (select s.code from sheet s) as in_sheet
      from public.workers a
  ), req as (
    select b.*, to_jsonb(b) as j, private.documents_is_sample(b.name, b.iqama_no) as sample from public.worker_requests b
  ), all_rows as (
    select 'worker:' || w.code as key, 'worker' as kind, w.name, w.code, w.iqama_no, w.sample, w.active is false as inactive,
           coalesce(w.j ->> 'created_at', (select min(r.created_at)::text from req r where r.employee_code = w.code)) as at,
           case when exists (select 1 from req r where r.employee_code = w.code) then 'قُبل من طلب توظيف'
                when w.in_sheet then 'نُقل من الجدول' when w.documents_updated_at is not null then 'أُضيف أو عُدّل من برنامج الوثائق'
                else 'مسجّل في جدول العمال مباشرة' end as source,
           array(select r.id from req r where r.employee_code = w.code order by r.id) as requests,
           jsonb_build_array(w.j) || coalesce((select jsonb_agg(r.j order by r.id) from req r where r.employee_code = w.code), '[]') as content,
           (select coalesce(jsonb_agg(l - 'code' order by l ->> 'table'), '[]') from jsonb_array_elements(v_links) l where l ->> 'code' = w.code) as links
      from w where w.sample or not w.in_sheet
    union all
    select 'request:' || r.id, 'request', r.name, r.employee_code, r.iqama_no, r.sample, false, r.created_at::text,
           case r.status when 'new' then 'طلب توظيف ينتظر المحاسب' when 'rejected' then 'طلب توظيف مرفوض' else 'طلب توظيف مقبول، وسجل عامله غير موجود' end,
           array[r.id], jsonb_build_array(r.j), '[]'
      from req r where r.employee_code is null or not exists (select 1 from w where w.code = r.employee_code)
    union all
    select 'shared:' || s.id, 'shared', s.name, null, s.iqama_no, true, false, null, 'العمالة المشاركة', '{}', jsonb_build_array(to_jsonb(s)), '[]'
      from public.documents_shared_workers s where private.documents_is_sample(s.name, s.iqama_no)
  )
  select a.key, md5(a.content::text || a.links::text),
         jsonb_build_object('key', a.key, 'stamp', md5(a.content::text || a.links::text), 'kind', a.kind, 'name', a.name, 'code', a.code,
           'iqama', a.iqama_no, 'at', left(a.at, 10), 'source', a.source, 'inactive', a.inactive, 'sample', a.sample,
           'requests', case when a.kind = 'worker' then cardinality(a.requests) else 0 end, 'links', a.links, 'photos', cardinality(p.files),
           'hints', to_jsonb(array_remove(array[
             case when a.sample then 'من الأمثلة المدمجة في البرنامج' end,
             case when a.name ~* '(تجرب|تجريب|وهمي|اختبار|test|demo)' then 'في الاسم كلمة تدل على التجربة' end,
             case when private.documents_clean_id(a.iqama_no) !~ '^[12][0-9]{9}$' or private.documents_clean_id(a.iqama_no) ~ '([0-9])\1{5}' then 'رقم الإقامة غير معتاد' end,
             case when private.documents_clean_id(a.iqama_no) is null then 'بلا رقم إقامة' end], null))),
         a.code, a.requests, p.files
    from all_rows a cross join lateral (
      select coalesce(array_agg(distinct e.value), '{}') as files
        from jsonb_array_elements(a.content) c cross join lateral jsonb_each_text(c) e
       where a.kind <> 'shared' and e.key like '%\_photo' and coalesce(e.value, '') <> '') p
   order by a.sample desc, a.kind = 'request', a.at nulls last, a.key;
end $$;

-- عرض فقط، ولا يُكتب شيء
create or replace function public.documents_test_data() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_role('manager');
  if not exists (select 1 from private.documents_imports i where i.undone_at is null) then
    raise exception 'انقل بيانات الجدول إلى القاعدة أولًا، حتى يُعرف العمال الحقيقيون ويُستبعدوا من القائمة.';
  end if;
  return jsonb_build_object(
    'items', (select coalesce(jsonb_agg(r.item), '[]') from private.documents_test_rows() r),
    'protected', (select count(*) from public.workers w where not private.documents_is_sample(w.name, w.iqama_no)
                    and w.code in (select d.key from private.documents_import_rows d join private.documents_imports i on i.id = d.import_id
                                    where d.kind = 'worker' and i.undone_at is null)));
end $$;

-- يحذف السجلات المختارة وحدها، كلها أو لا شيء منها. الصور تُسجَّل للحذف، وتحذفها الصفحة عبر Storage
create or replace function public.documents_delete_test_data(p_items jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  x        record;
  t        record;
  v_rows   jsonb;
  v_data   jsonb;
  v_photos text[] := '{}';
  v_count  int := 0;
begin
  perform private.require_role('manager');
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'لم تختر أي سجل.';
  end if;
  if not exists (select 1 from private.documents_imports i where i.undone_at is null) then
    raise exception 'انقل بيانات الجدول إلى القاعدة أولًا. لم يُحذف شيء.';
  end if;
  lock table public.workers, public.worker_requests, public.documents_shared_workers in share row exclusive mode;

  for x in
    select r.*, e.value ->> 'key' as wanted, e.value ->> 'stamp' as seen
      from (select distinct i.value from jsonb_array_elements(p_items) i) e left join private.documents_test_rows() r on r.key = e.value ->> 'key'
  loop
    if x.key is null or x.stamp is distinct from x.seen then
      raise exception 'تغيّر أحد السجلات بعد عرضه (%). أعد عرض القائمة. لم يُحذف شيء.', coalesce(x.item ->> 'name', split_part(x.wanted, ':', 2));
    end if;
    if exists (select 1 from jsonb_array_elements(x.item -> 'links') l where not (l ->> 'owned')::boolean) then
      raise exception 'لا يمكن حذف %: سجله مستخدم في جدول %. لم يُحذف شيء.', x.item ->> 'name',
        (select l ->> 'table' from jsonb_array_elements(x.item -> 'links') l where not (l ->> 'owned')::boolean limit 1);
    end if;

    v_data := '{}';
    if x.item ->> 'kind' = 'shared' then
      with d as (delete from public.documents_shared_workers s where 'shared:' || s.id = x.key returning to_jsonb(s) as j)
      select jsonb_build_object('documents_shared_workers', jsonb_agg(d.j)) into v_data from d;
    else
      if x.item ->> 'kind' = 'worker' then
        for t in select l.* from private.documents_worker_links() l where l.owned loop
          execute format('with d as (delete from %s q where q.%I::text = $1 returning to_jsonb(q) as j) select jsonb_agg(d.j) from d', t.tbl, t.col)
            into v_rows using x.code;
          if v_rows is not null then v_data := v_data || jsonb_build_object(t.tbl::text, v_rows); end if;
        end loop;
      end if;
      with d as (delete from public.worker_onboarding o where o.request_id = any (x.requests) returning to_jsonb(o) as j)
      select v_data || jsonb_build_object('worker_onboarding', coalesce(jsonb_agg(d.j), '[]')) into v_data from d;
      with d as (delete from public.worker_requests r where r.id = any (x.requests) returning to_jsonb(r) as j)
      select v_data || jsonb_build_object('worker_requests', coalesce(jsonb_agg(d.j), '[]')) into v_data from d;
      if x.item ->> 'kind' = 'worker' then
        with d as (delete from public.workers w where w.code = x.code returning to_jsonb(w) as j)
        select v_data || jsonb_build_object('workers', jsonb_agg(d.j)) into v_data from d;
      end if;
      v_photos := v_photos || x.photos;
    end if;
    insert into private.documents_deleted (by, key, data) values (auth.uid(), x.key, v_data);
    v_count := v_count + 1;
  end loop;

  -- لا تُحذف صورة يستخدمها سجل باقٍ
  insert into private.pending_photo_deletions (file)
  select distinct f from unnest(v_photos) f
   where not exists (select 1 from public.workers w, jsonb_each_text(to_jsonb(w)) e where e.key like '%\_photo' and e.value = f)
     and not exists (select 1 from public.worker_requests r, jsonb_each_text(to_jsonb(r)) e where e.key like '%\_photo' and e.value = f)
  on conflict do nothing;
  return jsonb_build_object('deleted', v_count);
exception
  when foreign_key_violation then
    raise exception 'أحد السجلات المختارة مستخدم في جدول آخر من نظام الفرق، فلا يمكن حذفه. لم يُحذف شيء.';
end $$;

-- 9) صلاحيات استدعاء الأوامر (كل أمر يتحقق من الدور داخله أيضًا)
revoke all on all tables    in schema private from public, anon, authenticated;
revoke all on all sequences in schema private from public, anon, authenticated;
revoke all on all functions in schema private from public, anon, authenticated;
grant execute on function private.has_role(text), private.can_delete_photo(text) to authenticated;
revoke all on function public.documents_load(), public.documents_save(jsonb), public.documents_import(jsonb, text),
  public.documents_undo_import(), public.documents_test_data(), public.documents_delete_test_data(jsonb) from public, anon, authenticated;
grant execute on function public.documents_load(), public.documents_save(jsonb), public.documents_import(jsonb, text),
  public.documents_undo_import(), public.documents_test_data(), public.documents_delete_test_data(jsonb) to authenticated;

commit;

notify pgrst, 'reload schema';

-- 10) تقرير المراجعة (قراءة فقط)
select * from (
  select 1 as "م", 'الرابط العام لا يستطيع استخدام أوامر الوثائق' as "البند",
         case when count(*) = 6 and not bool_or(has_function_privilege('anon', p.oid, 'execute')) then 'سليم' else 'راجع' end as "الحالة"
  from pg_proc p where p.pronamespace = 'public'::regnamespace
   and p.proname in ('documents_load', 'documents_save', 'documents_import', 'documents_undo_import', 'documents_test_data', 'documents_delete_test_data')
  union all
  select 2, 'جدول العمال والجداول الجديدة مقفلة أمام القراءة المباشرة',
         case when bool_and(c.relrowsecurity) and not exists (select 1 from pg_policies p where p.schemaname = 'public'
                and p.tablename in ('workers', 'documents_shared_workers', 'documents_settings')) then 'سليم' else 'راجع' end
  from pg_class c where c.oid in ('public.workers'::regclass, 'public.documents_shared_workers'::regclass, 'public.documents_settings'::regclass)
  union all
  select 3, 'أعمدة الوثائق في جدول العمال', count(*) || ' من 8' from information_schema.columns
   where table_schema = 'public' and table_name = 'workers' and (column_name in ('blood_type', 'card_status', 'serial_letter') or column_name like 'documents\_%')
  union all
  select 4, 'عدد العمال الحاليين (لم تتغير بياناتهم)', count(*)::text from public.workers
  union all
  select 5, 'عدد المديرين', count(*)::text from private.staff_roles where role = 'manager'
  union all
  select 6, 'عدد مسؤولي الوثائق', count(*)::text from private.staff_roles where role = 'documents'
) report
order by 1;

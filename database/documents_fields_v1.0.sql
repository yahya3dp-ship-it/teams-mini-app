-- ============================================================
-- بيانات العمال الإضافية والاستيراد الذكي  |  documents_fields  |  الإصدار v1.0  |  2026-12-28
-- يُشغّل بعد documents_v1.2.sql. ولا يهم ترتيبه مع names_split_v1.0.sql و distribution_v2.0.sql و recruitment_v2.8.sql.
--
-- ما الذي يضيفه (لبرنامج الوثائق v3.5):
--   * عمود رقم الجواز، وعمود extra_fields للمعلومات التي لا خانة لها في جدول العمال (مثل: تاريخ الميلاد).
--   * جدول documents_fields: أسماء المعلومات الجديدة التي يضيفها المستخدم من ملفات Excel.
--   * حفظ ما يستورده البرنامج، مع إمكان التراجع عن آخر استيراد.
--
-- الصلاحيات:
--   * مسؤول الوثائق: يرى المعلومات ويستوردها، إلا الجوال والبريد الإلكتروني والسكن والراتب، وما يحدده المدير له وحده.
--   * لا تصل هذه المعلومات إلى لوحة التوزيع ولا إلى شاشة مسؤول التسكين.
--
-- تشغيل هذا الملف وحده لا يغيّر بيانات أي عامل ولا يحذف شيئًا، ولا يعدّل أي أمر من أوامر الملفات السابقة.
-- يمكن تشغيله أكثر من مرة، وإن حدث خطأ أُلغيت كل التعديلات.
-- ============================================================

begin;

do $$
begin
  if to_regprocedure('public.documents_save(jsonb)') is null or to_regprocedure('private.documents_worker_columns(jsonb,text)') is null
     or to_regprocedure('private.documents_write_worker(text,jsonb,boolean)') is null then
    raise exception 'شغّل documents_v1.2.sql أولًا. لم يُجرَ أي تعديل.';
  end if;
end $$;

-- 1) الأعمدة والجداول
alter table public.workers
  add column if not exists passport_no  text,
  add column if not exists extra_fields jsonb not null default '{}';
comment on column public.workers.passport_no  is 'رقم جواز السفر';
comment on column public.workers.extra_fields is 'معلومات إضافية أسماؤها في documents_fields، بصيغة {"x1": "القيمة"}';

create table if not exists public.documents_fields (
  id           bigint generated always as identity primary key,
  label        text not null check (label = btrim(label) and char_length(label) between 1 and 60),
  manager_only boolean not null default false,
  import_id    bigint,
  created_at   timestamptz not null default now(),
  created_by   uuid
);
comment on table  public.documents_fields              is 'أسماء المعلومات الإضافية عن العمال';
comment on column public.documents_fields.manager_only is 'لا يراها إلا المدير';
create unique index if not exists documents_fields_label_key on public.documents_fields (lower(private.documents_name_key(label)));

create table if not exists private.documents_field_imports (
  id        bigint generated always as identity primary key,
  at        timestamptz not null default now(),
  by        uuid,
  source    text not null,
  undone_at timestamptz
);
create table if not exists private.documents_field_import_rows (
  import_id bigint not null references private.documents_field_imports (id),
  code      text not null,
  before    jsonb not null, -- القيم التي تغيّرت وحدها
  after     jsonb not null,
  primary key (import_id, code)
);
comment on table private.documents_field_import_rows is 'القيم قبل الاستيراد الذكي وبعده، للتراجع';

alter table public.documents_fields enable row level security;
revoke all on public.documents_fields from public, anon, authenticated;

-- 2) كل المعلومات: ما له عمود في جدول العمال، وما أضافه المستخدم
create or replace function private.documents_field_list()
returns table (pos bigint, key text, col text, label text, kind text, manager_only boolean, custom boolean)
language sql stable set search_path = '' as $$
  select k.pos, k.key, k.col, k.label, k.kind, k.manager_only, false from (values
      (1,  'nationality',     'nationality',      'الجنسية',                     'text',   false),
      (2,  'passportNo',      'passport_no',      'رقم الجواز',                  'text',   false),
      (3,  'passportEnd',     'passport_end',     'نهاية الجواز',                'date',   false),
      (4,  'qualification',   'qualification',    'المؤهل',                      'text',   false),
      (5,  'iqamaProfession', 'iqama_profession', 'مهنة الإقامة',                'text',   false),
      (6,  'nameEn',          'name_en',          'الاسم بالإنجليزية',           'text',   false),
      (7,  'qiwaStart',       'qiwa_start',       'بداية عقد قوى',               'date',   false),
      (8,  'qiwaEnd',         'qiwa_end',         'نهاية عقد قوى',               'date',   false),
      (9,  'arrivalDate',     'arrival_date',     'موعد الوصول',                 'date',   false),
      (10, 'isDriver',        'is_driver',        'هل يقود السيارة؟',            'yesno',  false),
      (11, 'hasLicense',      'has_license',      'هل لديه رخصة قيادة؟',         'yesno',  false),
      (12, 'shoeSize',        'shoe_size',        'مقاس الحذاء',                 'text',   false),
      (13, 'uniformSize',     'uniform_size',     'مقاس الزي',                   'text',   false),
      (14, 'phone',           'phone',            'رقم الجوال',                  'text',   true),
      (15, 'email',           'email',            'البريد الإلكتروني',           'text',   true),
      (16, 'housing',         'housing_location', 'موقع السكن',                  'text',   true),
      (17, 'salary',          'salary',           'الراتب',                      'number', true)
    ) k (pos, key, col, label, kind, manager_only)
  union all
  select 100 + f.id, 'x' || f.id, 'x' || f.id, f.label, 'text', f.manager_only, true from public.documents_fields f;
$$;

-- سجل العامل في صورة واحدة: أعمدته، ومعها معلوماته الإضافية
create or replace function private.documents_field_state(w public.workers) returns jsonb
language sql stable set search_path = '' as $$
  select (to_jsonb(w) - array['extra_fields', 'documents_updated_at', 'documents_updated_by']) || w.extra_fields;
$$;

-- يكتب المعلومات المذكورة في p_values وحدها، وأعمدة الوثائق إن وُجدت فيها
create or replace function private.documents_field_write(p_code text, p_values jsonb) returns void
language plpgsql set search_path = '' as $$
begin
  perform private.documents_write_worker(p_code, p_values, true);
  update public.workers w
     set (nationality, passport_no, passport_end, qualification, iqama_profession, name_en, qiwa_start, qiwa_end, arrival_date,
          is_driver, has_license, shoe_size, uniform_size, phone, email, housing_location, salary)
       = (select n.nationality, n.passport_no, n.passport_end, n.qualification, n.iqama_profession, n.name_en, n.qiwa_start, n.qiwa_end, n.arrival_date,
                 n.is_driver, n.has_license, n.shoe_size, n.uniform_size, n.phone, n.email, n.housing_location, n.salary
            from jsonb_populate_record(w, p_values) n),
         extra_fields = jsonb_strip_nulls(w.extra_fields || (select coalesce(jsonb_object_agg(e.key, e.value), '{}')
                                                               from jsonb_each(p_values) e where e.key ~ '^x[0-9]+$'))
   where w.code = p_code;
end $$;

-- يتحقق من القيمة، ويعيدها كما تُحفظ. الفارغ يعني حذف القيمة
create or replace function private.documents_field_value(p_label text, p_kind text, p_value text) returns text
language plpgsql immutable set search_path = '' as $$
declare
  v text := nullif(btrim(p_value), '');
begin
  if v is null then return null; end if;
  if char_length(v) > 500 then raise exception '%: النص أطول من 500 حرف. لم يُحفظ شيء.', p_label; end if;
  if p_kind = 'date' and not private.documents_date_ok(v) then
    raise exception '%: تاريخ غير صحيح (%). اكتب التاريخ الميلادي. لم يُحفظ شيء.', p_label, v;
  elsif p_kind = 'yesno' and v not in ('نعم', 'لا') then
    raise exception '%: القيمة يجب أن تكون نعم أو لا (%). لم يُحفظ شيء.', p_label, v;
  elsif p_kind = 'number' and v !~ '^[0-9]{1,9}(\.[0-9]{1,2})?$' then
    raise exception '%: رقم غير صحيح (%). لم يُحفظ شيء.', p_label, v;
  end if;
  return v;
end $$;

-- 3) القراءة: المعلومات التي يحق للحساب رؤيتها
create or replace function public.documents_fields_load() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_manager boolean := private.has_role('manager');
begin
  perform private.require_role('documents');
  return jsonb_build_object(
    'isManager', v_manager,
    'fields', (select jsonb_agg(jsonb_build_object('key', f.key, 'label', f.label, 'kind', f.kind, 'managerOnly', f.manager_only, 'custom', f.custom) order by f.pos)
                 from private.documents_field_list() f where v_manager or not f.manager_only),
    'values', (select coalesce(jsonb_object_agg(v.code, v.data), '{}') from (
        select w.code, jsonb_object_agg(f.key, s.data ->> f.col) as data
          from public.workers w
         cross join lateral (select private.documents_field_state(w) as data) s
          join private.documents_field_list() f on (v_manager or not f.manager_only) and coalesce(s.data ->> f.col, '') <> ''
         where w.active is not false and not w.documents_hidden
         group by w.code) v),
    -- من لا يظهر في البرنامج، حتى يُذكر سبب عدم استيراد بياناته
    'others', (select coalesce(jsonb_agg(o.item), '[]') from (
        select jsonb_build_object('iqama', private.documents_clean_id(w.iqama_no), 'reason', case when w.active is false then 'inactive' else 'hidden' end) as item
          from public.workers w where (w.active is false or w.documents_hidden) and private.documents_clean_id(w.iqama_no) is not null
        union all
        select jsonb_build_object('iqama', private.documents_clean_id(r.iqama_no), 'reason', 'request')
          from public.worker_requests r where r.status = 'new' and private.documents_clean_id(r.iqama_no) is not null) o),
    'lastImport', (select jsonb_build_object('id', i.id, 'at', i.at, 'source', i.source, 'workers', (select count(*) from private.documents_field_import_rows r where r.import_id = i.id))
                     from private.documents_field_imports i
                    where i.undone_at is null and (v_manager or i.by = auth.uid()) order by i.id desc limit 1));
end $$;

-- 4) الحفظ. كل شيء أو لا شيء.
-- p_data: {source, newFields: [{ref, label, managerOnly}], add: [عامل بصيغة برنامج الوثائق], changes: [{code, fields: {key: {old, new}}}]}
-- old: القيمة التي راجعها المستخدم. إن تغيّرت بعد ذلك رُفض الحفظ، فلا يُستبدل شيء لم يره.
create or replace function public.documents_fields_save(p_data jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  core constant text[] := array['name', 'iqamaEnd', 'ajeerEnd', 'secCoEnd', 'bloodType', 'cardStatus', 'sponsorship', 'role', 'serialLetter', 'firstIssue', 'driveUrl', 'notes'];
  v_manager boolean := private.has_role('manager');
  v_import  bigint;
  v_refs    jsonb := '{}';
  v_core    jsonb;
  v_added   text[];
  x         jsonb;
  c         record;
  f         record;
  w         public.workers;
  v_id      bigint;
  v_key     text;
  v_now     text;
  v_corep   jsonb;
  v_values  jsonb;
  v_before  jsonb;
  v_after   jsonb;
  v_workers int := 0;
  v_count   int := 0;
begin
  perform private.require_role('documents');
  lock table public.workers in share row exclusive mode;
  if nullif(btrim(p_data ->> 'source'), '') is not null then
    insert into private.documents_field_imports (by, source) values (auth.uid(), left(btrim(p_data ->> 'source'), 200)) returning id into v_import;
  end if;

  for x in select value from jsonb_array_elements(coalesce(p_data -> 'newFields', '[]')) loop
    if (x ->> 'managerOnly')::boolean and not v_manager then
      raise exception 'لا يملك هذا الحساب صلاحية إضافة معلومة خاصة بالمدير.';
    end if;
    if coalesce(btrim(x ->> 'label'), '') = '' then raise exception 'اكتب اسم المعلومة الجديدة. لم يُحفظ شيء.'; end if;
    if exists (select 1 from private.documents_field_list() l where lower(private.documents_name_key(l.label)) = lower(private.documents_name_key(x ->> 'label'))) then
      raise exception 'المعلومة «%» موجودة من قبل، وقد تكون خاصة بالمدير. لم يُحفظ شيء.', x ->> 'label';
    end if;
    insert into public.documents_fields (label, manager_only, import_id, created_by)
    values (btrim(x ->> 'label'), coalesce((x ->> 'managerOnly')::boolean, false), v_import, auth.uid()) returning id into v_id;
    v_refs := v_refs || jsonb_build_object(x ->> 'ref', 'x' || v_id);
  end loop;

  v_added := array(select private.documents_clean_id(e ->> 'empId') from jsonb_array_elements(coalesce(p_data -> 'add', '[]')) e);
  if cardinality(v_added) > 0 then
    perform public.documents_save(jsonb_build_object('add', p_data -> 'add'));
  end if;

  select coalesce(jsonb_object_agg(e ->> 'empId', e), '{}') into v_core from jsonb_array_elements(public.documents_load() -> 'workers') e;

  for x in select value from jsonb_array_elements(coalesce(p_data -> 'changes', '[]')) loop
    select * into w from public.workers t where t.code = x ->> 'code';
    if not found or not v_core ? w.code then
      raise exception 'العامل ذو الرقم الوظيفي % غير موجود في برنامج الوثائق. حدّث الصفحة وأعد الاستيراد. لم يُحفظ شيء.', x ->> 'code';
    end if;
    v_before := private.documents_field_state(w);
    v_corep  := '{}';
    v_values := '{}';
    for c in select e.key, e.value from jsonb_each(x -> 'fields') e loop
      v_key := coalesce(v_refs ->> c.key, c.key);
      if v_key = any (core) then
        v_now := coalesce(v_core -> w.code ->> v_key, '');
        v_corep := v_corep || jsonb_build_object(v_key, c.value -> 'new');
      else
        select * into f from private.documents_field_list() l where l.key = v_key;
        if not found or (f.manager_only and not v_manager) then
          raise exception 'إحدى المعلومات غير متاحة لهذا الحساب. حدّث الصفحة وأعد المحاولة. لم يُحفظ شيء.';
        end if;
        v_now := coalesce(v_before ->> f.col, '');
        v_values := v_values || jsonb_build_object(f.col, private.documents_field_value(f.label, f.kind, c.value ->> 'new'));
      end if;
      -- من أُضيف في هذا الحفظ نفسه لا قيمة سابقة له (وقد يُفصل اسمه الإنجليزي تلقائيًا عند إضافته)
      if w.code <> all (v_added) and btrim(v_now) is distinct from btrim(coalesce(c.value ->> 'old', '')) then
        raise exception 'تغيّرت بيانات العامل % بعد عرضها. أعد المراجعة. لم يُحفظ شيء.', w.code;
      end if;
    end loop;
    perform private.documents_field_write(w.code, private.documents_worker_columns(v_corep, w.designation) || v_values);

    select private.documents_field_state(t) into v_after from public.workers t where t.code = w.code;
    select coalesce(jsonb_object_agg(k.key, v_before -> k.key), '{}'), coalesce(jsonb_object_agg(k.key, v_after -> k.key), '{}')
      into v_before, v_after
      from (select jsonb_object_keys(v_before || v_after) as key) k where v_before -> k.key is distinct from v_after -> k.key;
    if v_after <> '{}' then
      v_workers := v_workers + 1;
      v_count := v_count + (select count(*) from jsonb_object_keys(v_after));
      if v_import is not null then
        insert into private.documents_field_import_rows (import_id, code, before, after) values (v_import, w.code, v_before, v_after);
      end if;
    end if;
  end loop;
  return jsonb_build_object('workers', v_workers, 'values', v_count, 'added', cardinality(v_added));
exception
  when unique_violation then
    raise exception 'إحدى القيم مسجّلة لعامل آخر، أو تكرر العامل نفسه. لم يُحفظ شيء.';
  when check_violation or invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow then
    raise exception 'إحدى القيم غير مقبولة. لم يُحفظ شيء.';
end $$;

-- 5) التراجع عن آخر استيراد. ما عُدّل بعده يبقى كما هو، ومن أُضيف من العمال لا يُحذف
create or replace function public.documents_fields_undo(p_id bigint) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_last    record;
  r         record;
  v_now     jsonb;
  v_back    jsonb;
  v_restored int := 0;
  v_kept    int := 0;
begin
  perform private.require_role('documents');
  lock table public.workers in share row exclusive mode;
  select * into v_last from private.documents_field_imports i
   where i.undone_at is null and (private.has_role('manager') or i.by = auth.uid()) order by i.id desc limit 1 for update;
  if not found or v_last.id <> p_id then
    raise exception 'هذا ليس آخر استيراد. حدّث الصفحة ثم أعد المحاولة. لم يتغيّر شيء.';
  end if;
  perform set_config('names_split.off', 'on', true); -- يعود الاسم كما كان تمامًا
  for r in select * from private.documents_field_import_rows d where d.import_id = p_id loop
    select private.documents_field_state(t) into v_now from public.workers t where t.code = r.code;
    if not found then continue; end if;
    select coalesce(jsonb_object_agg(a.key, coalesce(r.before -> a.key, 'null')), '{}') into v_back
      from jsonb_each(r.after) a where v_now -> a.key is not distinct from a.value;
    v_kept := v_kept + (select count(*) from jsonb_each(r.after) a where v_now -> a.key is distinct from a.value);
    v_restored := v_restored + (select count(*) from jsonb_object_keys(v_back));
    if v_back <> '{}' then perform private.documents_field_write(r.code, v_back); end if;
  end loop;
  perform set_config('names_split.off', '', true);
  delete from public.documents_fields f
   where f.import_id = p_id and not exists (select 1 from public.workers t where t.extra_fields ? ('x' || f.id));
  update private.documents_field_imports i set undone_at = now() where i.id = p_id;
  return jsonb_build_object('restored', v_restored, 'kept', v_kept);
end $$;

-- 6) الصلاحيات
revoke all on private.documents_field_imports, private.documents_field_import_rows from public, anon, authenticated;
revoke all on all sequences in schema private from public, anon, authenticated;
revoke all on sequence public.documents_fields_id_seq from public, anon, authenticated;
revoke all on function private.documents_field_list(), private.documents_field_state(public.workers), private.documents_field_write(text, jsonb),
  private.documents_field_value(text, text, text) from public, anon, authenticated;
revoke all on function public.documents_fields_load(), public.documents_fields_save(jsonb), public.documents_fields_undo(bigint) from public, anon, authenticated;
grant execute on function public.documents_fields_load(), public.documents_fields_save(jsonb), public.documents_fields_undo(bigint) to authenticated;

commit;

notify pgrst, 'reload schema';

-- 7) تقرير المراجعة (قراءة فقط)
select * from (
  select 1 as "م", 'الرابط العام لا يستطيع استخدام أوامر البيانات الإضافية' as "البند",
         case when count(*) = 3 and not bool_or(has_function_privilege('anon', p.oid, 'execute')) then 'سليم' else 'راجع' end as "الحالة"
  from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('documents_fields_load', 'documents_fields_save', 'documents_fields_undo')
  union all
  select 2, 'جدول أسماء المعلومات مقفل أمام القراءة المباشرة',
         case when c.relrowsecurity and not exists (select 1 from pg_policies p where p.schemaname = 'public' and p.tablename = 'documents_fields') then 'سليم' else 'راجع' end
  from pg_class c where c.oid = 'public.documents_fields'::regclass
  union all
  select 3, 'عدد المعلومات المتاحة للاستيراد', count(*)::text from private.documents_field_list()
  union all
  select 4, 'عدد العمال الحاليين (لم تتغير بياناتهم)', count(*)::text from public.workers
) report
order by 1;

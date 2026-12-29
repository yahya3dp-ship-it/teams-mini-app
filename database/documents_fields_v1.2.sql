-- ============================================================
-- بيانات العمال الإضافية والاستيراد الذكي  |  documents_fields  |  الإصدار v1.2  |  2026-12-28
-- يُشغّل بعد documents_v1.2.sql. ولا يهم ترتيبه مع names_split_v1.0.sql و distribution_v2.0.sql و recruitment_v2.8.sql.
--
-- الجديد في v1.2 (يحل محل v1.1، ويُشغّل فوقه مباشرة، وتبقى البيانات المستوردة كما هي):
--   * يُضاف من الملف كل عامل له رقم إقامة أو رقم جواز، ولو لم تصدر إقامته بعد، ويُربط العامل المسجّل بأي منهما.
--   * اقتراح الرقم الوظيفي التالي لمن ليس له رقم في الملف، بالترقيم نفسه الذي يستخدمه المحاسب.
--   * تحديث بيانات العامل غير النشط والعامل الموقوفة متابعته، دون تغيير حالته إلا باختيار المستخدم.
--   * التراجع عن الاستيراد يحذف من أضافهم من العمال، إلا من عُدّل أو استُخدم في جدول آخر بعد ذلك.
--
-- ما الذي يضيفه (لبرنامج الوثائق v3.9):
--   * عمود رقم الجواز، وعمود extra_fields للمعلومات التي لا خانة لها في جدول العمال (مثل: تاريخ الميلاد).
--   * جدول documents_fields: أسماء المعلومات الجديدة التي يضيفها المستخدم من ملفات Excel.
--   * حفظ ما يستورده البرنامج، مع إمكان التراجع عن آخر استيراد.
--
-- الصلاحيات:
--   * مسؤول الوثائق: يرى المعلومات ويستوردها، إلا ما يخص المدير: الجوال والبريد الإلكتروني والسكن والراتب والمديونية والتقييم
--     وملاحظات نظام الفرق والوظيفة وصفة المشرف، والخانات التي لا يعرفها هذا الملف، وما يحدده المدير له وحده.
--   * لا تصل هذه المعلومات إلى لوحة التوزيع ولا إلى شاشة مسؤول التسكين.
--
-- تشغيل هذا الملف وحده لا يغيّر بيانات أي عامل ولا يحذف شيئًا، ولا يعدّل أي أمر من أوامر الملفات السابقة.
-- يمكن تشغيله أكثر من مرة، وإن حدث خطأ أُلغيت كل التعديلات.
-- ============================================================

begin;

do $$
begin
  if to_regprocedure('public.documents_save(jsonb)') is null or to_regprocedure('private.documents_worker_columns(jsonb,text)') is null
     or to_regprocedure('private.documents_write_worker(text,jsonb,boolean)') is null or to_regprocedure('private.documents_worker_links()') is null
     or to_regclass('private.employee_numbering') is null then
    raise exception 'شغّل recruitment_v2.5.sql و documents_v1.2.sql أولًا. لم يُجرَ أي تعديل.';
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
-- معلومة نُقلت قيمها إلى خانة أصلية فلم تعد تظهر. القيمة رقم الاستيراد الذي أخفاها، وصفر إن لم يُسجَّل
alter table public.documents_fields add column if not exists hidden_by bigint;
drop index if exists public.documents_fields_label_key;
create unique index documents_fields_label_key on public.documents_fields (lower(private.documents_name_key(label))) where hidden_by is null;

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
-- عامل أضافه هذا الاستيراد. after فيه سجله كاملًا كما أُضيف
alter table private.documents_field_import_rows add column if not exists added boolean not null default false;
comment on table private.documents_field_import_rows is 'القيم قبل الاستيراد الذكي وبعده، للتراجع';

alter table public.documents_fields enable row level security;
revoke all on public.documents_fields from public, anon, authenticated;

-- 2) كل المعلومات: خانات جدول العمال كما هي في القاعدة الآن، وما أضافه المستخدم
-- نوع الإخراج تغيّر عن v1.0، فتُحذف الدالة ثم تُنشأ
drop function if exists private.documents_field_list();
create function private.documents_field_list()
returns table (pos bigint, key text, col text, label text, kind text, manager_only boolean, custom boolean, options text[])
language sql stable set search_path = '' as $$
  with known (pos, key, col, label, kind, manager_only) as (values
      (1,  'nationality',     'nationality',      'الجنسية',                     null,     false),
      (2,  'passportNo',      'passport_no',      'رقم الجواز',                  null,     false),
      (3,  'passportEnd',     'passport_end',     'نهاية الجواز',                null,     false),
      (4,  'qualification',   'qualification',    'المؤهل',                      null,     false),
      (5,  'iqamaProfession', 'iqama_profession', 'مهنة الإقامة',                null,     false),
      (6,  'nameEn',          'name_en',          'الاسم بالإنجليزية',           null,     false),
      (7,  'qiwaStart',       'qiwa_start',       'بداية عقد قوى',               null,     false),
      (8,  'qiwaEnd',         'qiwa_end',         'نهاية عقد قوى',               null,     false),
      (9,  'arrivalDate',     'arrival_date',     'موعد الوصول',                 null,     false),
      (10, 'isDriver',        'is_driver',        'هل يقود السيارة؟',            'yesno',  false),
      (11, 'hasLicense',      'has_license',      'هل لديه رخصة قيادة؟',         'yesno',  false),
      (12, 'electrical',      'electrical_experience', 'هل عمل في الكهرباء سابقًا؟', 'yesno', false),
      (13, 'crafts',          'crafts',           'الحِرَف التي يتقنها',          null,     false),
      (14, 'craftOther',      'craft_other',      'حرفة أخرى',                   null,     false),
      (15, 'shoeSize',        'shoe_size',        'مقاس الحذاء',                 null,     false),
      (16, 'uniformSize',     'uniform_size',     'مقاس الزي',                   null,     false),
      (17, 'job',             'job',              'الوظيفة',                     null,     true),
      (18, 'isSupervisor',    'is_supervisor',    'هل هو مشرف؟',                 'yesno',  true),
      (19, 'phone',           'phone',            'رقم الجوال',                  null,     true),
      (20, 'email',           'email',            'البريد الإلكتروني',           null,     true),
      (21, 'housing',         'housing_location', 'موقع السكن',                  null,     true),
      (22, 'salary',          'salary',           'الراتب',                      null,     true),
      (23, 'debtAmount',      'debt_amount',      'مبلغ المديونية',              null,     true),
      (24, 'debtReason',      'debt_reason',      'سبب المديونية',               null,     true),
      (25, 'rating',          'rating',           'التقييم',                     null,     true),
      (26, 'teamNotes',       'notes',            'ملاحظات نظام الفرق',          null,     true)
  ), cols as (
    select a.attname::text as col, a.attnum, t.typname::text as typ, col_description(a.attrelid, a.attnum) as note,
           case when t.typtype = 'e' then array(select e.enumlabel::text from pg_catalog.pg_enum e where e.enumtypid = t.oid order by e.enumsortorder)
                else (select array(select m[1] from regexp_matches(pg_get_constraintdef(c.oid), '''((?:[^'']|'''')*)''::', 'g') m where m[1] <> '')
                        from pg_catalog.pg_constraint c
                       where c.conrelid = a.attrelid and c.contype = 'c' and c.conkey = array[a.attnum]
                         and pg_get_constraintdef(c.oid) ~ ('^CHECK \(\(\(?"?' || a.attname || '"?\)?(::text)? = ANY \(+ARRAY\[[^]]*\]\)?(::text\[\])?\)+$') limit 1) end as options
      from pg_catalog.pg_attribute a join pg_catalog.pg_type t on t.oid = a.atttypid
     where a.attrelid = 'public.workers'::regclass and a.attnum > 0 and not a.attisdropped
       and a.attidentity = '' and a.attgenerated = ''
       and (t.typname in ('text', 'varchar', 'bpchar', 'date', 'bool', 'numeric', 'int2', 'int4', 'int8', 'float4', 'float8', '_text') or t.typtype = 'e')
       -- ما يعرفه برنامج الوثائق أصلًا، وما يديره النظام بنفسه
       and a.attname not in ('id', 'code', 'name', 'iqama_no', 'designation', 'sponsorship_type', 'first_issue', 'iqama_end', 'ajeer_end', 'sceco_card_end',
             'drive_link', 'blood_type', 'card_status', 'serial_letter', 'documents_notes', 'documents_hidden', 'documents_position', 'active')
       and a.attname not like '%\_photo' and a.attname !~ '(_by|_at|_token)$'
       -- المراجع إلى جداول أخرى والأرقام التلقائية لا تُكتب من ملف
       and not exists (select 1 from pg_catalog.pg_constraint c where c.conrelid = a.attrelid and c.contype in ('f', 'p') and a.attnum = any (c.conkey))
       and not exists (select 1 from pg_catalog.pg_attrdef d where d.adrelid = a.attrelid and d.adnum = a.attnum and pg_get_expr(d.adbin, d.adrelid) like 'nextval(%')
  )
  select coalesce(k.pos, 50) * 1000 + c.attnum, coalesce(k.key, 'c_' || c.col), c.col,
         coalesce(k.label, nullif(left(btrim(regexp_replace(c.note, '\s*\([^)]*\)\s*$', '')), 60), ''), replace(c.col, '_', ' ')),
         coalesce(case when c.typ <> 'bool' then k.kind end,
           case when c.typ = 'date' then 'date' when c.typ = 'bool' then 'yesno' when c.typ = '_text' then 'list'
                when c.typ in ('int2', 'int4', 'int8') then 'integer' when c.typ in ('numeric', 'float4', 'float8') then 'number'
                when c.options <@ array['نعم', 'لا'] and cardinality(c.options) > 0 then 'yesno' when cardinality(c.options) > 0 then 'choice' else 'text' end),
         coalesce(k.manager_only, true), false, case when cardinality(c.options) > 0 then c.options end
    from cols c left join known k on k.col = c.col
  union all
  select 1000000 + f.id, 'x' || f.id, 'x' || f.id, f.label, 'text', f.manager_only, true, null from public.documents_fields f where f.hidden_by is null;
$$;

-- القيمة نصًا كما يعرضها البرنامج
create or replace function private.documents_field_text(p_value jsonb) returns text
language sql immutable set search_path = '' as $$
  select case jsonb_typeof(p_value) when 'boolean' then case when p_value = 'true' then 'نعم' else 'لا' end
    when 'array' then (select string_agg(e.v, '، ' order by e.i) from jsonb_array_elements_text(p_value) with ordinality e (v, i))
    else p_value #>> '{}' end;
$$;

-- سجل العامل في صورة واحدة: أعمدته، ومعها معلوماته الإضافية
create or replace function private.documents_field_state(w public.workers) returns jsonb
language sql stable set search_path = '' as $$
  select (to_jsonb(w) - array['extra_fields', 'documents_updated_at', 'documents_updated_by']) || w.extra_fields;
$$;

-- يكتب المعلومات المذكورة في p_values وحدها، وأعمدة الوثائق إن وُجدت فيها
create or replace function private.documents_field_write(p_code text, p_values jsonb) returns void
language plpgsql set search_path = '' as $$
declare
  v_set text;
begin
  perform private.documents_write_worker(p_code, p_values, true);
  select string_agg(format('%1$I = n.%1$I', l.col), ', ') into v_set from private.documents_field_list() l where not l.custom and p_values ? l.col;
  if v_set is not null then
    execute format('update public.workers w set %s from jsonb_populate_record(null::public.workers, $1) n where w.code = $2', v_set) using p_values, p_code;
  end if;
  update public.workers w
     set extra_fields = jsonb_strip_nulls(w.extra_fields || (select jsonb_object_agg(e.key, e.value) from jsonb_each(p_values) e where e.key ~ '^x[0-9]+$'))
   where w.code = p_code and exists (select 1 from jsonb_object_keys(p_values) k where k ~ '^x[0-9]+$');
end $$;

-- يتحقق من القيمة، ويعيدها كما تُحفظ. الفارغ يعني حذف القيمة
drop function if exists private.documents_field_value(text, text, text);
create or replace function private.documents_field_value(p_label text, p_kind text, p_value text, p_options text[], p_col text) returns jsonb
language plpgsql stable set search_path = '' as $$
declare
  v     text := nullif(btrim(p_value), '');
  v_max int;
begin
  if v is null then return 'null'; end if;
  if char_length(v) > 500 then raise exception '%: النص أطول من 500 حرف. لم يُحفظ شيء.', p_label; end if;
  if p_kind = 'date' and not private.documents_date_ok(v) then
    raise exception '%: تاريخ غير صحيح (%). اكتب التاريخ الميلادي. لم يُحفظ شيء.', p_label, v;
  elsif p_kind = 'yesno' and v not in ('نعم', 'لا') then
    raise exception '%: القيمة يجب أن تكون نعم أو لا (%). لم يُحفظ شيء.', p_label, v;
  elsif p_kind = 'integer' and v !~ '^[0-9]{1,9}$' then
    raise exception '%: المطلوب رقم صحيح (%). لم يُحفظ شيء.', p_label, v;
  elsif p_kind = 'choice' and v <> all (p_options) then
    raise exception '%: القيمة (%) غير مقبولة. المقبول: %. لم يُحفظ شيء.', p_label, v, array_to_string(p_options, '، ');
  elsif p_kind = 'number' and v !~ '^[0-9]{1,9}(\.[0-9]{1,2})?$' then
    raise exception '%: رقم غير صحيح (%). لم يُحفظ شيء.', p_label, v;
  end if;
  if p_kind = 'list' then
    return (select jsonb_agg(btrim(e.v)) from regexp_split_to_table(v, '[,،]') e (v) where btrim(e.v) <> '');
  end if;
  select case when t.typname = 'varchar' then a.atttypmod - 4 when t.typname = 'bool' then -1 end into v_max
    from pg_catalog.pg_attribute a join pg_catalog.pg_type t on t.oid = a.atttypid
   where a.attrelid = 'public.workers'::regclass and a.attname = p_col;
  if v_max = -1 then return to_jsonb(v = 'نعم'); end if;
  if v_max > 0 and char_length(v) > v_max then raise exception '%: النص أطول من % حرفًا (%). لم يُحفظ شيء.', p_label, v_max, v; end if;
  return to_jsonb(v);
end $$;

-- بيانات العامل بصيغة برنامج الوثائق، كما في documents_load
create or replace function private.documents_core_item(w public.workers) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_build_object('empId', w.code, 'name', coalesce(nullif(btrim(w.name), ''), w.name_en, ''), 'iqama', coalesce(w.iqama_no, ''),
    'serialLetter', coalesce(nullif(w.serial_letter, ''), 'C'),
    'role', case when btrim(w.designation) = 'إداري' then 'admin' else 'worker' end,
    'sponsorship', case when coalesce(btrim(w.sponsorship_type), '') in ('', 'على الكفالة') then 'كفالة المؤسسة' else btrim(w.sponsorship_type) end,
    'firstIssue', coalesce(btrim(w.first_issue) = 'نعم', false),
    'iqamaEnd', coalesce(w.iqama_end::text, ''), 'ajeerEnd', coalesce(w.ajeer_end::text, ''), 'secCoEnd', coalesce(w.sceco_card_end::text, ''),
    'driveUrl', coalesce(w.drive_link, ''), 'notes', coalesce(w.documents_notes, ''), 'bloodType', coalesce(w.blood_type, ''),
    'cardStatus', coalesce(w.card_status, 'active'));
$$;

-- الرقم التالي لكل نوع كفالة (A على الكفالة، O خارجية)، بالحساب نفسه في approve_worker_request
create or replace function private.documents_next_codes() returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_object_agg(k.letter, 1 + coalesce(greatest(
      case when coalesce(n.separate, false) then case k.letter when 'A' then n.last_a else n.last_o end else greatest(n.last_a, n.last_o) end,
      (select max(split_part(w.code, '-', 1)::bigint) from public.workers w
        where w.code ~ '^[0-9]{1,15}-[AO]$' and (not coalesce(n.separate, false) or right(w.code, 1) = k.letter))), 0))
    || jsonb_build_object('separate', coalesce(bool_or(n.separate), false))
    from (values ('A'), ('O')) k (letter) left join private.employee_numbering n on n.id = 1;
$$;

-- 3) القراءة: المعلومات التي يحق للحساب رؤيتها
create or replace function public.documents_fields_load() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_manager boolean := private.has_role('manager');
begin
  perform private.require_role('documents');
  return jsonb_build_object(
    'isManager', v_manager,
    'fields', (select jsonb_agg(jsonb_build_object('key', f.key, 'label', f.label, 'kind', f.kind, 'managerOnly', f.manager_only, 'custom', f.custom,
                    'col', f.col, 'options', f.options) order by f.pos)
                 from private.documents_field_list() f where v_manager or not f.manager_only),
    'values', (select coalesce(jsonb_object_agg(v.code, v.data), '{}') from (
        select w.code, jsonb_object_agg(f.key, private.documents_field_text(s.data -> f.col)) as data
          from public.workers w
         cross join lateral (select private.documents_field_state(w) as data) s
          join private.documents_field_list() f on (v_manager or not f.manager_only) and coalesce(private.documents_field_text(s.data -> f.col), '') <> ''
         group by w.code) v),
    'next', private.documents_next_codes(),
    -- من لا يظهر في البرنامج، حتى يُعرف عند الاستيراد فلا يُضاف مرة أخرى
    'others', (select coalesce(jsonb_agg(o.item), '[]') from (
        select private.documents_core_item(w) || jsonb_build_object('reason', case when w.active is false then 'inactive' else 'hidden' end) as item
          from public.workers w where w.active is false or w.documents_hidden
        union all
        select jsonb_build_object('iqama', private.documents_clean_id(r.iqama_no), 'reason', 'request')
          from public.worker_requests r where r.status = 'new' and private.documents_clean_id(r.iqama_no) is not null) o),
    'lastImport', (select jsonb_build_object('id', i.id, 'at', i.at, 'source', i.source, 'workers', (select count(*) from private.documents_field_import_rows r where r.import_id = i.id))
                     from private.documents_field_imports i
                    where i.undone_at is null and (v_manager or i.by = auth.uid()) order by i.id desc limit 1));
end $$;

-- 4) الحفظ. كل شيء أو لا شيء.
-- p_data: {source, retire: مفتاح المعلومة المنقولة، newFields: [{ref, label, managerOnly}], add: [عامل بصيغة برنامج الوثائق], show: [رقم وظيفي تُستأنف متابعته], changes: [{code, fields: {key: {old, new}}}]}
-- old: القيمة التي راجعها المستخدم. إن تغيّرت بعد ذلك رُفض الحفظ، فلا يُستبدل شيء لم يره.
create or replace function public.documents_fields_save(p_data jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  core constant text[] := array['name', 'iqama', 'iqamaEnd', 'ajeerEnd', 'secCoEnd', 'bloodType', 'cardStatus', 'sponsorship', 'role', 'serialLetter', 'firstIssue', 'driveUrl', 'notes'];
  v_manager boolean := private.has_role('manager');
  v_import  bigint;
  v_refs    jsonb := '{}';
  v_core    jsonb;
  v_added   text[] := '{}';
  v_code    text;
  v_other   text;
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
    if exists (select 1 from private.documents_field_list() l where lower(private.documents_name_key(x ->> 'label')) in (lower(private.documents_name_key(l.label)), l.col, replace(l.col, '_', ''))) then
      raise exception 'المعلومة «%» موجودة من قبل، وقد تكون خاصة بالمدير. لم يُحفظ شيء.', x ->> 'label';
    end if;
    insert into public.documents_fields (label, manager_only, import_id, created_by)
    values (btrim(x ->> 'label'), coalesce((x ->> 'managerOnly')::boolean, false), v_import, auth.uid()) returning id into v_id;
    v_refs := v_refs || jsonb_build_object(x ->> 'ref', 'x' || v_id);
  end loop;

  -- عامل له طلب توظيف لم يُقبل بعد يُضاف أيضًا، لأن المستخدم اختار ذلك في المراجعة
  for x in select value from jsonb_array_elements(coalesce(p_data -> 'add', '[]')) loop
    v_code := private.documents_clean_id(x ->> 'empId');
    if v_code is null or char_length(v_code) > 30 then raise exception 'اكتب الرقم الوظيفي للعامل %. لم يُحفظ شيء.', x ->> 'name'; end if;
    if exists (select 1 from public.workers t where t.code = v_code) then
      raise exception 'الرقم الوظيفي % مستخدم لعامل آخر. اختر الملف من جديد ليُقترح رقم آخر. لم يُحفظ شيء.', v_code;
    end if;
    select t.code into v_other from public.workers t where private.documents_clean_id(t.iqama_no) = private.documents_clean_id(x ->> 'iqama') limit 1;
    if found then raise exception 'رقم الإقامة % مسجّل بالرقم الوظيفي %. أعد المراجعة. لم يُحفظ شيء.', x ->> 'iqama', v_other; end if;
    insert into public.workers (code, name) values (v_code, btrim(x ->> 'name'));
    perform private.documents_write_worker(v_code, private.documents_worker_columns(x, null), true);
    v_added := v_added || v_code;
  end loop;

  select coalesce(jsonb_object_agg(t.code, private.documents_core_item(t)), '{}') into v_core from public.workers t;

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
        v_now := coalesce(private.documents_field_text(v_before -> f.col), '');
        v_values := v_values || jsonb_build_object(f.col, private.documents_field_value(f.label, f.kind, c.value ->> 'new', f.options, f.col));
      end if;
      if v_key = 'iqama' then
        select t.code into v_other from public.workers t where t.code <> w.code and private.documents_clean_id(t.iqama_no) = private.documents_clean_id(c.value ->> 'new') limit 1;
        if found then raise exception 'رقم الإقامة % مسجّل بالرقم الوظيفي %. أعد المراجعة. لم يُحفظ شيء.', c.value ->> 'new', v_other; end if;
      end if;
      -- من أُضيف في هذا الحفظ نفسه لا قيمة سابقة له (وقد يُفصل اسمه الإنجليزي تلقائيًا عند إضافته)
      if w.code <> all (v_added) and btrim(v_now) is distinct from btrim(coalesce(c.value ->> 'old', '')) then
        raise exception 'تغيّرت بيانات العامل % بعد عرضها. أعد المراجعة. لم يُحفظ شيء.', w.code;
      end if;
    end loop;
    perform private.documents_field_write(w.code, private.documents_worker_columns(v_corep, w.designation) || v_values
      || case when coalesce(p_data -> 'show', '[]') ? w.code then '{"documents_hidden": false}' else '{}' end::jsonb);

    select private.documents_field_state(t) into v_after from public.workers t where t.code = w.code;
    select coalesce(jsonb_object_agg(k.key, v_before -> k.key), '{}'), coalesce(jsonb_object_agg(k.key, v_after -> k.key), '{}')
      into v_before, v_after
      from (select jsonb_object_keys(v_before || v_after) as key) k where v_before -> k.key is distinct from v_after -> k.key;
    if v_after <> '{}' then
      v_workers := v_workers + 1;
      v_count := v_count + (select count(*) from jsonb_object_keys(v_after));
      if v_import is not null and w.code <> all (v_added) then
        insert into private.documents_field_import_rows (import_id, code, before, after) values (v_import, w.code, v_before, v_after);
      end if;
    end if;
  end loop;

  if v_import is not null then
    insert into private.documents_field_import_rows (import_id, code, before, after, added)
    select v_import, t.code, '{}', private.documents_field_state(t), true from public.workers t where t.code = any (v_added);
  end if;

  -- معلومة نُقلت كل قيمها إلى خانة أصلية: لا تظهر بعد الآن، وتعود بالتراجع. وإن بقيت لها قيمة بقيت ظاهرة
  update public.documents_fields d set hidden_by = coalesce(v_import, 0)
   where 'x' || d.id = p_data ->> 'retire' and d.hidden_by is null and (v_manager or not d.manager_only)
     and not exists (select 1 from public.workers t where t.extra_fields ? ('x' || d.id));
  return jsonb_build_object('workers', v_workers, 'values', v_count, 'added', cardinality(v_added));
exception
  when unique_violation then
    raise exception 'إحدى القيم مسجّلة لعامل آخر، أو تكرر العامل نفسه. لم يُحفظ شيء.';
  when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or string_data_right_truncation then
    raise exception 'إحدى القيم غير مقبولة. لم يُحفظ شيء.';
end $$;

-- 5) التراجع عن آخر استيراد. ما عُدّل بعده يبقى كما هو. ومن أضافه من العمال يُحذف، إلا من عُدّل أو استُخدم في جدول آخر بعده
create or replace function public.documents_fields_undo(p_id bigint) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_last    record;
  r         record;
  v_now     jsonb;
  v_back    jsonb;
  v_restored int := 0;
  v_kept    int := 0;
  v_removed int := 0;
  v_stay    text[] := '{}';
  v_used    boolean;
  l         record;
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
    if r.added then
      v_used := v_now is distinct from r.after;
      for l in select * from private.documents_worker_links() loop
        exit when v_used;
        execute format('select exists (select 1 from %s q where q.%I::text = $1)', l.tbl, l.col) into v_used using r.code;
      end loop;
      if v_used or exists (select 1 from public.worker_requests q where q.employee_code = r.code) then
        v_stay := v_stay || r.code;
      else
        delete from public.workers t where t.code = r.code;
        v_removed := v_removed + 1;
      end if;
      continue;
    end if;
    select coalesce(jsonb_object_agg(a.key, coalesce(r.before -> a.key, 'null')), '{}') into v_back
      from jsonb_each(r.after) a where coalesce(v_now -> a.key, 'null') = a.value; -- القيمة المحذوفة تُسجَّل null
    v_kept := v_kept + (select count(*) from jsonb_each(r.after) a where coalesce(v_now -> a.key, 'null') <> a.value);
    v_restored := v_restored + (select count(*) from jsonb_object_keys(v_back));
    if v_back <> '{}' then perform private.documents_field_write(r.code, v_back); end if;
  end loop;
  perform set_config('names_split.off', '', true);
  delete from public.documents_fields f
   where f.import_id = p_id and not exists (select 1 from public.workers t where t.extra_fields ? ('x' || f.id));
  update public.documents_fields f set hidden_by = null
   where f.hidden_by = p_id and not exists (select 1 from public.documents_fields g where g.hidden_by is null
           and lower(private.documents_name_key(g.label)) = lower(private.documents_name_key(f.label)));
  update private.documents_field_imports i set undone_at = now() where i.id = p_id;
  return jsonb_build_object('restored', v_restored, 'kept', v_kept, 'removed', v_removed, 'stay', to_jsonb(v_stay));
end $$;

-- 6) الصلاحيات
revoke all on private.documents_field_imports, private.documents_field_import_rows from public, anon, authenticated;
revoke all on all sequences in schema private from public, anon, authenticated;
revoke all on sequence public.documents_fields_id_seq from public, anon, authenticated;
revoke all on function private.documents_field_list(), private.documents_field_state(public.workers), private.documents_field_write(text, jsonb),
  private.documents_field_value(text, text, text, text[], text), private.documents_field_text(jsonb),
  private.documents_core_item(public.workers), private.documents_next_codes() from public, anon, authenticated;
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
  select 4, 'خانات لا يعرفها الملف، تظهر للمدير وحده', coalesce(string_agg(l.label, '، ' order by l.pos), 'لا يوجد') from private.documents_field_list() l where l.key like 'c\_%'
  union all
  select 5, 'معلومات أُضيفت من ملفات Excel', coalesce(string_agg(l.label, '، ' order by l.pos), 'لا يوجد') from private.documents_field_list() l where l.custom
  union all
  select 6, 'الرقم الوظيفي التالي المقترح', (n.j ->> 'A') || '-A' || '، ' || (n.j ->> 'O') || '-O' from (select private.documents_next_codes() as j) n
  union all
  select 7, 'عدد العمال الحاليين (لم تتغير بياناتهم)', count(*)::text from public.workers
) report
order by 1;

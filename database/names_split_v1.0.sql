-- ============================================================
-- فصل الأسماء العربية عن الإنجليزية  |  names_split  |  الإصدار v1.0  |  2026-12-28
-- يُشغّل بعد documents_v1.2.sql و distribution_v1.0.sql.
--
-- الخطوة 1: تشغيل هذا الملف. لا يغيّر اسم أي عامل، ويعرض في آخره ما سيتغيّر (قبل وبعد).
-- الخطوة 2: بعد مراجعة المعاينة، ينفّذ هذا السطر الفصل:
--     select * from private.names_apply() limit 1000;
-- للتراجع عن الفصل:
--     select * from private.names_undo() limit 1000;
--
-- القواعد:
--   * الحروف العربية في خانة name، والإنجليزية في خانة name_en. لا ترجمة ولا اختراع لاسم ناقص.
--   * الخانة التي فيها الاسمان معًا تُفصل إذا كان كل جزء كلمتين فأكثر، وإلا بقيت كما هي للمراجعة.
--   * إذا وُجد اسمان مختلفان باللغة نفسها فلا يتغيّر شيء، ويظهر العامل للمراجعة.
--   * من ليس له اسم عربي تبقى خانته العربية فارغة، وتعرض البرامج اسمه الإنجليزي.
--   * كل اسم يُضاف أو يُعدّل بعد تشغيل الملف يُفصل تلقائيًا.
--
-- * يمكن تشغيل الملف أكثر من مرة، وإن حدث خطأ أُلغيت كل التعديلات.
-- * إن أُعيد تشغيل documents أو distribution بعده فأعد تشغيل هذا الملف.
-- ============================================================

begin;

do $$
declare
  v text;
begin
  if (select count(*) from information_schema.columns where table_schema = 'public' and table_name = 'workers' and column_name in ('code', 'name', 'name_en')) <> 3 then
    raise exception 'جدول العمال تنقصه خانات الأسماء. شغّل recruitment_v2.5.sql أولًا. لم يُجرَ أي تعديل.';
  end if;
  if to_regprocedure('private.documents_plan(jsonb)') is null or to_regprocedure('private.documents_test_rows()') is null
     or to_regprocedure('public.distribution_load(date)') is null then
    raise exception 'شغّل documents_v1.2.sql و distribution_v1.0.sql أولًا. لم يُجرَ أي تعديل.';
  end if;
  -- الخانة العربية ستكون فارغة عند من ليس له اسم عربي، فلا يصح أن تمنع ذلك قاعدة قديمة على الجدول
  select string_agg(x.d, ' ، ') into v from (
    select c.conname || ': ' || pg_get_constraintdef(c.oid) as d
      from pg_constraint c join pg_attribute a on a.attrelid = c.conrelid and a.attnum = any (c.conkey)
     where c.conrelid = 'public.workers'::regclass and c.contype = 'c' and a.attname in ('name', 'name_en')
    union
    select i.indexrelid::regclass::text || ': ' || pg_get_indexdef(i.indexrelid)
      from pg_index i where i.indrelid = 'public.workers'::regclass and i.indisunique and pg_get_indexdef(i.indexrelid) ~ '\mname\M') x;
  if v is not null then
    raise exception 'على خانة الاسم قاعدة قد تمنع الفصل: %. لم يُجرَ أي تعديل.', v;
  end if;
end $$;

-- 1) قراءة الاسم: الجزء العربي والجزء الإنجليزي. clear = false: لا يمكن فصله بأمان
create or replace function private.name_parts(p text, out ar text, out en text, out clear boolean)
language plpgsql immutable set search_path = '' as $$
declare
  a   constant text := '\u0620-\u065F\u0670-\u06D3\u06D5-\u06DC\u06FA-\u06FF\u0750-\u077F\u08A0-\u08FF\uFB50-\uFDFF\uFE70-\uFEFC';
  e   constant text := 'A-Za-z\u00C0-\u00D6\u00D8-\u00F6\u00F8-\u024F';
  sep constant text := '[-[:space:]/|\\()\[\]{},;:_.\u060C\u061B\u2013\u2014]*';
  run_a constant text := '([' || a || ']+(?:[- .''\u2019]+[' || a || ']+)*)';
  run_e constant text := '([' || e || ']+(?:[- .''\u2019]+[' || e || ']+)*)';
  s   text;
  m   text[];
begin
  -- علامات الاتجاه والمسافات غير المرئية تأتي مع النسخ من الجداول
  s := regexp_replace(coalesce(p, ''), '[\u200B-\u200F\u202A-\u202E\u2060-\u2069\uFEFF]', '', 'g');
  s := btrim(regexp_replace(replace(s, U&'\00A0', ' '), '[[:space:]]+', ' ', 'g'));
  clear := true;
  if s = '' then return; end if;
  if regexp_replace(s, '[' || a || e || ']', '', 'g') ~ '[^\u0001-\u007F\u060C\u061B\u0660-\u0669\u06F0-\u06F9\u2013\u2014\u2018\u2019]' then
    clear := false; -- حروف لغة أخرى
  elsif s ~ ('[' || a || ']') and s ~ ('[' || e || ']') then
    m := regexp_match(s, '^' || sep || run_a || sep || run_e || sep || '$');
    if m is null then
      m := regexp_match(s, '^' || sep || run_e || sep || run_a || sep || '$');
      m := array[m[2], m[1]];
    end if;
    -- كلمة واحدة في لغة قد تكون بقية الاسم نفسه، مثل: أحمد KHAN
    clear := coalesce(m[1] ~ ' ' and m[2] ~ ' ', false);
    if clear then ar := m[1]; en := m[2]; end if;
  elsif s ~ ('[' || a || ']') then ar := s;
  elsif s ~ ('[' || e || ']') then en := s;
  else clear := false;
  end if;
end $$;

-- 2) الخانتان معًا. status: ok صحيح، change يُفصل، review يبقى كما هو للمراجعة
create or replace function private.names_split(p_name text, p_name_en text, out name text, out name_en text, out status text, out reason text)
language plpgsql immutable set search_path = '' as $$
declare
  n record;
  e record;
begin
  name := p_name; name_en := p_name_en; status := 'ok';
  select * into n from private.name_parts(p_name);
  select * into e from private.name_parts(p_name_en);
  if not n.clear or not e.clear then
    status := 'review'; reason := 'لا يمكن تحديد لغة الاسم أو فصله بأمان';
  elsif n.en is null and e.ar is null then
    return;
  elsif private.documents_name_key(n.ar) <> private.documents_name_key(e.ar) and n.ar is not null and e.ar is not null then
    status := 'review'; reason := 'اسمان عربيان مختلفان في الخانتين';
  elsif lower(private.documents_name_key(n.en)) <> lower(private.documents_name_key(e.en)) and n.en is not null and e.en is not null then
    status := 'review'; reason := 'اسمان إنجليزيان مختلفان في الخانتين';
  else
    status := 'change';
    name := coalesce(n.ar, e.ar, '');
    name_en := coalesce(e.en, n.en);
  end if;
end $$;

-- الاسم الذي تعرضه البرامج: العربي، فإن كان فارغًا فالإنجليزي
create or replace function private.worker_name(p_name text, p_name_en text) returns text
language sql immutable set search_path = '' as $$
  select coalesce(nullif(btrim(p_name), ''), p_name_en, '');
$$;

-- هل p هو الاسم المكتوب في الخانتين قبل فصله؟ حتى لا يُعدّ الاسم نفسه مختلفًا عند إعادة قراءة جدول Google
create or replace function private.is_split_name(p text, p_name text, p_name_en text) returns boolean
language sql immutable set search_path = '' as $$
  select coalesce((select q.clear and lower(private.documents_name_key(q.en)) = lower(private.documents_name_key(p_name_en))
                      and (q.ar is null or private.documents_name_key(q.ar) = private.documents_name_key(p_name))
                     from private.name_parts(p) q where q.en is not null), false);
$$;

-- 3) الفصل التلقائي لكل اسم يُضاف أو يُعدّل
create or replace function private.split_worker_name() returns trigger
language plpgsql set search_path = '' as $$
declare
  t record;
  s record;
begin
  if current_setting('names_split.off', true) = 'on' then return new; end if;
  if tg_op = 'UPDATE' then
    if new.name is not distinct from old.name and new.name_en is not distinct from old.name_en then return new; end if;
    -- عُدّلت خانة واحدة: ما كُتب يذهب إلى خانة لغته، ويبقى الاسم باللغة الأخرى
    if new.name_en is not distinct from old.name_en then
      select * into t from private.name_parts(new.name);
      if t.clear and t.en is not null then
        new.name := coalesce(t.ar, (select q.ar from private.name_parts(old.name) q where q.clear and q.en is null), '');
        new.name_en := t.en;
      end if;
      return new;
    elsif new.name is not distinct from old.name then
      select * into t from private.name_parts(new.name_en);
      if t.clear and t.ar is not null then
        new.name_en := coalesce(t.en, (select q.en from private.name_parts(old.name_en) q where q.clear and q.ar is null));
        new.name := t.ar;
      end if;
      return new;
    end if;
  end if;
  select * into s from private.names_split(new.name, new.name_en);
  if s.status = 'change' then
    new.name := s.name;
    new.name_en := s.name_en;
  end if;
  return new;
end $$;
drop trigger if exists split_worker_name on public.workers;
create trigger split_worker_name before insert or update of name, name_en on public.workers
  for each row execute function private.split_worker_name();

-- 4) المعاينة والتنفيذ والتراجع. تُستدعى من SQL Editor وحده
create table if not exists private.names_split_log (
  id          bigint generated always as identity primary key,
  at          timestamptz not null default now(),
  code        text not null,
  name        text,
  name_en     text,
  new_name    text,
  new_name_en text,
  undone_at   timestamptz
);
comment on table private.names_split_log is 'الأسماء قبل الفصل وبعده، للتراجع';

create or replace function private.names_preview()
returns table ("الرقم الوظيفي" text, "النتيجة" text, "العربي الآن" text, "الإنجليزي الآن" text, "العربي بعد" text, "الإنجليزي بعد" text)
language sql stable set search_path = '' as $$
  with x as (
    select w.code::text as code, w.name::text as n, w.name_en::text as e, s.*
      from public.workers w cross join lateral private.names_split(w.name, w.name_en) s (new_n, new_e, status, reason)
  ), r as (
    select 0 as o, 'المجموع: ' || count(*) as code,
           'سيُفصل: ' || count(*) filter (where status = 'change') || '، للمراجعة: ' || count(*) filter (where status = 'review')
             || '، صحيح: ' || count(*) filter (where status = 'ok') as result,
           null as n, null as e, null as new_n, null as new_e from x
    union all
    select case status when 'review' then 1 else 2 end, code,
           case status when 'review' then 'للمراجعة، لن يتغيّر: ' || reason else 'سيُفصل' end, n, e, new_n, new_e
      from x where status <> 'ok'
  )
  select r.code, r.result, r.n, r.e, r.new_n, r.new_e from r order by r.o, r.code;
$$;

create or replace function private.names_apply()
returns table ("الرقم الوظيفي" text, "النتيجة" text, "العربي" text, "الإنجليزي" text)
language plpgsql set search_path = '' as $$
declare
  v_at    timestamptz := clock_timestamp();
  v_count int;
begin
  lock table public.workers in share row exclusive mode;
  insert into private.names_split_log (at, code, name, name_en, new_name, new_name_en)
  select v_at, w.code, w.name, w.name_en, s.name, s.name_en
    from public.workers w cross join lateral private.names_split(w.name, w.name_en) s where s.status = 'change';
  get diagnostics v_count = row_count;
  perform set_config('names_split.off', 'on', true);
  update public.workers w set name = l.new_name, name_en = l.new_name_en
    from private.names_split_log l where l.at = v_at and l.code = w.code;
  perform set_config('names_split.off', '', true);
  return query
    select 'المجموع'::text, 'فُصل: ' || v_count, null::text, null::text
    union all
    (select w.code::text, 'للمراجعة، لم يتغيّر: ' || s.reason, w.name::text, w.name_en::text
       from public.workers w cross join lateral private.names_split(w.name, w.name_en) s where s.status = 'review' order by w.code)
    union all
    (select l.code, 'فُصل', l.new_name, l.new_name_en from private.names_split_log l where l.at = v_at order by l.code);
end $$;

-- يعيد كل اسم إلى ما كان عليه قبل آخر فصل، إلا اسمًا عُدّل بعده
create or replace function private.names_undo()
returns table ("الرقم الوظيفي" text, "النتيجة" text, "العربي" text, "الإنجليزي" text)
language plpgsql set search_path = '' as $$
declare
  v_at timestamptz := (select max(l.at) from private.names_split_log l where l.undone_at is null);
begin
  lock table public.workers in share row exclusive mode;
  perform set_config('names_split.off', 'on', true);
  return query
    with back as (
      update public.workers w set name = l.name, name_en = l.name_en from private.names_split_log l
       where l.at = v_at and l.code = w.code and w.name is not distinct from l.new_name and w.name_en is not distinct from l.new_name_en
      returning w.code::text as code, w.name::text as n, w.name_en::text as e)
    select 'المجموع'::text, 'عاد إلى ما كان عليه: ' || (select count(*) from back), null::text, null::text
    union all
    (select b.code, 'عاد إلى ما كان عليه', b.n, b.e from back b order by b.code);
  perform set_config('names_split.off', '', true);
  update private.names_split_log l set undone_at = now() where l.at = v_at;
end $$;

-- 5) البرامج تعرض الاسم الإنجليزي لمن ليس له اسم عربي.
-- يُستبدل موضع الاسم وحده في الأوامر الحالية، وإن اختلف أمر عن المتوقع توقف الملف ولم يتغيّر شيء
do $$
declare
  x     record;
  v_def text;
begin
  for x in select * from (values
    ('public.documents_load()', 1, $q$'empId', w.code, 'name', w.name,$q$, $q$'empId', w.code, 'name', private.worker_name(w.name, w.name_en),$q$),
    ('public.documents_undo_import()', 2, $q$'code', w.code, 'name', w.name,$q$, $q$'code', w.code, 'name', private.worker_name(w.name, w.name_en),$q$),
    ('private.documents_test_rows()', 1, $q$select a.code, a.name, a.iqama_no,$q$, $q$select a.code, private.worker_name(a.name, a.name_en) as name, a.iqama_no,$q$),
    ('public.distribution_load(date)', 1, $q$'code', w.code, 'name', w.name,$q$, $q$'code', w.code, 'name', private.worker_name(w.name, w.name_en),$q$),
    ('public.distribution_load(date)', 1, $q$order by w.name, w.code)$q$, $q$order by private.worker_name(w.name, w.name_en), w.code)$q$),
    ('private.documents_plan(jsonb)', 2, $q$v_code, by_code.name)$q$, $q$v_code, private.worker_name(by_code.name, by_code.name_en))$q$),
    ('private.documents_plan(jsonb)', 1, $q$private.documents_name_key(x.j ->> 'name') <> private.documents_name_key(by_code.name) then$q$,
      $q$private.documents_name_key(x.j ->> 'name') <> private.documents_name_key(by_code.name) and not private.is_split_name(x.j ->> 'name', by_code.name, by_code.name_en) then$q$),
    ('private.documents_plan(jsonb)', 1, $q$<> regexp_replace(btrim(w.name), '\s+', ' ', 'g') then$q$,
      $q$<> regexp_replace(btrim(w.name), '\s+', ' ', 'g') and not private.is_split_name(x.j ->> 'name', w.name, w.name_en) then$q$),
    ('private.documents_plan(jsonb)', 1, $q$'field', 'الاسم', 'database', w.name,$q$, $q$'field', 'الاسم', 'database', private.worker_name(w.name, w.name_en),$q$),
    ('private.documents_plan(jsonb)', 1, $q$else 'update' end, 'name', w.name,$q$, $q$else 'update' end, 'name', private.worker_name(w.name, w.name_en),$q$)
  ) v (fn, times, old_text, new_text) loop
    v_def := pg_get_functiondef(x.fn::regprocedure);
    if (char_length(v_def) - char_length(replace(v_def, x.new_text, ''))) / char_length(x.new_text) = x.times then continue; end if; -- عُدّل من قبل
    if (char_length(v_def) - char_length(replace(v_def, x.old_text, ''))) / char_length(x.old_text) <> x.times then
      raise exception 'الأمر % مختلف عن المتوقع. لم يُجرَ أي تعديل.', x.fn;
    end if;
    execute replace(v_def, x.old_text, x.new_text);
  end loop;
end $$;

comment on column public.workers.name    is 'الاسم بالعربية. فارغ إن لم يُعرف، ويُفصل تلقائيًا عن الإنجليزي';
comment on column public.workers.name_en is 'الاسم بالإنجليزية. يُفصل تلقائيًا عن العربي';

revoke all on private.names_split_log from public, anon, authenticated;
revoke all on all sequences in schema private from public, anon, authenticated;
revoke all on function private.name_parts(text), private.names_split(text, text), private.worker_name(text, text),
  private.is_split_name(text, text, text), private.split_worker_name(), private.names_preview(), private.names_apply(), private.names_undo()
  from public, anon, authenticated;

commit;

-- 6) المعاينة (قراءة فقط): لم يتغيّر أي اسم بعد
select * from private.names_preview() limit 1000;

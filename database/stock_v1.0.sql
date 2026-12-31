-- ============================================================
-- لوحة توزيع الفرق: المخزون  |  stock  |  الإصدار v1.0  |  2026-12-31
-- يُشغّل مرة واحدة من SQL Editor في قاعدة نظام الفرق، بعد distribution_v3.1.sql و staff_editor_v1.0.sql.
--
-- ما الذي يضيفه:
--   * stock_items: الأصناف، ونوع كل صنف (أداة مستهلكة، مادة بلا رجيع، مادة لها رجيع)، ووحدته، والحد الأدنى لرصيده.
--   * stock_entries: كمية واحدة لكل (يوم، جهة، صنف، نوع حركة). فإعادة إدخال الكمية تصححها ولا تجمعها.
--     والجهة: المستودع، أو فرقة، أو مشرف.
--   * أمران للصفحة: stock_load للعرض، و stock_save للحفظ. ولا يفتحهما إلا المدير ومدير المشرفين.
--
-- طريقة الحساب:
--   رصيد المستودع = آخر جرد + الوارد (مشترى أو من شركة الكهرباء) − المصروف + المُعاد إليه من الجديد، بعد يوم الجرد. والجرد يُحسب في نهاية يومه.
--   ما مع الفرقة أو المشرف = المصروف له − المستهلك − المُعاد + ما أخذه من غيره − ما أعطاه لغيره.
--   والمستهلك من التقرير اليدوي، وإن لم يُسجَّل تقرير لليوم فمن بلاغات الجهاز.
--   الأدوات المستهلكة لا تظهر في التقارير، فتُعد مستهلكة عند صرفها.
--   الرجيع هو السكراب المفكوك من الموقع، وله رصيد مستقل عن الجديد: الرجيع في المستودع = المستلم − المُسلَّم لشركة الكهرباء.
--   والمتبقي منه عند الفرقة = المستهلك من المواد التي لها رجيع − الرجيع المستلم منها.
--
-- لا يحذف هذا الملف شيئًا، ولا يعدّل الجداول السابقة، ومنها items و stock_movements و team_reports و report_tasks.
-- يمكن تشغيله أكثر من مرة، وإن حدث خطأ أُلغيت كل التعديلات.
-- ============================================================

begin;

do $$
begin
  if to_regprocedure('private.require_distribution()') is null or to_regclass('public.daily_teams') is null
     or to_regprocedure('private.refuse_delete()') is null then
    raise exception 'شغّل distribution_v3.1.sql ثم staff_editor_v1.0.sql أولًا. لم يُجرَ أي تعديل.';
  end if;
end $$;

-- 1) الجداول
create table if not exists public.stock_items (
  code       text primary key,
  name       text not null check (btrim(name) <> '' and char_length(name) <= 120),
  type       text not null default '' check (type in ('', 'tool', 'material', 'returnable')),
  unit       text not null default '' check (char_length(unit) <= 30),
  min_qty    numeric(14, 3) check (min_qty >= 0),
  active     boolean not null default true,
  created_at timestamptz not null default now()
);
create unique index if not exists stock_items_name_key on public.stock_items (lower(name));
comment on table  public.stock_items         is 'أصناف المستهلكات في المستودع';
comment on column public.stock_items.type    is 'tool أداة مستهلكة، material مادة بلا رجيع، returnable مادة لها رجيع (فارغ = لم يُحدَّد، ويُعامل كمادة بلا رجيع)';
comment on column public.stock_items.min_qty is 'الحد الأدنى للرصيد (فارغ = لم يُحدَّد)';

create table if not exists public.stock_entries (
  work_date  date not null,
  holder     text not null default '',
  to_holder  text not null default '',
  item_code  text not null references public.stock_items (code) on update cascade,
  kind       text not null check (kind in ('count', 'bought', 'company', 'issued', 'used_report', 'used_device', 'returned', 'scrap', 'scrap_out', 'transfer')),
  qty        numeric(14, 3) check (qty >= 0),
  updated_at timestamptz not null default now(),
  updated_by uuid,
  primary key (work_date, holder, to_holder, item_code, kind),
  check (kind not in ('count', 'bought', 'company', 'scrap_out') or holder = ''),
  check (kind not in ('used_report', 'used_device', 'transfer') or holder <> ''),
  check ((kind = 'transfer') = (to_holder <> '') and holder <> to_holder or kind <> 'transfer' and to_holder = '')
);
create index if not exists stock_entries_item_idx on public.stock_entries (item_code, work_date);
comment on table  public.stock_entries           is 'كميات المخزون: سطر واحد لكل يوم وجهة وصنف ونوع حركة';
comment on column public.stock_entries.holder    is 'رمز الفرقة أو المشرف. فارغ = المستودع نفسه، أو مصروف لم تُذكر جهته';
comment on column public.stock_entries.to_holder is 'الجهة التي أخذت الكمية، في المناولة فقط';
comment on column public.stock_entries.kind      is 'count جرد، bought وارد مشترى، company وارد منصرف من شركة الكهرباء، issued مصروف، used_report مستهلك في التقرير اليدوي، used_device مستهلك في بلاغات الجهاز، returned جديد أُعيد إلى المستودع، scrap رجيع مستلم (سكراب مفكوك من الموقع)، scrap_out رجيع سُلّم لشركة الكهرباء، transfer مناولة بين الفرق والمشرفين';
comment on column public.stock_entries.qty       is 'فارغ = أُلغيت الكمية بعد إدخالها';

alter table public.stock_items   enable row level security;
alter table public.stock_entries enable row level security;
revoke all on public.stock_items, public.stock_entries from public, anon, authenticated;
drop trigger if exists a_refuse_delete on public.stock_items;
create trigger a_refuse_delete before delete on public.stock_items for each row execute function private.refuse_delete();
drop trigger if exists a_refuse_delete on public.stock_entries;
create trigger a_refuse_delete before delete on public.stock_entries for each row execute function private.refuse_delete();

-- 2) العرض
create or replace function public.stock_load(p_from date, p_to date, p_day date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_today date := (now() at time zone 'Asia/Riyadh')::date;
begin
  perform private.require_distribution();
  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'راجع المدة: يجب أن يكون تاريخ البداية قبل تاريخ النهاية.';
  end if;
  return (
    with e as materialized (select x.*, i.type from public.stock_entries x join public.stock_items i on i.code = x.item_code where x.qty is not null),
    counted as (select distinct on (e.item_code) e.item_code, e.work_date, e.qty from e where e.kind = 'count' order by e.item_code, e.work_date desc),
    reported as (select distinct e.work_date, e.holder from e where e.kind = 'used_report'),
    -- المستهلك المعتمد: التقرير اليدوي، وإلا فبلاغات الجهاز. والأداة المستهلكة تُستهلك عند صرفها
    used as (select e.holder, e.item_code, e.work_date, e.type, e.qty from e
              left join reported r on r.work_date = e.work_date and r.holder = e.holder
              where e.type <> 'tool' and (e.kind = 'used_report' or e.kind = 'used_device' and r.holder is null)
             union all
             select e.holder, e.item_code, e.work_date, e.type, case e.kind when 'issued' then e.qty else -e.qty end from e where e.type = 'tool' and e.kind in ('issued', 'returned')),
    -- كل حركة كما تؤثر في ما مع الجهة
    moves as (select e.holder, e.item_code, case e.kind when 'issued' then e.qty else -e.qty end as qty from e where e.type <> 'tool' and e.kind in ('issued', 'returned', 'transfer')
              union all select e.to_holder, e.item_code, e.qty from e where e.type <> 'tool' and e.kind = 'transfer'
              union all select u.holder, u.item_code, -u.qty from used u where u.type <> 'tool'),
    custody as (select m.holder, m.item_code, sum(m.qty) as held from moves m where m.holder <> '' group by 1, 2),
    ranged as (select x.holder, x.item_code, sum(x.issued) as issued, sum(x.report) as report, sum(x.device) as device, sum(x.returned) as returned, sum(x.moved) as moved from (
                 select e.holder, e.item_code, case when e.kind = 'issued' then e.qty else 0 end as issued, case when e.kind = 'used_report' then e.qty else 0 end as report,
                        case when e.kind = 'used_device' then e.qty else 0 end as device, case when e.kind = 'returned' then e.qty else 0 end as returned,
                        case when e.kind = 'transfer' then -e.qty else 0 end as moved from e where e.work_date between p_from and p_to
                 union all select e.to_holder, e.item_code, 0, 0, 0, 0, e.qty from e where e.kind = 'transfer' and e.work_date between p_from and p_to) x
                where x.holder <> '' group by 1, 2),
    -- الرجيع: قديم مقابل كل ما رُكّب من المواد التي لها رجيع، منذ أول تسجيل
    scrap as (select x.holder, x.item_code, sum(x.due) as due, sum(x.received) as received from (
                select u.holder, u.item_code, u.qty as due, 0 as received from used u where u.type = 'returnable'
                union all select e.holder, e.item_code, 0, e.qty from e where e.kind = 'scrap') x group by 1, 2),
    -- معدل الصرف: آخر 30 يومًا، لأيام الصرف وحدها
    recent as (select e.item_code, sum(e.qty) as qty from e where e.kind = 'issued' and e.work_date > v_today - 30 and e.work_date <= v_today group by 1),
    recent_days as (select count(distinct e.work_date) as n from e where e.kind = 'issued' and e.qty > 0 and e.work_date > v_today - 30 and e.work_date <= v_today)
    select jsonb_build_object(
      'items', (select coalesce(jsonb_agg(jsonb_build_object('code', i.code, 'name', i.name, 'type', i.type, 'unit', i.unit, 'min', i.min_qty, 'active', i.active,
          'counted_on', c.work_date, 'balance', b.balance, 'bought', r.bought, 'company', r.company, 'issued', r.issued, 'returned', r.returned, 'scrap', r.scrap, 'scrap_out', r.scrap_out, 'scrap_balance', z.balance, 'scrap_last', z.last_out,
          'used', (select coalesce(sum(u.qty), 0) from used u where u.item_code = i.code and u.work_date between p_from and p_to),
          'held', (select coalesce(sum(h.held), 0) from custody h where h.item_code = i.code),
          'days', case when (select n from recent_days) >= 3 and q.qty > 0 then floor(greatest(b.balance, 0) * (select n from recent_days) / q.qty) end) order by i.name), '[]')
          from public.stock_items i
          left join counted c on c.item_code = i.code
          left join recent q on q.item_code = i.code
          cross join lateral (select coalesce(c.qty, 0) + coalesce(sum(case when e.kind in ('bought', 'company', 'returned') then e.qty when e.kind = 'issued' then -e.qty end), 0) as balance
                                from e where e.item_code = i.code and (c.work_date is null or e.work_date > c.work_date)) b
          cross join lateral (select coalesce(sum(e.qty) filter (where e.kind = 'bought'), 0) as bought, coalesce(sum(e.qty) filter (where e.kind = 'company'), 0) as company,
                                     coalesce(sum(e.qty) filter (where e.kind = 'issued'), 0) as issued, coalesce(sum(e.qty) filter (where e.kind = 'returned'), 0) as returned,
                                     coalesce(sum(e.qty) filter (where e.kind = 'scrap'), 0) as scrap, coalesce(sum(e.qty) filter (where e.kind = 'scrap_out'), 0) as scrap_out
                                from e where e.item_code = i.code and e.work_date between p_from and p_to) r
          cross join lateral (select coalesce(sum(case e.kind when 'scrap' then e.qty when 'scrap_out' then -e.qty end), 0) as balance, max(e.work_date) filter (where e.kind = 'scrap_out' and e.qty > 0) as last_out
                                from e where e.item_code = i.code) z),
      'holders', (select coalesce(jsonb_agg(jsonb_build_object('holder', x.holder, 'item', x.item_code, 'issued', coalesce(r.issued, 0), 'report', coalesce(r.report, 0), 'device', coalesce(r.device, 0),
          'returned', coalesce(r.returned, 0), 'moved', coalesce(r.moved, 0), 'held', coalesce(h.held, 0)) order by char_length(x.holder), x.holder, x.item_code), '[]')
          from (select r.holder, r.item_code from ranged r where r.issued + r.report + r.device + r.returned + abs(r.moved) <> 0 union select h.holder, h.item_code from custody h where h.held <> 0) x
          left join ranged r on r.holder = x.holder and r.item_code = x.item_code
          left join custody h on h.holder = x.holder and h.item_code = x.item_code),
      -- الفرق بين التقرير اليدوي وبلاغات الجهاز، في الأيام التي وصل فيها الاثنان
      'differences', (select coalesce(jsonb_agg(jsonb_build_object('date', d.work_date, 'holder', d.holder, 'item', d.item_code, 'report', d.report, 'device', d.device,
          'supervisor', coalesce(t.supervisor_code, '')) order by d.work_date desc, char_length(d.holder), d.holder, d.item_code), '[]')
          from (select e.work_date, e.holder, e.item_code, coalesce(sum(e.qty) filter (where e.kind = 'used_report'), 0) as report, coalesce(sum(e.qty) filter (where e.kind = 'used_device'), 0) as device
                  from e join reported r on r.work_date = e.work_date and r.holder = e.holder
                 where e.type <> 'tool' and e.kind in ('used_report', 'used_device') and e.work_date between p_from and p_to
                   and exists (select 1 from e v where v.work_date = e.work_date and v.holder = e.holder and v.kind = 'used_device')
                 group by 1, 2, 3) d
          left join public.daily_teams t on t.work_date = d.work_date and t.team_code = d.holder
         where d.report <> d.device),
      -- فرق صُرفت لها مواد أو بلّغت باستهلاك في يوم مضى، ولم يُسجَّل تقريرها اليدوي
      'missing', (select coalesce(jsonb_agg(jsonb_build_object('date', m.work_date, 'holder', m.holder, 'supervisor', coalesce(t.supervisor_code, '')) order by m.work_date desc, char_length(m.holder), m.holder), '[]')
          from (select distinct e.work_date, e.holder from e where e.type <> 'tool' and e.kind in ('issued', 'used_device') and e.qty > 0 and e.holder ~ '^T[0-9]{2,3}$'
                   and e.work_date between p_from and p_to and e.work_date < v_today) m
          left join public.daily_teams t on t.work_date = m.work_date and t.team_code = m.holder
         where not exists (select 1 from reported r where r.work_date = m.work_date and r.holder = m.holder)),
      'scrap', (select coalesce(jsonb_agg(jsonb_build_object('holder', c.holder, 'item', c.item_code, 'due', c.due, 'received', c.received) order by c.due - c.received desc, char_length(c.holder), c.holder), '[]')
          from scrap c where c.holder <> '' and c.due <> c.received),
      'day', (select coalesce(jsonb_agg(jsonb_build_object('holder', e.holder, 'to', e.to_holder, 'item', e.item_code, 'kind', e.kind, 'qty', e.qty)), '[]') from e where e.work_date = p_day)));
end $$;

-- 3) الحفظ: إما أن يُحفظ كله أو لا يُحفظ شيء
-- p_items: [{"code": "" للجديد، "name", "type", "unit", "min", "active"}]
-- p_entries: [{"date", "holder": رمز الفرقة أو المشرف، وفارغ للمستودع، "to": الآخذ في المناولة، "item": رمز الصنف، أو "item_name": اسمه إن كان جديدًا، "kind", "qty": فارغ لإلغاء الكمية}]
create or replace function public.stock_save(p_items jsonb, p_entries jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  r      record;
  v_next int;
  v_bad  text;
  v_n    int;
begin
  perform private.require_distribution();
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_typeof(p_entries) is distinct from 'array' then
    raise exception 'بيانات المخزون غير صحيحة. لم يُحفظ شيء.';
  end if;
  perform pg_advisory_xact_lock(hashtext('stock'));

  select coalesce(max(substr(i.code, 2)::int), 0) into v_next from public.stock_items i where i.code ~ '^M[0-9]{3,8}$';
  for r in select coalesce(x.code, '') as code, btrim(regexp_replace(coalesce(x.name, ''), '\s+', ' ', 'g')) as name, coalesce(x.type, '') as type, btrim(coalesce(x.unit, '')) as unit, x.min, coalesce(x.active, true) as active
             from jsonb_to_recordset(p_items) as x (code text, name text, type text, unit text, min numeric, active boolean)
  loop
    if r.name = '' or char_length(r.name) > 120 or char_length(r.unit) > 30 or r.min < 0 or r.type not in ('', 'tool', 'material', 'returnable') then
      raise exception 'راجع بيانات الصنف «%»: الاسم مطلوب، والحد الأدنى لا يقل عن صفر. لم يُحفظ شيء.', left(r.name, 60);
    end if;
    if exists (select 1 from public.stock_items i where lower(i.name) = lower(r.name) and i.code <> r.code) then
      raise exception 'الصنف «%» موجود من قبل. لم يُحفظ شيء.', r.name;
    end if;
    if r.code = '' then
      v_next := v_next + 1;
      insert into public.stock_items (code, name, type, unit, min_qty, active) values ('M' || lpad(v_next::text, 3, '0'), r.name, r.type, r.unit, r.min, r.active);
    else
      update public.stock_items i set name = r.name, type = r.type, unit = r.unit, min_qty = r.min, active = r.active where i.code = r.code;
      if not found then raise exception 'الصنف «%» لم يعد موجودًا. أعد تحميل الصفحة. لم يُحفظ شيء.', r.name; end if;
    end if;
  end loop;

  create temp table if not exists stock_incoming (work_date date, holder text, to_holder text, item_code text, item_name text, kind text, qty numeric) on commit drop;
  delete from pg_temp.stock_incoming where true;
  insert into pg_temp.stock_incoming
  select x.date, coalesce(x.holder, ''), coalesce(x."to", ''), coalesce(i.code, ''), coalesce(x.item, x.item_name, ''), coalesce(x.kind, ''), x.qty
    from jsonb_to_recordset(p_entries) as x (date date, holder text, "to" text, item text, item_name text, kind text, qty numeric)
    left join public.stock_items i on case when coalesce(x.item, '') <> '' then i.code = x.item else lower(i.name) = lower(btrim(regexp_replace(x.item_name, '\s+', ' ', 'g'))) end;

  select string_agg(distinct n.item_name, '، ') into v_bad from pg_temp.stock_incoming n where n.item_code = '';
  if v_bad is not null then raise exception 'أصناف غير موجودة: %. أعد تحميل الصفحة. لم يُحفظ شيء.', v_bad; end if;
  if exists (select 1 from pg_temp.stock_incoming n where n.work_date is null or n.work_date not between current_date - 1100 and current_date + 1) then
    raise exception 'راجع التواريخ: يوجد تاريخ فارغ أو بعيد. لم يُحفظ شيء.';
  end if;
  if exists (select 1 from pg_temp.stock_incoming n where n.qty < 0 or n.qty >= 1e10) then
    raise exception 'الكمية لا تكون أقل من صفر. لم يُحفظ شيء.';
  end if;
  if exists (select 1 from pg_temp.stock_incoming n where n.kind not in ('count', 'bought', 'company', 'issued', 'used_report', 'used_device', 'returned', 'scrap', 'scrap_out', 'transfer')
                or n.kind in ('count', 'bought', 'company', 'scrap_out') and n.holder <> '' or n.kind in ('used_report', 'used_device', 'transfer') and n.holder = ''
                or (n.kind = 'transfer') <> (n.to_holder <> '') or n.kind = 'transfer' and n.holder = n.to_holder)
     or exists (select 1 from pg_temp.stock_incoming n cross join lateral (values (n.holder), (n.to_holder)) h (code)
                 where h.code <> '' and h.code !~ '^T[0-9]{2,3}$' and not exists (select 1 from public.supervisors s where s.code = h.code))
     or exists (select 1 from pg_temp.stock_incoming n group by n.work_date, n.holder, n.to_holder, n.item_code, n.kind having count(*) > 1) then
    raise exception 'بيانات الكميات غير صحيحة. أعد تحميل الصفحة. لم يُحفظ شيء.';
  end if;

  insert into public.stock_entries as s (work_date, holder, to_holder, item_code, kind, qty, updated_by)
  select n.work_date, n.holder, n.to_holder, n.item_code, n.kind, n.qty, auth.uid() from pg_temp.stock_incoming n
  on conflict (work_date, holder, to_holder, item_code, kind) do update set qty = excluded.qty, updated_at = now(), updated_by = excluded.updated_by
   where s.qty is distinct from excluded.qty;
  get diagnostics v_n = row_count;
  return jsonb_build_object('changed', v_n);
end $$;

revoke all on function public.stock_load(date, date, date), public.stock_save(jsonb, jsonb) from public, anon, authenticated;
grant execute on function public.stock_load(date, date, date), public.stock_save(jsonb, jsonb) to authenticated;

commit;

notify pgrst, 'reload schema';

-- 4) تقرير المراجعة (قراءة فقط)
select * from (
  select 1 as "م", 'أوامر المخزون مغلقة أمام الرابط العام' as "البند",
         case when has_function_privilege('anon', 'public.stock_load(date, date, date)', 'execute') or has_function_privilege('anon', 'public.stock_save(jsonb, jsonb)', 'execute') then 'راجع' else 'سليم' end as "الحالة"
  union all
  select 2, 'جداول المخزون مغلقة أمام القراءة المباشرة',
         case when has_table_privilege('anon', 'public.stock_items', 'select') or has_table_privilege('authenticated', 'public.stock_items', 'select')
                or has_table_privilege('anon', 'public.stock_entries', 'select') or has_table_privilege('authenticated', 'public.stock_entries', 'select') then 'راجع' else 'سليم' end
  union all
  select 3, 'عدد الأصناف المسجلة', count(*)::text from public.stock_items
  union all
  select 4, 'عدد الكميات المسجلة', count(*)::text from public.stock_entries where qty is not null
  union all
  -- الجداول القديمة من supervisors_db v1.2: هل فيها بيانات؟ (لم تتغير)
  select 5, 'سطور الجدول القديم ' || t.name, coalesce((xpath('/row/n/text()', query_to_xml(format('select count(*) as n from public.%I', t.name), false, true, '')))[1]::text, '0')
    from unnest(array['items', 'stock_movements', 'team_reports', 'report_tasks']) as t (name) where to_regclass('public.' || t.name) is not null
) report
order by 1, 2;

-- ============================================================
-- لوحة توزيع الفرق: سؤال الصباح على تيليجرام  |  distribution_telegram  |  الإصدار v1.0  |  2026-12-29
-- يُشغّل مرة واحدة بعد distribution_v3.0.sql، وبعد نشر الدالة distribution-bot وحفظ السر TELEGRAM_BOT_TOKEN في Supabase.
-- لا يوضع رمز البوت في هذا الملف ولا في أي ملف آخر.
--
-- ما الذي يضيفه:
--   * ربط حساب مدير المشرفين بتيليجرام برابط يصلح مرة واحدة لمدة 15 دقيقة.
--   * سؤال كل يوم الساعة 8 صباحًا بتوقيت الرياض: هل الخطة كما هي أم حصل تعديل؟ وإن تعذر الإرسال تُعاد المحاولة كل 10 دقائق إلى 8:50.
--   * الاعتماد النهائي من الرسالة نفسها. ولا يُقبل إلا من الحساب المربوط ما دام له دور مدير المشرفين.
--   * من لا يجيب لا تُعتمد خطته تلقائيًا.
-- * يمكن تشغيل الملف أكثر من مرة، وإن حدث خطأ أُلغيت كل التعديلات.
-- * لإيقاف السؤال اليومي: select cron.unschedule('distribution-morning');
-- ============================================================

begin;

do $$
begin
  if to_regprocedure('public.distribution_stages(date)') is null then
    raise exception 'شغّل distribution_v3.0.sql أولًا. لم يُجرَ أي تعديل.';
  end if;
end $$;

create extension if not exists pg_cron;
create extension if not exists pg_net;

-- 1) الجداول
create table if not exists private.telegram_links (
  user_id   uuid primary key references auth.users (id) on delete cascade,
  chat_id   bigint not null unique,
  linked_at timestamptz not null default now()
);
create table if not exists private.telegram_codes (
  user_id    uuid primary key references auth.users (id) on delete cascade,
  code       text not null unique,
  expires_at timestamptz not null
);
create table if not exists private.telegram_asked (
  work_date date not null,
  chat_id   bigint not null,
  asked_at  timestamptz not null default now(),
  primary key (work_date, chat_id)
);
alter table private.telegram_links enable row level security;
alter table private.telegram_codes enable row level security;
alter table private.telegram_asked enable row level security;
revoke all on private.telegram_links, private.telegram_codes, private.telegram_asked from public, anon, authenticated;

-- 2) الربط من اللوحة
create or replace function private.require_supervisors_manager() returns void
language plpgsql stable set search_path = '' as $$
begin
  if not private.has_role('supervisors_manager') then
    raise exception 'سؤال الصباح لحساب مدير المشرفين فقط.' using errcode = '42501';
  end if;
end $$;

create or replace function public.distribution_telegram_status() returns boolean
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.require_supervisors_manager();
  return exists (select 1 from private.telegram_links l where l.user_id = auth.uid());
end $$;

create or replace function public.distribution_telegram_code() returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_code text := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
begin
  perform private.require_supervisors_manager();
  insert into private.telegram_codes as c (user_id, code, expires_at) values (auth.uid(), v_code, now() + interval '15 minutes')
  on conflict (user_id) do update set code = excluded.code, expires_at = excluded.expires_at;
  return v_code;
end $$;

create or replace function public.distribution_telegram_unlink() returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.require_supervisors_manager();
  delete from private.telegram_links l where l.user_id = auth.uid();
  delete from private.telegram_codes c where c.user_id = auth.uid();
end $$;

-- 3) أوامر البوت (service_role فقط)
-- صاحب المحادثة إن كان دوره مدير المشرفين الآن
create or replace function private.telegram_manager(p_chat bigint) returns uuid
language sql stable set search_path = '' as $$
  select l.user_id from private.telegram_links l join private.staff_roles r on r.user_id = l.user_id and r.role = 'supervisors_manager' where l.chat_id = p_chat;
$$;

-- حالة اليوم كما تظهر في الرسالة
create or replace function private.telegram_day(p_date date) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_build_object('date', p_date, 'approved', x.v ->> 'approved_at' is not null, 'final', x.v ->> 'final_at' is not null,
    'teams', jsonb_array_length(x.v -> 'teams'), 'workers', (select count(*) from jsonb_array_elements(x.v -> 'teams') t, jsonb_array_elements_text(t -> 'workers')),
    'changed', (select count(*) from public.distribution_days d, private.distribution_diff(d.plan, x.v -> 'teams') where d.work_date = p_date and d.plan is not null),
    'stamp', left(md5(x.v::text), 16))
  from (select private.distribution_day(p_date) as v) x;
$$;

create or replace function public.distribution_bot_link(p_code text, p_chat bigint) returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid;
begin
  delete from private.telegram_codes c where c.code = p_code and c.expires_at > now()
    and exists (select 1 from private.staff_roles r where r.user_id = c.user_id and r.role = 'supervisors_manager') returning c.user_id into v_user;
  if v_user is null then return false; end if;
  delete from private.telegram_links l where l.chat_id = p_chat or l.user_id = v_user;
  insert into private.telegram_links (user_id, chat_id) values (v_user, p_chat);
  return true;
end $$;

-- من يُسأل الآن. كل محادثة مرة واحدة في اليوم، وبين 8 و9 صباحًا فقط، فلا يفيد استدعاء الدالة من الخارج في تكرار الرسائل
create or replace function public.distribution_bot_ask() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_now timestamp := now() at time zone 'Asia/Riyadh';
  v_day jsonb;
  v_chats jsonb;
begin
  if extract(hour from v_now) <> 8 then return null; end if;
  v_day := private.telegram_day(v_now::date);
  -- يوم بلا فرق (إجازة مثلًا) أو معتمد نهائيًا: لا سؤال
  if (v_day ->> 'teams')::int = 0 or (v_day ->> 'final')::boolean then return null; end if;
  with asked as (
    insert into private.telegram_asked (work_date, chat_id)
    select v_now::date, l.chat_id from private.telegram_links l where private.telegram_manager(l.chat_id) is not null
    on conflict do nothing returning chat_id)
  select jsonb_agg(chat_id::text) into v_chats from asked;
  if v_chats is null then return null; end if;
  return v_day || jsonb_build_object('chats', v_chats);
end $$;

-- لم تصل الرسالة: يُعاد إرسالها في المحاولة التالية
create or replace function public.distribution_bot_unsent(p_date date, p_chat bigint) returns void
language sql security definer set search_path = '' as $$
  delete from private.telegram_asked a where a.work_date = p_date and a.chat_id = p_chat;
$$;

-- الجواب «كما هي». status: denied | old | changed | draft | final
create or replace function public.distribution_bot_confirm(p_chat bigint, p_date date, p_stamp text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := private.telegram_manager(p_chat);
  v_day  jsonb;
begin
  if v_user is null then return jsonb_build_object('status', 'denied'); end if;
  if p_date is distinct from (now() at time zone 'Asia/Riyadh')::date then return jsonb_build_object('status', 'old'); end if;
  perform pg_advisory_xact_lock(hashtext('distribution'), p_date - date '2000-01-01');
  v_day := private.telegram_day(p_date);
  if (v_day ->> 'final')::boolean then return v_day || jsonb_build_object('status', 'final'); end if;
  if not (v_day ->> 'approved')::boolean then return v_day || jsonb_build_object('status', 'draft'); end if;
  -- عُدّل التوزيع بعد إرسال الرسالة: يُعرض عليه من جديد ولا يُعتمد ما لم يره
  if v_day ->> 'stamp' is distinct from p_stamp then return v_day || jsonb_build_object('status', 'changed'); end if;
  update public.distribution_days d set final_at = now(), final_by = v_user, final_via = 'telegram' where d.work_date = p_date;
  return v_day || jsonb_build_object('status', 'final');
end $$;

create or replace function public.distribution_bot_day(p_chat bigint) returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when private.telegram_manager(p_chat) is not null then private.telegram_day((now() at time zone 'Asia/Riyadh')::date) end;
$$;

revoke all on function public.distribution_telegram_status(), public.distribution_telegram_code(), public.distribution_telegram_unlink(),
  public.distribution_bot_link(text, bigint), public.distribution_bot_ask(), public.distribution_bot_unsent(date, bigint),
  public.distribution_bot_confirm(bigint, date, text), public.distribution_bot_day(bigint) from public, anon, authenticated;
grant execute on function public.distribution_telegram_status(), public.distribution_telegram_code(), public.distribution_telegram_unlink() to authenticated;
grant execute on function public.distribution_bot_link(text, bigint), public.distribution_bot_ask(), public.distribution_bot_unsent(date, bigint),
  public.distribution_bot_confirm(bigint, date, text), public.distribution_bot_day(bigint) to service_role;

-- 4) الموعد: الساعة 5 بتوقيت غرينتش هي 8 صباحًا في الرياض طوال السنة. ولا يحمل الطلب أي مفتاح
select cron.schedule('distribution-morning', '*/10 5 * * *', $job$
  select net.http_post(url := 'https://wgiojybhlswfokksllqh.supabase.co/functions/v1/distribution-bot',
    headers := '{"Content-Type": "application/json"}'::jsonb, body := '{"action": "ask"}'::jsonb, timeout_milliseconds := 20000);
$job$);

commit;

notify pgrst, 'reload schema';

-- 5) تقرير المراجعة (قراءة فقط)
select * from (
  select 1 as "م", 'أوامر البوت مغلقة أمام الرابط العام وحسابات الموظفين' as "البند",
         case when exists (select 1 from pg_proc p, unnest(array['anon', 'authenticated']) r where p.pronamespace = 'public'::regnamespace and p.proname like 'distribution\_bot\_%' and has_function_privilege(r, p.oid, 'execute')) then 'راجع' else 'سليم' end as "الحالة"
  union all
  select 2, 'موعد السؤال اليومي (8 صباحًا بتوقيت الرياض)', case when exists (select 1 from cron.job where jobname = 'distribution-morning' and active) then 'سليم' else 'راجع' end
  union all
  select 3, 'حسابات لها دور مدير المشرفين', count(*)::text from private.staff_roles where role = 'supervisors_manager'
  union all
  select 4, 'حسابات مربوطة بتيليجرام', count(*)::text from private.telegram_links
) report
order by 1;
